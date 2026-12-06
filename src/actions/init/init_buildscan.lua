--
-- actions/init/init_buildscan.lua
-- Parses existing project build files (Makefiles, Automake/Autoconf Makefiles,
-- and CMakeLists.txt) to automatically pre-populate both mandatory and optional
-- Premake configuration fields (targets, exact sources, includes, defines,
-- linked libraries, language dialect, warnings, sanitizers, and compiler/linker flags).
--

	local p = premake
	p.init = p.init or {}
	p.init.buildscan = {}
	local buildscan = p.init.buildscan


	local SOURCE_CANDIDATE_EXTS = { ".c", ".cpp", ".cc", ".cxx", ".C", ".c++", ".cp" }
	local KNOWN_SOURCE_EXTS = {
		[".c"] = true, [".cpp"] = true, [".cc"] = true, [".cxx"] = true,
		[".C"] = true, [".c++"] = true, [".cp"] = true, [".ixx"] = true, [".cppm"] = true,
		[".h"] = true, [".hpp"] = true, [".hh"] = true, [".hxx"] = true,
		[".H"] = true, [".h++"] = true, [".inl"] = true, [".ipp"] = true, [".inc"] = true,
	}
	local CPP_EXTS = {
		[".cpp"] = true, [".cc"] = true, [".cxx"] = true, [".C"] = true,
		[".c++"] = true, [".cp"] = true, [".ixx"] = true, [".cppm"] = true,
		[".hpp"] = true, [".hh"] = true, [".hxx"] = true, [".H"] = true, [".h++"] = true,
	}


	local function appendUnique(list, item)
		if item and item ~= "" and not table.contains(list, item) then
			table.insert(list, item)
		end
	end


	local function sliceArray(arr, first, last)
		local out = {}
		for idx = first, (last or #arr) do
			if arr[idx] ~= nil then
				table.insert(out, arr[idx])
			end
		end
		return out
	end


	local function getExtExact(fname)
		local dot = fname:match("^.*()%.")
		if not dot or dot == 1 then
			return nil
		end
		return fname:sub(dot)
	end


	local function normalizeRelPath(rootDir, baseDir, rawPath)
		if not rawPath or rawPath == "" then
			return nil
		end
		rawPath = rawPath:gsub("\\", "/")
		rawPath = rawPath:gsub("^%./", "")
		if rawPath == "" then
			rawPath = "."
		end

		-- Preserve globs carefully relative to rootDir
		if rawPath:find("*", 1, true) then
			local full = path.isabsolute(rawPath) and rawPath or path.join(baseDir, rawPath)
			return path.getrelative(rootDir, full)
		end

		local abs = path.isabsolute(rawPath) and path.normalize(rawPath) or path.getabsolute(path.join(baseDir, rawPath))
		local rel = path.getrelative(rootDir, abs)
		if rel == "" then
			rel = "."
		end
		return rel
	end


---
-- POSIX-style shell tokenizer that handles single quotes, double quotes, and
-- backslash escapes so flags like `-DFOO='"bar baz"'` and `-DFOO=\"bar\ baz\"`
-- both cleanly become `-DFOO="bar baz"`.
---
	function buildscan.tokenizeShellWords(str)
		local tokens = {}
		if not str or str == "" then
			return tokens
		end

		local i = 1
		local n = #str
		local cur = {}
		local inToken = false
		local quoteMode = nil -- nil | "'" | '"'

		while i <= n do
			local ch = str:sub(i, i)

			if quoteMode == "'" then
				if ch == "'" then
					quoteMode = nil
				else
					table.insert(cur, ch)
				end
				i = i + 1
			elseif quoteMode == '"' then
				if ch == '"' then
					quoteMode = nil
					i = i + 1
				elseif ch == "\\" and i < n then
					local nxt = str:sub(i + 1, i + 1)
					if nxt == '"' or nxt == "\\" or nxt == "$" or nxt == "`" then
						table.insert(cur, nxt)
						i = i + 2
					else
						table.insert(cur, ch)
						i = i + 1
					end
				else
					table.insert(cur, ch)
					i = i + 1
				end
			else
				if ch == " " or ch == "\t" or ch == "\r" or ch == "\n" then
					if inToken then
						table.insert(tokens, table.concat(cur))
						cur = {}
						inToken = false
					end
					i = i + 1
				elseif ch == "'" or ch == '"' then
					quoteMode = ch
					inToken = true
					i = i + 1
				elseif ch == "\\" and i < n then
					inToken = true
					table.insert(cur, str:sub(i + 1, i + 1))
					i = i + 2
				else
					inToken = true
					table.insert(cur, ch)
					i = i + 1
				end
			end
		end

		if inToken then
			table.insert(tokens, table.concat(cur))
		end

		return tokens
	end


	local STD_FLAG_MAP = {
		["c89"]            = "c89",
		["iso9899:1990"]   = "c89",
		["c90"]            = "c90",
		["c99"]            = "c99",
		["iso9899:1999"]   = "c99",
		["c11"]            = "c11",
		["iso9899:2011"]   = "c11",
		["c17"]            = "c17",
		["c18"]            = "c17",
		["c2x"]            = "c23",
		["c23"]            = "c23",
		["gnu89"]          = "gnu89",
		["gnu90"]          = "gnu90",
		["gnu99"]          = "gnu99",
		["gnu11"]          = "gnu11",
		["gnu17"]          = "gnu17",
		["gnu18"]          = "gnu17",
		["gnu2x"]          = "gnu23",
		["gnu23"]          = "gnu23",
		["c++98"]          = "c++98",
		["c++03"]          = "c++98",
		["c++11"]          = "c++11",
		["c++0x"]          = "c++11",
		["c++14"]          = "c++14",
		["c++1y"]          = "c++14",
		["c++17"]          = "c++17",
		["c++1z"]          = "c++17",
		["c++20"]          = "c++20",
		["c++2a"]          = "c++20",
		["c++23"]          = "c++23",
		["c++2b"]          = "c++23",
		["c++26"]          = "c++26",
		["c++2c"]          = "c++26",
		["c++latest"]      = "c++latest",
		["gnu++11"]        = "gnu++11",
		["gnu++14"]        = "gnu++14",
		["gnu++17"]        = "gnu++17",
		["gnu++20"]        = "gnu++20",
		["gnu++23"]        = "gnu++23",
	}


	local function createFlagBucket()
		return {
			defines           = {},
			includes          = {},
			systemIncludes    = {},
			libDirs           = {},
			links             = {},
			macosLinks        = {},
			linuxLinks        = {},
			windowsLinks      = {},
			compilerFlags     = {},
			linkerFlags       = {},
			sanitizers        = {},
			candidateLibFiles = {},
			lang              = nil,
			warnings          = nil,
			warningsAsErrors  = false,
			rtti              = nil,
			exceptions        = nil,
			staticRuntime     = nil,
			ltoInRelease      = false,
		}
	end


	local function mergeFlagBuckets(dst, src)
		if not dst or not src then return end
		for _, v in ipairs(src.defines)           do appendUnique(dst.defines, v) end
		for _, v in ipairs(src.includes)          do appendUnique(dst.includes, v) end
		for _, v in ipairs(src.systemIncludes)    do appendUnique(dst.systemIncludes, v) end
		for _, v in ipairs(src.libDirs)           do appendUnique(dst.libDirs, v) end
		for _, v in ipairs(src.links)             do appendUnique(dst.links, v) end
		for _, v in ipairs(src.macosLinks)        do appendUnique(dst.macosLinks, v) end
		for _, v in ipairs(src.linuxLinks)        do appendUnique(dst.linuxLinks, v) end
		for _, v in ipairs(src.windowsLinks)      do appendUnique(dst.windowsLinks, v) end
		for _, v in ipairs(src.compilerFlags)     do appendUnique(dst.compilerFlags, v) end
		for _, v in ipairs(src.linkerFlags)       do appendUnique(dst.linkerFlags, v) end
		for _, v in ipairs(src.sanitizers)        do appendUnique(dst.sanitizers, v) end
		for _, v in ipairs(src.candidateLibFiles) do appendUnique(dst.candidateLibFiles, v) end
		dst.lang             = dst.lang or src.lang
		dst.warnings         = dst.warnings or src.warnings
		dst.warningsAsErrors = dst.warningsAsErrors or src.warningsAsErrors
		dst.rtti             = dst.rtti or src.rtti
		dst.exceptions       = dst.exceptions or src.exceptions
		dst.staticRuntime    = dst.staticRuntime or src.staticRuntime
		dst.ltoInRelease     = dst.ltoInRelease or src.ltoInRelease
	end


	local function isLikelyLinkerFlag(tok)
		if tok:sub(1, 4) == "-Wl," or tok:sub(1, 9) == "-Xlinker=" or tok == "-rdynamic"
			or tok == "-pie" or tok == "-no-pie" or tok:sub(1, 9) == "-fuse-ld="
			or tok == "-s" or tok == "-Wl" then
			return true
		end
		return false
	end


	local function isLibraryPathToken(tok)
		if not tok or tok == "" or tok:sub(1, 1) == "-" or tok:sub(1, 1) == "/" and not os.isfile(tok) then
			return false
		end
		return tok:match("%.a$") ~= nil
			or tok:match("%.la$") ~= nil
			or tok:match("%.[sS][oO]$") ~= nil
			or tok:match("%.[sS][oO]%.[%d%.]+$") ~= nil
			or tok:match("%.dylib$") ~= nil
			or tok:match("%.lib$") ~= nil
	end


	local function extractLibraryStem(tok)
		local name = path.getname(tok or "")
		name = name:gsub("%.la$", "")
			:gsub("%.a$", "")
			:gsub("%.[sS][oO]%.[%d%.]+$", "")
			:gsub("%.[sS][oO]$", "")
			:gsub("%.[%d%.]+%.dylib$", "")
			:gsub("%.dylib$", "")
			:gsub("%.dll$", "")
			:gsub("%.lib$", "")
		name = name:gsub("^lib", "")
		return name
	end


---
-- Classify compiler, preprocessor, and linker CLI flags into structured Premake
-- front-end fields.
---
	local function parseFlagsIntoBucket(tokens, rootDir, baseDir, bucket, mode)
		local i = 1
		while i <= #tokens do
			local tok = tokens[i]

			-- Skip unexpanded autoconf placeholders like @XOPEN_DEFINES@
			if tok:match("^@.-@$") or tok == "" then
				-- ignore
			elseif (tok == "-D" or tok == "/D") and i < #tokens then
				i = i + 1
				local d = tokens[i]
				if d ~= "DEBUG" and d ~= "_DEBUG" and d ~= "NDEBUG" then
					appendUnique(bucket.defines, d)
				end
			elseif (tok:sub(1, 2) == "-D" or tok:sub(1, 2) == "/D") and #tok > 2 then
				local d = tok:sub(3)
				if d ~= "DEBUG" and d ~= "_DEBUG" and d ~= "NDEBUG" then
					appendUnique(bucket.defines, d)
				end
			elseif (tok == "-I" or tok == "/I" or tok == "-iquote") and i < #tokens then
				i = i + 1
				local inc = normalizeRelPath(rootDir, baseDir, tokens[i])
				if inc and not inc:find("^/usr/include") then
					appendUnique(bucket.includes, inc)
				end
			elseif (tok:sub(1, 2) == "-I" or tok:sub(1, 2) == "/I") and #tok > 2 then
				local inc = normalizeRelPath(rootDir, baseDir, tok:sub(3))
				if inc and not inc:find("^/usr/include") then
					appendUnique(bucket.includes, inc)
				end
			elseif tok:sub(1, 7) == "-iquote" and #tok > 7 then
				local inc = normalizeRelPath(rootDir, baseDir, tok:sub(8))
				if inc then
					appendUnique(bucket.includes, inc)
				end
			elseif (tok == "-isystem" or tok == "/external:I") and i < #tokens then
				i = i + 1
				local inc = normalizeRelPath(rootDir, baseDir, tokens[i])
				if inc then
					appendUnique(bucket.systemIncludes, inc)
				end
			elseif tok:sub(1, 8) == "-isystem" and #tok > 8 then
				local inc = normalizeRelPath(rootDir, baseDir, tok:sub(9))
				if inc then
					appendUnique(bucket.systemIncludes, inc)
				end
			elseif tok:sub(1, 11) == "/external:I" and #tok > 11 then
				local inc = normalizeRelPath(rootDir, baseDir, tok:sub(12))
				if inc then
					appendUnique(bucket.systemIncludes, inc)
				end
			elseif tok == "-L" and i < #tokens then
				i = i + 1
				local dir = normalizeRelPath(rootDir, baseDir, tokens[i])
				if dir then
					appendUnique(bucket.libDirs, dir)
				end
			elseif tok:sub(1, 2) == "-L" and #tok > 2 then
				local dir = normalizeRelPath(rootDir, baseDir, tok:sub(3))
				if dir then
					appendUnique(bucket.libDirs, dir)
				end
			elseif tok:lower():sub(1, 9) == "/libpath:" and #tok > 9 then
				local dir = normalizeRelPath(rootDir, baseDir, tok:sub(10))
				if dir then
					appendUnique(bucket.libDirs, dir)
				end
			elseif tok == "-l" and i < #tokens then
				i = i + 1
				appendUnique(bucket.links, tokens[i])
			elseif tok:sub(1, 2) == "-l" and #tok > 2 then
				appendUnique(bucket.links, tok:sub(3))
			elseif tok == "-framework" and i < #tokens then
				i = i + 1
				local fw = tokens[i]
				if not fw:endswith(".framework") then
					fw = fw .. ".framework"
				end
				appendUnique(bucket.macosLinks, fw)
			elseif tok == "-pthread" then
				appendUnique(bucket.linuxLinks, "pthread")
			elseif tok:sub(1, 5) == "-std=" or tok:sub(1, 5) == "/std:" then
				local stdVal = tok:sub(6):lower()
				if STD_FLAG_MAP[stdVal] then
					bucket.lang = STD_FLAG_MAP[stdVal]
				end
			elseif tok == "-Werror" or tok == "/WX" then
				bucket.warningsAsErrors = true
			elseif tok == "-Weverything" then
				bucket.warnings = "everything"
			elseif tok == "-Wextra" or tok == "-W" or tok == "/W4" then
				if bucket.warnings ~= "everything" then
					bucket.warnings = "extra"
				end
			elseif tok == "-Wall" or tok == "/W3" then
				if bucket.warnings ~= "extra" and bucket.warnings ~= "everything" then
					bucket.warnings = "high"
				end
			elseif tok == "/W1" or tok == "/W2" then
				if not bucket.warnings then
					bucket.warnings = "default"
				end
			elseif tok == "-w" or tok == "/W0" then
				bucket.warnings = "off"
			elseif tok == "-fno-rtti" or tok == "/GR-" then
				bucket.rtti = "Off"
			elseif tok == "-frtti" or tok == "/GR" then
				bucket.rtti = "On"
			elseif tok == "-fno-exceptions" or tok == "/EHs-c-" then
				bucket.exceptions = "Off"
			elseif tok == "-fexceptions" or tok == "/EHsc" or tok == "/EHa" then
				bucket.exceptions = "On"
			elseif tok == "/MT" or tok == "/MTd" or tok == "-static" or tok == "-static-libstdc++" then
				bucket.staticRuntime = "On"
			elseif tok == "/MD" or tok == "/MDd" then
				bucket.staticRuntime = "Off"
			elseif tok == "-flto" or tok:match("^%-flto=") or tok == "/GL" or tok == "/LTCG" then
				bucket.ltoInRelease = true
			elseif tok:match("^[%-/]fsanitize=") then
				local list = tok:sub(12)
				for item in list:gmatch("[^,]+") do
					local mapped = p.init.steps.SANITIZERS[item:lower()]
					if mapped then
						appendUnique(bucket.sanitizers, mapped)
					end
				end
			elseif tok == "-MM" or tok == "-MMD" or tok == "-MD" or tok == "-MP" or tok == "-c" or tok == "-pipe"
				or tok == "-shared" or tok == "-dynamiclib" or tok == "-fPIC" or tok == "-fpic" then
				-- Dependency-tracking / compile-only / PIC / shared-lib flags handled natively by Premake backends
			elseif (tok == "-MF" or tok == "-MT" or tok == "-MQ" or tok == "-o" or tok == "-install_name") and i < #tokens then
				i = i + 1
			elseif tok:match("^%-O[0123sfastg]?$") or tok:match("^/O[d12x]$") or tok:match("^%-g[%d]?$") or tok == "-ggdb" or tok == "/Zi" or tok == "/Z7" then
				-- Optimization and debug symbol flags are managed by Premake Debug/Release modes
			elseif mode == "link" or mode == "recipe_link" then
				if isLibraryPathToken(tok) then
					local relLib = normalizeRelPath(rootDir, baseDir, tok)
					if relLib and os.isfile(path.join(rootDir, relLib)) then
						appendUnique(bucket.links, relLib)
					else
						appendUnique(bucket.candidateLibFiles, tok)
					end
				elseif mode == "link" then
					if tok:sub(1, 1) == "-" then
						appendUnique(bucket.linkerFlags, tok)
					end
				else
					-- In a Makefile recipe (`$(CC) $(CFLAGS) -o $@ ...`), do not let compiler flags leak into linkerFlags
					if isLikelyLinkerFlag(tok) then
						appendUnique(bucket.linkerFlags, tok)
					elseif tok:sub(1, 2) == "-W" or tok:sub(1, 2) == "-f" or tok:sub(1, 2) == "-m"
						or tok == "-pedantic" or tok == "-pedantic-errors" or tok == "-ansi" then
						appendUnique(bucket.compilerFlags, tok)
					end
				end
			else
				if tok:sub(1, 4) == "-Wl," then
					appendUnique(bucket.linkerFlags, tok)
				elseif tok:sub(1, 1) == "-" then
					appendUnique(bucket.compilerFlags, tok)
				end
			end

			i = i + 1
		end
	end


-- =============================================================================
-- 1. MAKEFILE & AUTOMAKE / AUTOCONF PARSER
-- =============================================================================

	local function stripMakeComment(line)
		local quoteMode = nil
		local i = 1
		local n = #line
		while i <= n do
			local ch = line:sub(i, i)
			if quoteMode then
				if ch == "\\" and quoteMode == '"' and i < n then
					i = i + 2
				elseif ch == quoteMode then
					quoteMode = nil
					i = i + 1
				else
					i = i + 1
				end
			else
				if ch == "'" or ch == '"' then
					quoteMode = ch
					i = i + 1
				elseif ch == "\\" and i < n then
					i = i + 2
				elseif ch == "#" then
					return line:sub(1, i - 1)
				else
					i = i + 1
				end
			end
		end
		return line
	end


	local function readLogicalMakeLines(content)
		content = content:gsub("\r\n", "\n"):gsub("\r", "\n")
		local logical = {}
		local buf = nil

		for rawLine in (content .. "\n"):gmatch("(.-)\n") do
			-- Full-line comment fast path
			if not buf and rawLine:match("^%s*#") then
				-- skip comment line completely (do not honor trailing '\' on comments)
			else
				local stripped = stripMakeComment(rawLine)
				local cont = stripped:match("^(.-)\\$")
				if cont then
					buf = (buf and (buf .. " ") or "") .. cont:match("^%s*(.-)%s*$")
				else
					if buf then
						table.insert(logical, buf .. " " .. stripped:match("^%s*(.-)%s*$"))
						buf = nil
					else
						table.insert(logical, stripped)
					end
				end
			end
		end

		if buf then
			table.insert(logical, buf)
		end

		return logical
	end


	local function matchMakePattern(word, pat)
		local pPre, pSuf = pat:match("^(.-)%%(.*)$")
		if not pPre then
			return (word == pat) and "" or nil
		end
		if #word < (#pPre + #pSuf) then
			return nil
		end
		if pPre ~= "" and word:sub(1, #pPre) ~= pPre then
			return nil
		end
		if pSuf ~= "" and not word:endswith(pSuf) then
			return nil
		end
		return word:sub(#pPre + 1, #word - #pSuf)
	end


	local function expandMakeExpr(expr, vars, rootDir, baseDir, depth)
		depth = depth or 0
		if depth > 12 or not expr or expr == "" then
			return expr or ""
		end

		local function resolveOne(inner)
			inner = expandMakeExpr(inner, vars, rootDir, baseDir, depth + 1)

			-- $(wildcard pattern1 pattern2)
			local wcArgs = inner:match("^wildcard%s+(.+)$")
			if wcArgs then
				local matched = {}
				for pat in wcArgs:gmatch("%S+") do
					local absPat = path.isabsolute(pat) and pat or path.join(baseDir, pat)
					local files = os.matchfiles(absPat)
					if files and #files > 0 then
						table.sort(files)
						for _, f in ipairs(files) do
							table.insert(matched, path.getrelative(baseDir, f))
						end
					else
						table.insert(matched, pat)
					end
				end
				return table.concat(matched, " ")
			end

			-- $(patsubst pattern,replacement,text)
			local pFrom, pTo, pText = inner:match("^patsubst%s+([^,]+),([^,]*),(.+)$")
			if pFrom then
				pFrom = pFrom:match("^%s*(.-)%s*$")
				pTo   = pTo:match("^%s*(.-)%s*$")
				local rPre, rSuf = pTo:match("^(.-)%%(.*)$")
				local out = {}
				for w in pText:gmatch("%S+") do
					local stem = matchMakePattern(w, pFrom)
					if stem ~= nil then
						if rPre ~= nil then
							table.insert(out, rPre .. stem .. rSuf)
						else
							table.insert(out, pTo)
						end
					else
						table.insert(out, w)
					end
				end
				return table.concat(out, " ")
			end

			-- $(subst from,to,text)
			local sFrom, sTo, sText = inner:match("^subst%s+([^,]+),([^,]*),(.+)$")
			if sFrom then
				return (sText:gsub(string.escapepattern(sFrom), function() return sTo end))
			end

			-- $(addprefix prefix,names...)
			local addPre, addPreText = inner:match("^addprefix%s+([^,]*),(.+)$")
			if addPre then
				local out = {}
				for w in addPreText:gmatch("%S+") do
					table.insert(out, addPre .. w)
				end
				return table.concat(out, " ")
			end

			-- $(addsuffix suffix,names...)
			local addSuf, addSufText = inner:match("^addsuffix%s+([^,]*),(.+)$")
			if addSuf then
				local out = {}
				for w in addSufText:gmatch("%S+") do
					table.insert(out, w .. addSuf)
				end
				return table.concat(out, " ")
			end

			-- $(notdir names...)
			local notdirText = inner:match("^notdir%s+(.+)$")
			if notdirText then
				local out = {}
				for w in notdirText:gmatch("%S+") do
					table.insert(out, path.getname(w))
				end
				return table.concat(out, " ")
			end

			-- $(basename names...)
			local baseText = inner:match("^basename%s+(.+)$")
			if baseText then
				local out = {}
				for w in baseText:gmatch("%S+") do
					local ext = getExtExact(w)
					table.insert(out, ext and w:sub(1, #w - #ext) or w)
				end
				return table.concat(out, " ")
			end

			-- $(filter patterns...,text) / $(filter-out patterns...,text)
			local filterOutPats, filterOutText = inner:match("^filter%-out%s+([^,]+),(.+)$")
			if filterOutPats then
				local pats = {}
				for pTok in filterOutPats:gmatch("%S+") do table.insert(pats, pTok) end
				local out = {}
				for w in filterOutText:gmatch("%S+") do
					local hit = false
					for _, pat in ipairs(pats) do
						if matchMakePattern(w, pat) ~= nil then hit = true; break end
					end
					if not hit then table.insert(out, w) end
				end
				return table.concat(out, " ")
			end

			local filterPats, filterText = inner:match("^filter%s+([^,]+),(.+)$")
			if filterPats then
				local pats = {}
				for pTok in filterPats:gmatch("%S+") do table.insert(pats, pTok) end
				local out = {}
				for w in filterText:gmatch("%S+") do
					for _, pat in ipairs(pats) do
						if matchMakePattern(w, pat) ~= nil then
							table.insert(out, w)
							break
						end
					end
				end
				return table.concat(out, " ")
			end

			-- $(strip text) / $(sort list)
			local stripText = inner:match("^strip%s+(.+)$")
			if stripText then
				local out = {}
				for w in stripText:gmatch("%S+") do table.insert(out, w) end
				return table.concat(out, " ")
			end
			local sortText = inner:match("^sort%s+(.+)$")
			if sortText then
				local out = {}
				for w in sortText:gmatch("%S+") do appendUnique(out, w) end
				table.sort(out)
				return table.concat(out, " ")
			end

			-- $(VAR:.o=.c) or $(VAR:%.o=%.c) or $(VAR:src/%.c=build/%.o)
			local varName, lhs, rhs = inner:match("^([A-Za-z0-9_%.%-]+):([^=]*)=([^=]*)$")
			if varName then
				local baseVal = expandMakeExpr(vars[varName] or "", vars, rootDir, baseDir, depth + 1)
				local hasPct = lhs:find("%", 1, true) ~= nil
				local rPre, rSuf = rhs:match("^(.-)%%(.*)$")
				local out = {}
				for w in baseVal:gmatch("%S+") do
					if hasPct then
						local stem = matchMakePattern(w, lhs)
						if stem ~= nil then
							table.insert(out, rPre ~= nil and (rPre .. stem .. rSuf) or rhs)
						else
							table.insert(out, w)
						end
					elseif lhs == "" or w:endswith(lhs) then
						table.insert(out, w:sub(1, #w - #lhs) .. rhs)
					else
						table.insert(out, w)
					end
				end
				return table.concat(out, " ")
			end

			if vars[inner] ~= nil then
				return expandMakeExpr(vars[inner], vars, rootDir, baseDir, depth + 1)
			end
			return ""
		end

		-- Expand single-letter $U (Automake ANSI2KNR empty macro) while leaving $$ intact
		local result = expr:gsub("%$%$", "\001DOLLAR\001")

		local changed = true
		local guard = 0
		while changed and guard < 12 do
			changed = false
			guard = guard + 1
			local nextStr, n1 = result:gsub("%$%(([^%(%)]+)%)", function(inner)
				changed = true
				return resolveOne(inner)
			end)
			local nextStr2, n2 = nextStr:gsub("%${([^{}]+)}", function(inner)
				changed = true
				return resolveOne(inner)
			end)
			result = nextStr2
			if n1 == 0 and n2 == 0 then
				break
			end
		end

		-- Strip unexpanded single-char Automake $U macro, then restore literal '$'
		result = result:gsub("%$U", "")
		result = result:gsub("\001DOLLAR\001", "$")
		return result
	end


	local function resolveSourceItemFromMakeToken(tok, rootDir, baseDir, targetPrefix)
		if not tok or tok == "" or tok:sub(1, 1) == "-" then
			return nil
		end
		tok = tok:gsub("^%./", "")
		if tok:find("@", 1, true) then
			-- Autoconf placeholders when Makefile.in / Makefile.am hasn't been configured yet
			local hostOs = os.target()
			if hostOs == "macosx" then hostOs = "darwin" end
			local relRoot = path.getrelative(baseDir, rootDir)
			if relRoot == "" then relRoot = "." end
			tok = tok:gsub("@PLATFORM@", hostOs)
				:gsub("@OBJEXT@", "o")
				:gsub("@EXEEXT@", "")
				:gsub("@srcdir@", ".")
				:gsub("@top_srcdir@", relRoot)
				:gsub("@builddir@", ".")
				:gsub("@top_builddir@", relRoot)
			tok = tok:gsub("^%./", "")
			if tok:find("@", 1, true) then
				return nil
			end
		end

		local ext = getExtExact(tok)

		-- Wildcard glob (recover `*.o` globs produced by `$(SRCS:.c=.o)` back to source globs)
		if tok:find("*", 1, true) then
			if ext == ".o" or ext == ".obj" or ext == ".lo" then
				local stemGlob = tok:sub(1, #tok - #ext)
				for _, candExt in ipairs(SOURCE_CANDIDATE_EXTS) do
					local absGlob = path.isabsolute(stemGlob) and (stemGlob .. candExt) or path.join(baseDir, stemGlob .. candExt)
					local matched = os.matchfiles(absGlob)
					if matched and #matched > 0 then
						return normalizeRelPath(rootDir, baseDir, stemGlob .. candExt)
					end
				end
				return normalizeRelPath(rootDir, baseDir, stemGlob .. ".c")
			end
			return normalizeRelPath(rootDir, baseDir, tok)
		end

		if ext and KNOWN_SOURCE_EXTS[ext] then
			local rel = normalizeRelPath(rootDir, baseDir, tok)
			if rel and os.isfile(path.join(rootDir, rel)) then
				return rel
			end
			return nil
		end

		-- Yacc / Lex (.y / .l) -> check if generated .c / .cpp already exists on disk
		if ext == ".y" or ext == ".l" then
			local stem = tok:sub(1, #tok - #ext)
			for _, candExt in ipairs(SOURCE_CANDIDATE_EXTS) do
				local rel = normalizeRelPath(rootDir, baseDir, stem .. candExt)
				if rel and os.isfile(path.join(rootDir, rel)) then
					return rel
				end
			end
			return nil
		end

		-- Object file (.o, .obj, .lo) -> map back to existing .c / .cpp / .cc / .cxx on disk
		if ext == ".o" or ext == ".obj" or ext == ".lo" then
			local stem = tok:sub(1, #tok - #ext)
			local candidateStems = { stem }

			-- Strip Automake per-target object prefix (`<canon>-foo` or `lib<canon>_la-foo`)
			local stemDir = path.getdirectory(stem)
			local stemFile = path.getname(stem)
			if targetPrefix and targetPrefix ~= "" then
				local escapedPre = string.escapepattern(targetPrefix)
				local stripped = stemFile:match("^" .. escapedPre .. "%-(.+)$")
				if stripped then
					table.insert(candidateStems, stemDir ~= "." and (stemDir .. "/" .. stripped) or stripped)
				end
			end
			local genericStripped = stemFile:match("^[A-Za-z0-9_]+%-(.+)$")
			if genericStripped then
				table.insert(candidateStems, stemDir ~= "." and (stemDir .. "/" .. genericStripped) or genericStripped)
			end

			for _, st in ipairs(candidateStems) do
				for _, candExt in ipairs(SOURCE_CANDIDATE_EXTS) do
					local candRel = normalizeRelPath(rootDir, baseDir, st .. candExt)
					if candRel and os.isfile(path.join(rootDir, candRel)) then
						return candRel
					end
				end
			end

			-- Also check basename in baseDir/{.,src,source,lib} then rootDir/{.,src,source,lib}
			for _, st in ipairs(candidateStems) do
				local baseStem = path.getbasename(st)
				for _, searchBase in ipairs({ baseDir, rootDir }) do
					for _, dirPrefix in ipairs({ "", "src/", "source/", "lib/" }) do
						for _, candExt in ipairs(SOURCE_CANDIDATE_EXTS) do
							local candRel = normalizeRelPath(rootDir, searchBase, dirPrefix .. baseStem .. candExt)
							if candRel and os.isfile(path.join(rootDir, candRel)) then
								return candRel
							end
						end
					end
				end
			end
		end

		return nil
	end


	local SKIPPED_MAKE_SUBDIRS = {
		["."] = true, [".."] = true,
		["test"] = true, ["tests"] = true, ["testing"] = true, ["regress"] = true,
		["doc"] = true, ["docs"] = true, ["man"] = true, ["po"] = true, ["m4"] = true,
		["examples"] = true, ["example"] = true, ["samples"] = true,
		["fuzz"] = true, ["bench"] = true, ["benchmarks"] = true,
	}

	local NON_BINARY_RULE_EXTS = {
		[".o"] = true, [".obj"] = true, [".lo"] = true,
		[".d"] = true, [".dep"] = true, [".Po"] = true, [".Plo"] = true,
		[".h"] = true, [".hpp"] = true, [".hh"] = true, [".hxx"] = true,
		[".gch"] = true, [".pch"] = true, [".c"] = true, [".cpp"] = true,
		[".cc"] = true, [".cxx"] = true, [".stamp"] = true, [".in"] = true,
		[".cmake"] = true,
	}


	local function parseMakefileData(makefilePath, rootDir, visitedMakefiles)
		rootDir = path.getabsolute(rootDir or path.getdirectory(makefilePath))
		local absMk = path.getabsolute(makefilePath)
		visitedMakefiles = visitedMakefiles or {}
		if visitedMakefiles[absMk] then
			return nil
		end
		visitedMakefiles[absMk] = true

		local baseDir = path.getdirectory(absMk)
		local content = io.readfile(absMk)
		if not content then
			return nil
		end

		-- Never treat generated Makefiles (Premake, CMake, QMake) as upstream input Makefiles
		local headerHead = content:sub(1, 512)
		if headerHead:find("autogenerated by Premake", 1, true)
			or headerHead:find("CMAKE generated file: DO NOT EDIT", 1, true)
			or headerHead:find("Generated by qmake", 1, true) then
			return nil
		end

		local vars = {
			OBJEXT       = "o",
			EXEEXT       = "",
			srcdir       = ".",
			top_srcdir   = path.getrelative(baseDir, rootDir),
			builddir     = ".",
			top_builddir = path.getrelative(baseDir, rootDir),
			sysconfdir   = "/etc",
			prefix       = "/usr/local",
			exec_prefix  = "/usr/local",
			bindir       = "/usr/local/bin",
			libdir       = "/usr/local/lib",
			includedir   = "/usr/local/include",
			datarootdir  = "/usr/local/share",
			datadir      = "/usr/local/share",
		}
		if vars.top_srcdir == "" then vars.top_srcdir = "." end
		if vars.top_builddir == "" then vars.top_builddir = "." end

		local rules = {}
		local phonySet = {
			all = true, clean = true, distclean = true, mostlyclean = true, maintainer_clean = true,
			install = true, uninstall = true, test = true, tests = true, check = true,
			run = true, rebuild = true, depend = true, tags = true, ctags = true,
			format = true, lint = true, docs = true, doc = true, dist = true,
		}
		local currentRule = nil
		local includedGuard = { [absMk] = true }

		local function processLines(lines, curDir)
			for _, line in ipairs(lines) do
				if line:sub(1, 1) == "\t" then
					if currentRule then
						table.insert(currentRule.recipes, line:sub(2))
					end
				else
					local trimmed = line:match("^%s*(.-)%s*$")
					local incSpec = trimmed:match("^%-?s?include%s+(.+)$")
					if incSpec then
						currentRule = nil
						local expandedInc = expandMakeExpr(incSpec, vars, rootDir, curDir, 0)
						for _, incTok in ipairs(buildscan.tokenizeShellWords(expandedInc)) do
							local incExt = getExtExact(incTok)
							if not incTok:find("*", 1, true) and not incTok:find("%", 1, true)
								and incExt ~= ".d" and incExt ~= ".dep" and incExt ~= ".Po" and incExt ~= ".Plo" then
								local incAbs = path.isabsolute(incTok) and path.normalize(incTok) or path.getabsolute(path.join(curDir, incTok))
								if not includedGuard[incAbs] and os.isfile(incAbs) then
									includedGuard[incAbs] = true
									local incContent = io.readfile(incAbs)
									if incContent then
										processLines(readLogicalMakeLines(incContent), path.getdirectory(incAbs))
									end
								end
							end
						end
					elseif trimmed == "" or trimmed:match("^if%s+") or trimmed:match("^ifdef%s+")
						or trimmed:match("^ifndef%s+") or trimmed:match("^ifeq%s*")
						or trimmed:match("^ifneq%s*") or trimmed == "else" or trimmed == "endif" then
						currentRule = nil
					else
						local assignLine = trimmed:gsub("^export%s+", ""):gsub("^override%s+", "")
						-- Variable assignment (=, :=, ?=, +=)
						local lhs, op, rhs = assignLine:match("^([A-Za-z0-9_%.%-]+)%s*([:%?%+]=)%s*(.*)$")
						if not lhs then
							lhs, op, rhs = assignLine:match("^([A-Za-z0-9_%.%-]+)%s*(=)%s*(.*)$")
						end

						if lhs and not lhs:find(":", 1, true) then
							currentRule = nil
							if op == ":=" then
								vars[lhs] = expandMakeExpr(rhs, vars, rootDir, curDir, 0)
							elseif op == "+=" then
								if vars[lhs] and vars[lhs] ~= "" then
									vars[lhs] = vars[lhs] .. " " .. rhs
								else
									vars[lhs] = rhs
								end
							elseif op == "?=" then
								if vars[lhs] == nil then
									vars[lhs] = rhs
								end
							else
								vars[lhs] = rhs
							end
						else
							-- Target rule: `target: prereqs` or `target:: prereqs`
							local rTarget, rDeps = trimmed:match("^([^:=]+)::?%s*(.*)$")
							if rTarget then
								local cleanTarget = rTarget:match("^%s*(.-)%s*$")
								if cleanTarget == ".PHONY" then
									currentRule = nil
									local phonyExpanded = expandMakeExpr(rDeps or "", vars, rootDir, curDir, 0)
									for _, ptok in ipairs(buildscan.tokenizeShellWords(phonyExpanded)) do
										phonySet[ptok] = true
									end
								elseif not cleanTarget:match("^%.") then
									currentRule = {
										target  = cleanTarget,
										deps    = rDeps or "",
										recipes = {},
									}
									table.insert(rules, currentRule)
								else
									currentRule = nil
								end
							else
								currentRule = nil
							end
						end
					end
				end
			end
		end

		processLines(readLogicalMakeLines(content), baseDir)

		local function getExpanded(varName)
			if not vars[varName] then
				return ""
			end
			return expandMakeExpr(vars[varName], vars, rootDir, baseDir, 0)
		end

		-- Collect workspace-wide compiler/preprocessor/linker flags
		local globalFlags = createFlagBucket()
		local cppFlagVars = { "DEFS", "DEFAULT_INCLUDES", "INCLUDES", "AM_CPPFLAGS", "CPPFLAGS" }
		local cFlagVars   = { "AM_CFLAGS", "CFLAGS", "AM_CXXFLAGS", "CXXFLAGS" }
		local ldFlagVars  = { "AM_LDFLAGS", "LDFLAGS" }
		local libVars     = { "LIBS", "LDLIBS" }

		for _, v in ipairs(cppFlagVars) do
			parseFlagsIntoBucket(buildscan.tokenizeShellWords(getExpanded(v)), rootDir, baseDir, globalFlags, "compile")
		end
		for _, v in ipairs(cFlagVars) do
			parseFlagsIntoBucket(buildscan.tokenizeShellWords(getExpanded(v)), rootDir, baseDir, globalFlags, "compile")
		end
		for _, v in ipairs(ldFlagVars) do
			parseFlagsIntoBucket(buildscan.tokenizeShellWords(getExpanded(v)), rootDir, baseDir, globalFlags, "link")
		end
		for _, v in ipairs(libVars) do
			parseFlagsIntoBucket(buildscan.tokenizeShellWords(getExpanded(v)), rootDir, baseDir, globalFlags, "link")
		end

		local targets = {}

		-- 1) Check Automake program / library variables first
		local automakeGroups = {
			{ vars = { "bin_PROGRAMS", "sbin_PROGRAMS", "noinst_PROGRAMS" }, type = "exe" },
			{ vars = { "lib_LIBRARIES", "noinst_LIBRARIES" },                type = "static_lib" },
			{ vars = { "lib_LTLIBRARIES", "noinst_LTLIBRARIES" },            type = "shared_lib" },
		}

		for _, grp in ipairs(automakeGroups) do
			for _, vname in ipairs(grp.vars) do
				local rawList = getExpanded(vname)
				for _, prog in ipairs(buildscan.tokenizeShellWords(rawList)) do
					local cleanName = path.getname(prog)
					cleanName = cleanName:gsub("%.exe$", ""):gsub("%.la$", ""):gsub("%.a$", "")
					if grp.type ~= "exe" then
						cleanName = cleanName:gsub("^lib", "")
					end
					local canon = path.getname(prog):gsub("%.exe$", ""):gsub("[^A-Za-z0-9_]", "_")

					local sources = {}
					local resolvedObjCount = 0
					-- Prefer <canon>_OBJECTS when present (reflects active ./configure conditionals!)
					local objTokens = buildscan.tokenizeShellWords(getExpanded(canon .. "_OBJECTS"))
					if #objTokens > 0 then
						for _, otok in ipairs(objTokens) do
							local src = resolveSourceItemFromMakeToken(otok, rootDir, baseDir, canon)
							if src then
								resolvedObjCount = resolvedObjCount + 1
								appendUnique(sources, src)
							end
						end
					end

					-- Also check <canon>_SOURCES / dist_<canon>_SOURCES / nodist_<canon>_SOURCES
					-- for headers (or all sources if _OBJECTS wasn't defined / resolved 0 files, e.g. Makefile.am)
					local srcVarNames = {
						canon .. "_SOURCES",
						"dist_" .. canon .. "_SOURCES",
						"nodist_" .. canon .. "_SOURCES",
					}
					for _, sv in ipairs(srcVarNames) do
						for _, stok in ipairs(buildscan.tokenizeShellWords(getExpanded(sv))) do
							local resolved = resolveSourceItemFromMakeToken(stok, rootDir, baseDir, canon)
							if resolved then
								local ext = getExtExact(resolved)
								if resolvedObjCount == 0 or (ext and (ext == ".h" or ext == ".hpp" or ext == ".hh" or ext == ".hxx")) then
									appendUnique(sources, resolved)
								end
							end
						end
					end

					-- Check <canon>_LDADD / <canon>_LIBADD / LDADD for compatibility LIBOBJS (.o files) and sibling/system libs
					local targetBucket = createFlagBucket()
					local ldaddParts = {}
					for _, lv in ipairs({ canon .. "_LDADD", canon .. "_LIBADD" }) do
						local v = getExpanded(lv)
						if v ~= "" then table.insert(ldaddParts, v) end
					end
					if #ldaddParts == 0 and grp.type == "exe" then
						local defaultLdadd = getExpanded("LDADD")
						if defaultLdadd ~= "" then table.insert(ldaddParts, defaultLdadd) end
					end
					for _, ltok in ipairs(buildscan.tokenizeShellWords(table.concat(ldaddParts, " "))) do
						local ext = getExtExact(ltok)
						if ext == ".o" or ext == ".obj" or ext == ".lo" then
							local compatSrc = resolveSourceItemFromMakeToken(ltok, rootDir, baseDir, canon)
							appendUnique(sources, compatSrc)
						else
							parseFlagsIntoBucket({ ltok }, rootDir, baseDir, targetBucket, "link")
						end
					end

					-- Per-target Automake CFLAGS / CPPFLAGS / LDFLAGS
					for _, tv in ipairs({ canon .. "_CPPFLAGS", canon .. "_CFLAGS", canon .. "_CXXFLAGS" }) do
						parseFlagsIntoBucket(buildscan.tokenizeShellWords(getExpanded(tv)), rootDir, baseDir, targetBucket, "compile")
					end
					parseFlagsIntoBucket(buildscan.tokenizeShellWords(getExpanded(canon .. "_LDFLAGS")), rootDir, baseDir, targetBucket, "link")

					if #sources > 0 then
						table.insert(targets, {
							name    = cleanName,
							type    = grp.type,
							sources = sources,
							bucket  = targetBucket,
						})
					end
				end
			end
		end

		-- 2) Fallback: Handwritten Makefile rules & common SRCS/OBJS/TARGET variables
		if #targets == 0 then
			for _, ptok in ipairs(buildscan.tokenizeShellWords(getExpanded(".PHONY"))) do
				phonySet[ptok] = true
			end

			for _, r in ipairs(rules) do
				local tname = expandMakeExpr(r.target, vars, rootDir, baseDir, 0):match("^%s*(.-)%s*$")
				local textExt = getExtExact(tname)
				if tname ~= "" and not tname:find("[%%%$%s]") and not phonySet[tname]
					and not (textExt and NON_BINARY_RULE_EXTS[textExt]) then
					local depsExpanded = expandMakeExpr(r.deps, vars, rootDir, baseDir, 0)
					local sources = {}
					local rBucket = createFlagBucket()
					for _, dtok in ipairs(buildscan.tokenizeShellWords(depsExpanded)) do
						if isLibraryPathToken(dtok) then
							appendUnique(rBucket.candidateLibFiles, dtok)
						else
							local resolved = resolveSourceItemFromMakeToken(dtok, rootDir, baseDir)
							appendUnique(sources, resolved)
						end
					end

					-- GNU Make implicit rule fallback (`myprog:` with no explicit .o/.c deps -> `myprog.c` / `src/myprog.c`)
					if #sources == 0 then
						local stemName = path.getname(tname):gsub("%.exe$", "")
						for _, dirPrefix in ipairs({ "", "src/", "source/" }) do
							for _, candExt in ipairs(SOURCE_CANDIDATE_EXTS) do
								local candRel = normalizeRelPath(rootDir, baseDir, dirPrefix .. stemName .. candExt)
								if candRel and os.isfile(path.join(rootDir, candRel)) then
									appendUnique(sources, candRel)
									break
								end
							end
							if #sources > 0 then break end
						end
					end

					if #sources > 0 then
						local recipeText = expandMakeExpr(table.concat(r.recipes, " "), vars, rootDir, baseDir, 0)
						local ttype = "exe"
						local baseFile = path.getname(tname)
						if baseFile:endswith(".a") or recipeText:match("%f[%w]ar%s+") then
							ttype = "static_lib"
							tname = baseFile:gsub("%.a$", ""):gsub("^lib", "")
						elseif baseFile:match("%.[sS][oO]$") or baseFile:match("%.[sS][oO]%.[%d%.]+$")
							or baseFile:endswith(".dylib") or baseFile:endswith(".dll")
							or recipeText:find("-shared", 1, true) or recipeText:find("-dynamiclib", 1, true) then
							ttype = "shared_lib"
							tname = extractLibraryStem(baseFile)
						else
							tname = baseFile:gsub("%.exe$", "")
						end

						if ttype ~= "static_lib" then
							parseFlagsIntoBucket(buildscan.tokenizeShellWords(recipeText), rootDir, baseDir, rBucket, "recipe_link")
						end

						table.insert(targets, {
							name    = tname,
							type    = ttype,
							sources = sources,
							bucket  = rBucket,
						})
					end
				end
			end

			-- Implicit `all: prog1 prog2` fallback (GNU Make built-in `%: %.c` / `%: %.cpp` with no per-binary rule)
			if #targets == 0 then
				for _, r in ipairs(rules) do
					local rName = expandMakeExpr(r.target, vars, rootDir, baseDir, 0):match("^%s*(.-)%s*$")
					if rName == "all" or rName == "default" then
						local depsExpanded = expandMakeExpr(r.deps, vars, rootDir, baseDir, 0)
						for _, dtok in ipairs(buildscan.tokenizeShellWords(depsExpanded)) do
							local stemName = path.getname(dtok):gsub("%.exe$", "")
							if stemName ~= "" and not phonySet[stemName] then
								for _, dirPrefix in ipairs({ "", "src/", "source/" }) do
									local matchedSrc = nil
									for _, candExt in ipairs(SOURCE_CANDIDATE_EXTS) do
										local candRel = normalizeRelPath(rootDir, baseDir, dirPrefix .. stemName .. candExt)
										if candRel and os.isfile(path.join(rootDir, candRel)) then
											matchedSrc = candRel
											break
										end
									end
									if matchedSrc then
										table.insert(targets, {
											name    = stemName,
											type    = "exe",
											sources = { matchedSrc },
											bucket  = createFlagBucket(),
										})
										break
									end
								end
							end
						end
					end
				end
			end

			-- Variable-only Makefile fallback (SRCS / SOURCES / OBJS + TARGET / BIN)
			if #targets == 0 then
				local sources = {}
				for _, sv in ipairs({ "SRCS", "SOURCES", "CFILES", "CPPFILES", "CXXFILES", "OBJS", "OBJECTS", "OBJ" }) do
					for _, stok in ipairs(buildscan.tokenizeShellWords(getExpanded(sv))) do
						local resolved = resolveSourceItemFromMakeToken(stok, rootDir, baseDir)
						appendUnique(sources, resolved)
					end
				end
				if #sources > 0 then
					local tname = getExpanded("TARGET")
					if tname == "" then tname = getExpanded("BIN") end
					if tname == "" then tname = getExpanded("PROGRAM") end
					if tname == "" then tname = getExpanded("APP") end
					if tname == "" then tname = path.getname(baseDir) end
					tname = path.getname(tname):gsub("%.exe$", "")
					table.insert(targets, {
						name    = tname,
						type    = "exe",
						sources = sources,
						bucket  = createFlagBucket(),
					})
				end
			end
		end

		-- 3) Recurse into SUBDIRS (Automake & multi-directory GNU Makefiles) and `$(MAKE) -C dir`
		local subdirs = {}
		for _, sd in ipairs(buildscan.tokenizeShellWords(getExpanded("SUBDIRS"))) do
			appendUnique(subdirs, sd)
		end
		if #subdirs == 0 and #targets == 0 then
			for _, r in ipairs(rules) do
				local recipeText = expandMakeExpr(table.concat(r.recipes, " "), vars, rootDir, baseDir, 0)
				for subDir in recipeText:gmatch("%f[%S]%-C%s+([^%s;&|]+)") do
					appendUnique(subdirs, subDir)
				end
			end
		end

		local mkBaseName = path.getname(absMk)
		local childCandidates = (mkBaseName == "Makefile.am")
			and { "Makefile.am" }
			or { "Makefile", "GNUmakefile", "makefile", "Makefile.am" }

		for _, sd in ipairs(subdirs) do
			local sdName = path.getname(sd):lower()
			if not SKIPPED_MAKE_SUBDIRS[sdName] and not sd:find("[%$%%]", 1, true) then
				local subDirAbs = path.isabsolute(sd) and sd or path.join(baseDir, sd)
				if os.isdir(subDirAbs) then
					for _, candMk in ipairs(childCandidates) do
						local childMk = path.join(subDirAbs, candMk)
						if os.isfile(childMk) then
							local subRes = parseMakefileData(childMk, rootDir, visitedMakefiles)
							if subRes then
								mergeFlagBuckets(globalFlags, subRes.globalFlags)
								for _, ct in ipairs(subRes.targets) do
									table.insert(targets, ct)
								end
								break
							end
						end
					end
				end
			end
		end

		local wksName = getExpanded("PACKAGE_NAME")
		if wksName == "" or wksName:find("@", 1, true) then wksName = getExpanded("PACKAGE") end
		if wksName:find("@", 1, true) then wksName = "" end

		return {
			wksName     = wksName,
			globalFlags = globalFlags,
			targets     = targets,
		}
	end


	local function hasMeaningfulBucketFlags(b)
		if not b then return false end
		return #b.defines > 0 or #b.includes > 0 or #b.systemIncludes > 0
			or #b.libDirs > 0 or #b.links > 0 or #b.linuxLinks > 0
			or #b.windowsLinks > 0 or #b.macosLinks > 0 or #b.compilerFlags > 0
			or #b.linkerFlags > 0 or #b.sanitizers > 0 or b.lang ~= nil
			or b.warnings ~= nil or b.warningsAsErrors == true
	end


	function buildscan.parseMakefile(makefilePath, rootDir)
		rootDir = path.getabsolute(rootDir or path.getdirectory(makefilePath))
		local data = parseMakefileData(makefilePath, rootDir, {})
		if not data then
			return nil
		end

		local targets = data.targets
		local globalFlags = data.globalFlags

		-- Hybrid fallback: if a Makefile has dynamic shell/eval rules that yielded 0 static targets,
		-- combine its discovered compiler/linker flags with directory source scanning instead of losing flags!
		if #targets == 0 and hasMeaningfulBucketFlags(globalFlags) and p.init.scanner then
			local scan = p.init.scanner.scanDirectory(rootDir)
			if scan and scan.found and #scan.sources > 0 then
				table.insert(targets, {
					name    = (data.wksName ~= "" and data.wksName) or scan.targetName,
					type    = scan.targetType or "exe",
					sources = scan.sources,
					bucket  = createFlagBucket(),
				})
				for _, inc in ipairs(scan.includes or {}) do
					appendUnique(globalFlags.includes, inc)
				end
			end
		end

		if #targets == 0 then
			return nil
		end

		-- Wire sibling library references (.a / .la / .so / .dylib / .lib) in candidateLibFiles -> target.bucket.links
		local siblingNames = {}
		for _, t in ipairs(targets) do
			if t.type ~= "exe" and t.type ~= "gui" then
				siblingNames[t.name] = true
			end
		end
		for _, t in ipairs(targets) do
			for _, cand in ipairs(t.bucket.candidateLibFiles or {}) do
				local stem = extractLibraryStem(cand)
				if stem ~= "" and stem ~= t.name and siblingNames[stem] then
					appendUnique(t.bucket.links, stem)
				end
			end
		end

		-- Determine workspace name (PACKAGE_NAME / PACKAGE from Makefile, configure.ac AC_INIT, or folder/first target)
		local wksName = data.wksName or ""
		if wksName == "" then
			local configureAc = path.join(rootDir, "configure.ac")
			if not os.isfile(configureAc) then
				configureAc = path.join(rootDir, "configure.in")
			end
			if os.isfile(configureAc) then
				local acText = io.readfile(configureAc) or ""
				local acName = acText:match("AC_INIT%s*%(%s*%[?([^,%]%)]+)")
				if acName then
					wksName = acName:gsub('["\'%s]', "")
				end
			end
		end
		if wksName == "" then
			wksName = targets[1].name ~= "" and targets[1].name or path.getname(rootDir)
		end

		return buildscan._assembleImportedState("Makefile (" .. path.getname(makefilePath) .. ")", rootDir, wksName, globalFlags, targets)
	end


-- =============================================================================
-- 2. CMAKE (`CMakeLists.txt`) PARSER
-- =============================================================================

	local CMAKE_IMPORTED_TARGETS = {
		["threads::threads"]               = { linux = "pthread" },
		["zlib::zlib"]                     = { all = "z" },
		["bzip2::bzip2"]                   = { all = "bz2" },
		["liblzma::liblzma"]               = { all = "lzma" },
		["zstd::libzstd"]                  = { all = "zstd" },
		["zstd::libzstd_shared"]           = { all = "zstd" },
		["zstd::libzstd_static"]           = { all = "zstd" },
		["openssl::ssl"]                   = { all = "ssl" },
		["openssl::crypto"]                = { all = "crypto" },
		["curl::libcurl"]                  = { all = "curl" },
		["png::png"]                       = { all = "png" },
		["jpeg::jpeg"]                     = { all = "jpeg" },
		["sqlite::sqlite3"]                = { all = "sqlite3" },
		["expat::expat"]                   = { all = "expat" },
		["freetype::freetype"]             = { all = "freetype" },
		["ogg::ogg"]                       = { all = "ogg" },
		["vorbis::vorbis"]                 = { all = "vorbis" },
		["openal::openal"]                 = { windows = "OpenAL32", linux = "openal", macos = "OpenAL.framework" },
		["opengl::gl"]                     = { windows = "opengl32", linux = "GL", macos = "OpenGL.framework" },
		["opengl::glu"]                    = { windows = "glu32", linux = "GLU", macos = "OpenGL.framework" },
		["vulkan::vulkan"]                 = { windows = "vulkan-1", linux = "vulkan", macos = "vulkan" },
		["sdl2::sdl2"]                     = { all = "SDL2" },
		["sdl2::sdl2main"]                 = { all = "SDL2main" },
		["sdl3::sdl3"]                     = { all = "SDL3" },
		["glfw"]                           = { all = "glfw" },
		["fmt::fmt"]                       = { all = "fmt" },
		["spdlog::spdlog"]                 = { all = "spdlog" },
		["gtest::gtest"]                   = { all = "gtest" },
		["gtest::gtest_main"]              = { all = "gtest_main" },
		["gtest::gmock"]                   = { all = "gmock" },
		["catch2::catch2"]                 = { all = "Catch2" },
		["catch2::catch2withmain"]         = { all = "Catch2Main" },
		-- Header-only imported targets (no linker input needed)
		["fmt::fmt-header-only"]           = {},
		["spdlog::spdlog_header_only"]     = {},
		["nlohmann_json::nlohmann_json"]   = {},
		["boost::headers"]                 = {},
		["boost::boost"]                   = {},
		["eigen3::eigen"]                  = {},
		["glm::glm"]                       = {},
	}

	local CMAKE_DL_LIBS_SENTINEL = "__CMAKE_BNS_DL_LIBS__"


	local function tokenizeCMakeCommands(content)
		content = content:gsub("\r\n", "\n"):gsub("\r", "\n")
		local commands = {}
		local i = 1
		local n = #content

		local function skipWsAndComments()
			while i <= n do
				local ch = content:sub(i, i)
				if ch == " " or ch == "\t" or ch == "\n" then
					i = i + 1
				elseif ch == "#" then
					-- Bracket comment #[[ ... ]] or #[=[ ... ]=]
					local eqs = content:match("^#%[(=*)%[", i)
					if eqs then
						local closePat = "%]" .. eqs .. "%]"
						local _, endIdx = content:find(closePat, i + 3 + #eqs)
						i = endIdx and (endIdx + 1) or (n + 1)
					else
						while i <= n and content:sub(i, i) ~= "\n" do
							i = i + 1
						end
					end
				else
					break
				end
			end
		end

		while i <= n do
			skipWsAndComments()
			if i > n then break end

			local cmdName, nextPos = content:match("^([A-Za-z_][A-Za-z0-9_]*)%s*%(()", i)
			if not cmdName then
				-- Advance past unexpected line
				while i <= n and content:sub(i, i) ~= "\n" do
					i = i + 1
				end
			else
				i = nextPos
				local args = {}
				local depth = 1

				while i <= n and depth > 0 do
					skipWsAndComments()
					if i > n then break end

					local ch = content:sub(i, i)
					if ch == "(" then
						depth = depth + 1
						table.insert(args, "(")
						i = i + 1
					elseif ch == ")" then
						depth = depth - 1
						if depth > 0 then
							table.insert(args, ")")
						end
						i = i + 1
					elseif ch == "[" and content:match("^%[(=*)%[", i) then
						local eqs = content:match("^%[(=*)%[", i)
						local openLen = 2 + #eqs
						local closePat = "%]" .. eqs .. "%]"
						local closeStart, closeEnd = content:find(closePat, i + openLen)
						if closeStart then
							table.insert(args, content:sub(i + openLen, closeStart - 1))
							i = closeEnd + 1
						else
							table.insert(args, content:sub(i + openLen))
							i = n + 1
						end
					elseif ch == '"' then
						i = i + 1
						local buf = {}
						while i <= n do
							local c = content:sub(i, i)
							if c == '"' then
								i = i + 1
								break
							elseif c == "\\" and i < n then
								local nxt = content:sub(i + 1, i + 1)
								if nxt == '"' or nxt == "\\" or nxt == "n" or nxt == "t" then
									if nxt == "n" then table.insert(buf, "\n")
									elseif nxt == "t" then table.insert(buf, "\t")
									else table.insert(buf, nxt) end
									i = i + 2
								else
									table.insert(buf, c)
									i = i + 1
								end
							else
								table.insert(buf, c)
								i = i + 1
							end
						end
						table.insert(args, table.concat(buf))
					else
						local word, afterWord = content:match("^([^%s%(%)#\"]+)()", i)
						if word then
							table.insert(args, word)
							i = afterWord
						else
							i = i + 1
						end
					end
				end

				table.insert(commands, {
					name = cmdName:lower(),
					args = args,
				})
			end
		end

		return commands
	end


	local function unwrapCMakeGenex(str)
		if not str or not str:find("$<", 1, true) then
			return str or ""
		end

		local function evalGenex(expr)
			if expr:sub(1, 18) == "INSTALL_INTERFACE:" then
				return ""
			elseif expr:sub(1, 16) == "BUILD_INTERFACE:" then
				return expr:sub(17)
			end
			-- Conditional `$<COND:VAL>`: unwrap GNU/Clang/C/CXX compile options, drop MSVC-only if on POSIX (or keep generic)
			local cond, val = expr:match("^([^:]+):(.*)$")
			if cond and val then
				local upCond = cond:upper()
				if upCond == "0" then
					return ""
				elseif upCond == "1" then
					return val
				elseif upCond:find("COMPILE_LANGUAGE", 1, true) then
					if upCond:find("C", 1, true) or upCond:find("CXX", 1, true) then
						return val
					end
					return ""
				elseif upCond:find("COMPILER_ID", 1, true) then
					local isWin = os.istarget("windows")
					if isWin and upCond:find("MSVC", 1, true) then
						return val
					elseif (not isWin) and (upCond:find("GNU", 1, true) or upCond:find("CLANG", 1, true)) then
						return val
					end
					return ""
				elseif upCond:find("CONFIG:DEBUG", 1, true) then
					return ""
				end
			end
			return ""
		end

		-- Resolve innermost `$<...>` expressions iteratively so nested generator expressions work
		local guard = 0
		while str:find("$<", 1, true) and guard < 12 do
			guard = guard + 1
			local replaced, count = str:gsub("%$<([^<>]+)>", function(inner)
				return evalGenex(inner)
			end)
			str = replaced
			if count == 0 then
				break
			end
		end

		-- Strip any malformed/unclosed generator fragments
		if str:find("$<", 1, true) then
			return ""
		end
		return str
	end


	local function expandCMakeArg(arg, vars)
		if not arg then return "" end
		arg = unwrapCMakeGenex(arg)
		if arg == "" then return "" end

		local guard = 0
		while guard < 10 do
			guard = guard + 1
			local replaced, count = arg:gsub("%${([A-Za-z0-9_]+)}", function(vname)
				if vars[vname] ~= nil then
					if type(vars[vname]) == "table" then
						return table.concat(vars[vname], ";")
					end
					return tostring(vars[vname])
				end
				return ""
			end)
			arg = replaced
			if count == 0 then break end
		end
		return unwrapCMakeGenex(arg)
	end


	local function expandCMakeArgs(rawArgs, vars)
		local out = {}
		for _, raw in ipairs(rawArgs) do
			local exp = expandCMakeArg(raw, vars)
			if exp ~= "" then
				-- CMake lists are semicolon-separated
				if exp:find(";", 1, true) then
					for part in exp:gmatch("[^;]+") do
						if part ~= "" then
							table.insert(out, part)
						end
					end
				else
					table.insert(out, exp)
				end
			end
		end
		return out
	end


	local ALL_OS_SET = { windows = true, linux = true, macos = true }

	local function copyOsSet(s)
		return {
			windows = s.windows == true,
			linux   = s.linux == true,
			macos   = s.macos == true,
		}
	end

	local function intersectOsSets(a, b)
		return {
			windows = a.windows and b.windows,
			linux   = a.linux and b.linux,
			macos   = a.macos and b.macos,
		}
	end

	local function unionOsSets(a, b)
		return {
			windows = a.windows or b.windows,
			linux   = a.linux or b.linux,
			macos   = a.macos or b.macos,
		}
	end

	local function invertOsSet(s)
		return {
			windows = not s.windows,
			linux   = not s.linux,
			macos   = not s.macos,
		}
	end

	local function subtractOsSet(a, b)
		return {
			windows = a.windows and not b.windows,
			linux   = a.linux and not b.linux,
			macos   = a.macos and not b.macos,
		}
	end

	local function osSetIsEmpty(s)
		return not (s.windows or s.linux or s.macos)
	end

	local function osSetIsAll(s)
		return s.windows and s.linux and s.macos
	end

	local function singleOsKey(s)
		if s.windows and not s.linux and not s.macos then return "windows" end
		if s.linux and not s.windows and not s.macos then return "linux" end
		if s.macos and not s.windows and not s.linux then return "macos" end
		return nil
	end


	function buildscan.parseCMake(cmakeFile, rootDir)
		rootDir = path.getabsolute(rootDir or path.getdirectory(cmakeFile))

		local hostTarget = os.target()
		local hostOsKey = (hostTarget == "windows") and "windows"
			or (hostTarget == "macosx") and "macos"
			or "linux"

		local wksName = nil
		local projectHasC = false
		local projectHasCxx = false
		local globalFlags = createFlagBucket()
		local platformBuckets = {
			windows = createFlagBucket(),
			linux   = createFlagBucket(),
			macos   = createFlagBucket(),
		}
		local cStandard = nil
		local cExtensions = true
		local cxxStandard = nil
		local cxxExtensions = true

		local targets = {}
		local targetMap = {}
		local aliasMap = {}
		local userMacros = {} -- lowerName -> { params = {...}, cmds = {...} }
		local macroCallDepth = 0
		local globVarOrigins = {} -- varName -> true if populated via file(GLOB/GLOB_RECURSE)
		local removedItemsByVar = {} -- varName -> { relPath1, ... }
		local visitedDirs = {}
		local visitedIncludes = {}

		local function getOrCreateTarget(name, ttype, dirHint)
			local t = targetMap[name]
			if not t then
				t = {
					name           = name,
					type           = ttype or "exe",
					dirAbs         = dirHint or rootDir,
					sources        = {},
					excludeSources = {},
					bucket         = createFlagBucket(),
					publicInc      = {},
					publicDefines  = {},
					pchHeader      = nil,
				}
				targetMap[name] = t
				table.insert(targets, t)
			elseif dirHint and not t.dirAbs then
				t.dirAbs = dirHint
			end
			return t
		end

		local function resolveCMakeSourcePath(curDir, rawItem)
			local rel = normalizeRelPath(rootDir, curDir, rawItem)
			if not rel or rel == "" then
				return nil
			end
			if rel:find("*", 1, true) then
				return rel
			end
			local absCandidate = path.join(rootDir, rel)
			if os.isfile(absCandidate) then
				return rel
			end
			-- If a generated source under `build/` does not exist yet on disk, try matching basename in curDir/src
			-- rather than emitting a broken `build/...` source path that fails `make`/`ninja`.
			if rel:sub(1, 6) == "build/" then
				local baseName = path.getname(rel)
				for _, fallbackDir in ipairs({ curDir, path.join(curDir, "src"), path.join(rootDir, "src") }) do
					local fbAbs = path.join(fallbackDir, baseName)
					if os.isfile(fbAbs) then
						return path.getrelative(rootDir, fbAbs)
					end
				end
				return nil
			end
			return rel
		end

		local function addLinkToBucketForOs(bucket, libName, osSet)
			if not libName or libName == "" then return end
			if osSetIsAll(osSet) then
				appendUnique(bucket.links, libName)
			else
				if osSet.windows then appendUnique(bucket.windowsLinks, libName) end
				if osSet.linux   then appendUnique(bucket.linuxLinks, libName) end
				if osSet.macos   then appendUnique(bucket.macosLinks, libName) end
			end
		end

		local function routeLibraryToken(bucket, lib, osSet)
			local fwInline = lib:match("^%-framework%s+(.+)$")
			if fwInline then
				fwInline = fwInline:match("^%s*(.-)%s*$")
				if not fwInline:endswith(".framework") then
					fwInline = fwInline .. ".framework"
				end
				appendUnique(bucket.macosLinks, fwInline)
				return
			end

			lib = lib:gsub("^%-l", "")
			if lib == "" or lib:sub(1, 1) == "-" then return end

			if lib == CMAKE_DL_LIBS_SENTINEL then
				if osSet.linux then
					appendUnique(bucket.linuxLinks, "dl")
				end
				return
			end

			if aliasMap[lib] then
				lib = aliasMap[lib]
			end

			local lowLib = lib:lower()
			local importedSpec = CMAKE_IMPORTED_TARGETS[lowLib]
			if importedSpec then
				if importedSpec.all then
					addLinkToBucketForOs(bucket, importedSpec.all, osSet)
				else
					if importedSpec.windows and osSet.windows then appendUnique(bucket.windowsLinks, importedSpec.windows) end
					if importedSpec.linux   and osSet.linux   then appendUnique(bucket.linuxLinks, importedSpec.linux) end
					if importedSpec.macos   and osSet.macos   then appendUnique(bucket.macosLinks, importedSpec.macos) end
				end
				return
			end

			local ns, shortAlias = lib:match("^(.-)::(.+)$")
			if shortAlias then
				if targetMap[shortAlias] then
					addLinkToBucketForOs(bucket, shortAlias, osSet)
				elseif ns:lower() == "boost" then
					addLinkToBucketForOs(bucket, "boost_" .. shortAlias:lower(), osSet)
				elseif ns:lower() == "pkgconfig" then
					addLinkToBucketForOs(bucket, shortAlias, osSet)
				end
				return
			end

			addLinkToBucketForOs(bucket, lib, osSet)
		end

		local function applyTargetProperty(t, propName, propVal)
			local upProp = propName:upper()
			if upProp == "CXX_STANDARD" then
				t.cxxStd = propVal
			elseif upProp == "CXX_EXTENSIONS" then
				t.cxxExt = (propVal:upper() ~= "OFF" and propVal:upper() ~= "FALSE")
			elseif upProp == "C_STANDARD" then
				t.cStd = propVal
			elseif upProp == "C_EXTENSIONS" then
				t.cExt = (propVal:upper() ~= "OFF" and propVal:upper() ~= "FALSE")
			elseif upProp == "INTERPROCEDURAL_OPTIMIZATION" or upProp == "INTERPROCEDURAL_OPTIMIZATION_RELEASE" then
				if propVal:upper() == "ON" or propVal:upper() == "TRUE" or propVal == "1" then
					t.bucket.ltoInRelease = true
				end
			elseif upProp == "COMPILE_WARNING_AS_ERROR" then
				if propVal:upper() == "ON" or propVal:upper() == "TRUE" or propVal == "1" then
					t.bucket.warningsAsErrors = true
				end
			elseif upProp == "MSVC_RUNTIME_LIBRARY" then
				local upVal = propVal:upper()
				if upVal:find("MULTITHREADED", 1, true) then
					t.bucket.staticRuntime = upVal:find("DLL", 1, true) and "Off" or "On"
				end
			end
		end

		local function processDirectory(dirAbs, parentVars)
			dirAbs = path.getabsolute(dirAbs)
			if visitedDirs[dirAbs] then return end
			visitedDirs[dirAbs] = true

			local fileAbs = path.join(dirAbs, "CMakeLists.txt")
			if not os.isfile(fileAbs) then return end
			local content = io.readfile(fileAbs)
			if not content then return end

			local envCc = (os.getenv("CC") or ""):lower()
			local isClangDefault = (hostOsKey == "macos") or (envCc:find("clang", 1, true) ~= nil)
			local vars = {
				CMAKE_SOURCE_DIR         = rootDir,
				PROJECT_SOURCE_DIR       = rootDir,
				CMAKE_CURRENT_SOURCE_DIR = dirAbs,
				CMAKE_CURRENT_LIST_DIR   = dirAbs,
				CMAKE_BINARY_DIR         = path.join(rootDir, "build"),
				CMAKE_CURRENT_BINARY_DIR = path.join(rootDir, "build"),
				CMAKE_DL_LIBS            = CMAKE_DL_LIBS_SENTINEL,
				WIN32                    = (hostOsKey == "windows") and "1" or "",
				MSVC                     = (hostOsKey == "windows") and "1" or "",
				APPLE                    = (hostOsKey == "macos") and "1" or "",
				UNIX                     = (hostOsKey ~= "windows") and "1" or "",
				LINUX                    = (hostOsKey == "linux") and "1" or "",
				CMAKE_SYSTEM_NAME        = (hostOsKey == "windows" and "Windows") or (hostOsKey == "macos" and "Darwin") or "Linux",
				CMAKE_COMPILER_IS_GNU    = (not isClangDefault and hostOsKey ~= "windows") and "1" or "",
				CMAKE_COMPILER_IS_GNUCC  = (not isClangDefault and hostOsKey ~= "windows") and "1" or "",
				CMAKE_COMPILER_IS_GNUCXX = (not isClangDefault and hostOsKey ~= "windows") and "1" or "",
				CMAKE_COMPILER_IS_CLANG  = isClangDefault and "1" or "",
			}
			if parentVars then
				for k, v in pairs(parentVars) do
					vars[k] = type(v) == "table" and table.shallowcopy(v) or v
				end
				vars.CMAKE_CURRENT_SOURCE_DIR = dirAbs
				vars.CMAKE_CURRENT_LIST_DIR   = dirAbs
				vars.CMAKE_CURRENT_BINARY_DIR = path.join(rootDir, "build")
			end

			local function isCMakeTruthy(token)
				if token == nil then return false end
				local up = tostring(token):upper()
				if up == "" or up == "0" or up == "OFF" or up == "NO" or up == "FALSE" or up == "N" or up == "IGNORE" or up == "NOTFOUND" or up:endswith("-NOTFOUND") then
					return false
				end
				if up == "1" or up == "ON" or up == "YES" or up == "TRUE" or up == "Y" then
					return true
				end
				if vars[token] ~= nil then
					local v = vars[token]
					if type(v) == "table" then return #v > 0 end
					local vup = tostring(v):upper()
					return not (vup == "" or vup == "0" or vup == "OFF" or vup == "NO" or vup == "FALSE" or vup:endswith("-NOTFOUND"))
				end
				return false
			end

			-- Classify pure OS conditions into an OS mask `{ windows, linux, macos }` so cross-platform
			-- `if(WIN32) ... elseif(APPLE) ... else() ... endif()` blocks populate all 3 platform link/flag sets!
			local function evalOsPredicate(rawArgs)
				-- Strip outer parens if wrapped
				if #rawArgs >= 3 and rawArgs[1] == "(" and rawArgs[#rawArgs] == ")" then
					local depth = 0
					local wrapsAll = true
					for k = 1, #rawArgs - 1 do
						if rawArgs[k] == "(" then depth = depth + 1
						elseif rawArgs[k] == ")" then depth = depth - 1 end
						if depth == 0 then wrapsAll = false; break end
					end
					if wrapsAll then
						return evalOsPredicate(sliceArray(rawArgs, 2, #rawArgs - 1))
					end
				end

				-- Binary OR / AND (respecting paren nesting)
				local depth = 0
				for idx, tok in ipairs(rawArgs) do
					if tok == "(" then depth = depth + 1
					elseif tok == ")" then depth = depth - 1
					elseif depth == 0 and tok:upper() == "OR" and idx > 1 and idx < #rawArgs then
						local l = evalOsPredicate(sliceArray(rawArgs, 1, idx - 1))
						local r = evalOsPredicate(sliceArray(rawArgs, idx + 1, #rawArgs))
						if l and r then return unionOsSets(l, r) end
						return nil
					end
				end
				depth = 0
				for idx, tok in ipairs(rawArgs) do
					if tok == "(" then depth = depth + 1
					elseif tok == ")" then depth = depth - 1
					elseif depth == 0 and tok:upper() == "AND" and idx > 1 and idx < #rawArgs then
						local l = evalOsPredicate(sliceArray(rawArgs, 1, idx - 1))
						local r = evalOsPredicate(sliceArray(rawArgs, idx + 1, #rawArgs))
						if l and r then return intersectOsSets(l, r) end
						return nil
					end
				end

				if #rawArgs >= 2 and rawArgs[1]:upper() == "NOT" then
					local sub = evalOsPredicate(sliceArray(rawArgs, 2, #rawArgs))
					if sub then return invertOsSet(sub) end
					return nil
				end

				if #rawArgs == 1 then
					local up = rawArgs[1]:upper()
					if up == "WIN32" or up == "MSVC" or up == "MINGW" or up == "CMAKE_HOST_WIN32" then
						return { windows = true, linux = false, macos = false }
					elseif up == "APPLE" or up == "MACOSX" or up == "CMAKE_HOST_APPLE" then
						return { windows = false, linux = false, macos = true }
					elseif up == "LINUX" then
						return { windows = false, linux = true, macos = false }
					elseif up == "UNIX" or up == "CMAKE_HOST_UNIX" then
						return { windows = false, linux = true, macos = true }
					end
				elseif #rawArgs == 3 and (rawArgs[2]:upper() == "STREQUAL" or rawArgs[2]:upper() == "MATCHES") then
					local lhs = rawArgs[1]:gsub("^%${(.-)}$", "%1"):upper()
					local rhs = rawArgs[3]:upper()
					if lhs == "CMAKE_SYSTEM_NAME" then
						if rhs:find("WINDOWS", 1, true) then return { windows = true, linux = false, macos = false } end
						if rhs:find("DARWIN", 1, true)  then return { windows = false, linux = false, macos = true } end
						if rhs:find("LINUX", 1, true)   then return { windows = false, linux = true, macos = false } end
					end
				end

				return nil
			end

			local function evalBoolCond(rawArgs)
				local joined = table.concat(rawArgs, " "):upper()
				if joined:find("CMAKE_COMPILER_IS_IAR", 1, true) or joined:find("WATCOM", 1, true) or joined:find("BORLAND", 1, true) then
					return false
				end
				if joined:find("CMAKE_COMPILER_IS_MSVC", 1, true) then
					return hostOsKey == "windows"
				end

				local depth = 0
				for idx, tok in ipairs(rawArgs) do
					if tok == "(" then depth = depth + 1
					elseif tok == ")" then depth = depth - 1
					elseif depth == 0 and tok:upper() == "OR" and idx > 1 and idx < #rawArgs then
						return evalBoolCond(sliceArray(rawArgs, 1, idx - 1)) or evalBoolCond(sliceArray(rawArgs, idx + 1, #rawArgs))
					end
				end
				depth = 0
				for idx, tok in ipairs(rawArgs) do
					if tok == "(" then depth = depth + 1
					elseif tok == ")" then depth = depth - 1
					elseif depth == 0 and tok:upper() == "AND" and idx > 1 and idx < #rawArgs then
						return evalBoolCond(sliceArray(rawArgs, 1, idx - 1)) and evalBoolCond(sliceArray(rawArgs, idx + 1, #rawArgs))
					end
				end

				if #rawArgs >= 3 and rawArgs[1] == "(" and rawArgs[#rawArgs] == ")" then
					return evalBoolCond(sliceArray(rawArgs, 2, #rawArgs - 1))
				elseif #rawArgs >= 2 and rawArgs[1]:upper() == "NOT" then
					return not evalBoolCond(sliceArray(rawArgs, 2, #rawArgs))
				elseif #rawArgs == 2 and rawArgs[1]:upper() == "DEFINED" then
					return vars[rawArgs[2]] ~= nil
				elseif #rawArgs == 2 and rawArgs[1]:upper() == "TARGET" then
					local tName = expandCMakeArg(rawArgs[2], vars)
					return targetMap[tName] ~= nil or aliasMap[tName] ~= nil
				elseif #rawArgs == 3 and rawArgs[2]:upper() == "STREQUAL" then
					local a = vars[rawArgs[1]] ~= nil and tostring(vars[rawArgs[1]]) or expandCMakeArg(rawArgs[1], vars)
					local b = vars[rawArgs[3]] ~= nil and tostring(vars[rawArgs[3]]) or expandCMakeArg(rawArgs[3], vars)
					return a == b
				elseif #rawArgs == 1 then
					if vars[rawArgs[1]] ~= nil then
						return isCMakeTruthy(rawArgs[1])
					end
					return isCMakeTruthy(expandCMakeArg(rawArgs[1], vars))
				end

				return true
			end

			-- Each condStack frame:
			--   active      : bool (any OS or boolean branch active)
			--   isOsChain   : bool (true when tracking OS partition across if/elseif/else)
			--   unclaimedOs : osSet remaining for subsequent elseif/else in an OS chain
			--   seenTrue    : bool (for standard boolean if/elseif/else chains)
			--   osSet       : osSet active for this branch
			local condStack = {}
			local fnDepth = 0

			local function currentEffectiveOsSet()
				if fnDepth > 0 then
					return { windows = false, linux = false, macos = false }
				end
				local cur = copyOsSet(ALL_OS_SET)
				for idx = 1, #condStack do
					if not condStack[idx].active then
						return { windows = false, linux = false, macos = false }
					end
					cur = intersectOsSets(cur, condStack[idx].osSet)
				end
				return cur
			end

			local function isActiveBranch()
				return not osSetIsEmpty(currentEffectiveOsSet())
			end

			local function isActiveOnHost()
				local eff = currentEffectiveOsSet()
				return eff[hostOsKey] == true
			end

			local function executeCommandList(cmds, curDir)
				local function runCommandRange(startIdx, endIdx)
					local idxCmd = startIdx
					while idxCmd <= endIdx do
						local cmd = cmds[idxCmd]
						local cname = cmd.name

						if cname == "function" or cname == "macro" then
							local endTag = (cname == "function") and "endfunction" or "endmacro"
							local depth = 1
							local closeIdx = idxCmd + 1
							while closeIdx <= endIdx and depth > 0 do
								if cmds[closeIdx].name == cname then
									depth = depth + 1
								elseif cmds[closeIdx].name == endTag then
									depth = depth - 1
									if depth == 0 then break end
								end
								closeIdx = closeIdx + 1
							end
							if isActiveBranch() and #cmd.args >= 1 then
								local mName = cmd.args[1]:lower()
								userMacros[mName] = {
									isFunction = (cname == "function"),
									params     = sliceArray(cmd.args, 2, #cmd.args),
									bodyCmds   = sliceArray(cmds, idxCmd + 1, closeIdx - 1),
								}
							end
							idxCmd = closeIdx + 1
						elseif cname == "endfunction" or cname == "endmacro" or cname == "return" then
							idxCmd = idxCmd + 1
						elseif cname == "if" then
							if not isActiveBranch() then
								table.insert(condStack, {
									active      = false,
									isOsChain   = false,
									seenTrue    = true,
									unclaimedOs = { windows = false, linux = false, macos = false },
									osSet       = { windows = false, linux = false, macos = false },
								})
							else
								local osPred = evalOsPredicate(cmd.args)
								if osPred then
									local parentOs = currentEffectiveOsSet()
									local branchOs = intersectOsSets(parentOs, osPred)
									table.insert(condStack, {
										active      = not osSetIsEmpty(branchOs),
										isOsChain   = true,
										seenTrue    = false,
										unclaimedOs = subtractOsSet(parentOs, branchOs),
										osSet       = branchOs,
									})
								else
									local okCond = evalBoolCond(cmd.args)
									table.insert(condStack, {
										active      = okCond,
										isOsChain   = false,
										seenTrue    = okCond,
										unclaimedOs = { windows = false, linux = false, macos = false },
										osSet       = copyOsSet(ALL_OS_SET),
									})
								end
							end
							idxCmd = idxCmd + 1
						elseif cname == "elseif" then
							local top = condStack[#condStack]
							if top then
								if top.isOsChain then
									if osSetIsEmpty(top.unclaimedOs) then
										top.active = false
										top.osSet  = { windows = false, linux = false, macos = false }
									else
										local osPred = evalOsPredicate(cmd.args)
										if osPred then
											local branchOs = intersectOsSets(top.unclaimedOs, osPred)
											top.active      = not osSetIsEmpty(branchOs)
											top.osSet       = branchOs
											top.unclaimedOs = subtractOsSet(top.unclaimedOs, branchOs)
										else
											local okCond = evalBoolCond(cmd.args)
											top.active = okCond
											top.osSet  = okCond and copyOsSet(top.unclaimedOs) or { windows = false, linux = false, macos = false }
											if okCond then
												top.unclaimedOs = { windows = false, linux = false, macos = false }
											end
										end
									end
								else
									if top.seenTrue then
										top.active = false
										top.osSet  = { windows = false, linux = false, macos = false }
									else
										local osPred = evalOsPredicate(cmd.args)
										if osPred then
											top.isOsChain   = true
											top.active      = not osSetIsEmpty(osPred)
											top.osSet       = osPred
											top.unclaimedOs = invertOsSet(osPred)
										else
											local okCond = evalBoolCond(cmd.args)
											top.active   = okCond
											top.seenTrue = okCond
											top.osSet    = copyOsSet(ALL_OS_SET)
										end
									end
								end
							end
							idxCmd = idxCmd + 1
						elseif cname == "else" then
							local top = condStack[#condStack]
							if top then
								if top.isOsChain then
									top.active      = not osSetIsEmpty(top.unclaimedOs)
									top.osSet       = copyOsSet(top.unclaimedOs)
									top.unclaimedOs = { windows = false, linux = false, macos = false }
								else
									top.active   = not top.seenTrue
									top.seenTrue = true
									top.osSet    = copyOsSet(ALL_OS_SET)
								end
							end
							idxCmd = idxCmd + 1
						elseif cname == "endif" then
							if #condStack > 0 then
								table.remove(condStack)
							end
							idxCmd = idxCmd + 1
						elseif cname == "foreach" then
							-- Find matching endforeach
							local depth = 1
							local closeIdx = idxCmd + 1
							while closeIdx <= endIdx and depth > 0 do
								if cmds[closeIdx].name == "foreach" then
									depth = depth + 1
								elseif cmds[closeIdx].name == "endforeach" then
									depth = depth - 1
									if depth == 0 then break end
								end
								closeIdx = closeIdx + 1
							end

							if isActiveBranch() and #cmd.args >= 2 then
								local loopVar = cmd.args[1]
								local items = {}
								if cmd.args[2] and cmd.args[2]:upper() == "IN" and cmd.args[3] and cmd.args[3]:upper() == "LISTS" then
									for li = 4, #cmd.args do
										local lv = vars[cmd.args[li]]
										if type(lv) == "table" then
											for _, it in ipairs(lv) do table.insert(items, it) end
										elseif lv and lv ~= "" then
											for part in tostring(lv):gmatch("[^;]+") do table.insert(items, part) end
										end
									end
								else
									local startLi = (cmd.args[2] and cmd.args[2]:upper() == "IN" and cmd.args[3] and cmd.args[3]:upper() == "ITEMS") and 4 or 2
									items = expandCMakeArgs(sliceArray(cmd.args, startLi, #cmd.args), vars)
								end

								local prevVal = vars[loopVar]
								for _, itemVal in ipairs(items) do
									vars[loopVar] = itemVal
									runCommandRange(idxCmd + 1, closeIdx - 1)
								end
								vars[loopVar] = prevVal
							end
							idxCmd = closeIdx + 1
						elseif not isActiveBranch() then
							idxCmd = idxCmd + 1
						else
							local effOs = currentEffectiveOsSet()
							local singleOs = singleOsKey(effOs)
							local onHost = isActiveOnHost()
							local args = expandCMakeArgs(cmd.args, vars)

							if cname == "option" and onHost and #args >= 1 then
								local optName = args[1]
								local optDef  = args[3] or "OFF"
								if vars[optName] == nil then
									vars[optName] = optDef
								end
							elseif cname == "project" and onHost and #args >= 1 then
								if not wksName then
									wksName = args[1]
								end
								vars.PROJECT_NAME = args[1]
								local inLangs = false
								for idx = 2, #args do
									local up = args[idx]:upper()
									if up == "LANGUAGES" then
										inLangs = true
									elseif up == "VERSION" or up == "DESCRIPTION" or up == "HOMEPAGE_URL" then
										inLangs = false
									elseif inLangs or up == "C" or up == "CXX" then
										if up == "C" then projectHasC = true end
										if up == "CXX" then projectHasCxx = true end
									end
								end
							elseif cname == "include" and onHost and #args >= 1 then
								local incArg = args[1]
								if incArg:lower():endswith(".cmake") then
									local incAbs = path.isabsolute(incArg) and path.normalize(incArg) or path.getabsolute(path.join(curDir, incArg))
									if not visitedIncludes[incAbs] and os.isfile(incAbs) then
										visitedIncludes[incAbs] = true
										local incText = io.readfile(incAbs)
										if incText then
											local prevListDir = vars.CMAKE_CURRENT_LIST_DIR
											local incDir = path.getdirectory(incAbs)
											vars.CMAKE_CURRENT_LIST_DIR = incDir
											executeCommandList(tokenizeCMakeCommands(incText), incDir)
											vars.CMAKE_CURRENT_LIST_DIR = prevListDir
										end
									end
								end
							elseif cname == "set" and onHost and #args >= 1 then
								local varName = cmd.args[1] and expandCMakeArg(cmd.args[1], vars) or args[1]
								local vals = {}
								local hasParentScope = false
								for idx = 2, #args do
									local a = args[idx]
									if a == "CACHE" or a == "FORCE" then
										break
									elseif a == "PARENT_SCOPE" then
										hasParentScope = true
										break
									else
										table.insert(vals, a)
									end
								end
								vars[varName] = (#vals == 1) and vals[1] or vals
								globVarOrigins[varName] = nil
								if hasParentScope and parentVars then
									parentVars[varName] = vars[varName]
								end

								if varName == "CMAKE_C_STANDARD" and vals[1] then
									cStandard = vals[1]
								elseif varName == "CMAKE_C_EXTENSIONS" and vals[1] then
									cExtensions = (vals[1]:upper() ~= "OFF" and vals[1]:upper() ~= "FALSE")
								elseif varName == "CMAKE_CXX_STANDARD" and vals[1] then
									cxxStandard = vals[1]
								elseif varName == "CMAKE_CXX_EXTENSIONS" and vals[1] then
									cxxExtensions = (vals[1]:upper() ~= "OFF" and vals[1]:upper() ~= "FALSE")
								elseif varName == "CMAKE_COMPILE_WARNING_AS_ERROR" and vals[1] then
									if isCMakeTruthy(vals[1]) then globalFlags.warningsAsErrors = true end
								elseif varName == "CMAKE_INTERPROCEDURAL_OPTIMIZATION" and vals[1] then
									if isCMakeTruthy(vals[1]) then globalFlags.ltoInRelease = true end
								elseif varName == "CMAKE_MSVC_RUNTIME_LIBRARY" and vals[1] then
									local upVal = vals[1]:upper()
									if upVal:find("MULTITHREADED", 1, true) then
										globalFlags.staticRuntime = upVal:find("DLL", 1, true) and "Off" or "On"
									end
								elseif varName == "CMAKE_C_FLAGS" or varName == "CMAKE_CXX_FLAGS" then
									parseFlagsIntoBucket(buildscan.tokenizeShellWords(table.concat(vals, " ")), rootDir, curDir, globalFlags, "compile")
								elseif varName == "CMAKE_EXE_LINKER_FLAGS" or varName == "CMAKE_SHARED_LINKER_FLAGS" then
									parseFlagsIntoBucket(buildscan.tokenizeShellWords(table.concat(vals, " ")), rootDir, curDir, globalFlags, "link")
								end
							elseif cname == "list" and onHost and #args >= 2 then
								local subOp = args[1]:upper()
								local varName = args[2]
								if subOp == "APPEND" then
									local cur = vars[varName]
									if type(cur) ~= "table" then
										cur = (cur and cur ~= "") and { tostring(cur) } or {}
									end
									for idx = 3, #args do
										table.insert(cur, args[idx])
									end
									vars[varName] = cur
								elseif subOp == "REMOVE_ITEM" and #args >= 3 then
									local cur = vars[varName]
									if type(cur) ~= "table" then
										cur = (cur and cur ~= "") and { tostring(cur) } or {}
									end
									local toRemove = {}
									for idx = 3, #args do
										toRemove[args[idx]] = true
										local relRem = normalizeRelPath(rootDir, curDir, args[idx])
										if relRem then
											toRemove[relRem] = true
											if globVarOrigins[varName] then
												removedItemsByVar[varName] = removedItemsByVar[varName] or {}
												appendUnique(removedItemsByVar[varName], relRem)
											end
										end
									end
									local filtered = {}
									for _, item in ipairs(cur) do
										if not toRemove[item] then
											table.insert(filtered, item)
										end
									end
									vars[varName] = filtered
								end
							elseif cname == "aux_source_directory" and onHost and #args >= 2 then
								local auxDir = path.isabsolute(args[1]) and args[1] or path.join(curDir, args[1])
								local outVar = args[2]
								local cur = vars[outVar]
								if type(cur) ~= "table" then
									cur = (cur and cur ~= "") and { tostring(cur) } or {}
								end
								if os.isdir(auxDir) then
									for _, candExt in ipairs(SOURCE_CANDIDATE_EXTS) do
										local matched = os.matchfiles(path.join(auxDir, "*" .. candExt))
										table.sort(matched)
										for _, mf in ipairs(matched) do
											local rel = normalizeRelPath(rootDir, curDir, mf)
											appendUnique(cur, rel)
										end
									end
								end
								vars[outVar] = cur
							elseif cname == "file" and onHost and #args >= 2 and (args[1]:upper() == "GLOB" or args[1]:upper() == "GLOB_RECURSE") then
								local isRecurse = (args[1]:upper() == "GLOB_RECURSE")
								local varIdx = 2
								local skipNext = false
								local rawPatterns = {}
								local outVar = nil
								while varIdx <= #args do
									local a = args[varIdx]
									local up = a:upper()
									if skipNext then
										skipNext = false
									elseif up == "CONFIGURE_DEPENDS" or up == "FOLLOW_SYMLINKS" then
										-- ignore keyword
									elseif up == "RELATIVE" or up == "LIST_DIRECTORIES" then
										skipNext = true
									elseif not outVar then
										outVar = a
									else
										local relPat = normalizeRelPath(rootDir, curDir, a)
										if relPat and isRecurse and not relPat:find("**", 1, true) then
											relPat = relPat:gsub("%*", "**", 1)
										end
										if relPat then
											table.insert(rawPatterns, relPat)
										end
									end
									varIdx = varIdx + 1
								end
								if outVar then
									-- If multiple patterns were passed (e.g. `src/*.c src/*.cpp`) and at least one
									-- matches real files on disk, prune zero-match globs so pure-C projects stay C!
									local nonEmptyPatterns = {}
									if #rawPatterns > 1 then
										for _, pat in ipairs(rawPatterns) do
											local matches = os.matchfiles(path.join(rootDir, pat))
											if matches and #matches > 0 then
												table.insert(nonEmptyPatterns, pat)
											end
										end
									end
									vars[outVar] = (#nonEmptyPatterns > 0) and nonEmptyPatterns or rawPatterns
									globVarOrigins[outVar] = true
								end
							elseif cname == "include_directories" and onHost then
								local isSys = false
								for _, a in ipairs(args) do
									local up = a:upper()
									if up == "SYSTEM" then
										isSys = true
									elseif up ~= "BEFORE" and up ~= "AFTER" then
										local rel = normalizeRelPath(rootDir, curDir, a)
										if rel then
											appendUnique(isSys and globalFlags.systemIncludes or globalFlags.includes, rel)
										end
									end
								end
							elseif cname == "link_directories" and onHost then
								for _, a in ipairs(args) do
									local up = a:upper()
									if up ~= "BEFORE" and up ~= "AFTER" then
										local rel = normalizeRelPath(rootDir, curDir, a)
										appendUnique(globalFlags.libDirs, rel)
									end
								end
							elseif cname == "link_libraries" then
								local idx = 1
								while idx <= #args do
									local a = args[idx]
									local up = a:upper()
									if a == "-framework" and args[idx + 1] then
										routeLibraryToken(globalFlags, "-framework " .. args[idx + 1], effOs)
										idx = idx + 1
									elseif up ~= "OPTIMIZED" and up ~= "DEBUG" and up ~= "GENERAL" then
										routeLibraryToken(globalFlags, a, effOs)
									end
									idx = idx + 1
								end
							elseif cname == "add_compile_definitions" or cname == "add_definitions" then
								local dstBucket = singleOs and platformBuckets[singleOs] or (onHost and globalFlags or nil)
								if dstBucket then
									for _, a in ipairs(args) do
										local d = a:gsub("^[%-/]D", "")
										if d ~= "" and d ~= "DEBUG" and d ~= "_DEBUG" and d ~= "NDEBUG" then
											appendUnique(dstBucket.defines, d)
										end
									end
								end
							elseif cname == "add_compile_options" then
								if singleOs and not onHost then
									parseFlagsIntoBucket(args, rootDir, curDir, platformBuckets[singleOs], "compile")
								elseif onHost then
									parseFlagsIntoBucket(args, rootDir, curDir, globalFlags, "compile")
								end
							elseif cname == "add_link_options" then
								if singleOs and not onHost then
									parseFlagsIntoBucket(args, rootDir, curDir, platformBuckets[singleOs], "link")
								elseif onHost then
									parseFlagsIntoBucket(args, rootDir, curDir, globalFlags, "link")
								end
							elseif cname == "add_executable" and onHost and #args >= 1 then
								local tname = args[1]
								local isImportedOrAlias = false
								local aliasTarget = nil
								local ttype = "exe"
								local srcList = {}
								for idx = 2, #args do
									local a = args[idx]
									local up = a:upper()
									if up == "IMPORTED" then
										isImportedOrAlias = true
										break
									elseif up == "ALIAS" then
										isImportedOrAlias = true
										aliasTarget = args[idx + 1]
										break
									elseif up == "WIN32" or up == "MACOSX_BUNDLE" then
										ttype = "gui"
									elseif up ~= "EXCLUDE_FROM_ALL" then
										local rel = resolveCMakeSourcePath(curDir, a)
										appendUnique(srcList, rel)
									end
								end
								if aliasTarget then
									aliasMap[tname] = aliasTarget
								elseif not isImportedOrAlias then
									local t = getOrCreateTarget(tname, ttype, curDir)
									t.type = ttype
									for _, s in ipairs(srcList) do
										appendUnique(t.sources, s)
									end
									for _, rawArg in ipairs(cmd.args) do
										local vref = rawArg:match("^%${([A-Za-z0-9_]+)}$")
										if vref and removedItemsByVar[vref] then
											for _, ex in ipairs(removedItemsByVar[vref]) do
												appendUnique(t.excludeSources, ex)
											end
										end
									end
								end
							elseif cname == "add_library" and onHost and #args >= 1 then
								local tname = args[1]
								local isImportedOrAlias = false
								local aliasTarget = nil
								local ttype = "static_lib"
								local startIdx = 2
								if args[2] then
									local up2 = args[2]:upper()
									if up2 == "ALIAS" then
										isImportedOrAlias = true
										aliasTarget = args[3]
									elseif up2 == "IMPORTED" then
										isImportedOrAlias = true
									elseif up2 == "STATIC" or up2 == "OBJECT" then
										ttype = "static_lib"
										startIdx = 3
									elseif up2 == "SHARED" or up2 == "MODULE" then
										ttype = "shared_lib"
										startIdx = 3
									elseif up2 == "INTERFACE" then
										ttype = "header_only"
										startIdx = 3
									end
								end
								if not isImportedOrAlias then
									for idx = startIdx, #args do
										local up = args[idx]:upper()
										if up == "IMPORTED" then
											isImportedOrAlias = true
											break
										elseif up == "ALIAS" then
											isImportedOrAlias = true
											aliasTarget = args[idx + 1]
											break
										end
									end
								end
								if aliasTarget then
									aliasMap[tname] = aliasTarget
								elseif not isImportedOrAlias then
									local t = getOrCreateTarget(tname, ttype, curDir)
									t.type = ttype
									for idx = startIdx, #args do
										local a = args[idx]
										if a:upper() ~= "EXCLUDE_FROM_ALL" then
											local rel = resolveCMakeSourcePath(curDir, a)
											appendUnique(t.sources, rel)
										end
									end
									for _, rawArg in ipairs(cmd.args) do
										local vref = rawArg:match("^%${([A-Za-z0-9_]+)}$")
										if vref and removedItemsByVar[vref] then
											for _, ex in ipairs(removedItemsByVar[vref]) do
												appendUnique(t.excludeSources, ex)
											end
										end
									end
								end
							elseif cname == "target_sources" and onHost and #args >= 2 then
								local t = targetMap[args[1]]
								if t then
									for idx = 2, #args do
										local a = args[idx]
										local up = a:upper()
										if up ~= "PRIVATE" and up ~= "PUBLIC" and up ~= "INTERFACE"
											and up ~= "FILE_SET" and up ~= "HEADERS" and up ~= "TYPE" and up ~= "BASE_DIRS" and up ~= "FILES" then
											local rel = resolveCMakeSourcePath(curDir, a)
											appendUnique(t.sources, rel)
										end
									end
								end
							elseif cname == "target_include_directories" and onHost and #args >= 2 then
								local t = targetMap[args[1]]
								if t then
									local isSys = false
									local vis = "PRIVATE"
									for idx = 2, #args do
										local a = args[idx]
										local up = a:upper()
										if up == "SYSTEM" then
											isSys = true
										elseif up == "PUBLIC" or up == "PRIVATE" or up == "INTERFACE" then
											vis = up
										elseif up ~= "BEFORE" and up ~= "AFTER" then
											local rel = normalizeRelPath(rootDir, curDir, a)
											if rel then
												if isSys then
													appendUnique(t.bucket.systemIncludes, rel)
												else
													appendUnique(t.bucket.includes, rel)
													if (vis == "PUBLIC" or vis == "INTERFACE") and t.type ~= "exe" and t.type ~= "gui" then
														appendUnique(t.publicInc, rel)
													end
												end
											end
										end
									end
								end
							elseif cname == "target_compile_definitions" and onHost and #args >= 2 then
								local t = targetMap[args[1]]
								if t then
									local vis = "PRIVATE"
									for idx = 2, #args do
										local a = args[idx]
										local up = a:upper()
										if up == "PUBLIC" or up == "PRIVATE" or up == "INTERFACE" then
											vis = up
										else
											local d = a:gsub("^[%-/]D", "")
											if d ~= "" and d ~= "DEBUG" and d ~= "_DEBUG" and d ~= "NDEBUG" then
												appendUnique(t.bucket.defines, d)
												if (vis == "PUBLIC" or vis == "INTERFACE") and t.type ~= "exe" and t.type ~= "gui" then
													appendUnique(t.publicDefines, d)
												end
											end
										end
									end
								end
							elseif cname == "target_compile_options" and onHost and #args >= 2 then
								local t = targetMap[args[1]]
								if t then
									local filtered = {}
									for idx = 2, #args do
										local up = args[idx]:upper()
										if up ~= "PUBLIC" and up ~= "PRIVATE" and up ~= "INTERFACE" and up ~= "BEFORE" then
											table.insert(filtered, args[idx])
										end
									end
									parseFlagsIntoBucket(filtered, rootDir, curDir, t.bucket, "compile")
								end
							elseif cname == "target_compile_features" and onHost and #args >= 2 then
								local t = targetMap[args[1]]
								if t then
									for idx = 2, #args do
										local low = args[idx]:lower()
										local cxxVer = low:match("^cxx_std_(%d+)$")
										local cVer   = low:match("^c_std_(%d+)$")
										if cxxVer and STD_FLAG_MAP["c++" .. cxxVer] then
											t.bucket.lang = STD_FLAG_MAP["c++" .. cxxVer]
										elseif cVer and STD_FLAG_MAP["c" .. cVer] then
											t.bucket.lang = STD_FLAG_MAP["c" .. cVer]
										end
									end
								end
							elseif cname == "set_target_properties" and onHost and #args >= 4 then
								local propIdx = nil
								for idx = 2, #args do
									if args[idx]:upper() == "PROPERTIES" then
										propIdx = idx
										break
									end
								end
								if propIdx and propIdx > 1 then
									for ti = 1, propIdx - 1 do
										local t = targetMap[args[ti]]
										if t then
											local k = propIdx + 1
											while k + 1 <= #args do
												applyTargetProperty(t, args[k], args[k + 1])
												k = k + 2
											end
										end
									end
								end
							elseif cname == "set_property" and onHost and #args >= 5 and args[1]:upper() == "TARGET" then
								local propIdx = nil
								for idx = 2, #args do
									if args[idx]:upper() == "PROPERTY" then
										propIdx = idx
										break
									end
								end
								if propIdx and propIdx > 2 and args[propIdx + 1] and args[propIdx + 2] then
									for ti = 2, propIdx - 1 do
										local t = targetMap[args[ti]]
										if t then
											applyTargetProperty(t, args[propIdx + 1], args[propIdx + 2])
										end
									end
								end
							elseif cname == "target_link_directories" and onHost and #args >= 2 then
								local t = targetMap[args[1]]
								if t then
									for idx = 2, #args do
										local up = args[idx]:upper()
										if up ~= "PUBLIC" and up ~= "PRIVATE" and up ~= "INTERFACE" and up ~= "BEFORE" then
											local rel = normalizeRelPath(rootDir, curDir, args[idx])
											appendUnique(t.bucket.libDirs, rel)
										end
									end
								end
							elseif cname == "target_link_options" and onHost and #args >= 2 then
								local t = targetMap[args[1]]
								if t then
									local filtered = {}
									for idx = 2, #args do
										local up = args[idx]:upper()
										if up ~= "PUBLIC" and up ~= "PRIVATE" and up ~= "INTERFACE" and up ~= "BEFORE" then
											table.insert(filtered, args[idx])
										end
									end
									parseFlagsIntoBucket(filtered, rootDir, curDir, t.bucket, "link")
								end
							elseif cname == "target_link_libraries" and #args >= 2 then
								local t = targetMap[args[1]]
								if t then
									local idx = 2
									while idx <= #args do
										local lib = args[idx]
										local up = lib:upper()
										if lib == "-framework" and args[idx + 1] then
											routeLibraryToken(t.bucket, "-framework " .. args[idx + 1], effOs)
											idx = idx + 1
										elseif up ~= "PUBLIC" and up ~= "PRIVATE" and up ~= "INTERFACE"
											and up ~= "LINK_PUBLIC" and up ~= "LINK_PRIVATE"
											and up ~= "OPTIMIZED" and up ~= "DEBUG" and up ~= "GENERAL" then
											routeLibraryToken(t.bucket, lib, effOs)
										end
										idx = idx + 1
									end
								end
							elseif cname == "target_precompile_headers" and onHost and #args >= 2 then
								local t = targetMap[args[1]]
								if t then
									for idx = 2, #args do
										local a = args[idx]
										local up = a:upper()
										if up ~= "PUBLIC" and up ~= "PRIVATE" and up ~= "INTERFACE" and up ~= "REUSE_FROM" then
											t.pchHeader = a:gsub("^<(.+)>$", "%1")
											break
										end
									end
								end
							elseif cname == "add_subdirectory" and onHost and #args >= 1 then
								local subName = args[1]
								local subLower = path.getname(subName):lower()
								-- Skip pure test/fuzz/doc/program-demo subdirectories when importing library/app targets
								if subLower ~= "tests" and subLower ~= "test" and subLower ~= "regress"
									and subLower ~= "docs" and subLower ~= "doc" and subLower ~= "doxygen"
									and subLower ~= "fuzz" and subLower ~= "benchmarks" and subLower ~= "benchmark" then
									local subAbs = path.isabsolute(subName) and subName or path.join(curDir, subName)
									if os.isdir(subAbs) then
										processDirectory(subAbs, vars)
									end
								end
							elseif onHost and userMacros[cname] and macroCallDepth < 6 then
								local mdef = userMacros[cname]
								macroCallDepth = macroCallDepth + 1
								local savedVars = {}
								for _, pName in ipairs(mdef.params) do
									savedVars[pName] = vars[pName]
								end
								savedVars.ARGN = vars.ARGN
								savedVars.ARGV = vars.ARGV
								savedVars.ARGC = vars.ARGC

								for pIdx, pName in ipairs(mdef.params) do
									vars[pName] = args[pIdx] or ""
								end
								vars.ARGN = sliceArray(args, #mdef.params + 1, #args)
								vars.ARGV = table.shallowcopy(args)
								vars.ARGC = tostring(#args)

								executeCommandList(mdef.bodyCmds, curDir)

								for _, pName in ipairs(mdef.params) do
									vars[pName] = savedVars[pName]
								end
								vars.ARGN = savedVars.ARGN
								vars.ARGV = savedVars.ARGV
								vars.ARGC = savedVars.ARGC
								macroCallDepth = macroCallDepth - 1
							end
							idxCmd = idxCmd + 1
						end
					end
				end

				runCommandRange(1, #cmds)
			end

			executeCommandList(tokenizeCMakeCommands(content), dirAbs)
		end

		processDirectory(path.getdirectory(path.getabsolute(cmakeFile)), nil)

		-- Fallback: if a declared CMake target had unexpanded dynamic source variables (`#t.sources == 0`),
		-- scan its target directory (`t.dirAbs`) on disk so we preserve its name, kind, links, defines & includes!
		local validTargets = {}
		for _, t in ipairs(targets) do
			if t.name and t.name ~= "" then
				if t.type ~= "header_only" and #t.sources == 0 and p.init.scanner then
					local scanDir = t.dirAbs or rootDir
					if #targets == 1 or scanDir ~= rootDir then
						local fallbackScan = p.init.scanner.scanDirectory(scanDir)
						if fallbackScan and fallbackScan.found and #fallbackScan.sources > 0 then
							for _, sGlob in ipairs(fallbackScan.sources) do
								local rebased = normalizeRelPath(rootDir, scanDir, sGlob)
								appendUnique(t.sources, rebased)
							end
							for _, incDir in ipairs(fallbackScan.includes or {}) do
								local rebasedInc = normalizeRelPath(rootDir, scanDir, incDir)
								appendUnique(t.bucket.includes, rebasedInc)
							end
						end
					end
				end

				if t.type == "header_only" or #t.sources > 0 then
					if not t.bucket.lang then
						if t.cxxStd then
							local pre = (t.cxxExt == false) and "c++" or "gnu++"
							t.bucket.lang = STD_FLAG_MAP[pre .. tostring(t.cxxStd)] or STD_FLAG_MAP["c++" .. tostring(t.cxxStd)]
						elseif t.cStd then
							local pre = (t.cExt == false) and "c" or "gnu"
							t.bucket.lang = STD_FLAG_MAP[pre .. tostring(t.cStd)] or STD_FLAG_MAP["c" .. tostring(t.cStd)]
						end
					end
					table.insert(validTargets, t)
				end
			end
		end
		targets = validTargets

		if #targets == 0 then
			return nil
		end

		-- Apply global CMake C and C++ standards separately so pure-C targets stay C!
		if cxxStandard then
			local prefix = cxxExtensions and "gnu++" or "c++"
			globalFlags.cxxLang = STD_FLAG_MAP[prefix .. tostring(cxxStandard)] or STD_FLAG_MAP["c++" .. tostring(cxxStandard)]
		end
		if cStandard then
			local prefix = cExtensions and "gnu" or "c"
			globalFlags.cLang = STD_FLAG_MAP[prefix .. tostring(cStandard)] or STD_FLAG_MAP["c" .. tostring(cStandard)]
		end
		if projectHasC and not projectHasCxx then
			globalFlags.pureCProject = true
		end

		wksName = wksName or targets[1].name or path.getname(rootDir)
		wksName = wksName:gsub("%s+", "_")

		return buildscan._assembleImportedState("CMake (CMakeLists.txt)", rootDir, wksName, globalFlags, targets, platformBuckets)
	end


-- =============================================================================
-- 3. ASSEMBLING UNIFIED WIZARD STATE FROM EXTRACTED BUILD DATA
-- =============================================================================

	local function resolveUniformTargetPolicy(rawTargets, getter)
		local chosen = nil
		local anyMissing = false
		local compilableCount = 0
		for _, rt in ipairs(rawTargets) do
			if rt.type ~= "header_only" and rt.type ~= "custom" then
				compilableCount = compilableCount + 1
				local val = rt.bucket and getter(rt.bucket) or nil
				if val == nil or val == false then
					anyMissing = true
				elseif chosen == nil then
					chosen = val
				elseif chosen ~= val then
					return nil
				end
			end
		end
		if compilableCount == 0 or anyMissing then
			return nil
		end
		return chosen
	end


	function buildscan._assembleImportedState(sourceLabel, rootDir, wksName, globalFlags, rawTargets, platformBuckets)
		local normArch = p.init.steps.detectHostArchKey()

		-- Promote uniform per-target compiler policies (e.g. single-target `target_compile_options`)
		-- to `[compiler]` when workspace-level flags did not set them.
		local effWarnings         = globalFlags.warnings or resolveUniformTargetPolicy(rawTargets, function(b) return b.warnings end)
		local effWarningsAsErrors = globalFlags.warningsAsErrors or (resolveUniformTargetPolicy(rawTargets, function(b) return b.warningsAsErrors and true or nil end) == true)
		local effRtti             = globalFlags.rtti or resolveUniformTargetPolicy(rawTargets, function(b) return b.rtti end)
		local effExceptions       = globalFlags.exceptions or resolveUniformTargetPolicy(rawTargets, function(b) return b.exceptions end)
		local effStaticRuntime    = globalFlags.staticRuntime or resolveUniformTargetPolicy(rawTargets, function(b) return b.staticRuntime end)
		local effLto              = globalFlags.ltoInRelease or (resolveUniformTargetPolicy(rawTargets, function(b) return b.ltoInRelease and true or nil end) == true)
		local effSanitizers       = table.shallowcopy(globalFlags.sanitizers or {})
		if #effSanitizers == 0 and #rawTargets == 1 and rawTargets[1].bucket then
			for _, s in ipairs(rawTargets[1].bucket.sanitizers or {}) do
				appendUnique(effSanitizers, s)
			end
		end

		local step1Targets = {}
		local exportsInput = {}
		local depsInput    = {}
		local ovrInput     = {}
		local summaryStats = {
			targets       = #rawTargets,
			links         = 0,
			defines       = #globalFlags.defines,
			compilerFlags = #globalFlags.compilerFlags,
		}

		for _, rt in ipairs(rawTargets) do
			local tb = rt.bucket or createFlagBucket()

			-- Infer target language if not explicitly specified by -std= or target_compile_features
			local hasCpp = false
			if not globalFlags.pureCProject then
				for _, s in ipairs(rt.sources) do
					local ext = getExtExact(s)
					if ext and CPP_EXTS[ext] then
						hasCpp = true
						break
					end
				end
			end

			local chosenLang = tb.lang
			if not chosenLang then
				if hasCpp then
					chosenLang = globalFlags.cxxLang or globalFlags.lang or "c++20"
				else
					chosenLang = globalFlags.cLang or globalFlags.lang or "c17"
				end
			end
			if hasCpp and chosenLang:sub(1, 3) ~= "c++" and chosenLang:sub(1, 5) ~= "gnu++" then
				chosenLang = globalFlags.cxxLang or "c++20"
			end

			local mergedInc = table.shallowcopy(globalFlags.includes)
			for _, inc in ipairs(tb.includes) do
				appendUnique(mergedInc, inc)
			end
			-- If rootDir headers exist alongside rootDir sources and no include dir was explicit, add "."
			if #mergedInc == 0 then
				for _, s in ipairs(rt.sources) do
					if not s:find("/", 1, true) then
						table.insert(mergedInc, ".")
						break
					end
				end
			end

			local langMeta = p.init.steps.LANGUAGES[chosenLang] or { language = "C" }
			local kind     = p.init.steps.TARGET_TYPES[rt.type] or "ConsoleApp"

			table.insert(step1Targets, {
				name       = rt.name,
				rawType    = rt.type,
				kind       = kind,
				langKey    = chosenLang,
				language   = langMeta.language,
				cdialect   = langMeta.cdialect,
				cppdialect = langMeta.cppdialect,
				sources    = rt.sources,
				includes   = mergedInc,
			})

			-- Step 2: Public library exports & dependencies
			if (rt.publicInc and #rt.publicInc > 0) or (rt.publicDefines and #rt.publicDefines > 0) then
				exportsInput[rt.name] = {
					publicIncludes = rt.publicInc or {},
					publicDefines  = rt.publicDefines or {},
				}
			end

			local mergedLinks    = {}
			local mergedSysInc   = table.shallowcopy(globalFlags.systemIncludes)
			local mergedLibDirs  = table.shallowcopy(globalFlags.libDirs)
			local mergedWinLinks = {}
			local mergedLinLinks = {}
			local mergedMacLinks = {}

			for _, v in ipairs(globalFlags.links)        do if v ~= rt.name then appendUnique(mergedLinks, v) end end
			for _, v in ipairs(tb.links)                 do if v ~= rt.name then appendUnique(mergedLinks, v) end end
			for _, v in ipairs(tb.systemIncludes)        do appendUnique(mergedSysInc, v) end
			for _, v in ipairs(tb.libDirs)               do appendUnique(mergedLibDirs, v) end
			for _, v in ipairs(globalFlags.windowsLinks) do if v ~= rt.name then appendUnique(mergedWinLinks, v) end end
			for _, v in ipairs(tb.windowsLinks)          do if v ~= rt.name then appendUnique(mergedWinLinks, v) end end
			for _, v in ipairs(globalFlags.linuxLinks)   do if v ~= rt.name then appendUnique(mergedLinLinks, v) end end
			for _, v in ipairs(tb.linuxLinks)            do if v ~= rt.name then appendUnique(mergedLinLinks, v) end end
			for _, v in ipairs(globalFlags.macosLinks)   do if v ~= rt.name then appendUnique(mergedMacLinks, v) end end
			for _, v in ipairs(tb.macosLinks)            do if v ~= rt.name then appendUnique(mergedMacLinks, v) end end

			summaryStats.links = summaryStats.links + #mergedLinks + #mergedWinLinks + #mergedLinLinks + #mergedMacLinks

			depsInput[rt.name] = {
				links          = mergedLinks,
				systemIncludes = mergedSysInc,
				libDirs        = mergedLibDirs,
				windowsLinks   = mergedWinLinks,
				linuxLinks     = mergedLinLinks,
				macosLinks     = mergedMacLinks,
			}

			-- Step 3: Per-target defines, compiler/linker flags, PCH
			local mergedDefines = table.shallowcopy(globalFlags.defines)
			local mergedCFlags  = table.shallowcopy(globalFlags.compilerFlags)
			local mergedLdFlags = table.shallowcopy(globalFlags.linkerFlags)

			for _, v in ipairs(tb.defines)       do appendUnique(mergedDefines, v) end
			for _, v in ipairs(tb.compilerFlags) do appendUnique(mergedCFlags, v) end
			for _, v in ipairs(tb.linkerFlags)   do appendUnique(mergedLdFlags, v) end

			-- Preserve divergent per-target compiler policies when not promoted workspace-wide
			if tb.warnings and tb.warnings ~= effWarnings then
				if tb.warnings == "extra" then
					appendUnique(mergedCFlags, "-Wall")
					appendUnique(mergedCFlags, "-Wextra")
				elseif tb.warnings == "high" then
					appendUnique(mergedCFlags, "-Wall")
				elseif tb.warnings == "everything" then
					appendUnique(mergedCFlags, "-Weverything")
				elseif tb.warnings == "off" then
					appendUnique(mergedCFlags, "-w")
				end
			end
			if tb.warningsAsErrors and not effWarningsAsErrors then
				appendUnique(mergedCFlags, "-Werror")
			end
			if tb.rtti and tb.rtti ~= effRtti then
				appendUnique(mergedCFlags, tb.rtti == "Off" and "-fno-rtti" or "-frtti")
			end
			if tb.exceptions and tb.exceptions ~= effExceptions then
				appendUnique(mergedCFlags, tb.exceptions == "Off" and "-fno-exceptions" or "-fexceptions")
			end
			if tb.ltoInRelease and not effLto then
				appendUnique(mergedCFlags, "-flto")
				appendUnique(mergedLdFlags, "-flto")
			end
			if #tb.sanitizers > 0 and #effSanitizers == 0 then
				local rawSans = {}
				for _, s in ipairs(tb.sanitizers) do
					table.insert(rawSans, s == "UndefinedBehavior" and "undefined" or s:lower())
				end
				local sanFlag = "-fsanitize=" .. table.concat(rawSans, ",")
				appendUnique(mergedCFlags, sanFlag)
				appendUnique(mergedLdFlags, sanFlag)
			end

			summaryStats.defines       = math.max(summaryStats.defines, #mergedDefines)
			summaryStats.compilerFlags = math.max(summaryStats.compilerFlags, #mergedCFlags)

			ovrInput[rt.name] = {
				pchHeader      = rt.pchHeader,
				pchSource      = nil,
				defines        = mergedDefines,
				excludeSources = rt.excludeSources or {},
				compilerFlags  = mergedCFlags,
				linkerFlags    = mergedLdFlags,
			}
		end

		local platformsOut = {}
		if platformBuckets then
			for _, osKey in ipairs({ "windows", "linux", "macos" }) do
				local pb = platformBuckets[osKey]
				if pb and (#pb.defines > 0 or #pb.compilerFlags > 0 or #pb.linkerFlags > 0) then
					platformsOut[osKey] = {
						defines        = pb.defines,
						excludeSources = {},
						compilerFlags  = pb.compilerFlags,
						linkerFlags    = pb.linkerFlags,
					}
				end
			end
		end

		local step1 = {
			workspace = {
				name     = wksName,
				buildDir = "build",
				modes    = { "Debug", "Release" },
				archs    = { p.init.steps.ARCHS[normArch] or "x86_64" },
			},
			targets = step1Targets,
		}

		local step2 = {
			exports     = exportsInput,
			deps        = depsInput,
			subprojects = {},
		}

		local warningsRaw = effWarnings
		local warningsCanonical = warningsRaw and p.init.steps.WARNINGS[warningsRaw:lower()] or nil

		local step3 = {
			compiler = {
				warnings         = warningsCanonical,
				warningsKey      = warningsRaw or "",
				warningsAsErrors = effWarningsAsErrors == true,
				rtti             = effRtti,
				exceptions       = effExceptions,
				staticRuntime    = effStaticRuntime,
				ltoInRelease     = effLto == true,
				debugSanitizers  = effSanitizers,
			},
			platforms       = platformsOut,
			targetOverrides = ovrInput,
		}

		local step4 = {
			debug = {},
			hooks = {},
		}

		return {
			sourceLabel  = sourceLabel,
			rootDir      = rootDir,
			summaryStats = summaryStats,
			step1        = step1,
			step2        = step2,
			step3        = step3,
			step4        = step4,
		}
	end


-- =============================================================================
-- 4. MESON (`meson.build`), VISUAL STUDIO (`.vcxproj`/`.sln`) & `compile_commands.json` FALLBACKS
-- =============================================================================

	local MESON_DEP_LINKS = {
		["threads"]  = { linux = "pthread" },
		["dl"]       = { linux = "dl" },
		["m"]        = { linux = "m" },
		["zlib"]     = { all = "z" },
		["openssl"]  = { all = { "ssl", "crypto" } },
		["libssl"]   = { all = "ssl" },
		["libcrypto"]= { all = "crypto" },
		["libcurl"]  = { all = "curl" },
		["curl"]     = { all = "curl" },
		["sqlite3"]  = { all = "sqlite3" },
		["libpng"]   = { all = "png" },
		["libjpeg"]  = { all = "jpeg" },
		["sdl2"]     = { all = "SDL2" },
		["sdl3"]     = { all = "SDL3" },
		["glfw3"]    = { all = "glfw" },
		["vulkan"]   = { windows = "vulkan-1", linux = "vulkan", macos = "vulkan" },
		["gl"]       = { windows = "opengl32", linux = "GL", macos = "OpenGL.framework" },
		["opengl"]   = { windows = "opengl32", linux = "GL", macos = "OpenGL.framework" },
		["fmt"]      = { all = "fmt" },
		["spdlog"]   = { all = "spdlog" },
	}

	local function extractQuotedStrings(expr)
		local out = {}
		if not expr then return out end
		local i = 1
		local n = #expr
		while i <= n do
			local ch = expr:sub(i, i)
			if ch == "#" then
				while i <= n and expr:sub(i, i) ~= "\n" do i = i + 1 end
			elseif ch == "'" or ch == '"' then
				local q = ch
				if expr:sub(i, i + 2) == q .. q .. q then
					local closeIdx = expr:find(q .. q .. q, i + 3, true)
					if closeIdx then
						table.insert(out, expr:sub(i + 3, closeIdx - 1))
						i = closeIdx + 3
					else
						break
					end
				else
					i = i + 1
					local buf = {}
					while i <= n do
						local c = expr:sub(i, i)
						if c == "\\" and i < n then
							table.insert(buf, expr:sub(i + 1, i + 1))
							i = i + 2
						elseif c == q then
							i = i + 1
							break
						else
							table.insert(buf, c)
							i = i + 1
						end
					end
					table.insert(out, table.concat(buf))
				end
			else
				i = i + 1
			end
		end
		return out
	end

	local function stripMesonComments(text)
		local out = {}
		local i = 1
		local n = #text
		local quote = nil
		while i <= n do
			local ch = text:sub(i, i)
			if quote then
				table.insert(out, ch)
				if ch == "\\" and i < n then
					table.insert(out, text:sub(i + 1, i + 1))
					i = i + 2
				elseif ch == quote then
					quote = nil
					i = i + 1
				else
					i = i + 1
				end
			else
				if ch == "'" or ch == '"' then
					quote = ch
					table.insert(out, ch)
					i = i + 1
				elseif ch == "#" then
					while i <= n and text:sub(i, i) ~= "\n" do i = i + 1 end
				else
					table.insert(out, ch)
					i = i + 1
				end
			end
		end
		return table.concat(out)
	end

	local function splitTopLevelCommas(argStr)
		local parts = {}
		local cur = {}
		local depth = 0
		local quote = nil
		local i = 1
		local n = #argStr
		while i <= n do
			local ch = argStr:sub(i, i)
			if quote then
				table.insert(cur, ch)
				if ch == "\\" and i < n then
					table.insert(cur, argStr:sub(i + 1, i + 1))
					i = i + 2
				elseif ch == quote then
					quote = nil
					i = i + 1
				else
					i = i + 1
				end
			else
				if ch == "'" or ch == '"' then
					quote = ch
					table.insert(cur, ch)
				elseif ch == "(" or ch == "[" or ch == "{" then
					depth = depth + 1
					table.insert(cur, ch)
				elseif ch == ")" or ch == "]" or ch == "}" then
					if depth > 0 then depth = depth - 1 end
					table.insert(cur, ch)
				elseif ch == "," and depth == 0 then
					table.insert(parts, table.concat(cur):match("^%s*(.-)%s*$"))
					cur = {}
				else
					table.insert(cur, ch)
				end
				i = i + 1
			end
		end
		local tail = table.concat(cur):match("^%s*(.-)%s*$")
		if tail ~= "" then
			table.insert(parts, tail)
		end
		return parts
	end

	function buildscan.parseMeson(mesonPath, rootDir)
		rootDir = path.getabsolute(rootDir or path.getdirectory(mesonPath))
		local wksName = nil
		local globalFlags = createFlagBucket()
		local targets = {}
		local visitedMesonDirs = {}
		local varLists = {}    -- varName -> { items... }
		local incDirVars = {}  -- varName -> { relIncDirs... }
		local depVars = {}     -- varName -> depSpecName
		local targetVars = {}  -- varName -> targetName

		local function resolveMesonItems(expr, curDir, kind)
			local results = {}
			-- Check quoted strings inside expr
			for _, s in ipairs(extractQuotedStrings(expr)) do
				if kind == "path" then
					local rel = normalizeRelPath(rootDir, curDir, s)
					appendUnique(results, rel)
				else
					appendUnique(results, s)
				end
			end
			-- Also expand bare variable identifiers referenced in expr (outside quotes)
			local unquoted = expr:gsub("'[^']*'", " "):gsub('"[^"]*"', " ")
			for ident in unquoted:gmatch("[A-Za-z_][A-Za-z0-9_]*") do
				if kind == "inc" and incDirVars[ident] then
					for _, v in ipairs(incDirVars[ident]) do appendUnique(results, v) end
				elseif kind == "target" and targetVars[ident] then
					appendUnique(results, targetVars[ident])
				elseif kind == "dep" and depVars[ident] then
					appendUnique(results, depVars[ident])
				elseif varLists[ident] then
					for _, v in ipairs(varLists[ident]) do appendUnique(results, v) end
				end
			end
			return results
		end

		local function processMesonDir(dirAbs)
			dirAbs = path.getabsolute(dirAbs)
			if visitedMesonDirs[dirAbs] then return end
			visitedMesonDirs[dirAbs] = true

			local mFile = path.join(dirAbs, "meson.build")
			if not os.isfile(mFile) then return end
			local raw = io.readfile(mFile)
			if not raw then return end

			local clean = stripMesonComments(raw)
			local i = 1
			local n = #clean

			local function readBalancedParens(openPos)
				local depth = 1
				local pos = openPos + 1
				local quote = nil
				while pos <= n and depth > 0 do
					local c = clean:sub(pos, pos)
					if quote then
						if c == "\\" and pos < n then pos = pos + 2
						elseif c == quote then quote = nil; pos = pos + 1
						else pos = pos + 1 end
					else
						if c == "'" or c == '"' then quote = c
						elseif c == "(" then depth = depth + 1
						elseif c == ")" then depth = depth - 1; if depth == 0 then return clean:sub(openPos + 1, pos - 1), pos + 1 end
						end
						pos = pos + 1
					end
				end
				return clean:sub(openPos + 1), n + 1
			end

			local function readBalancedBrackets(openPos)
				local depth = 1
				local pos = openPos + 1
				local quote = nil
				while pos <= n and depth > 0 do
					local c = clean:sub(pos, pos)
					if quote then
						if c == "\\" and pos < n then pos = pos + 2
						elseif c == quote then quote = nil; pos = pos + 1
						else pos = pos + 1 end
					else
						if c == "'" or c == '"' then quote = c
						elseif c == "[" then depth = depth + 1
						elseif c == "]" then depth = depth - 1; if depth == 0 then return clean:sub(openPos + 1, pos - 1), pos + 1 end
						end
						pos = pos + 1
					end
				end
				return clean:sub(openPos + 1), n + 1
			end

			while i <= n do
				-- Skip whitespace
				local _, wsEnd = clean:find("^%s+", i)
				if wsEnd then i = wsEnd + 1 end
				if i > n then break end

				-- Match `<lhs> (+=|=) <call_or_array>` OR `<call>(...)`
				local assignVar, assignOp, afterAssign = clean:match("^([A-Za-z_][A-Za-z0-9_]*)%s*(%+?=)%s*()", i)
				local callStart = afterAssign or i
				local fnName, openParenPos = clean:match("^([A-Za-z_][A-Za-z0-9_]*)%s*()%(", callStart)

				if assignVar and not fnName and clean:sub(callStart, callStart) == "[" then
					local arrBody, nextPos = readBalancedBrackets(callStart)
					local items = resolveMesonItems(arrBody, dirAbs, "path")
					if assignOp == "+=" and varLists[assignVar] then
						for _, it in ipairs(items) do appendUnique(varLists[assignVar], it) end
					else
						varLists[assignVar] = items
					end
					i = nextPos
				elseif fnName and openParenPos then
					local argBody, nextPos = readBalancedParens(openParenPos)
					local lowFn = fnName:lower()
					local topArgs = splitTopLevelCommas(argBody)
					local posArgs = {}
					local kwArgs = {}
					for _, a in ipairs(topArgs) do
						local k, v = a:match("^([A-Za-z_][A-Za-z0-9_]*)%s*:%s*(.+)$")
						if k then
							kwArgs[k:lower()] = v
						else
							table.insert(posArgs, a)
						end
					end

					if lowFn == "project" and #posArgs >= 1 then
						local strs = extractQuotedStrings(posArgs[1])
						if strs[1] and not wksName then
							wksName = strs[1]
						end
						if kwArgs.default_options then
							for _, opt in ipairs(extractQuotedStrings(kwArgs.default_options)) do
								local okKey, okVal = opt:match("^([A-Za-z0-9_]+)%s*=%s*(.+)$")
								if okKey and okVal then
									if okKey == "c_std" and STD_FLAG_MAP[okVal:lower()] then
										globalFlags.cLang = STD_FLAG_MAP[okVal:lower()]
									elseif okKey == "cpp_std" and STD_FLAG_MAP[okVal:lower()] then
										globalFlags.cxxLang = STD_FLAG_MAP[okVal:lower()]
									elseif okKey == "warning_level" then
										if okVal == "0" then globalFlags.warnings = "off"
										elseif okVal == "1" then globalFlags.warnings = "default"
										elseif okVal == "2" then globalFlags.warnings = "high"
										elseif okVal == "3" or okVal == "everything" then globalFlags.warnings = "extra" end
									elseif okKey == "werror" and okVal == "true" then
										globalFlags.warningsAsErrors = true
									elseif okKey == "b_lto" and okVal == "true" then
										globalFlags.ltoInRelease = true
									elseif okKey == "b_sanitize" and okVal ~= "none" then
										for sItem in okVal:gmatch("[^,]+") do
											local mapped = p.init.steps.SANITIZERS[sItem:lower()]
											if mapped then appendUnique(globalFlags.sanitizers, mapped) end
										end
									end
								end
							end
						end
					elseif lowFn == "files" and assignVar then
						local items = resolveMesonItems(argBody, dirAbs, "path")
						if assignOp == "+=" and varLists[assignVar] then
							for _, it in ipairs(items) do appendUnique(varLists[assignVar], it) end
						else
							varLists[assignVar] = items
						end
					elseif lowFn == "include_directories" and assignVar then
						local incs = {}
						for _, s in ipairs(extractQuotedStrings(argBody)) do
							local rel = normalizeRelPath(rootDir, dirAbs, s)
							appendUnique(incs, rel)
						end
						if #incs == 0 then
							appendUnique(incs, normalizeRelPath(rootDir, dirAbs, "."))
						end
						incDirVars[assignVar] = incs
					elseif lowFn == "dependency" or lowFn == "find_library" then
						if assignVar and #posArgs >= 1 then
							local dNames = extractQuotedStrings(posArgs[1])
							if dNames[1] then
								depVars[assignVar] = dNames[1]
							end
						end
					elseif lowFn == "add_project_arguments" or lowFn == "add_global_arguments" then
						parseFlagsIntoBucket(extractQuotedStrings(argBody), rootDir, dirAbs, globalFlags, "compile")
					elseif lowFn == "add_project_link_arguments" or lowFn == "add_global_link_arguments" then
						parseFlagsIntoBucket(extractQuotedStrings(argBody), rootDir, dirAbs, globalFlags, "link")
					elseif lowFn == "subdir" and #posArgs >= 1 then
						local sdNames = extractQuotedStrings(posArgs[1])
						local sd = sdNames[1]
						if sd and not SKIPPED_MAKE_SUBDIRS[path.getname(sd):lower()] then
							local subAbs = path.join(dirAbs, sd)
							if os.isdir(subAbs) then
								processMesonDir(subAbs)
							end
						end
					elseif (lowFn == "executable" or lowFn == "library" or lowFn == "static_library"
						or lowFn == "shared_library" or lowFn == "both_libraries") and #posArgs >= 1 then
						local tNames = extractQuotedStrings(posArgs[1])
						local tname = tNames[1]
						if tname and tname ~= "" then
							local ttype = "exe"
							if lowFn == "static_library" or lowFn == "library" or lowFn == "both_libraries" then
								ttype = "static_lib"
							elseif lowFn == "shared_library" then
								ttype = "shared_lib"
							elseif kwArgs.win_subsystem and kwArgs.win_subsystem:lower():find("windows", 1, true) then
								ttype = "gui"
							end

							local srcs = {}
							for pIdx = 2, #posArgs do
								for _, it in ipairs(resolveMesonItems(posArgs[pIdx], dirAbs, "path")) do
									local ext = getExtExact(it)
									if (ext and KNOWN_SOURCE_EXTS[ext]) or it:find("*", 1, true) then
										appendUnique(srcs, it)
									end
								end
							end
							if kwArgs.sources then
								for _, it in ipairs(resolveMesonItems(kwArgs.sources, dirAbs, "path")) do
									appendUnique(srcs, it)
								end
							end

							local tb = createFlagBucket()
							if kwArgs.include_directories then
								for _, inc in ipairs(resolveMesonItems(kwArgs.include_directories, dirAbs, "inc")) do
									appendUnique(tb.includes, inc)
								end
							end
							for _, argKey in ipairs({ "c_args", "cpp_args" }) do
								if kwArgs[argKey] then
									parseFlagsIntoBucket(extractQuotedStrings(kwArgs[argKey]), rootDir, dirAbs, tb, "compile")
								end
							end
							if kwArgs.link_args then
								parseFlagsIntoBucket(extractQuotedStrings(kwArgs.link_args), rootDir, dirAbs, tb, "link")
							end
							if kwArgs.link_with then
								for _, lw in ipairs(resolveMesonItems(kwArgs.link_with, dirAbs, "target")) do
									appendUnique(tb.links, lw)
								end
							end
							if kwArgs.dependencies then
								local depNames = resolveMesonItems(kwArgs.dependencies, dirAbs, "dep")
								for _, inlineDep in ipairs(extractQuotedStrings(kwArgs.dependencies)) do
									appendUnique(depNames, inlineDep)
								end
								for _, dn in ipairs(depNames) do
									local spec = MESON_DEP_LINKS[dn:lower()]
									if spec then
										if type(spec.all) == "table" then
											for _, l in ipairs(spec.all) do appendUnique(tb.links, l) end
										elseif spec.all then
											appendUnique(tb.links, spec.all)
										end
										if spec.linux   then appendUnique(tb.linuxLinks, spec.linux) end
										if spec.windows then appendUnique(tb.windowsLinks, spec.windows) end
										if spec.macos   then appendUnique(tb.macosLinks, spec.macos) end
									else
										appendUnique(tb.links, dn:gsub("^lib", ""))
									end
								end
							end

							if assignVar then
								targetVars[assignVar] = tname
							end
							if #srcs > 0 then
								table.insert(targets, {
									name      = tname,
									type      = ttype,
									sources   = srcs,
									bucket    = tb,
									publicInc = (ttype ~= "exe" and ttype ~= "gui") and table.shallowcopy(tb.includes) or {},
								})
							end
						end
					end
					i = nextPos
				else
					local _, nextLine = clean:find("[^\n]*\n?", i)
					i = (nextLine and nextLine >= i) and (nextLine + 1) or (i + 1)
				end
			end
		end

		processMesonDir(path.getdirectory(path.getabsolute(mesonPath)))
		if #targets == 0 then
			return nil
		end
		wksName = (wksName or targets[1].name or path.getname(rootDir)):gsub("%s+", "_")
		return buildscan._assembleImportedState("Meson (meson.build)", rootDir, wksName, globalFlags, targets)
	end


	local IGNORED_VCXPROJ_DEFINES = {
		["WIN32"] = true, ["_WIN32"] = true, ["WIN64"] = true, ["_WIN64"] = true,
		["_DEBUG"] = true, ["DEBUG"] = true, ["NDEBUG"] = true,
		["_CONSOLE"] = true, ["_WINDOWS"] = true, ["_LIB"] = true, ["_USRDLL"] = true,
		["UNICODE"] = true, ["_UNICODE"] = true,
	}

	local DEFAULT_WIN32_IMPORT_LIBS = {
		["kernel32"] = true, ["user32"] = true, ["gdi32"] = true, ["winspool"] = true,
		["comdlg32"] = true, ["advapi32"] = true, ["shell32"] = true, ["ole32"] = true,
		["oleaut32"] = true, ["uuid"] = true, ["odbc32"] = true, ["odbccp32"] = true,
	}

	function buildscan.parseVisualStudio(rootDir)
		rootDir = path.getabsolute(rootDir or os.getcwd())
		local slnFiles = os.matchfiles(path.join(rootDir, "*.sln"))
		local vcxFiles = {}
		local wksName = nil

		if slnFiles and #slnFiles > 0 then
			table.sort(slnFiles)
			wksName = path.getbasename(slnFiles[1])
			local slnDir = path.getdirectory(slnFiles[1])
			local slnText = io.readfile(slnFiles[1]) or ""
			-- Skip Premake-generated solutions
			if slnText:sub(1, 512):find("Generated by Premake", 1, true) then
				slnFiles = {}
			else
				for relProj in slnText:gmatch('Project%b()%s*=%s*"[^"]*"%s*,%s*"([^"]+%.vcxproj)"') do
					local normProj = relProj:gsub("\\", "/")
					local absProj = path.getabsolute(path.join(slnDir, normProj))
					if os.isfile(absProj) then
						appendUnique(vcxFiles, absProj)
					end
				end
			end
		end

		if #vcxFiles == 0 then
			for _, f in ipairs(os.matchfiles(path.join(rootDir, "*.vcxproj")) or {}) do
				appendUnique(vcxFiles, f)
			end
			for _, f in ipairs(os.matchfiles(path.join(rootDir, "*/*.vcxproj")) or {}) do
				local parentName = path.getname(path.getdirectory(f)):lower()
				if parentName ~= "build" and not SKIPPED_MAKE_SUBDIRS[parentName] then
					appendUnique(vcxFiles, f)
				end
			end
			table.sort(vcxFiles)
		end

		if #vcxFiles == 0 then
			return nil
		end

		local targets = {}
		local projFileToName = {}
		local pendingRefs = {} -- targetName -> { absRefVcxproj... }

		for _, vcxAbs in ipairs(vcxFiles) do
			local xml = io.readfile(vcxAbs) or ""
			if not xml:sub(1, 512):find("Generated by Premake", 1, true) then
				local vcxDir = path.getdirectory(vcxAbs)
				local tname = xml:match("<ProjectName>([^<]+)</ProjectName>") or path.getbasename(vcxAbs)
				tname = tname:match("^%s*(.-)%s*$")
				projFileToName[path.getabsolute(vcxAbs)] = tname

				local cfgType = xml:match("<ConfigurationType>([^<]+)</ConfigurationType>") or "Application"
				local subSys  = xml:match("<SubSystem>([^<]+)</SubSystem>") or ""
				local ttype = "exe"
				if cfgType == "StaticLibrary" then
					ttype = "static_lib"
				elseif cfgType == "DynamicLibrary" then
					ttype = "shared_lib"
				elseif subSys:lower() == "windows" then
					ttype = "gui"
				end

				local tb = createFlagBucket()
				local cppStd = xml:match("<LanguageStandard>([^<]+)</LanguageStandard>")
				local cStd   = xml:match("<LanguageStandard_C>([^<]+)</LanguageStandard_C>")
				if cppStd then
					local ver = cppStd:lower():match("^stdcpp(.+)$")
					if ver and STD_FLAG_MAP["c++" .. ver] then tb.lang = STD_FLAG_MAP["c++" .. ver] end
				elseif cStd then
					local ver = cStd:lower():match("^stdc(%d+)$")
					if ver and STD_FLAG_MAP["c" .. ver] then tb.lang = STD_FLAG_MAP["c" .. ver] end
				end

				local srcs = {}
				for itemTag in xml:gmatch("<ClCompile%s+Include=\"([^\"]+)\"") do
					local cleanRel = itemTag:gsub("\\", "/")
					local rel = normalizeRelPath(rootDir, vcxDir, cleanRel)
					if rel and os.isfile(path.join(rootDir, rel)) then
						appendUnique(srcs, rel)
					end
				end
				for itemTag in xml:gmatch("<ClInclude%s+Include=\"([^\"]+)\"") do
					local cleanRel = itemTag:gsub("\\", "/")
					local rel = normalizeRelPath(rootDir, vcxDir, cleanRel)
					if rel and os.isfile(path.join(rootDir, rel)) then
						appendUnique(srcs, rel)
					end
				end

				local function cleanMsbuildPath(pStr)
					pStr = pStr:gsub("%$%(ProjectDir%)", vcxDir .. "/")
						:gsub("%$%(SolutionDir%)", rootDir .. "/")
						:gsub("\\", "/")
					if pStr:find("%%%(", 1) or pStr:find("%$%(", 1) then
						return nil
					end
					return normalizeRelPath(rootDir, vcxDir, pStr)
				end

				for incBlock in xml:gmatch("<AdditionalIncludeDirectories>([^<]+)</AdditionalIncludeDirectories>") do
					for part in incBlock:gmatch("[^;]+") do
						local relInc = cleanMsbuildPath(part:match("^%s*(.-)%s*$"))
						appendUnique(tb.includes, relInc)
					end
				end

				for defBlock in xml:gmatch("<PreprocessorDefinitions>([^<]+)</PreprocessorDefinitions>") do
					for part in defBlock:gmatch("[^;]+") do
						local d = part:match("^%s*(.-)%s*$")
						if d ~= "" and not d:find("%%%(", 1) and not d:find("%$%(", 1) and not IGNORED_VCXPROJ_DEFINES[d] then
							appendUnique(tb.defines, d)
						end
					end
				end

				for depBlock in xml:gmatch("<AdditionalDependencies>([^<]+)</AdditionalDependencies>") do
					for part in depBlock:gmatch("[^;]+") do
						local lib = part:match("^%s*(.-)%s*$")
						if lib ~= "" and not lib:find("%%%(", 1) and not lib:find("%$%(", 1) then
							local stem = path.getname(lib):gsub("%.[lL][iI][bB]$", "")
							if stem ~= "" and not DEFAULT_WIN32_IMPORT_LIBS[stem:lower()] then
								appendUnique(tb.windowsLinks, stem)
							end
						end
					end
				end

				for refProj in xml:gmatch("<ProjectReference%s+Include=\"([^\"]+)\"") do
					local absRef = path.getabsolute(path.join(vcxDir, refProj:gsub("\\", "/")))
					pendingRefs[tname] = pendingRefs[tname] or {}
					appendUnique(pendingRefs[tname], absRef)
				end

				if #srcs > 0 then
					table.insert(targets, {
						name    = tname,
						type    = ttype,
						sources = srcs,
						bucket  = tb,
					})
				end
			end
		end

		if #targets == 0 then
			return nil
		end

		for _, t in ipairs(targets) do
			for _, refAbs in ipairs(pendingRefs[t.name] or {}) do
				local sibName = projFileToName[refAbs]
				if sibName and sibName ~= t.name then
					appendUnique(t.bucket.links, sibName)
				end
			end
		end

		wksName = wksName or targets[1].name or path.getname(rootDir)
		return buildscan._assembleImportedState("Visual Studio (.vcxproj)", rootDir, wksName, createFlagBucket(), targets)
	end


	function buildscan.parseCompileCommands(ccPath, rootDir)
		rootDir = path.getabsolute(rootDir or path.getdirectory(ccPath))
		local content = io.readfile(ccPath)
		if not content or content == "" then
			return nil
		end

		local sources = {}
		local globalFlags = createFlagBucket()

		-- Extract each `{ ... }` object inside compile_commands.json
		for entryObj in content:gmatch("%b{}") do
			local dirStr = entryObj:match('"directory"%s*:%s*"([^"]*)"')
			local fileStr = entryObj:match('"file"%s*:%s*"([^"]*)"')
			if fileStr and fileStr ~= "" then
				dirStr = (dirStr and dirStr ~= "") and dirStr:gsub('\\"', '"'):gsub("\\\\", "\\") or rootDir
				fileStr = fileStr:gsub('\\"', '"'):gsub("\\\\", "\\")
				local absFile = path.isabsolute(fileStr) and path.normalize(fileStr) or path.getabsolute(path.join(dirStr, fileStr))
				local relFile = path.getrelative(rootDir, absFile)

				if relFile and not relFile:sub(1, 2):find("%.%.", 1, true)
					and not relFile:find("CMakeFiles/", 1, true)
					and os.isfile(absFile) then
					appendUnique(sources, relFile)

					local cmdStr = entryObj:match('"command"%s*:%s*"(.-)"%s*[,}]')
					local tokens = nil
					if cmdStr then
						cmdStr = cmdStr:gsub('\\"', '"'):gsub("\\\\", "\\")
						tokens = buildscan.tokenizeShellWords(cmdStr)
						if #tokens > 1 then
							tokens = sliceArray(tokens, 2, #tokens) -- drop compiler executable argv[0]
						end
					else
						local argsBlock = entryObj:match('"arguments"%s*:%s*(%b[])')
						if argsBlock then
							local rawArgs = extractQuotedStrings(argsBlock)
							if #rawArgs > 1 then
								tokens = sliceArray(rawArgs, 2, #rawArgs)
							end
						end
					end

					if tokens then
						parseFlagsIntoBucket(tokens, rootDir, dirStr, globalFlags, "compile")
					end
				end
			end
		end

		if #sources == 0 then
			return nil
		end

		-- Determine whether any compiled source defines main / WinMain
		local ttype = "static_lib"
		if p.init.scanner and p.init.scanner.classifyFileEntryPoint then
			for _, relSrc in ipairs(sources) do
				local ek = p.init.scanner.classifyFileEntryPoint(path.join(rootDir, relSrc))
				if ek == "exe" then
					ttype = "exe"
					break
				elseif ek == "gui" then
					ttype = "gui"
				end
			end
		else
			ttype = "exe"
		end

		local wksName = path.getname(rootDir):gsub("[^A-Za-z0-9_%-]", "_")
		if wksName == "" then wksName = "app" end

		local targets = {
			{
				name    = wksName,
				type    = ttype,
				sources = sources,
				bucket  = createFlagBucket(),
			}
		}

		return buildscan._assembleImportedState("compile_commands.json", rootDir, wksName, globalFlags, targets)
	end


---
-- Detect and parse an existing build configuration in `rootDir` (if present),
-- cascading through rich fallbacks so existing project metadata is never missed.
---
	function buildscan.detect(rootDir)
		rootDir = path.getabsolute(rootDir or os.getcwd())

		-- 1) Configured Autotools Makefile (contains exact ./configure host DEFS, LIBS, LIBOBJS)
		for _, mkName in ipairs({ "GNUmakefile", "Makefile", "makefile" }) do
			local mkPath = path.join(rootDir, mkName)
			if os.isfile(mkPath) then
				local head = (io.readfile(mkPath) or ""):sub(1, 512)
				if head:find("Generated from Makefile.in by configure", 1, true) then
					local res = buildscan.parseMakefile(mkPath, rootDir)
					if res then return res end
				end
			end
		end

		-- 2) CMakeLists.txt
		local cmakePath = path.join(rootDir, "CMakeLists.txt")
		if os.isfile(cmakePath) then
			local res = buildscan.parseCMake(cmakePath, rootDir)
			if res then return res end
		end

		-- 3) Handwritten GNUmakefile / Makefile / makefile
		for _, mkName in ipairs({ "GNUmakefile", "Makefile", "makefile" }) do
			local mkPath = path.join(rootDir, mkName)
			if os.isfile(mkPath) then
				local res = buildscan.parseMakefile(mkPath, rootDir)
				if res then return res end
			end
		end

		-- 4) Unconfigured Automake Makefile.am
		local amPath = path.join(rootDir, "Makefile.am")
		if os.isfile(amPath) then
			local res = buildscan.parseMakefile(amPath, rootDir)
			if res then return res end
		end

		-- 5) Unconfigured Autoconf Makefile.in
		local mkInPath = path.join(rootDir, "Makefile.in")
		if os.isfile(mkInPath) then
			local res = buildscan.parseMakefile(mkInPath, rootDir)
			if res then return res end
		end

		-- 6) Meson (meson.build)
		local mesonPath = path.join(rootDir, "meson.build")
		if os.isfile(mesonPath) then
			local res = buildscan.parseMeson(mesonPath, rootDir)
			if res then return res end
		end

		-- 7) Visual Studio (.sln / .vcxproj)
		local vsRes = buildscan.parseVisualStudio(rootDir)
		if vsRes then return vsRes end

		-- 8) Compilation database (compile_commands.json in root or standard build dirs)
		for _, ccRel in ipairs({
			"compile_commands.json",
			"build/compile_commands.json",
			"out/compile_commands.json",
			"cmake-build-debug/compile_commands.json",
			"cmake-build-release/compile_commands.json",
		}) do
			local ccAbs = path.join(rootDir, ccRel)
			if os.isfile(ccAbs) then
				local res = buildscan.parseCompileCommands(ccAbs, rootDir)
				if res then return res end
			end
		end

		-- 9) Immediate primary subdirectory build files (e.g. `src/CMakeLists.txt` or `src/Makefile`)
		for _, subDir in ipairs({ "src", "source", "app", "code" }) do
			local subAbs = path.join(rootDir, subDir)
			if os.isdir(subAbs) then
				local subCmake = path.join(subAbs, "CMakeLists.txt")
				if os.isfile(subCmake) then
					local res = buildscan.parseCMake(subCmake, rootDir)
					if res then return res end
				end
				local subMeson = path.join(subAbs, "meson.build")
				if os.isfile(subMeson) then
					local res = buildscan.parseMeson(subMeson, rootDir)
					if res then return res end
				end
				for _, mkName in ipairs({ "GNUmakefile", "Makefile", "makefile", "Makefile.am" }) do
					local subMk = path.join(subAbs, mkName)
					if os.isfile(subMk) then
						local res = buildscan.parseMakefile(subMk, rootDir)
						if res then return res end
					end
				end
			end
		end

		return nil
	end
