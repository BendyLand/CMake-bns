--
-- actions/init/init_scanner.lua
-- Recursively scans a project directory for C/C++ source and header files
-- (including variants like .C, .cc, .cxx, .hpp, .hh, etc.) and synthesizes
-- Premake glob paths and include directories for Step 1 pre-population.
--

	local p = premake
	p.init = p.init or {}
	p.init.scanner = {}
	local scanner = p.init.scanner

	-- Directories ignored during recursive auto-detection
	local IGNORED_DIRS = {
		["build"]           = true,
		["_build"]          = true,
		["builddir"]        = true,
		["bin"]             = true,
		["obj"]             = true,
		["out"]             = true,
		["debug"]           = true,
		["release"]         = true,
		["x64"]             = true,
		["win32"]           = true,
		["cmakefiles"]      = true,
		["_deps"]           = true,
		["vcpkg_installed"] = true,
		["node_modules"]    = true,
		["target"]          = true,
		["dist"]            = true,
		["artifacts"]       = true,
		["__pycache__"]     = true,
		["docs"]            = true,
		["doc"]             = true,
		["html"]            = true,
		["latex"]           = true,
	}

	-- Auxiliary top-level directories excluded from primary target globs when primary sources exist
	-- (prevents `tests/main.cpp` or `examples/demo.cpp` from causing duplicate `main` linker errors)
	local AUXILIARY_TOP_DIRS = {
		["test"]       = true,
		["tests"]      = true,
		["testing"]    = true,
		["examples"]   = true,
		["example"]    = true,
		["samples"]    = true,
		["sample"]     = true,
		["benchmarks"] = true,
		["benchmark"]  = true,
		["bench"]      = true,
		["fuzz"]       = true,
	}

	local CONTAINER_TOP_DIRS = {
		["libs"]        = true,
		["lib"]         = true,
		["modules"]     = true,
		["packages"]    = true,
		["subprojects"] = true,
	}

	local function isIgnoredDirName(name)
		local low = name:lower()
		if IGNORED_DIRS[low] then
			return true
		end
		if low:match("^cmake%-build%-") then
			return true
		end
		return false
	end

	-- Case-sensitive C / C++ extension classification
	local CPP_SOURCE_EXTS = {
		[".cpp"]  = true,
		[".cc"]   = true,
		[".cxx"]  = true,
		[".c++"]  = true,
		[".cp"]   = true,
		[".C"]    = true,
		[".ixx"]  = true,
		[".cppm"] = true,
		[".mm"]   = true,
	}

	local C_SOURCE_EXTS = {
		[".c"] = true,
	}

	local CPP_HEADER_EXTS = {
		[".hpp"] = true,
		[".hh"]  = true,
		[".hxx"] = true,
		[".h++"] = true,
		[".H"]   = true,
		[".ipp"] = true,
		[".tpp"] = true,
	}

	local COMMON_HEADER_EXTS = {
		[".h"]   = true,
		[".inl"] = true,
		[".inc"] = true,
	}


	local function getExtensionExact(filename)
		local dot = filename:match("^.*()%.")
		if not dot or dot == 1 then
			return nil
		end
		return filename:sub(dot)
	end


	-- Strip C/C++ comments and string/character literals, while preserving `extern "C"` markers.
	local function stripCommentsAndLiterals(src)
		local out = {}
		local i = 1
		local n = #src
		while i <= n do
			local c1 = src:sub(i, i)
			local c2 = (i < n) and src:sub(i + 1, i + 1) or ""
			if c1 == "/" and c2 == "/" then
				i = i + 2
				while i <= n and src:sub(i, i) ~= "\n" do
					i = i + 1
				end
			elseif c1 == "/" and c2 == "*" then
				i = i + 2
				while i <= n do
					if src:sub(i, i) == "*" and src:sub(i + 1, i + 1) == "/" then
						i = i + 2
						break
					end
					i = i + 1
				end
				table.insert(out, " ")
			elseif c1 == '"' or c1 == "'" then
				-- Keep `"C"` right after `extern` so `extern "C" { ... }` linkage blocks are recognizable
				local recent = table.concat(out, "", math.max(1, #out - 12), #out)
				local quote = c1
				local startQuote = i
				i = i + 1
				while i <= n do
					local ch = src:sub(i, i)
					if ch == "\\" and i < n then
						i = i + 2
					elseif ch == quote then
						i = i + 1
						break
					else
						i = i + 1
					end
				end
				local literal = src:sub(startQuote, i - 1)
				if literal == '"C"' and recent:match("extern%s*$") then
					table.insert(out, '"C"')
				else
					table.insert(out, " ")
				end
			else
				table.insert(out, c1)
				i = i + 1
			end
		end
		return table.concat(out)
	end


	-- Keep only top-level scope (brace depth 0, or inside `extern "C" { ... }`) so
	-- `struct Foo { int main() {} };` and `namespace bar { int main() {} }` never false-positive.
	local function extractTopLevelDeclarations(cleanCode)
		local top = {}
		local braceStack = {} -- stack of booleans: true = transparent (`extern "C"`), false = nested scope
		local i = 1
		local n = #cleanCode
		while i <= n do
			local ch = cleanCode:sub(i, i)
			if ch == "{" then
				local isTransparent = (#braceStack == 0 or braceStack[#braceStack] == true)
					and cleanCode:sub(math.max(1, i - 24), i - 1):match('extern%s+"C"%s*$') ~= nil
				table.insert(braceStack, isTransparent)
				table.insert(top, " ")
			elseif ch == "}" then
				if #braceStack > 0 then
					table.remove(braceStack)
				end
				table.insert(top, " ")
			else
				if #braceStack == 0 or braceStack[#braceStack] == true then
					table.insert(top, ch)
				end
			end
			i = i + 1
		end
		return table.concat(top)
	end


	local function hasStandaloneFunctionToken(topLevelCode, fnName)
		local searchPos = 1
		local pat = "()(" .. fnName .. "%s*%()"
		while true do
			local startIdx, matched = topLevelCode:match(pat, searchPos)
			if not startIdx then
				return false
			end
			-- Ensure identifier boundary before fnName and reject `.main(`, `->main(`, `::main(`
			local prevChar = (startIdx > 1) and topLevelCode:sub(startIdx - 1, startIdx - 1) or ""
			if not prevChar:match("[%w_]") then
				local prefix = topLevelCode:sub(math.max(1, startIdx - 16), startIdx - 1)
				if not prefix:match("[%.>:]%s*$") then
					-- Require a return-type / calling-convention identifier before `main(` (avoids bare calls)
					if prefix:match("[%w_]%s+$") or prefix:match("%*%s*$") then
						return true
					end
				end
			end
			searchPos = startIdx + #matched
		end
	end


	-- Curated mapping from unambiguous system / third-party `<header>` includes to linker inputs
	local SYSTEM_HEADER_LIB_MAP = {
		["pthread.h"]          = { linux = "pthread" },
		["thread"]             = { linux = "pthread" },
		["dlfcn.h"]            = { linux = "dl" },
		["math.h"]             = { cOnlyLinux = "m" },
		["zlib.h"]             = { all = "z" },
		["bzlib.h"]            = { all = "bz2" },
		["lzma.h"]             = { all = "lzma" },
		["zstd.h"]             = { all = "zstd" },
		["curl/curl.h"]        = { all = "curl" },
		["openssl/ssl.h"]      = { all = { "ssl", "crypto" } },
		["openssl/crypto.h"]   = { all = "crypto" },
		["openssl/evp.h"]      = { all = "crypto" },
		["sqlite3.h"]          = { all = "sqlite3" },
		["png.h"]              = { all = "png" },
		["jpeglib.h"]          = { all = "jpeg" },
		["expat.h"]            = { all = "expat" },
		["ncurses.h"]          = { all = "ncurses" },
		["curses.h"]           = { all = "ncurses" },
		["readline/readline.h"]= { all = "readline" },
		["uv.h"]               = { all = "uv" },
		["SDL2/SDL.h"]         = { all = "SDL2" },
		["SDL3/SDL.h"]         = { all = "SDL3" },
		["GLFW/glfw3.h"]       = { all = "glfw" },
		["vulkan/vulkan.h"]    = { windows = "vulkan-1", linux = "vulkan", macos = "vulkan" },
		["GL/gl.h"]            = { windows = "opengl32", linux = "GL", macos = "OpenGL.framework" },
		["OpenGL/gl.h"]        = { macos = "OpenGL.framework" },
		["winsock2.h"]         = { windows = "ws2_32" },
		["ws2tcpip.h"]         = { windows = "ws2_32" },
		["winhttp.h"]          = { windows = "winhttp" },
		["wininet.h"]          = { windows = "wininet" },
		["mmsystem.h"]         = { windows = "winmm" },
		["d3d11.h"]            = { windows = "d3d11" },
		["d3d12.h"]            = { windows = "d3d12" },
		["dxgi.h"]             = { windows = "dxgi" },
		["dbghelp.h"]          = { windows = "dbghelp" },
		["bcrypt.h"]           = { windows = "bcrypt" },
	}


	local function appendUnique(list, item)
		if item and item ~= "" and not table.contains(list, item) then
			table.insert(list, item)
		end
	end


	-- Inspect a C/C++ source or header file (<= 256 KB) in a single pass to extract:
	--   1) entryKind ("exe" | "gui" | nil) for compilable source files
	--   2) quoted `#include "..."` directives (for automatic non-standard include root solving)
	--   3) angled `#include <...>` and `#pragma comment(lib, "...")` directives (for library inference)
	local function inspectSourceOrHeader(filepath, checkEntry)
		local info = {
			entryKind      = nil,
			quotedIncludes = {},
			angledIncludes = {},
			pragmaLibs     = {},
		}
		local st = os.stat(filepath)
		if st and st.size and st.size > 262144 then
			return info
		end
		local f = io.open(filepath, "rb")
		if not f then
			return info
		end
		local content = f:read("*a")
		f:close()
		if not content or content == "" then
			return info
		end

		for qInc in content:gmatch('#%s*include%s*"([^"]+)"') do
			appendUnique(info.quotedIncludes, qInc:gsub("\\", "/"))
		end
		for aInc in content:gmatch("#%s*include%s*<([^>]+)>") do
			appendUnique(info.angledIncludes, aInc:gsub("\\", "/"))
		end
		for pLib in content:gmatch('#%s*pragma%s+comment%s*%(%s*lib%s*,%s*"([^"]+)"%s*%)') do
			local stem = path.getname(pLib:gsub("\\", "/")):gsub("%.[lL][iI][bB]$", "")
			appendUnique(info.pragmaLibs, stem)
		end

		if checkEntry and (content:find("main", 1, true) or content:find("WinMain", 1, true)) then
			local topLevel = extractTopLevelDeclarations(stripCommentsAndLiterals(content))
			if hasStandaloneFunctionToken(topLevel, "main")
				or hasStandaloneFunctionToken(topLevel, "wmain")
				or hasStandaloneFunctionToken(topLevel, "SDL_main") then
				info.entryKind = "exe"
			elseif hasStandaloneFunctionToken(topLevel, "WinMain")
				or hasStandaloneFunctionToken(topLevel, "wWinMain") then
				info.entryKind = "gui"
			end
		end

		return info
	end


	-- Returns "exe" (console main/wmain), "gui" (WinMain/wWinMain), or nil
	local function classifyEntryPoint(filepath)
		return inspectSourceOrHeader(filepath, true).entryKind
	end

	scanner.classifyFileEntryPoint = classifyEntryPoint


	local function sanitizeIdentifier(name)
		if not name or name == "" then
			return "app"
		end
		local cleaned = name:gsub("[^A-Za-z0-9_%-]", "_")
		cleaned = cleaned:gsub("_+", "_")
		cleaned = cleaned:gsub("^_+", ""):gsub("_+$", "")
		if cleaned == "" then
			return "app"
		end
		return cleaned
	end


---
-- Scan `rootDir` recursively for C/C++ source and header files.
--
-- If valid files are found, returns `found = true` along with detected
-- glob paths (`sources`), `includes`, `lang`, `targetType`, `workspaceName`,
-- and `targetName`.
-- If NO valid C/C++ files are found, returns `found = false` so Step 1 leaves
-- all fields at blank defaults ("" / []).
---
	local function newScanBucket()
		return {
			rootExts            = {},
			subdirExts          = {},
			includeDirs         = {},
			headerRelPaths      = {},
			sourceFiles         = {}, -- { rel = ..., isCpp = bool, entryKind = nil|"exe"|"gui" }
			quotedIncludeRefs   = {}, -- { fromDir = ..., inc = ... }
			angledIncludes      = {},
			pragmaLibs          = {},
			hasCpp              = false,
			hasC                = false,
			hasCompilableSource = false,
			hasConsoleMain      = false,
			hasGuiMain          = false,
			sourceCount         = 0,
			headerCount         = 0,
		}
	end


	local function solveMissingIncludeDirs(rootDir, bucket)
		if #bucket.quotedIncludeRefs == 0 or #bucket.headerRelPaths == 0 then
			return
		end
		for _, ref in ipairs(bucket.quotedIncludeRefs) do
			local incSpec = ref.inc:gsub("^%./", "")
			local satisfied = false

			-- 1) Relative to the including file's own directory
			local localCand = (ref.fromDir == "." or ref.fromDir == "")
				and incSpec
				or (ref.fromDir .. "/" .. incSpec)
			if os.isfile(path.join(rootDir, localCand)) then
				satisfied = true
			end

			-- 2) Relative to any already-collected include directory
			if not satisfied then
				for incDir, _ in pairs(bucket.includeDirs) do
					local cand = (incDir == ".") and incSpec or (incDir .. "/" .. incSpec)
					if os.isfile(path.join(rootDir, cand)) then
						satisfied = true
						break
					end
				end
			end

			-- 3) Fallback: find a discovered header ending with `incSpec` and add its prefix root!
			if not satisfied then
				local suffix = "/" .. incSpec
				for _, hdrRel in ipairs(bucket.headerRelPaths) do
					if hdrRel == incSpec then
						bucket.includeDirs["."] = true
						break
					elseif hdrRel:endswith(suffix) then
						local prefixDir = hdrRel:sub(1, #hdrRel - #suffix)
						if prefixDir ~= "" then
							bucket.includeDirs[prefixDir] = true
							break
						end
					end
				end
			end
		end
	end


	local function inferDepsFromIncludes(bucket)
		local deps = {
			links          = {},
			systemIncludes = {},
			libDirs        = {},
			windowsLinks   = {},
			linuxLinks     = {},
			macosLinks     = {},
		}
		for _, aInc in ipairs(bucket.angledIncludes) do
			local spec = SYSTEM_HEADER_LIB_MAP[aInc] or SYSTEM_HEADER_LIB_MAP[aInc:lower()]
			if spec then
				if type(spec.all) == "table" then
					for _, l in ipairs(spec.all) do appendUnique(deps.links, l) end
				elseif spec.all then
					appendUnique(deps.links, spec.all)
				end
				if spec.cOnlyLinux and not bucket.hasCpp then
					appendUnique(deps.linuxLinks, spec.cOnlyLinux)
				end
				if spec.linux   then appendUnique(deps.linuxLinks, spec.linux) end
				if spec.windows then appendUnique(deps.windowsLinks, spec.windows) end
				if spec.macos   then appendUnique(deps.macosLinks, spec.macos) end
			end
		end
		for _, pLib in ipairs(bucket.pragmaLibs) do
			appendUnique(deps.windowsLinks, pLib)
		end
		return deps
	end


	function scanner.scanDirectory(rootDir)
		rootDir = path.getabsolute(rootDir or os.getcwd())

		local primary = newScanBucket()
		local aux     = newScanBucket()

		local function walk(absDir, relDir, topDir)
			local m = os.matchstart(path.join(absDir, "*"))
			local entries = {}
			while os.matchnext(m) do
				local name = os.matchname(m)
				local isFile = os.matchisfile(m)
				table.insert(entries, { name = name, isFile = isFile })
			end
			os.matchdone(m)

			for i = 1, #entries do
				local entry = entries[i]
				local name = entry.name

				-- Always skip hidden files/directories (.git, .vs, .cache, etc.)
				if name:sub(1, 1) ~= "." then
					local childAbs = path.join(absDir, name)
					local childRel = (relDir == "") and name or (relDir .. "/" .. name)

					if entry.isFile then
						local ext = getExtensionExact(name)
						if ext then
							local isCppSrc = CPP_SOURCE_EXTS[ext]
							local isCSrc   = C_SOURCE_EXTS[ext]
							local isCppHdr = CPP_HEADER_EXTS[ext]
							local isHdr    = isCppHdr or COMMON_HEADER_EXTS[ext]

							if isCppSrc or isCSrc or isHdr then
								local bucket = (topDir and AUXILIARY_TOP_DIRS[topDir:lower()]) and aux or primary
								local inspected = inspectSourceOrHeader(childAbs, isCppSrc or isCSrc)

								for _, qInc in ipairs(inspected.quotedIncludes) do
									table.insert(bucket.quotedIncludeRefs, { fromDir = relDir, inc = qInc })
								end
								for _, aInc in ipairs(inspected.angledIncludes) do
									appendUnique(bucket.angledIncludes, aInc)
								end
								for _, pLib in ipairs(inspected.pragmaLibs) do
									appendUnique(bucket.pragmaLibs, pLib)
								end

								if isCppSrc or isCppHdr then
									bucket.hasCpp = true
								end
								if isCSrc then
									bucket.hasC = true
								end
								if isCppSrc or isCSrc then
									bucket.hasCompilableSource = true
									bucket.sourceCount = bucket.sourceCount + 1
									local entryKind = inspected.entryKind
									if entryKind == "exe" then
										bucket.hasConsoleMain = true
									elseif entryKind == "gui" then
										bucket.hasGuiMain = true
									end
									table.insert(bucket.sourceFiles, {
										rel       = childRel,
										isCpp     = isCppSrc == true,
										entryKind = entryKind,
									})
								else
									bucket.headerCount = bucket.headerCount + 1
									table.insert(bucket.headerRelPaths, childRel)
								end

								if not topDir then
									bucket.rootExts[ext] = true
								else
									bucket.subdirExts[topDir] = bucket.subdirExts[topDir] or {}
									bucket.subdirExts[topDir][ext] = true
								end

								if isHdr then
									if not topDir then
										bucket.includeDirs["."] = true
									else
										-- Detect nested `.../include` or container `libs/foo/src` conventions
										local nestedInc = childRel:match("^(.-/include)/")
										local nestedSrc = CONTAINER_TOP_DIRS[topDir:lower()] and childRel:match("^(.-/src)/") or nil
										if nestedInc then
											bucket.includeDirs[nestedInc] = true
										elseif nestedSrc then
											bucket.includeDirs[nestedSrc] = true
										else
											bucket.includeDirs[topDir] = true
										end
									end
								end
							end
						end
					else
						if not isIgnoredDirName(name) then
							walk(childAbs, childRel, topDir or name)
						end
					end
				end
			end
		end

		walk(rootDir, "", nil)

		-- Prefer primary project files; fall back to auxiliary (e.g. standalone `tests/` folder) only if primary is empty
		local chosen = ((primary.sourceCount + primary.headerCount) > 0) and primary or aux
		local totalFiles = chosen.sourceCount + chosen.headerCount
		if totalFiles == 0 then
			return {
				found       = false,
				rootDir     = rootDir,
				sourceCount = 0,
				headerCount = 0,
				sources     = {},
				includes    = {},
			}
		end

		-- Solve any `#include "..."` references pointing into nested header directories
		solveMissingIncludeDirs(rootDir, chosen)

		-- Build deterministic glob list
		local sources = {}

		local rootExtKeys = table.keys(chosen.rootExts)
		table.sort(rootExtKeys)
		for _, ext in ipairs(rootExtKeys) do
			table.insert(sources, "*" .. ext)
		end

		local topDirs = table.keys(chosen.subdirExts)
		table.sort(topDirs)
		for _, dir in ipairs(topDirs) do
			local exts = table.keys(chosen.subdirExts[dir])
			table.sort(exts)
			for _, ext in ipairs(exts) do
				table.insert(sources, dir .. "/**" .. ext)
			end
		end

		-- Build deterministic include directories list
		local includes = table.keys(chosen.includeDirs)
		table.sort(includes, function(a, b)
			-- Put "include" first when present
			if a == "include" and b ~= "include" then return true end
			if b == "include" and a ~= "include" then return false end
			return a < b
		end)

		local lang = chosen.hasCpp and "c++20" or "c17"
		local targetType
		if not chosen.hasCompilableSource then
			targetType = "header_only"
		elseif chosen.hasConsoleMain then
			targetType = "exe"
		elseif chosen.hasGuiMain then
			targetType = "gui"
		else
			targetType = "static_lib"
		end

		local folderName = path.getname(rootDir)
		local wksName    = sanitizeIdentifier(folderName)
		local targetName = wksName
		local hostArch   = (p.init.steps and p.init.steps.detectHostArchKey)
			and p.init.steps.detectHostArchKey()
			or "x86_64"

		-- Synthesize full wizard state when multiple entry-point files exist OR `#include <...>` inferred libraries!
		local mainSources = {}
		local sharedSources = {}
		for _, sf in ipairs(chosen.sourceFiles) do
			if sf.entryKind then
				table.insert(mainSources, sf)
			else
				table.insert(sharedSources, sf)
			end
		end
		table.sort(mainSources, function(a, b) return a.rel < b.rel end)
		table.sort(sharedSources, function(a, b) return a.rel < b.rel end)

		local inferredDeps = inferDepsFromIncludes(chosen)
		local hasInferredDeps = (#inferredDeps.links > 0 or #inferredDeps.linuxLinks > 0
			or #inferredDeps.windowsLinks > 0 or #inferredDeps.macosLinks > 0)

		local inferredState = nil
		if p.init.steps and (#mainSources > 1 or hasInferredDeps) then
			local normArchCanonical = p.init.steps.ARCHS[hostArch] or "x86_64"
			local stateTargets = {}
			local stateDeps = {}
			local stateExports = {}
			local usedTargetNames = {}

			local function uniqueTargetName(base)
				local clean = sanitizeIdentifier(base)
				if not usedTargetNames[clean:lower()] then
					usedTargetNames[clean:lower()] = true
					return clean
				end
				local suffix = 2
				while usedTargetNames[(clean .. "_" .. tostring(suffix)):lower()] do
					suffix = suffix + 1
				end
				local final = clean .. "_" .. tostring(suffix)
				usedTargetNames[final:lower()] = true
				return final
			end

			if #mainSources > 1 then
				local sharedLibName = nil
				if #sharedSources > 0 then
					sharedLibName = uniqueTargetName(wksName .. "_common")
					local sharedSrcList = {}
					local sharedHasCpp = false
					for _, sf in ipairs(sharedSources) do
						table.insert(sharedSrcList, sf.rel)
						if sf.isCpp then sharedHasCpp = true end
					end
					for _, hr in ipairs(chosen.headerRelPaths) do
						table.insert(sharedSrcList, hr)
					end
					local sharedLangKey = (sharedHasCpp or chosen.hasCpp) and "c++20" or "c17"
					local sharedMeta = p.init.steps.LANGUAGES[sharedLangKey]
					table.insert(stateTargets, {
						name       = sharedLibName,
						rawType    = "static_lib",
						kind       = "StaticLib",
						langKey    = sharedLangKey,
						language   = sharedMeta.language,
						cdialect   = sharedMeta.cdialect,
						cppdialect = sharedMeta.cppdialect,
						sources    = sharedSrcList,
						includes   = table.shallowcopy(includes),
					})
					if #includes > 0 then
						stateExports[sharedLibName] = {
							publicIncludes = table.shallowcopy(includes),
							publicDefines  = {},
						}
					end
					stateDeps[sharedLibName] = table.deepcopy(inferredDeps)
				end

				for _, mf in ipairs(mainSources) do
					local baseStem = path.getbasename(mf.rel)
					if baseStem:lower() == "main" or baseStem:lower() == "winmain" then
						local parentDir = path.getname(path.getdirectory(mf.rel))
						if parentDir and parentDir ~= "." and parentDir ~= "" and parentDir:lower() ~= "src" then
							baseStem = parentDir
						end
					end
					local exeName = uniqueTargetName(baseStem)
					local exeLangKey = (mf.isCpp or chosen.hasCpp) and "c++20" or "c17"
					local exeMeta = p.init.steps.LANGUAGES[exeLangKey]
					local exeKind = p.init.steps.TARGET_TYPES[mf.entryKind] or "ConsoleApp"

					table.insert(stateTargets, {
						name       = exeName,
						rawType    = mf.entryKind,
						kind       = exeKind,
						langKey    = exeLangKey,
						language   = exeMeta.language,
						cdialect   = exeMeta.cdialect,
						cppdialect = exeMeta.cppdialect,
						sources    = { mf.rel },
						includes   = table.shallowcopy(includes),
					})

					local exeDeps = table.deepcopy(inferredDeps)
					if sharedLibName then
						table.insert(exeDeps.links, 1, sharedLibName)
					end
					stateDeps[exeName] = exeDeps
				end
			else
				local langMeta = p.init.steps.LANGUAGES[lang]
				table.insert(stateTargets, {
					name       = targetName,
					rawType    = targetType,
					kind       = p.init.steps.TARGET_TYPES[targetType] or "ConsoleApp",
					langKey    = lang,
					language   = langMeta.language,
					cdialect   = langMeta.cdialect,
					cppdialect = langMeta.cppdialect,
					sources    = table.shallowcopy(sources),
					includes   = table.shallowcopy(includes),
				})
				stateDeps[targetName] = inferredDeps
			end

			inferredState = {
				step1 = {
					workspace = {
						name     = wksName,
						buildDir = "build",
						modes    = { "Debug", "Release" },
						archs    = { normArchCanonical },
					},
					targets = stateTargets,
				},
				step2 = {
					exports     = stateExports,
					deps        = stateDeps,
					subprojects = {},
				},
				step3 = { compiler = {}, platforms = {}, targetOverrides = {} },
				step4 = { debug = {}, hooks = {} },
			}
		end

		return {
			found         = true,
			rootDir       = rootDir,
			sourceCount   = chosen.sourceCount,
			headerCount   = chosen.headerCount,
			workspaceName = wksName,
			targetName    = targetName,
			targetType    = targetType,
			lang          = lang,
			sources       = sources,
			includes      = includes,
			buildDir      = "build",
			modes         = { "debug", "release" },
			archs         = { hostArch },
			inferredState = inferredState,
		}
	end
