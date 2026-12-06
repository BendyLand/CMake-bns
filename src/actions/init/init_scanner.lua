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


	-- Returns "exe" (console main/wmain), "gui" (WinMain/wWinMain), or nil
	local function classifyEntryPoint(filepath)
		local st = os.stat(filepath)
		if st and st.size and st.size > 262144 then
			return nil
		end
		local f = io.open(filepath, "rb")
		if not f then
			return nil
		end
		local content = f:read("*a")
		f:close()
		if not content or not (content:find("main", 1, true) or content:find("WinMain", 1, true)) then
			return nil
		end

		local topLevel = extractTopLevelDeclarations(stripCommentsAndLiterals(content))
		if hasStandaloneFunctionToken(topLevel, "main")
			or hasStandaloneFunctionToken(topLevel, "wmain")
			or hasStandaloneFunctionToken(topLevel, "SDL_main") then
			return "exe"
		end
		if hasStandaloneFunctionToken(topLevel, "WinMain")
			or hasStandaloneFunctionToken(topLevel, "wWinMain") then
			return "gui"
		end
		return nil
	end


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
			hasCpp              = false,
			hasC                = false,
			hasCompilableSource = false,
			hasConsoleMain      = false,
			hasGuiMain          = false,
			sourceCount         = 0,
			headerCount         = 0,
		}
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

								if isCppSrc or isCppHdr then
									bucket.hasCpp = true
								end
								if isCSrc then
									bucket.hasC = true
								end
								if isCppSrc or isCSrc then
									bucket.hasCompilableSource = true
									bucket.sourceCount = bucket.sourceCount + 1
									if not bucket.hasConsoleMain then
										local entryKind = classifyEntryPoint(childAbs)
										if entryKind == "exe" then
											bucket.hasConsoleMain = true
										elseif entryKind == "gui" then
											bucket.hasGuiMain = true
										end
									end
								else
									bucket.headerCount = bucket.headerCount + 1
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
		local targetName = sanitizeIdentifier(folderName)
		local hostArch = (p.init.steps and p.init.steps.detectHostArchKey)
			and p.init.steps.detectHostArchKey()
			or "x86_64"

		return {
			found         = true,
			rootDir       = rootDir,
			sourceCount   = chosen.sourceCount,
			headerCount   = chosen.headerCount,
			workspaceName = sanitizeIdentifier(folderName),
			targetName    = targetName,
			targetType    = targetType,
			lang          = lang,
			sources       = sources,
			includes      = includes,
			buildDir      = "build",
			modes         = { "debug", "release" },
			archs         = { hostArch },
		}
	end
