--
-- actions/init/init_edit.lua
-- Interactive human-readable configuration editor (`cmake-bns edit`) that
-- loads an existing `cmake-bns.toml` (or initializes a new one), guides the
-- user through updating fields via plain-English menus/prompts, and writes
-- back a validated `cmake-bns.toml`.
--

	local p = premake
	p.init = p.init or {}
	p.init.edit = {}
	local edit = p.init.edit
	local steps = p.init.steps


	local function trim(s)
		if type(s) ~= "string" then
			return ""
		end
		return (s:match("^%s*(.-)%s*$"))
	end


	local function copyList(list)
		local out = {}
		for _, v in ipairs(list or {}) do
			if type(v) == "string" and v ~= "" then
				table.insert(out, v)
			end
		end
		return out
	end


	local function appendUnique(list, item)
		for _, v in ipairs(list) do
			if v == item then
				return
			end
		end
		table.insert(list, item)
	end


	local function removeValue(list, item)
		for i = #list, 1, -1 do
			if list[i] == item then
				table.remove(list, i)
			end
		end
	end


---
-- Split a user-typed list string while respecting single/double quotes.
-- @param raw        Raw input line
-- @param commaOnly  If true, split only on commas/semicolons (preserving spaces inside commands)
---
	function edit.splitInputItems(raw, commaOnly)
		local items = {}
		local buf = {}
		local quoteChar = nil
		local i = 1
		local len = #raw

		local function flush()
			local token = trim(table.concat(buf))
			buf = {}
			if token ~= "" then
				table.insert(items, token)
			end
		end

		while i <= len do
			local ch = raw:sub(i, i)
			if quoteChar then
				if ch == "\\" and i < len then
					table.insert(buf, raw:sub(i, i + 1))
					i = i + 2
				elseif ch == quoteChar then
					quoteChar = nil
					i = i + 1
				else
					table.insert(buf, ch)
					i = i + 1
				end
			else
				if ch == '"' or ch == "'" then
					quoteChar = ch
					i = i + 1
				elseif ch == "," or ch == ";" then
					flush()
					i = i + 1
				elseif (not commaOnly) and ch:match("%s") then
					flush()
					i = i + 1
				else
					table.insert(buf, ch)
					i = i + 1
				end
			end
		end
		flush()
		return items
	end


---
-- Apply user list input onto an existing array:
--   * "" (Enter)          -> keep current list
--   * "clear" / "none"    -> empty list {}
--   * "+item" / "-item"   -> incremental add/remove (for flag fields where values start with '-', use "+flag" / "~flag")
--   * plain list          -> replace list
---
	function edit.applyListInput(current, raw, opts)
		opts = opts or {}
		local currentCopy = copyList(current)
		if raw == nil then
			return currentCopy, false
		end
		local cleaned = trim(raw)
		if cleaned == "" then
			return currentCopy, false
		end
		local low = cleaned:lower()
		if low == "clear" or low == "none" or (not opts.allowLeadingDash and cleaned == "-") then
			return {}, true
		end

		local tokens = edit.splitInputItems(cleaned, opts.commaOnly)
		if #tokens == 0 then
			return currentCopy, false
		end

		local removePrefix = opts.allowLeadingDash and "~" or "-"
		local isDelta = true
		for _, tok in ipairs(tokens) do
			local first = tok:sub(1, 1)
			if first ~= "+" and first ~= removePrefix then
				isDelta = false
				break
			end
		end

		if isDelta then
			for _, tok in ipairs(tokens) do
				local op = tok:sub(1, 1)
				local val = trim(tok:sub(2))
				if val ~= "" then
					if op == "+" then
						appendUnique(currentCopy, val)
					elseif op == removePrefix then
						removeValue(currentCopy, val)
					end
				end
			end
			return currentCopy, true
		end

		local replaced = {}
		for _, tok in ipairs(tokens) do
			appendUnique(replaced, tok)
		end
		return replaced, true
	end


	local function newEmptyTarget(name)
		return {
			name              = name or "",
			type              = "exe",
			lang              = "c++20",
			sources           = {},
			includes          = {},
			public_includes   = {},
			public_defines    = {},
			links             = {},
			system_includes   = {},
			lib_dirs          = {},
			windows_links     = {},
			linux_links       = {},
			macos_links       = {},
			defines           = {},
			exclude_sources   = {},
			compiler_flags    = {},
			linker_flags      = {},
			pch_header        = "",
			pch_source        = "",
			debug_working_dir = "",
			debug_command     = "",
			debug_args        = {},
			debug_env         = {},
			pre_build         = {},
			pre_link          = {},
			post_build        = {},
		}
	end


	local function newEmptyModel()
		return {
			workspace = {
				name        = "",
				build_dir   = "build",
				modes       = { "debug", "release" },
				archs       = { "x86_64" },
				subprojects = {},
			},
			targets = {},
			compiler = {
				warnings           = "",
				warnings_as_errors = false,
				rtti               = "",
				exceptions         = "",
				static_runtime     = "",
				lto_in_release     = false,
				debug_sanitizers   = {},
			},
			platforms = {
				windows = { defines = {}, exclude_sources = {}, compiler_flags = {}, linker_flags = {} },
				linux   = { defines = {}, exclude_sources = {}, compiler_flags = {}, linker_flags = {} },
				macos   = { defines = {}, exclude_sources = {}, compiler_flags = {}, linker_flags = {} },
			},
		}
	end


---
-- Convert a parsed TOML table (even if partially blank from `--blank`) into
-- a normalized mutable model suitable for interactive editing.
---
	function edit.tomlToModel(data)
		local doc = newEmptyModel()
		if type(data) ~= "table" then
			return doc
		end

		local wks = type(data.workspace) == "table" and data.workspace or {}
		doc.workspace.name      = trim(wks.name or "")
		doc.workspace.build_dir = trim(wks.build_dir or "") ~= "" and trim(wks.build_dir) or "build"
		doc.workspace.modes     = (#copyList(wks.modes) > 0) and copyList(wks.modes) or { "debug", "release" }
		doc.workspace.archs     = (#copyList(wks.archs) > 0) and copyList(wks.archs) or { "x86_64" }

		local subs = copyList(wks.subprojects)
		if type(data.external) == "table" then
			for _, s in ipairs(copyList(data.external.subprojects)) do
				appendUnique(subs, s)
			end
		end
		doc.workspace.subprojects = subs

		local exportsMap = type(data.exports) == "table" and data.exports or {}
		local depsMap    = type(data.deps) == "table" and data.deps or {}
		local ovrMap     = type(data.target_overrides) == "table" and data.target_overrides or {}
		local dbgMap     = type(data.debug) == "table" and data.debug or {}
		local hooksMap   = type(data.hooks) == "table" and data.hooks or {}

		for _, rt in ipairs(type(data.targets) == "table" and data.targets or {}) do
			if type(rt) == "table" then
				local tname = trim(rt.name or "")
				local t = newEmptyTarget(tname)
				t.type     = trim(rt.type or ""):lower()
				t.lang     = trim(rt.lang or ""):lower()
				t.sources  = copyList(rt.sources)
				t.includes = copyList(rt.includes)

				local exp = (tname ~= "" and type(exportsMap[tname]) == "table") and exportsMap[tname] or {}
				local dep = (tname ~= "" and type(depsMap[tname]) == "table") and depsMap[tname] or {}
				local ovr = (tname ~= "" and type(ovrMap[tname]) == "table") and ovrMap[tname] or {}
				local dbg = (tname ~= "" and type(dbgMap[tname]) == "table") and dbgMap[tname] or {}
				local hks = (tname ~= "" and type(hooksMap[tname]) == "table") and hooksMap[tname] or {}

				t.public_includes   = #copyList(rt.public_includes) > 0 and copyList(rt.public_includes) or copyList(exp.public_includes)
				t.public_defines    = #copyList(rt.public_defines)  > 0 and copyList(rt.public_defines)  or copyList(exp.public_defines)
				t.links             = #copyList(rt.links)           > 0 and copyList(rt.links)           or copyList(dep.links)
				t.system_includes   = #copyList(rt.system_includes) > 0 and copyList(rt.system_includes) or copyList(dep.system_includes)
				t.lib_dirs          = #copyList(rt.lib_dirs)        > 0 and copyList(rt.lib_dirs)        or copyList(dep.lib_dirs)
				t.windows_links     = #copyList(rt.windows_links)   > 0 and copyList(rt.windows_links)   or copyList(dep.windows_links)
				t.linux_links       = #copyList(rt.linux_links)     > 0 and copyList(rt.linux_links)     or copyList(dep.linux_links)
				t.macos_links       = #copyList(rt.macos_links)     > 0 and copyList(rt.macos_links)     or copyList(dep.macos_links)

				t.defines           = #copyList(rt.defines)         > 0 and copyList(rt.defines)         or copyList(ovr.defines)
				t.exclude_sources   = #copyList(rt.exclude_sources) > 0 and copyList(rt.exclude_sources) or copyList(ovr.exclude_sources)
				t.compiler_flags    = #copyList(rt.compiler_flags)  > 0 and copyList(rt.compiler_flags)  or copyList(ovr.compiler_flags)
				t.linker_flags      = #copyList(rt.linker_flags)    > 0 and copyList(rt.linker_flags)    or copyList(ovr.linker_flags)
				t.pch_header        = trim(rt.pch_header or ovr.pch_header or "")
				t.pch_source        = trim(rt.pch_source or ovr.pch_source or "")

				t.debug_working_dir = trim(rt.debug_working_dir or dbg.working_dir or "")
				t.debug_command     = trim(rt.debug_command     or dbg.command     or "")
				t.debug_args        = #copyList(rt.debug_args) > 0 and copyList(rt.debug_args) or copyList(dbg.args)
				t.debug_env         = #copyList(rt.debug_env)  > 0 and copyList(rt.debug_env)  or copyList(dbg.env)

				t.pre_build         = #copyList(rt.pre_build)  > 0 and copyList(rt.pre_build)  or copyList(hks.pre_build)
				t.pre_link          = #copyList(rt.pre_link)   > 0 and copyList(rt.pre_link)   or copyList(hks.pre_link)
				t.post_build        = #copyList(rt.post_build) > 0 and copyList(rt.post_build) or copyList(hks.post_build)

				table.insert(doc.targets, t)
			end
		end

		local comp = type(data.compiler) == "table" and data.compiler or {}
		doc.compiler.warnings           = trim(comp.warnings or ""):lower()
		doc.compiler.warnings_as_errors = (comp.warnings_as_errors == true)
		doc.compiler.rtti               = type(comp.rtti) == "boolean" and (comp.rtti and "on" or "off") or trim(tostring(comp.rtti or "")):lower()
		doc.compiler.exceptions         = type(comp.exceptions) == "boolean" and (comp.exceptions and "on" or "off") or trim(tostring(comp.exceptions or "")):lower()
		doc.compiler.static_runtime     = type(comp.static_runtime) == "boolean" and (comp.static_runtime and "on" or "off") or trim(tostring(comp.static_runtime or "")):lower()
		doc.compiler.lto_in_release     = (comp.lto_in_release == true)
		doc.compiler.debug_sanitizers   = copyList(comp.debug_sanitizers)

		local plat = type(data.platform) == "table" and data.platform or {}
		for _, osKey in ipairs({ "windows", "linux", "macos" }) do
			local srcPlat = type(plat[osKey]) == "table" and plat[osKey] or {}
			doc.platforms[osKey] = {
				defines         = copyList(srcPlat.defines),
				exclude_sources = copyList(srcPlat.exclude_sources),
				compiler_flags  = copyList(srcPlat.compiler_flags),
				linker_flags    = copyList(srcPlat.linker_flags),
			}
		end

		return doc
	end


---
-- Convert a mutable edit model into a raw unified TOML table and validate it
-- through `steps.validateUnifiedToml`.
---
	function edit.modelToState(doc)
		local rawData = {
			workspace = {
				name        = doc.workspace.name,
				build_dir   = doc.workspace.build_dir,
				modes       = copyList(doc.workspace.modes),
				archs       = copyList(doc.workspace.archs),
				subprojects = copyList(doc.workspace.subprojects),
			},
			targets  = {},
			compiler = {
				warnings           = doc.compiler.warnings,
				warnings_as_errors = doc.compiler.warnings_as_errors == true,
				rtti               = doc.compiler.rtti,
				exceptions         = doc.compiler.exceptions,
				static_runtime     = doc.compiler.static_runtime,
				lto_in_release     = doc.compiler.lto_in_release == true,
				debug_sanitizers   = copyList(doc.compiler.debug_sanitizers),
			},
			platform = {
				windows = table.deepcopy(doc.platforms.windows),
				linux   = table.deepcopy(doc.platforms.linux),
				macos   = table.deepcopy(doc.platforms.macos),
			},
		}

		for _, t in ipairs(doc.targets) do
			table.insert(rawData.targets, table.deepcopy(t))
		end

		return steps.validateUnifiedToml(rawData)
	end


	function edit.stateToModel(state)
		local tomlText = steps.renderUnifiedConfig(state)
		local parsed = p.toml.parse(tomlText)
		return edit.tomlToModel(parsed)
	end


-- =============================================================================
-- Interactive Prompt Helpers
-- =============================================================================

	local function readLine(promptText, reader)
		io.write(promptText)
		io.flush()
		if reader then
			return reader(promptText)
		end
		return io.read("*l")
	end


	local function askString(label, current, opts, reader)
		opts = opts or {}
		while true do
			local suffix = (current and current ~= "") and string.format(" [%s]", current) or ""
			local clearHint = opts.allowClear and " (\"-\" to clear)" or ""
			local ans = readLine(string.format("  %s%s%s: ", label, suffix, clearHint), reader)
			if ans == nil then
				if opts.required and (not current or current == "") then
					return nil
				end
				return current or ""
			end
			ans = trim(ans)
			if ans == "" then
				if opts.required and (not current or current == "") then
					print("    ! A value is required.")
				else
					return current or ""
				end
			elseif opts.allowClear and (ans == "-" or ans:lower() == "clear" or ans:lower() == "none") then
				return ""
			else
				if opts.validate then
					local ok, msg = opts.validate(ans)
					if not ok then
						printf("    ! %s", msg)
					else
						return ans
					end
				else
					return ans
				end
			end
		end
	end


	local function askBool(label, current, reader)
		local curTag = current and "Y/n" or "y/N"
		while true do
			local ans = readLine(string.format("  %s [%s]: ", label, curTag), reader)
			if ans == nil then
				return current == true
			end
			ans = trim(ans):lower()
			if ans == "" then
				return current == true
			elseif ans == "y" or ans == "yes" or ans == "true" or ans == "on" or ans == "1" then
				return true
			elseif ans == "n" or ans == "no" or ans == "false" or ans == "off" or ans == "0" then
				return false
			else
				print("    ! Please enter 'y' or 'n' (or press Enter to keep current).")
			end
		end
	end


	local function askChoice(label, choices, current, opts, reader)
		opts = opts or {}
		print(string.format("  %s:", label))
		for i, c in ipairs(choices) do
			local marker = (c.value == current) and "*" or " "
			printf("    %s [%d] %-14s - %s", marker, i, c.value ~= "" and c.value or "(default)", c.desc)
		end
		local curDisplay = (current and current ~= "") and current or (opts.emptyLabel or "default")
		while true do
			local customHint = opts.customValidator and " or type value" or ""
			local ans = readLine(string.format("  Choice (1-%d%s) [%s]: ", #choices, customHint, curDisplay), reader)
			if ans == nil then
				return current
			end
			ans = trim(ans)
			if ans == "" then
				if opts.required and (not current or current == "") then
					print("    ! Please choose one of the options above.")
				else
					return current
				end
			else
				local idx = tonumber(ans)
				if idx and choices[idx] then
					return choices[idx].value
				end
				local low = ans:lower()
				for _, c in ipairs(choices) do
					if c.value:lower() == low then
						return c.value
					end
				end
				if opts.customValidator then
					local ok, normalizedOrErr = opts.customValidator(low)
					if ok then
						return normalizedOrErr or low
					end
					printf("    ! %s", normalizedOrErr)
				else
					print("    ! Invalid selection; enter a number or value from the list.")
				end
			end
		end
	end


	local function formatListDisplay(list)
		if not list or #list == 0 then
			return "(none)"
		end
		return table.concat(list, ", ")
	end


	local function askList(label, current, opts, reader)
		opts = opts or {}
		while true do
			printf("  %s [current: %s]", label, formatListDisplay(current))
			local deltaHint = opts.allowLeadingDash
				and "(Enter=keep, comma-separated=replace, +item/~item=add/remove, clear=empty)"
				or "(Enter=keep, comma/space list=replace, +item/-item=add/remove, clear=empty)"
			local ans = readLine("    " .. deltaHint .. ": ", reader)
			local updated = edit.applyListInput(current, ans, opts)
			if opts.required and #updated == 0 then
				print("    ! At least one entry is required.")
			elseif opts.itemValidator then
				local badMsg = nil
				local normalized = {}
				for _, item in ipairs(updated) do
					local ok, normOrErr = opts.itemValidator(item)
					if not ok then
						badMsg = normOrErr
						break
					end
					appendUnique(normalized, normOrErr or item)
				end
				if badMsg then
					printf("    ! %s", badMsg)
				else
					return normalized
				end
			else
				return updated
			end
		end
	end


	local TARGET_TYPE_CHOICES = {
		{ value = "exe",         desc = "Console executable binary" },
		{ value = "gui",         desc = "Windowed GUI application" },
		{ value = "static_lib",  desc = "Static library (.a / .lib)" },
		{ value = "shared_lib",  desc = "Shared library (.so / .dylib / .dll)" },
		{ value = "header_only", desc = "Header-only / interface library" },
		{ value = "custom",      desc = "Custom utility / command-only target" },
	}

	local LANG_CHOICES = {
		{ value = "c11",   desc = "ISO C11" },
		{ value = "c17",   desc = "ISO C17" },
		{ value = "c23",   desc = "ISO C23" },
		{ value = "c++17", desc = "ISO C++17" },
		{ value = "c++20", desc = "ISO C++20" },
		{ value = "c++23", desc = "ISO C++23" },
	}

	local WARNING_CHOICES = {
		{ value = "",           desc = "Use toolchain default" },
		{ value = "off",        desc = "Disable all compiler warnings" },
		{ value = "default",    desc = "Standard compiler warnings" },
		{ value = "high",       desc = "High warnings (-Wall / /W3)" },
		{ value = "extra",      desc = "Extra warnings (-Wall -Wextra / /W4)" },
		{ value = "everything", desc = "Enable all warnings (-Weverything / /Wall)" },
	}

	local TOGGLE_CHOICES = {
		{ value = "",    desc = "Keep toolchain default" },
		{ value = "on",  desc = "Explicitly enable" },
		{ value = "off", desc = "Explicitly disable" },
	}


	local function validateLangInput(val)
		if steps.LANGUAGES[val] then
			return true, val
		end
		return false, string.format("Unknown language '%s' (examples: c99, c11, c17, gnu11, c++14, c++17, c++20, c++23, gnu++20)", val)
	end


	local function validateTargetTypeInput(val)
		if steps.TARGET_TYPES[val] then
			return true, val
		end
		return false, string.format("Unknown target type '%s' (allowed: exe, gui, static_lib, shared_lib, header_only, custom)", val)
	end


	local function isLibraryType(rawType)
		local k = steps.TARGET_TYPES[rawType or ""]
		return k == "StaticLib" or k == "SharedLib" or k == "None"
	end


	local function isRunnableType(rawType)
		local k = steps.TARGET_TYPES[rawType or ""]
		return k == "ConsoleApp" or k == "WindowedApp"
	end


	local function selectTarget(doc, promptTitle, reader)
		if #doc.targets == 0 then
			print("  No targets configured yet. Use [3] to add a target first.")
			return nil
		end
		if #doc.targets == 1 then
			return doc.targets[1], 1
		end
		printf("  %s:", promptTitle or "Select target")
		for i, t in ipairs(doc.targets) do
			printf("    [%d] %s (%s, %s)", i, t.name ~= "" and t.name or "<unnamed>", t.type ~= "" and t.type or "?", t.lang ~= "" and t.lang or "?")
		end
		while true do
			local ans = readLine(string.format("  Target (1-%d or name, Enter to cancel): ", #doc.targets), reader)
			if not ans or trim(ans) == "" then
				return nil
			end
			ans = trim(ans)
			local idx = tonumber(ans)
			if idx and doc.targets[idx] then
				return doc.targets[idx], idx
			end
			for i, t in ipairs(doc.targets) do
				if t.name:lower() == ans:lower() then
					return t, i
				end
			end
			print("    ! Unknown target; enter its number or exact name.")
		end
	end


	local function siblingLibNames(doc, excludeName)
		local out = {}
		for _, t in ipairs(doc.targets) do
			if t.name ~= excludeName and isLibraryType(t.type) and t.name ~= "" then
				table.insert(out, t.name)
			end
		end
		return out
	end


-- =============================================================================
-- Section Editors
-- =============================================================================

	local function editWorkspaceSection(doc, reader)
		print("\n--- Workspace Settings ---")
		doc.workspace.name = askString("Workspace / solution name", doc.workspace.name, { required = true }, reader) or doc.workspace.name
		doc.workspace.build_dir = askString("Generated build files directory", doc.workspace.build_dir, { required = true }, reader) or doc.workspace.build_dir

		doc.workspace.modes = askList("Build modes (debug, release, relwithdebinfo, minsizerel)", doc.workspace.modes, {
			required = true,
			itemValidator = function(m)
				local low = m:lower()
				if steps.MODES[low] then return true, low end
				return false, string.format("Unknown mode '%s' (allowed: debug, release, relwithdebinfo, minsizerel)", m)
			end
		}, reader)

		doc.workspace.archs = askList("Target architectures (x86_64, x86, arm64, universal, wasm32)", doc.workspace.archs, {
			required = true,
			itemValidator = function(a)
				local low = a:lower()
				if steps.ARCHS[low] then return true, low end
				return false, string.format("Unknown architecture '%s' (allowed: x86_64, x86, arm64, arm, riscv64, universal, wasm32)", a)
			end
		}, reader)

		doc.workspace.subprojects = askList("External subproject directories", doc.workspace.subprojects, {}, reader)
	end


	local function editTargetCore(doc, t, reader)
		local oldName = t.name
		t.name = askString("Target name", t.name, {
			required = true,
			validate = function(candidate)
				for _, other in ipairs(doc.targets) do
					if other ~= t and other.name:lower() == candidate:lower() then
						return false, string.format("Another target is already named '%s'.", other.name)
					end
				end
				return true
			end
		}, reader) or t.name

		-- Keep sibling target `links` in sync if this target was renamed
		if oldName ~= "" and oldName ~= t.name then
			for _, other in ipairs(doc.targets) do
				for i, lnk in ipairs(other.links or {}) do
					if lnk == oldName then
						other.links[i] = t.name
					end
				end
			end
		end

		t.type = askChoice("Target type", TARGET_TYPE_CHOICES, t.type ~= "" and t.type or "exe", {
			required = true,
			customValidator = validateTargetTypeInput,
		}, reader)

		t.lang = askChoice("Language & standard", LANG_CHOICES, t.lang ~= "" and t.lang or "c++20", {
			required = true,
			customValidator = validateLangInput,
		}, reader)

		local sourcesRequired = (steps.TARGET_TYPES[t.type] ~= "None" and steps.TARGET_TYPES[t.type] ~= "Utility")
		if sourcesRequired and #t.sources == 0 then
			t.sources = askList("Source file paths or globs (e.g. src/**.cpp include/**.hpp)", t.sources, { required = true }, reader)
		end
	end


	local function editTargetSourcesAndIncludes(t, reader)
		local sourcesRequired = (steps.TARGET_TYPES[t.type] ~= "None" and steps.TARGET_TYPES[t.type] ~= "Utility")
		t.sources         = askList("Source files / globs (e.g. src/**.cpp)", t.sources, { required = sourcesRequired }, reader)
		t.exclude_sources = askList("Excluded source files / globs", t.exclude_sources, {}, reader)
		t.includes        = askList("Private include directories", t.includes, {}, reader)
		t.system_includes = askList("System / third-party include directories (suppresses warnings)", t.system_includes, {}, reader)
	end


	local function editTargetDepsAndExports(doc, t, reader)
		local sibs = siblingLibNames(doc, t.name)
		if #sibs > 0 then
			printf("  (Available sibling libraries in workspace: %s)", table.concat(sibs, ", "))
		end
		t.links         = askList("Linked libraries (sibling targets or system libs like pthread, m)", t.links, {}, reader)
		t.lib_dirs      = askList("Library search directories (-L / /LIBPATH)", t.lib_dirs, {}, reader)
		t.linux_links   = askList("Linux-only libraries", t.linux_links, {}, reader)
		t.windows_links = askList("Windows-only libraries", t.windows_links, {}, reader)
		t.macos_links   = askList("macOS-only libraries or frameworks (e.g. Cocoa.framework)", t.macos_links, {}, reader)

		if isLibraryType(t.type) then
			print("  --- Public Library Exports (propagated to consumers linking this target) ---")
			t.public_includes = askList("PUBLIC include directories", t.public_includes, {}, reader)
			t.public_defines  = askList("PUBLIC preprocessor defines", t.public_defines, {}, reader)
		end
	end


	local function editTargetDefinesAndFlags(t, reader)
		t.defines        = askList("Preprocessor defines (e.g. USE_SIMD=1 ENABLE_LOGS)", t.defines, {}, reader)
		t.compiler_flags = askList("Extra compiler flags", t.compiler_flags, { commaOnly = true, allowLeadingDash = true }, reader)
		t.linker_flags   = askList("Extra linker flags", t.linker_flags, { commaOnly = true, allowLeadingDash = true }, reader)
	end


	local function editTargetHooksAndDebug(t, reader)
		t.pch_header = askString("Precompiled header file (e.g. pch.hpp)", t.pch_header, { allowClear = true }, reader)
		if t.pch_header ~= "" then
			t.pch_source = askString("Precompiled source file for MSVC (optional, e.g. src/pch.cpp)", t.pch_source, { allowClear = true }, reader)
		else
			t.pch_source = ""
		end

		t.pre_build  = askList("Pre-build shell commands", t.pre_build, { commaOnly = true, allowLeadingDash = true }, reader)
		t.pre_link   = askList("Pre-link shell commands", t.pre_link, { commaOnly = true, allowLeadingDash = true }, reader)
		t.post_build = askList("Post-build shell commands (e.g. {COPYDIR} assets %{cfg.targetdir}/assets)", t.post_build, { commaOnly = true, allowLeadingDash = true }, reader)

		if isRunnableType(t.type) then
			print("  --- IDE Debugger Launch Settings ---")
			t.debug_working_dir = askString("Debugger working directory", t.debug_working_dir, { allowClear = true }, reader)
			t.debug_command     = askString("Custom launch binary override", t.debug_command, { allowClear = true }, reader)
			t.debug_args        = askList("Debugger command-line arguments", t.debug_args, { commaOnly = true, allowLeadingDash = true }, reader)
			t.debug_env         = askList("Debugger environment variables (KEY=VALUE)", t.debug_env, { commaOnly = true, allowLeadingDash = true }, reader)
		end
	end


	local function editTargetSubmenu(doc, reader)
		local t = selectTarget(doc, "Select target to modify", reader)
		if not t then
			return
		end
		while true do
			printf("\n--- Editing Target '%s' [%s, %s] ---", t.name, t.type, t.lang)
			printf("  [1] Core settings       (name=%s, type=%s, lang=%s)", t.name, t.type, t.lang)
			printf("  [2] Sources & includes  (sources: %d, includes: %d, system_includes: %d)", #t.sources, #t.includes, #t.system_includes)
			printf("  [3] Libraries & exports (links: %s)", formatListDisplay(t.links))
			printf("  [4] Defines & flags     (defines: %s)", formatListDisplay(t.defines))
			printf("  [5] PCH, hooks & debug  (pch: %s, hooks: %d)", t.pch_header ~= "" and t.pch_header or "none", #t.pre_build + #t.pre_link + #t.post_build)
			print("  [b] Back to main menu")

			local choice = readLine("  Target option [1-5, b]: ", reader)
			if not choice then return end
			choice = trim(choice):lower()
			if choice == "" or choice == "b" or choice == "back" then
				return
			elseif choice == "1" then
				editTargetCore(doc, t, reader)
			elseif choice == "2" then
				editTargetSourcesAndIncludes(t, reader)
			elseif choice == "3" then
				editTargetDepsAndExports(doc, t, reader)
			elseif choice == "4" then
				editTargetDefinesAndFlags(t, reader)
			elseif choice == "5" then
				editTargetHooksAndDebug(t, reader)
			else
				print("    ! Choose 1-5 or 'b' to return.")
			end
		end
	end


	local function addNewTargetFlow(doc, reader)
		print("\n--- Add New Target ---")
		local t = newEmptyTarget("")
		t.name = askString("New target name", "", {
			required = true,
			validate = function(candidate)
				for _, other in ipairs(doc.targets) do
					if other.name:lower() == candidate:lower() then
						return false, string.format("Target '%s' already exists.", other.name)
					end
				end
				return true
			end
		}, reader)
		if not t.name or t.name == "" then
			return
		end

		t.type = askChoice("Target type", TARGET_TYPE_CHOICES, "exe", {
			required = true,
			customValidator = validateTargetTypeInput,
		}, reader)

		t.lang = askChoice("Language & standard", LANG_CHOICES, "c++20", {
			required = true,
			customValidator = validateLangInput,
		}, reader)

		local isCpp = t.lang:find("++", 1, true) ~= nil or t.lang == "cpp"
		local defaultGlob = isCpp and string.format("src/%s/**.cpp", t.name) or string.format("src/%s/**.c", t.name)
		local sourcesRequired = (steps.TARGET_TYPES[t.type] ~= "None" and steps.TARGET_TYPES[t.type] ~= "Utility")
		if sourcesRequired then
			t.sources = askList("Source files / globs", { defaultGlob }, { required = true }, reader)
		else
			t.sources = askList("Header / source globs (optional)", {}, {}, reader)
		end

		t.includes = askList("Include directories (optional)", {}, {}, reader)

		local sibs = siblingLibNames(doc, t.name)
		if #sibs > 0 then
			printf("  (Available sibling libraries: %s)", table.concat(sibs, ", "))
		end
		t.links = askList("Linked libraries (optional)", {}, {}, reader)

		if isLibraryType(t.type) then
			t.public_includes = askList("PUBLIC include directories exported to dependents (optional)", t.includes, {}, reader)
		end

		table.insert(doc.targets, t)
		printf("  + Added target '%s'.", t.name)
	end


	local function removeTargetFlow(doc, reader)
		if #doc.targets <= 1 then
			print("  ! At least one target must remain in the workspace.")
			return
		end
		local t, idx = selectTarget(doc, "Select target to remove", reader)
		if not t or not idx then
			return
		end
		if askBool(string.format("Remove target '%s'?", t.name), false, reader) then
			local removedName = t.name
			table.remove(doc.targets, idx)
			for _, other in ipairs(doc.targets) do
				removeValue(other.links, removedName)
			end
			printf("  - Removed target '%s'.", removedName)
		end
	end


	local function editCompilerAndPlatformFlow(doc, reader)
		print("\n--- Compiler & Platform Options ---")
		local c = doc.compiler
		c.warnings = askChoice("Compiler warning level", WARNING_CHOICES, c.warnings or "", {
			emptyLabel = "default",
		}, reader)
		c.warnings_as_errors = askBool("Treat compiler warnings as errors (-Werror / /WX)?", c.warnings_as_errors, reader)
		c.lto_in_release     = askBool("Enable Link-Time Optimization (LTO) in Release builds?", c.lto_in_release, reader)

		c.debug_sanitizers = askList("Debug sanitizers (address, ub, thread, fuzzer)", c.debug_sanitizers, {
			itemValidator = function(s)
				local low = s:lower()
				if steps.SANITIZERS[low] then return true, low end
				return false, string.format("Unknown sanitizer '%s' (allowed: address, ub, thread, fuzzer)", s)
			end
		}, reader)

		c.rtti           = askChoice("C++ Run-Time Type Information (RTTI)", TOGGLE_CHOICES, c.rtti or "", {}, reader)
		c.exceptions     = askChoice("C++ Exception Handling", TOGGLE_CHOICES, c.exceptions or "", {}, reader)
		c.static_runtime = askChoice("Static C/C++ Runtime (/MT / -static-libstdc++)", TOGGLE_CHOICES, c.static_runtime or "", {}, reader)

		if askBool("Edit OS-specific overrides (Linux / Windows / macOS)?", false, reader) then
			while true do
				local osAns = readLine("  Select OS [1=linux, 2=windows, 3=macos, Enter=done]: ", reader)
				if not osAns or trim(osAns) == "" then
					break
				end
				osAns = trim(osAns):lower()
				local osKey = (osAns == "1" or osAns == "linux") and "linux"
					or (osAns == "2" or osAns == "windows") and "windows"
					or (osAns == "3" or osAns == "macos") and "macos"
					or nil
				if not osKey then
					print("    ! Enter 1, 2, 3, or press Enter when done.")
				else
					local b = doc.platforms[osKey]
					printf("  --- [platform.%s] ---", osKey)
					b.defines         = askList(osKey .. " defines", b.defines, {}, reader)
					b.exclude_sources = askList(osKey .. " excluded sources/globs", b.exclude_sources, {}, reader)
					b.compiler_flags  = askList(osKey .. " compiler flags", b.compiler_flags, { commaOnly = true, allowLeadingDash = true }, reader)
					b.linker_flags    = askList(osKey .. " linker flags", b.linker_flags, { commaOnly = true, allowLeadingDash = true }, reader)
				end
			end
		end
	end


	local function ensureRequiredFieldsFilled(doc, reader)
		local missingWks = (doc.workspace.name == "")
		local missingTargets = (#doc.targets == 0)
		local incompleteTargets = {}
		for _, t in ipairs(doc.targets) do
			local kind = steps.TARGET_TYPES[t.type or ""]
			local needsSrc = (not kind) or (kind ~= "None" and kind ~= "Utility")
			if t.name == "" or not kind or not steps.LANGUAGES[t.lang or ""] or (needsSrc and #t.sources == 0) then
				table.insert(incompleteTargets, t)
			end
		end

		if not missingWks and not missingTargets and #incompleteTargets == 0 then
			return
		end

		print("\nSome required configuration fields are currently blank — let's fill them in:")
		if missingWks then
			editWorkspaceSection(doc, reader)
		end
		if missingTargets then
			addNewTargetFlow(doc, reader)
		else
			for _, t in ipairs(incompleteTargets) do
				printf("\n--- Complete Required Fields for Target %s ---", t.name ~= "" and ("'" .. t.name .. "'") or "(unnamed)")
				editTargetCore(doc, t, reader)
			end
		end
	end


	local function printSummary(doc, relPath)
		print("")
		print("======================================================================")
		printf(" cmake-bns edit : %s", relPath)
		printf(" Workspace : %s  (build_dir: %s | modes: %s | archs: %s)",
			doc.workspace.name ~= "" and doc.workspace.name or "<unset>",
			doc.workspace.build_dir,
			table.concat(doc.workspace.modes, ", "),
			table.concat(doc.workspace.archs, ", ")
		)
		print(" Targets   :")
		for i, t in ipairs(doc.targets) do
			local extras = {}
			table.insert(extras, string.format("%d source(s)", #t.sources))
			if #t.includes > 0 then table.insert(extras, string.format("%d include(s)", #t.includes)) end
			if #t.links > 0 then table.insert(extras, "links: " .. table.concat(t.links, ", ")) end
			if #t.defines > 0 then table.insert(extras, string.format("%d define(s)", #t.defines)) end
			printf("   %d. %-16s [%-10s | %-6s] (%s)", i, t.name, t.type, t.lang, table.concat(extras, " | "))
		end
		local compBits = {}
		if doc.compiler.warnings ~= "" then table.insert(compBits, "warnings=" .. doc.compiler.warnings) end
		if doc.compiler.warnings_as_errors then table.insert(compBits, "-Werror=on") end
		if doc.compiler.lto_in_release then table.insert(compBits, "LTO=on") end
		if #doc.compiler.debug_sanitizers > 0 then table.insert(compBits, "sanitizers=" .. table.concat(doc.compiler.debug_sanitizers, "+")) end
		if #compBits > 0 then
			printf(" Compiler  : %s", table.concat(compBits, ", "))
		end
		print("======================================================================")
	end


---
-- Run the interactive human-readable editor for `cmake-bns.toml`.
---
	function edit.runEdit(opts)
		opts = opts or {}
		local workDir = path.getabsolute(opts.workDir or os.getcwd())
		local reader = opts.promptReader

		local tomlPath = opts.configPath
		if not tomlPath then
			if not opts.workDir and _OPTIONS["file"] and path.hasextension(_OPTIONS["file"], ".toml") then
				tomlPath = path.getabsolute(_OPTIONS["file"])
			else
				local primary = path.join(workDir, "cmake-bns.toml")
				local legacy  = path.join(workDir, "premake.toml")
				if os.isfile(primary) or not os.isfile(legacy) then
					tomlPath = primary
				else
					tomlPath = legacy
				end
			end
		else
			tomlPath = path.getabsolute(tomlPath)
		end

		local relToml = path.getrelative(workDir, tomlPath)
		local doc = nil

		if os.isfile(tomlPath) then
			local raw = io.readfile(tomlPath) or ""
			local parsed, parseErr = p.toml.parse(raw)
			if not parsed then
				term.pushColor(term.errorColor)
				printf("TOML syntax error in '%s': %s", relToml, tostring(parseErr))
				term.popColor()
				return false
			end
			doc = edit.tomlToModel(parsed)
		else
			if not opts.autoCreate then
				if not askBool(string.format("'%s' does not exist yet. Initialize from current directory and edit?", relToml), true, reader) then
					print("Aborted.")
					return false
				end
			end
			local imported = p.init.buildscan.detect(workDir)
			if imported then
				doc = edit.stateToModel(imported)
			else
				local scan = p.init.scanner.scanDirectory(workDir)
				local step1Raw = p.toml.parse(steps.renderStep1(scan))
				doc = edit.tomlToModel(step1Raw)
			end
		end

		-- Support jumping directly into $EDITOR if `--open-editor` was requested
		if opts.openInEditor or _OPTIONS["open-editor"] then
			local preState = edit.modelToState(doc)
			local initialBuffer = preState and steps.renderUnifiedConfig(preState) or (os.isfile(tomlPath) and io.readfile(tomlPath) or steps.renderBlankConfig())
			local validatedState, err = p.init.editAndValidateStep(
				"Edit " .. relToml,
				".cmake-bns-edit.toml",
				initialBuffer,
				steps.validateUnifiedToml,
				opts
			)
			if not validatedState then
				print(err)
				return false
			end
			local finalToml = steps.renderUnifiedConfig(validatedState)
			io.writefile(tomlPath, finalToml)
			term.pushColor(term.infoColor)
			printf("Updated '%s'.", relToml)
			term.popColor()
			local backend = opts.backend or _OPTIONS["backend"]
			if backend and backend ~= "" and not opts.skipBackend then
				local okB, errB = p.init.runBackend(backend, tomlPath)
				if not okB then p.error("%s", errB); return false end
			end
			return true, tomlPath
		end

		ensureRequiredFieldsFilled(doc, reader)

		while true do
			printSummary(doc, relToml)
			print("  [1] Workspace settings          (name, build dir, modes, architectures, subprojects)")
			print("  [2] Edit an existing target     (type, C/C++ standard, sources, includes, defines)")
			print("  [3] Add a new target            (executable, static/shared lib, header-only)")
			print("  [4] Remove a target")
			print("  [5] Dependencies & exports      (linked libs, lib dirs, OS libs, PUBLIC exports)")
			print("  [6] Compiler & platform options (warnings, -Werror, sanitizers, LTO, RTTI, OS flags)")
			print("  [7] Build hooks & debugger      (PCH, pre/post-build commands, debugger args/cwd)")
			print("  [8] Open raw TOML in $EDITOR    (edit full cmake-bns.toml in text editor)")
			print("  [s] Save & finish")
			print("  [q] Quit without saving")

			local cmd = readLine("Select an option [1-8, s, q]: ", reader)
			if cmd == nil then
				-- EOF in scripted / non-interactive stream: save if valid
				cmd = "s"
			end
			cmd = trim(cmd):lower()

			if cmd == "1" then
				editWorkspaceSection(doc, reader)
			elseif cmd == "2" then
				editTargetSubmenu(doc, reader)
			elseif cmd == "3" then
				addNewTargetFlow(doc, reader)
			elseif cmd == "4" then
				removeTargetFlow(doc, reader)
			elseif cmd == "5" then
				local t = selectTarget(doc, "Select target for dependencies/exports", reader)
				if t then editTargetDepsAndExports(doc, t, reader) end
			elseif cmd == "6" then
				editCompilerAndPlatformFlow(doc, reader)
			elseif cmd == "7" then
				local t = selectTarget(doc, "Select target for hooks/debugger", reader)
				if t then editTargetHooksAndDebug(t, reader) end
			elseif cmd == "8" then
				local curState, curErrs = edit.modelToState(doc)
				local initialToml
				if curState then
					initialToml = steps.renderUnifiedConfig(curState)
				else
					print("  ! Fixing required fields before opening raw TOML...")
					for _, e in ipairs(curErrs or {}) do printf("    - %s", e) end
					ensureRequiredFieldsFilled(doc, reader)
					curState = edit.modelToState(doc)
					initialToml = curState and steps.renderUnifiedConfig(curState) or steps.renderBlankConfig()
				end
				local editedState, editErr = p.init.editAndValidateStep(
					"Edit " .. relToml,
					".cmake-bns-edit.toml",
					initialToml,
					steps.validateUnifiedToml,
					opts
				)
				if editedState then
					doc = edit.stateToModel(editedState)
				else
					print(editErr)
				end
			elseif cmd == "s" or cmd == "save" then
				local finalState, valErrors = edit.modelToState(doc)
				if not finalState then
					term.pushColor(term.errorColor)
					print("Cannot save yet — please resolve the following:")
					for _, e in ipairs(valErrors or {}) do
						printf("  - %s", e)
					end
					term.popColor()
				else
					local outToml = steps.renderUnifiedConfig(finalState)
					local okWrite, writeErr = io.writefile(tomlPath, outToml)
					if not okWrite then
						p.error("Failed to write '%s': %s", tomlPath, tostring(writeErr))
						return false
					end
					term.pushColor(term.infoColor)
					printf("Saved '%s'.", relToml)
					term.popColor()

					if opts.emitLua or _OPTIONS["emit-lua"] then
						local luaPath = path.join(path.getdirectory(tomlPath), "cmake-bns.lua")
						io.writefile(luaPath, p.init.emit.generateLua(finalState))
						printf("Exported '%s'.", path.getrelative(workDir, luaPath))
					end

					if opts.skipBackendPrompt then
						return true, tomlPath
					end

					local backend = opts.backend or _OPTIONS["backend"]
					if not backend or backend == "" then
						local ans = readLine(
							"Generate build files now? Enter backend (gmake, ninja, vs2022, xcode4, compilecommands) or press Enter to skip: ",
							reader
						)
						if ans then
							backend = trim(ans)
						end
					end

					if backend and backend ~= "" then
						local okB, errB = p.init.runBackend(backend, tomlPath)
						if not okB then
							p.error("%s", errB)
							return false
						end
					else
						print("Done. Run `cmake-bns gmake`, `cmake-bns ninja`, or `cmake-bns vs2022` anytime to build from cmake-bns.toml.")
					end

					return true, tomlPath
				end
			elseif cmd == "q" or cmd == "quit" then
				if opts.confirmQuit == false or askBool("Discard unsaved changes and exit?", false, reader) then
					print("Exited without saving.")
					return false
				end
			else
				print("  ! Please choose 1-8, 's' to save, or 'q' to quit.")
			end
		end
	end
