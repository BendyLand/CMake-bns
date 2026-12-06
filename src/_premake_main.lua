--
-- _premake_main.lua
-- Script-side entry point for the main program logic.
-- Copyright (c) 2002-2024 Jess Perkins and the Premake project
--

	local shorthelp     = "Type 'cmake-bns --help' for help"
	local versionhelp   = "cmake-bns (Premake Build Script Generator) %s"
	local startTime     = os.clock()

-- set main globals.
	_PREMAKE_STARTTIME = startTime

	-- default the target OS to the host OS
	_TARGET_OS = os.host()

-- Load the collection of core scripts, required for everything else to work

	local modules = dofile("_modules.lua")
	local manifest = dofile("_manifest.lua")
	for i = 1, #manifest do
		dofile(manifest[i])
	end


-- Create namespaces for myself

	local p = premake
	p.main = {}

	local m = p.main


-- Keep a table of modules that have been preloaded, and their associated
-- "should load" test functions.

	m._preloaded = {}


---
-- Add a new module loader that knows how to use the Premake paths like
-- PREMAKE_PATH and the --scripts option, and follows the module/module.lua
-- naming convention.
---

	function m.installModuleLoader()
		if not os.ishost('windows') then
			local premakeDir = path.getdirectory(_PREMAKE_COMMAND)
			package.cpath = package.cpath .. ';' .. premakeDir .. '/?.so'
		end
		table.insert(package.searchers, 2, m.moduleLoader)
	end

	function m.moduleLoader(name)
		local dir = path.getdirectory(name)
		local base = path.getname(name)

		if dir ~= "." then
			dir = dir .. "/" .. base
		else
			dir = base
		end

		local full = dir .. "/" .. base .. ".lua"

		-- list of paths where to look for the module
		local paths = {
			".modules/" .. full,
			"modules/" .. full,
			full,
			name .. ".lua"
		}

		-- If this module is being requested by an embedded script, favor embedded modules.
		-- This helps prevent local scripts from interfering with release build bootstrapping.
		if string.startswith(_SCRIPT_DIR, '$/') then
			table.insert(paths, 1, '$/' .. full)
		end

		-- try to locate the module
		for _, p in ipairs(paths) do
			local file = os.locate(p)
			if file then
				local chunk, err = loadfile(file)
				if chunk then
					return chunk
				end
				if err then
					return "\n\tload error " .. err
				end
			end
		end

		-- didn't find the module in supported paths, try the embedded scripts
		for _, p in ipairs(paths) do
			local chunk, err = loadfile("$/" .. p)
			if chunk then
				return chunk
			end
		end
	end


---
-- Prepare the script environment; anything that should be done
-- before the system script gets a chance to run.
---

	function m.prepareEnvironment()
		math.randomseed(os.time())
		_PREMAKE_DIR = path.getdirectory(_PREMAKE_COMMAND)
		p.path = p.path .. ";" .. _PREMAKE_DIR .. ";" .. _MAIN_SCRIPT_DIR
	end


---
-- Load the required core modules that are shipped as part of Premake and
-- expected to be present at startup. If a _preload.lua script is present,
-- that script is run and the return value (a "should load" test) is cached
-- to be called after baking is complete. Otherwise the module's main script
-- is run immediately.
---

	function m.preloadModules()
		for i = 1, #modules do
			local name = modules[i]
			local preloader = name .. "/_preload.lua"
			preloader = os.locate("modules/" .. preloader) or os.locate(preloader)
			if preloader then
				local modulePath = path.getdirectory(preloader)
				m._preloaded[modulePath] = include(preloader)
				if not m._preloaded[modulePath] then
					p.warn("module '%s' should return function from _preload.lua", name)
				end
			else
				require(name)
			end
		end
	end


---
-- Look for and run the system-wide configuration script; make sure any
-- configuration scoping gets cleared before continuing.
---

	function m.runSystemScript()
		dofileopt(_OPTIONS["systemscript"] or { "cmake-bns-system.lua", "premake5-system.lua", "premake-system.lua" })
		filter {}
	end


---
-- Look for a user project script, and set up the related global
-- variables if I can find one.
---

	function m.locateUserScript()
		local defaults = { "cmake-bns.toml", "premake.toml", "cmake-bns.lua", "premake5.lua", "premake4.lua" }
		for i = 1, #defaults do
			if os.isfile(defaults[i]) then
				_MAIN_SCRIPT = defaults[i]
				break
			end
		end

		if not _MAIN_SCRIPT then
			_MAIN_SCRIPT = defaults[1]
		end

		if _OPTIONS.file then
			_MAIN_SCRIPT = _OPTIONS.file
		end

		_MAIN_SCRIPT = path.getabsolute(_MAIN_SCRIPT)
		_MAIN_SCRIPT_DIR = path.getdirectory(_MAIN_SCRIPT)
	end


---
-- Set the action to be performed from the command line arguments.
---

	function m.prepareAction()
		-- Normalize friendly backend aliases (e.g. `cmake-bns make`, `cmake-bns xcode`, `cmake-bns vs`, `cmake-bns clangd`)
		if _ACTION and p.init and p.init.resolveBackendName and not p.action.get(_ACTION) then
			local mapped = p.init.resolveBackendName(_ACTION)
			if mapped and p.action.get(mapped) then
				_ACTION = mapped
			end
		end

		-- Infer action when invoked with front-end flags or zero arguments
		if not _ACTION and not _OPTIONS["help"] and not _OPTIONS["version"] and not _OPTIONS["interactive"] then
			if _OPTIONS["edit"] or _OPTIONS["open-editor"] then
				_ACTION = "edit"
			elseif _OPTIONS["init"] or _OPTIONS["blank"] or _OPTIONS["import"] or _OPTIONS["auto"] or _OPTIONS["from"] then
				_ACTION = "init"
			elseif p.init then
				if (_MAIN_SCRIPT and os.isfile(_MAIN_SCRIPT)) or p.init.isInteractiveTerminal() then
					_ACTION = p.init.detectDefaultBackend()
					printf("Using default backend '%s'...", _ACTION)
				end
			end
		end

		if p.init and p.init.autoConfigureHostToolset then
			p.init.autoConfigureHostToolset(_ACTION)
		end

		p.action.set(_ACTION)

		-- Allow the action to initialize stuff.
		local action = p.action.current()
		if action then
			p.action.initialize(action.trigger)
		end
	end


---
-- If there is a project script available, run it to get the
-- project information, available options and actions, etc.
---

	function m.runUserScript()
		if _ACTION == "init" or _ACTION == "edit" or _ACTION == "build" or _ACTION == "run" then
			return
		end

		local configurable = p.action.isConfigurable() and not _OPTIONS["help"] and not _OPTIONS["version"]

		-- Support `--from=FILE` directly alongside any configurable backend action
		if configurable and _OPTIONS["from"] and _OPTIONS["from"] ~= "" then
			local srcToml = path.getabsolute(_OPTIONS["from"])
			_MAIN_SCRIPT = srcToml
			_MAIN_SCRIPT_DIR = path.getdirectory(srcToml)
			if _OPTIONS["emit-lua"] then
				if not p.init.generateFromToml(srcToml, { skipBackend = true }) then
					os.exit(1)
				end
			end
			if not p.init.applyTomlToBackend(srcToml) then
				os.exit(1)
			end
			return
		end

		-- Support `--edit` / `--open-editor` chained directly with a backend action (e.g. `cmake-bns gmake --edit`)
		if configurable and (_OPTIONS["edit"] or _OPTIONS["open-editor"]) then
			local okEdit, editedPath = p.init.edit.runEdit({
				configPath        = path.hasextension(_MAIN_SCRIPT, ".toml") and _MAIN_SCRIPT or nil,
				skipBackendPrompt = true,
			})
			if not okEdit then
				os.exit(1)
			end
			if editedPath and os.isfile(editedPath) then
				_MAIN_SCRIPT = editedPath
				_MAIN_SCRIPT_DIR = path.getdirectory(editedPath)
			end
		end

		-- Parse cmake-bns.toml (or any --file=*.toml) directly and populate Premake's backend in memory
		if _MAIN_SCRIPT and path.hasextension(_MAIN_SCRIPT, ".toml") and os.isfile(_MAIN_SCRIPT) then
			if configurable then
				local ok = p.init.applyTomlToBackend(_MAIN_SCRIPT)
				if not ok then
					os.exit(1)
				end
			end
			return
		end

		if os.isfile(_MAIN_SCRIPT) then
			dofile(_MAIN_SCRIPT)
			return
		end

		if configurable then
			-- Support non-interactive `--auto`, `--import`, and `--blank` directly with a backend action
			if _OPTIONS["blank"] then
				local okBlank = p.init.writeBlankConfig({ outputPath = _MAIN_SCRIPT })
				os.exit(okBlank and 0 or 1)
			elseif _OPTIONS["auto"] or _OPTIONS["import"] then
				local okImport, createdPath = p.init.importExistingBuild({
					outputPath  = _MAIN_SCRIPT,
					emitToml    = true,
					skipBackend = true,
				})
				if not okImport then
					os.exit(1)
				end
				_MAIN_SCRIPT = createdPath
				if path.hasextension(createdPath, ".toml") then
					if not p.init.applyTomlToBackend(createdPath) then
						os.exit(1)
					end
				else
					dofile(createdPath)
				end
				return
			end

			if _OPTIONS["init"] or (p.init and p.init.isInteractiveTerminal()) then
				if _OPTIONS["init"] then
					local ok, createdPath = p.init.runWizard({
						outputPath        = _MAIN_SCRIPT,
						skipBackendPrompt = true,
						force             = true,
					})
					if not ok then
						os.exit(1)
					end
					if createdPath and os.isfile(createdPath) then
						_MAIN_SCRIPT = createdPath
						if path.hasextension(createdPath, ".toml") then
							if not p.init.applyTomlToBackend(createdPath) then
								os.exit(1)
							end
						else
							dofile(createdPath)
						end
					end
					return
				end

				local detected = p.init.buildscan and p.init.buildscan.detect(_MAIN_SCRIPT_DIR) or nil
				local scan = (not detected and p.init.scanner) and p.init.scanner.scanDirectory(_MAIN_SCRIPT_DIR) or nil
				local hasAutoSource = (detected ~= nil) or (scan and scan.found)

				local createdPath = nil
				if hasAutoSource then
					local sourceSummary = detected
						and string.format("%s (%d target(s))", detected.sourceLabel, (detected.summaryStats and detected.summaryStats.targets) or 1)
						or string.format("%d C/C++ source file(s) & %d header(s)", scan.sourceCount or 0, scan.headerCount or 0)

					printf("No configuration (%s) found — detected %s.", path.getname(_MAIN_SCRIPT), sourceSummary)
					print("  [1] Auto-configure & generate build files now (default)")
					print("  [2] Customize interactively in terminal menu (cmake-bns edit)")
					print("  [3] Open staged TOML wizard in $EDITOR (cmake-bns init)")
					print("  [n] Cancel")
					io.write("Choice [1]: ")
					io.flush()

					local ans = io.read("*l")
					ans = ans and ans:match("^%s*(.-)%s*$"):lower() or "n"

					if ans == "" or ans == "1" or ans == "y" or ans == "yes" or ans == "auto" then
						local okAuto
						okAuto, createdPath = p.init.importExistingBuild({
							workDir     = _MAIN_SCRIPT_DIR,
							outputPath  = _MAIN_SCRIPT,
							emitToml    = true,
							skipBackend = true,
							force       = true,
						})
						if not okAuto then os.exit(1) end
					elseif ans == "2" or ans == "e" or ans == "edit" then
						local okEdit
						okEdit, createdPath = p.init.edit.runEdit({
							workDir           = _MAIN_SCRIPT_DIR,
							configPath        = _MAIN_SCRIPT,
							autoCreate        = true,
							skipBackendPrompt = true,
						})
						if not okEdit then os.exit(1) end
					elseif ans == "3" or ans == "w" or ans == "wizard" or ans == "init" then
						local okWiz
						okWiz, createdPath = p.init.runWizard({
							workDir           = _MAIN_SCRIPT_DIR,
							outputPath        = _MAIN_SCRIPT,
							skipBackendPrompt = true,
							force             = true,
							detectedBuild     = detected,
						})
						if not okWiz then os.exit(1) end
					else
						os.exit(1)
					end
				else
					io.write(string.format(
						"No configuration (%s) or C/C++ files found. Set up interactively now? [Y/n]: ",
						path.getname(_MAIN_SCRIPT)
					))
					io.flush()
					local ans = io.read("*l")
					ans = ans and ans:match("^%s*(.-)%s*$"):lower() or "n"
					if ans == "" or ans == "y" or ans == "yes" then
						local okEdit
						okEdit, createdPath = p.init.edit.runEdit({
							workDir           = _MAIN_SCRIPT_DIR,
							configPath        = _MAIN_SCRIPT,
							autoCreate        = true,
							skipBackendPrompt = true,
						})
						if not okEdit then os.exit(1) end
					else
						os.exit(1)
					end
				end

				if createdPath and os.isfile(createdPath) then
					_MAIN_SCRIPT = createdPath
					if path.hasextension(createdPath, ".toml") then
						if not p.init.applyTomlToBackend(createdPath) then
							os.exit(1)
						end
					else
						dofile(createdPath)
					end
				end
			end
		end
	end


---
-- Run the interactive prompt, if requested.
---

	function m.checkInteractive()
		if _OPTIONS.interactive then
			debug.prompt()
		end
	end


---
-- Validate and process the command line options and arguments.
---

	function m.processCommandLine()
		-- Process special options
		if (_OPTIONS["version"]) then
			printf(versionhelp, _PREMAKE_VERSION)
			os.exit(0)
		end

		if (_OPTIONS["help"]) then
			p.showhelp()
			os.exit(1)
		end

		-- Validate the command-line arguments. This has to happen after the
		-- script has run to allow for project-specific options
		ok, err = p.option.validate(_OPTIONS)
		if not ok then
			print("Error: " .. err)
			os.exit(1)
		end

		-- If no further action is possible, show a short help message
		if not _OPTIONS.interactive then
			if not _ACTION then
				print(shorthelp)
				os.exit(1)
			end

			local action = p.action.current()
			if not action then
				print("Error: no such action '" .. _ACTION .. "'")
				os.exit(1)
			end

			if p.action.isConfigurable() and not os.isfile(_MAIN_SCRIPT) then
				print(string.format("No configuration (%s) found! Run 'cmake-bns init' to create one.", path.getname(_MAIN_SCRIPT)))
				os.exit(1)
			end
		end
	end

---
-- Start up MobDebug and try to hook up with ZeroBrane
---

	function m.tryHookDebugger()

		if (_OPTIONS["debugger"]) then
			print("Loading luasocket...")
			require('luasocket')
			print("Starting debugger...")
			local mobdebug = require('mobdebug')
			mobdebug.start()

		end
	end

---
-- Override point, for logic that should run before baking.
---

	function m.preBake()
		if p.action.isConfigurable() then
			print("Building configurations...")
		end
	end


---
-- "Bake" the project information, preparing it for use by the action.
---

	function m.bake()
		if p.action.isConfigurable() then
			p.oven.bake()
		end
	end


---
-- Override point, for logic that should run after baking but before
-- the configurations are validated.
---

	function m.postBake()
		local function shouldLoad(func)
			for wks in p.global.eachWorkspace() do
				for prj in p.workspace.eachproject(wks) do
					for cfg in p.project.eachconfig(prj) do
						if func(cfg) then
							return true
						end
					end
				end
			end
		end

		-- any modules need to load to support this project?
		for modulePath, func in pairs(m._preloaded) do
			local moduleName = path.getbasename(modulePath)
			if not package.loaded[moduleName] and shouldLoad(func) then
				_SCRIPT_DIR = modulePath
				require(moduleName)
			end
		end
	end


---
-- Sanity check the current project setup.
---

	function m.validate()
		if p.action.isConfigurable() then
			p.container.validate(p.api.rootContainer())
		end
	end

---
-- Run git integration part.
---

	function m.gitHookInstallation()
		p.git_integration.gitHookInstallation()
	end

---
-- Override point, for logic that should run after validation and
-- before the action takes control.
---

	function m.preAction()
		local action = p.action.current()
		printf("Running action '%s'...", action.trigger)
	end


---
-- Hand over control to the action.
---

	function m.callAction()
		local action = p.action.current()
		p.action.call(action.trigger)
	end


---
-- Processing is complete.
---

	function m.postAction()
		if p.action.isConfigurable() then
			local duration = math.floor((os.clock() - startTime) * 1000);
			printf("Done (%dms).", duration)
		end
	end



--
-- Script-side program entry point.
--

	m.elements = {
		m.tryHookDebugger,
		m.installModuleLoader,
		m.locateUserScript,
		m.prepareEnvironment,
		m.preloadModules,
		m.runSystemScript,
		m.prepareAction,
		m.runUserScript,
		m.checkInteractive,
		m.processCommandLine,
		m.preBake,
		m.bake,
		m.postBake,
		m.validate,
		m.gitHookInstallation,
		m.preAction,
		m.callAction,
		m.postAction,
	}

	function _premake_main()
		p.callArray(m.elements)
		return 0
	end
