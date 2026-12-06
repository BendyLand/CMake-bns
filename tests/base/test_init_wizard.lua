--
-- tests/base/test_init_wizard.lua
-- Automated tests for directory scanning, staged TOML skeletons,
-- interactive editor retry/skip flow, and real Premake baking of emitted cmake-bns.lua.
--

	local suite = test.declare("base_init_wizard")
	local p = premake
	local init = p.init
	local real_io_open = io.open
	local real_os_writefile_ifnotequal = os.writefile_ifnotequal

	local tmpRoot


	function suite.setup()
		io.open = real_io_open
		os.writefile_ifnotequal = real_os_writefile_ifnotequal
		p.api.reset()
		tmpRoot = path.join(os.getcwd(), ".tmp_init_wizard_test_" .. tostring(math.random(100000, 999999)))
		os.mkdir(tmpRoot)
	end


	function suite.teardown()
		if tmpRoot and os.isdir(tmpRoot) then
			os.rmdir(tmpRoot)
		end
	end


	function suite.scanner_emptyDirProducesBlankStep1Defaults()
		io.writefile(path.join(tmpRoot, "README.md"), "# Not a C/C++ file\n")
		local scan = init.scanner.scanDirectory(tmpRoot)
		test.isfalse(scan.found)

		local step1Text = init.steps.renderStep1(scan)
		local parsed, err = p.toml.parse(step1Text)
		test.isnil(err)
		test.isequal("", parsed.workspace.name)
		test.isequal("", parsed.workspace.build_dir)
		test.isequal({}, parsed.workspace.modes)
		test.isequal({}, parsed.workspace.archs)
		test.isequal(1, #parsed.targets)
		test.isequal("", parsed.targets[1].name)
		test.isequal("", parsed.targets[1].type)
		test.isequal("", parsed.targets[1].lang)
		test.isequal({}, parsed.targets[1].sources)
		test.isequal({}, parsed.targets[1].includes)
	end


	function suite.scanner_detectsCppVariantsAndBuildsGlobs()
		io.writefile(path.join(tmpRoot, "src/main.cc"), "int main() { return 0; }\n")
		io.writefile(path.join(tmpRoot, "src/detail/helper.C"), "int helper() { return 1; }\n")
		io.writefile(path.join(tmpRoot, "include/myproj/helper.hpp"), "#pragma once\nint helper();\n")
		-- Files inside ignored build/ directory must not pollute globs
		io.writefile(path.join(tmpRoot, "build/generated.cpp"), "int ignored = 0;\n")

		local scan = init.scanner.scanDirectory(tmpRoot)
		test.istrue(scan.found)
		test.isequal(2, scan.sourceCount)
		test.isequal(1, scan.headerCount)
		test.isequal("exe", scan.targetType)
		test.isequal("c++20", scan.lang)
		test.isequal({ "include/**.hpp", "src/**.C", "src/**.cc" }, scan.sources)
		test.isequal({ "include" }, scan.includes)
	end


	function suite.steps2To4_renderStrictBlankDefaults()
		local step1Parsed = p.toml.parse([=[
[workspace]
name = "BlankTest"
modes = ["debug", "release"]
archs = ["x86_64"]

[[targets]]
name = "mylib"
type = "static_lib"
lang = "c17"
sources = ["lib/**.c"]
includes = ["lib"]

[[targets]]
name = "myapp"
type = "exe"
lang = "c++20"
sources = ["src/**.cpp"]
includes = ["src"]
]=])
		local s1, errs1 = init.steps.validateStep1(step1Parsed)
		test.isnil(errs1)

		local s2Raw, e2 = p.toml.parse(init.steps.renderStep2(s1))
		test.isnil(e2)
		test.isequal({}, s2Raw.exports.mylib.public_includes)
		test.isequal({}, s2Raw.deps.myapp.links)
		local s2, v2 = init.steps.validateStep2(s2Raw, s1)
		test.isnil(v2)
		test.isnotnil(s2)

		local s3Raw, e3 = p.toml.parse(init.steps.renderStep3(s1))
		test.isnil(e3)
		test.isequal("", s3Raw.compiler.warnings)
		test.isfalse(s3Raw.compiler.warnings_as_errors)
		test.isequal({}, s3Raw.platform.linux.defines)
		local s3, v3 = init.steps.validateStep3(s3Raw, s1)
		test.isnil(v3)
		test.isnotnil(s3)

		local s4Raw, e4 = p.toml.parse(init.steps.renderStep4(s1))
		test.isnil(e4)
		test.isnil(s4Raw.debug.mylib) -- static_lib excluded from [debug.*]
		test.isequal("", s4Raw.debug.myapp.working_dir)
		test.isequal({}, s4Raw.hooks.myapp.post_build)
		local s4, v4 = init.steps.validateStep4(s4Raw, s1)
		test.isnil(v4)
		test.isnotnil(s4)
	end


	function suite.wizard_endToEndEmitsValidPremakeAndBakesCleanly()
		io.writefile(path.join(tmpRoot, "libs/math/add.cpp"), "int add(int a, int b) { return a + b; }\n")
		io.writefile(path.join(tmpRoot, "libs/math/include/add.hpp"), "#pragma once\nint add(int a, int b);\n")
		io.writefile(path.join(tmpRoot, "src/main.cpp"), "#include \"add.hpp\"\nint main() { return add(1, 2) - 3; }\n")

		-- Simulate interactive answers:
		-- 1) Step 2? "y"
		-- 2) Step 3? "y"
		-- 3) Step 4? "n" (skip Step 4!)
		-- 4) Backend prompt: "" (skip here; we bake & validate directly below)
		local answers = { "y", "y", "n", "" }
		local ansIdx = 0
		local function mockPromptReader()
			ansIdx = ansIdx + 1
			return answers[ansIdx] or ""
		end

		local editorCalls = 0
		local function mockEditorRunner(_, filePath)
			editorCalls = editorCalls + 1
			if filePath:find("step1", 1, true) then
				-- Verify scanner pre-populated C++ files before replacing with 2-target config
				local initial = io.readfile(filePath)
				test.istrue(initial:find("libs/**.cpp", 1, true) ~= nil)
				io.writefile(filePath, [=[
[workspace]
name = "CalcWorkspace"
build_dir = "build"
modes = ["debug", "release"]
archs = ["x86_64"]

[[targets]]
name = "math_lib"
type = "static_lib"
lang = "c++20"
sources = ["libs/math/**.cpp", "libs/math/**.hpp"]
includes = ["libs/math/include"]

[[targets]]
name = "calc_app"
type = "exe"
lang = "c++20"
sources = ["src/**.cpp"]
includes = ["src"]
]=])
			elseif filePath:find("step2", 1, true) then
				io.writefile(filePath, [[
[exports.math_lib]
public_includes = ["libs/math/include"]
public_defines = ["USE_FAST_MATH=1"]

[deps.calc_app]
links = ["math_lib"]
linux_links = ["m"]
]])
			elseif filePath:find("step3", 1, true) then
				io.writefile(filePath, [[
[compiler]
warnings = "extra"
warnings_as_errors = true
lto_in_release = true
]])
			end
			return true
		end

		local ok, outFile = init.runWizard({
			workDir      = tmpRoot,
			force        = true,
			promptReader = mockPromptReader,
			editorRunner = mockEditorRunner,
		})

		test.istrue(ok)
		test.isequal(3, editorCalls) -- Step 4 was skipped as requested
		test.istrue(os.isfile(outFile))
		test.isequal("cmake-bns.toml", path.getname(outFile))

		-- Populate Premake's backend directly from cmake-bns.toml in memory and run Oven + Validator
		p.api.reset()
		p.action.set("gmake")
		test.istrue(init.applyTomlToBackend(outFile))

		p.oven.bake()
		p.container.validate(p.api.rootContainer())

		local wks = p.global.getWorkspace("CalcWorkspace")
		test.isnotnil(wks)
		local appPrj = p.workspace.findproject(wks, "calc_app")
		test.isnotnil(appPrj)
		test.isequal("ConsoleApp", appPrj.kind)
		test.isequal("C++", appPrj.language)

		local dbgCfg = p.project.getconfig(appPrj, "Debug", "x86_64")
		test.isnotnil(dbgCfg)
		test.isequal("C++20", dbgCfg.cppdialect)
		test.isequal("Extra", dbgCfg.warnings)
		test.istrue(table.contains(dbgCfg.defines, "USE_FAST_MATH=1"))
		test.istrue(table.contains(dbgCfg.includedirs, path.join(tmpRoot, "libs/math/include")))
	end


	function suite.blankConfig_skipsInteractiveAndRoundTripsToBackend()
		-- Generate blank template even when C++ files exist (must NOT auto-populate)
		io.writefile(path.join(tmpRoot, "src/main.cpp"), "int main() { return 0; }\n")

		local okBlank, blankPath = init.writeBlankConfig({
			workDir        = tmpRoot,
			force          = true,
			nonInteractive = true,
		})
		test.istrue(okBlank)
		test.istrue(os.isfile(blankPath))
		test.isequal("cmake-bns.toml", path.getname(blankPath))

		local blankRaw = io.readfile(blankPath)
		local blankParsed, parseErr = p.toml.parse(blankRaw)
		test.isnil(parseErr)
		test.isequal("", blankParsed.workspace.name)
		test.isequal({}, blankParsed.workspace.modes)
		test.isequal("", blankParsed.targets[1].name)
		test.isequal("", blankParsed.targets[1].type)
		test.isequal("", blankParsed.targets[1].lang)
		test.isequal({}, blankParsed.targets[1].sources)
		test.isequal({}, blankParsed.targets[1].links)
		test.isfalse(blankParsed.compiler.warnings_as_errors)

		-- Unfilled blank template must fail validation cleanly on required fields
		local invalidState, valErrs = init.steps.validateUnifiedToml(blankParsed)
		test.isnil(invalidState)
		test.istrue(#valErrs >= 4)

		-- Fill ONLY the required fields + a couple optional fields in cmake-bns.toml
		local edited = blankRaw
			:gsub('name = ""', 'name = "BlankDemo"', 1)
			:gsub('name    = ""', 'name    = "demo_bin"', 1)
			:gsub('type    = ""', 'type    = "exe"', 1)
			:gsub('lang    = ""', 'lang    = "c++17"', 1)
			:gsub('sources = %[%]', 'sources = ["src/**.cpp"]', 1)
			:gsub('warnings           = ""', 'warnings           = "high"', 1)
		io.writefile(blankPath, edited)

		local okGen, luaPath = init.generateFromToml(blankPath, {
			workDir     = tmpRoot,
			skipBackend = true,
		})
		test.istrue(okGen)
		test.istrue(os.isfile(luaPath))

		p.api.reset()
		p.action.set("gmake")
		local prevDir = os.getcwd()
		os.chdir(tmpRoot)
		dofile(luaPath)
		os.chdir(prevDir)

		p.oven.bake()
		p.container.validate(p.api.rootContainer())

		local wks = p.global.getWorkspace("BlankDemo")
		test.isnotnil(wks)
		local prj = p.workspace.findproject(wks, "demo_bin")
		test.isnotnil(prj)
		local cfg = p.project.getconfig(prj, "Debug", "x86_64")
		test.isequal("C++17", cfg.cppdialect)
		test.isequal("High", cfg.warnings)
	end


	function suite.buildscan_importsCMakeOptionalFieldsEvenWhenWizardSkipsOptionalEditors()
		io.writefile(path.join(tmpRoot, "CMakeLists.txt"), [=[
cmake_minimum_required(VERSION 3.16)
project(EngineSuite)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_EXTENSIONS OFF)
add_compile_definitions(GLOBAL_FEATURE=1)
add_subdirectory(math)

add_executable(game_app src/main.cpp)
target_include_directories(game_app PRIVATE src SYSTEM vendor/inc)
target_compile_options(game_app PRIVATE -Werror -Wextra -fno-rtti)
target_link_libraries(game_app PRIVATE mathlib pthread)
]=])
		io.writefile(path.join(tmpRoot, "math/CMakeLists.txt"), [=[
add_library(mathlib STATIC vec.cpp)
target_include_directories(mathlib PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/include)
target_compile_definitions(mathlib PUBLIC MATH_SIMD=1)
]=])
		io.writefile(path.join(tmpRoot, "math/vec.cpp"), "int vec() { return 1; }\n")
		io.writefile(path.join(tmpRoot, "math/include/vec.hpp"), "#pragma once\nint vec();\n")
		io.writefile(path.join(tmpRoot, "src/main.cpp"), "int main() { return 0; }\n")
		os.mkdir(path.join(tmpRoot, "vendor/inc"))

		-- Answer "n" to all optional editor prompts (Steps 2, 3, 4) and "" to backend prompt:
		-- imported optional fields must STILL be automatically accepted!
		local answers = { "n", "n", "n", "" }
		local idx = 0
		local editorCalls = 0

		local ok, tomlPath = init.runWizard({
			workDir      = tmpRoot,
			force        = true,
			promptReader = function() idx = idx + 1; return answers[idx] or "" end,
			editorRunner = function() editorCalls = editorCalls + 1; return true end,
		})

		test.istrue(ok)
		test.isequal(1, editorCalls) -- Only Step 1 editor opened!
		test.isequal("cmake-bns.toml", path.getname(tomlPath))

		p.api.reset()
		p.action.set("gmake")
		test.istrue(init.applyTomlToBackend(tomlPath))

		p.oven.bake()
		p.container.validate(p.api.rootContainer())

		local wks = p.global.getWorkspace("EngineSuite")
		test.isnotnil(wks)
		local appPrj = p.workspace.findproject(wks, "game_app")
		test.isnotnil(appPrj)
		local cfg = p.project.getconfig(appPrj, "Debug", "x86_64")
		test.isequal("C++17", cfg.cppdialect)
		test.istrue(table.contains(cfg.defines, "GLOBAL_FEATURE=1"))
		test.istrue(table.contains(cfg.defines, "MATH_SIMD=1")) -- inherited via PUBLIC export!
		test.istrue(table.contains(cfg.links, "mathlib"))
		test.istrue(table.contains(cfg.links, "pthread"))
		test.istrue(table.contains(cfg.includedirs, path.join(tmpRoot, "math/include")))
		test.istrue(table.contains(cfg.externalincludedirs, path.join(tmpRoot, "vendor/inc")))
	end


	function suite.buildscan_importsMakefileDefinesDialectAndLibs()
		io.writefile(path.join(tmpRoot, "foo.c"), "int main(void) { return 0; }\n")
		io.writefile(path.join(tmpRoot, "util.c"), "int util(void) { return 1; }\n")
		io.writefile(path.join(tmpRoot, "unused_win32.c"), "#error should not be included\n")
		io.writefile(path.join(tmpRoot, "Makefile"), [=[
CC = clang
CFLAGS = -std=gnu99 -O2 -Wall -W -Wno-unused-parameter
CPPFLAGS = -DAPP_VERSION='"1.2.3"' -D_GNU_SOURCE -I.
LIBS = -lm -lpthread
OBJS = foo.o util.o

mytool: $(OBJS)
	$(CC) $(CFLAGS) -o $@ $(OBJS) $(LIBS)
]=])

		local okToml, tomlPath = init.importExistingBuild({
			workDir  = tmpRoot,
			emitToml = true,
			force    = true,
		})
		test.istrue(okToml)

		local okLua, luaPath = init.generateFromToml(tomlPath, {
			workDir     = tmpRoot,
			skipBackend = true,
		})
		test.istrue(okLua)

		p.api.reset()
		p.action.set("gmake")
		local prevDir = os.getcwd()
		os.chdir(tmpRoot)
		dofile(luaPath)
		os.chdir(prevDir)

		p.oven.bake()
		p.container.validate(p.api.rootContainer())

		local wks = p.global.getWorkspace("mytool")
		test.isnotnil(wks)
		local prj = p.workspace.findproject(wks, "mytool")
		test.isnotnil(prj)
		local cfg = p.project.getconfig(prj, "Release", "x86_64")
		test.isequal("gnu99", cfg.cdialect)
		test.isequal("Extra", cfg.warnings)
		test.istrue(table.contains(cfg.defines, 'APP_VERSION="1.2.3"'))
		test.istrue(table.contains(cfg.defines, "_GNU_SOURCE"))
		test.istrue(table.contains(cfg.links, "m"))
		test.istrue(table.contains(cfg.links, "pthread"))
		test.isequal(2, #cfg.files) -- exact 2 .c files from OBJS, NOT unused_win32.c!
	end


	function suite.tomlFirst_directBackendExecutionPopulatesWithoutLuaFile()
		io.writefile(path.join(tmpRoot, "src/main.cpp"), "int main() { return 0; }\n")
		local tomlPath = path.join(tmpRoot, "cmake-bns.toml")
		io.writefile(tomlPath, [=[
[workspace]
name = "DirectTomlApp"
build_dir = "build"
modes = ["debug", "release"]
archs = ["x86_64"]

[[targets]]
name = "runner"
type = "exe"
lang = "c++20"
sources = ["src/**.cpp"]
]=])

		local ok, err = init.runBackend("gmake", tomlPath)
		test.istrue(ok)
		test.isnil(err)
		-- Build files generated directly from cmake-bns.toml with NO intermediate cmake-bns.lua!
		test.istrue(os.isfile(path.join(tmpRoot, "build/Makefile")))
		test.isfalse(os.isfile(path.join(tmpRoot, "cmake-bns.lua")))
	end


	function suite.editMode_updatesExistingTomlViaHumanReadablePrompts()
		io.writefile(path.join(tmpRoot, "src/main.cpp"), "int main() { return 0; }\n")
		io.writefile(path.join(tmpRoot, "libs/core/core.cpp"), "int core() { return 42; }\n")
		io.writefile(path.join(tmpRoot, "libs/core/include/core.hpp"), "#pragma once\nint core();\n")

		local tomlPath = path.join(tmpRoot, "cmake-bns.toml")
		io.writefile(tomlPath, [=[
[workspace]
name = "InitialApp"
build_dir = "build"
modes = ["debug", "release"]
archs = ["x86_64"]

[[targets]]
name = "app"
type = "exe"
lang = "c++17"
sources = ["src/**.cpp"]
links = ["m"]
]=])

		-- Drive interactive `cmake-bns edit` menu:
		-- 1) [3] Add a new target:
		--      name="corelib", type="3" (static_lib), lang="5" (c++20),
		--      sources="libs/core/**.cpp", includes="libs/core/include", links="", public_includes="libs/core/include"
		-- 2) [2] Edit target -> select "1" (app) -> [1] Core settings:
		--      name="" (keep), type="" (keep), lang="5" (upgrade to c++20)
		--    then [3] Libraries & exports:
		--      links="+corelib +pthread" (incremental add!), lib_dirs="", linux_links="", windows_links="", macos_links=""
		--    then "b" (back to main menu)
		-- 3) [6] Compiler & platform options:
		--      warnings="5" (extra), -Werror="y", LTO="y", sanitizers="address",
		--      rtti="" (default), exceptions="" (default), static_runtime="", OS overrides="n"
		-- 4) "s" (save & finish), "" (skip backend prompt)
		local script = {
			"3",
			"corelib", "3", "5", "libs/core/**.cpp", "libs/core/include", "", "libs/core/include",
			"2",
			"1",
			"1", "", "", "5",
			"3", "+corelib +pthread", "", "", "", "",
			"b",
			"6",
			"5", "y", "y", "address", "", "", "", "n",
			"s", ""
		}
		local idx = 0
		local okEdit, savedPath = p.init.edit.runEdit({
			workDir      = tmpRoot,
			promptReader = function()
				idx = idx + 1
				return script[idx]
			end,
		})

		test.istrue(okEdit)
		test.isequal(tomlPath, savedPath)

		-- Verify saved cmake-bns.toml round-trips directly into Premake's backend
		p.api.reset()
		p.action.set("gmake")
		test.istrue(init.applyTomlToBackend(savedPath))
		p.oven.bake()
		p.container.validate(p.api.rootContainer())

		local wks = p.global.getWorkspace("InitialApp")
		test.isnotnil(wks)
		local corePrj = p.workspace.findproject(wks, "corelib")
		local appPrj  = p.workspace.findproject(wks, "app")
		test.isnotnil(corePrj)
		test.isnotnil(appPrj)
		test.isequal("StaticLib", corePrj.kind)

		local appDbg = p.project.getconfig(appPrj, "Debug", "x86_64")
		test.isequal("C++20", appDbg.cppdialect)
		test.isequal("Extra", appDbg.warnings)
		test.istrue(table.contains(appDbg.links, "m"))
		test.istrue(table.contains(appDbg.links, "corelib"))
		test.istrue(table.contains(appDbg.links, "pthread"))
		test.istrue(table.contains(appDbg.includedirs, path.join(tmpRoot, "libs/core/include")))
	end


	function suite.editMode_fillsBlankTemplateRequiredFieldsThenSaves()
		io.writefile(path.join(tmpRoot, "src/hello.c"), "int main(void) { return 0; }\n")
		local okBlank, blankPath = init.writeBlankConfig({
			workDir        = tmpRoot,
			force          = true,
			nonInteractive = true,
		})
		test.istrue(okBlank)

		-- Opening `edit` on an unfilled `--blank` template immediately prompts for missing required fields:
		-- Workspace: name="HelloC", build_dir="" (keep "build"), modes="" (keep debug, release), archs="" (keep x86_64), subprojects=""
		-- Target[1]: name="hello", type="1" (exe), lang="2" (c17), sources="src/**.c"
		-- Main menu: "s" (save), "" (skip backend)
		local answers = {
			"HelloC", "", "", "", "",
			"hello", "1", "2", "src/**.c",
			"s", ""
		}
		local idx = 0
		local okEdit = p.init.edit.runEdit({
			workDir      = tmpRoot,
			promptReader = function()
				idx = idx + 1
				return answers[idx]
			end,
		})
		test.istrue(okEdit)

		p.api.reset()
		p.action.set("gmake")
		test.istrue(init.applyTomlToBackend(blankPath))
		p.oven.bake()
		p.container.validate(p.api.rootContainer())

		local wks = p.global.getWorkspace("HelloC")
		test.isnotnil(wks)
		local prj = p.workspace.findproject(wks, "hello")
		test.isnotnil(prj)
		local cfg = p.project.getconfig(prj, "Debug", "x86_64")
		test.isequal("C17", cfg.cdialect)
	end


	function suite.scanner_ignoresCommentsAuxTestDirsAndClassifiesWinMain()
		-- Library source mentions `main()` in comments, string literals, and member calls
		io.writefile(path.join(tmpRoot, "src/engine.cpp"), [=[
// Initialize engine from main(int argc, char** argv)
/* Typical caller: int main() */
const char* msg = "failed inside int main()";
struct Runner { int main() { return 0; } };
int run_engine() { Runner r; return r.main(); }
]=])
		io.writefile(path.join(tmpRoot, "include/engine.h"), "#pragma once\nint run_engine();\n")
		-- Auxiliary test & CLion build dirs have real `int main()` that must not pollute primary target
		io.writefile(path.join(tmpRoot, "tests/test_engine.cpp"), "int main() { return 0; }\n")
		io.writefile(path.join(tmpRoot, "examples/demo.cpp"), "int main() { return 0; }\n")
		io.writefile(path.join(tmpRoot, "cmake-build-debug/CompilerId.cpp"), "int main() { return 0; }\n")

		local scan = init.scanner.scanDirectory(tmpRoot)
		test.istrue(scan.found)
		test.isequal("static_lib", scan.targetType)
		test.isequal(1, scan.sourceCount)
		test.isequal(1, scan.headerCount)
		test.isequal({ "include/**.h", "src/**.cpp" }, scan.sources)
		test.isequal({ "include" }, scan.includes)

		-- Verify WinMain entry point is classified as `gui`
		local guiRoot = path.join(tmpRoot, "win_gui")
		io.writefile(path.join(guiRoot, "src/win_app.cpp"), "int __stdcall WinMain(void* hInst, void* hPrev, char* cmd, int show) { return 0; }\n")
		local guiScan = init.scanner.scanDirectory(guiRoot)
		test.istrue(guiScan.found)
		test.isequal("gui", guiScan.targetType)
	end


	function suite.buildscan_makefileSubdirsWildcardPatsubstAndAutomakePrefixes()
		io.writefile(path.join(tmpRoot, "common.mk"), "COMMON_DEFS = -DUSE_COMMON_MK=1\n")
		io.writefile(path.join(tmpRoot, "Makefile"), [=[
PACKAGE_NAME = MultiMakePkg
include common.mk
CPPFLAGS = $(COMMON_DEFS)
SUBDIRS = lib src tests
]=])
		io.writefile(path.join(tmpRoot, "lib/Makefile"), [=[
SRCS := $(wildcard *.c)
OBJS := $(patsubst %.c,%.o,$(SRCS))

.PHONY: clean
libcore.a: $(OBJS)
	ar rcs $@ $(OBJS)
]=])
		io.writefile(path.join(tmpRoot, "src/Makefile"), [=[
bin_PROGRAMS = runner
runner_SOURCES = cli.c
runner_OBJECTS = runner-cli.$(OBJEXT)
runner_CFLAGS = -Wall -Wextra -Werror -Wno-unused-function
runner_LDADD = ../lib/libcore.a -lm
]=])
		io.writefile(path.join(tmpRoot, "lib/core.c"), "int core_fn(void) { return 7; }\n")
		io.writefile(path.join(tmpRoot, "src/cli.c"), "int core_fn(void); int main(void) { return core_fn(); }\n")
		io.writefile(path.join(tmpRoot, "tests/Makefile"), "bin_PROGRAMS = ignored_test\nignored_test_SOURCES = t.c\n")
		io.writefile(path.join(tmpRoot, "tests/t.c"), "int main(void) { return 0; }\n")

		local imported = init.buildscan.detect(tmpRoot)
		test.isnotnil(imported)
		test.isequal("MultiMakePkg", imported.step1.workspace.name)
		test.isequal(2, #imported.step1.targets)
		test.isequal("core", imported.step1.targets[1].name)
		test.isequal("static_lib", imported.step1.targets[1].rawType)
		test.isequal({ "lib/core.c" }, imported.step1.targets[1].sources)

		test.isequal("runner", imported.step1.targets[2].name)
		test.isequal("exe", imported.step1.targets[2].rawType)
		test.isequal({ "src/cli.c" }, imported.step1.targets[2].sources)
		test.istrue(table.contains(imported.step2.deps.runner.links, "core"))
		test.istrue(table.contains(imported.step2.deps.runner.links, "m"))
		test.istrue(table.contains(imported.step3.targetOverrides.runner.defines, "USE_COMMON_MK=1"))
		test.istrue(table.contains(imported.step3.targetOverrides.runner.compilerFlags, "-Werror"))
		test.isequal(0, #imported.step3.targetOverrides.runner.linkerFlags)
	end


	function suite.buildscan_cmakeCrossPlatformBranchesPropertiesAndImportedTargets()
		io.writefile(path.join(tmpRoot, "CMakeLists.txt"), [=[
cmake_minimum_required(VERSION 3.20)
project(CrossPlatformSuite VERSION 1.0 LANGUAGES CXX)

add_library(core_impl STATIC src/core.cpp)
add_library(MySuite::core ALIAS core_impl)

add_executable(client src/main.cpp)
set_target_properties(client PROPERTIES
    CXX_STANDARD 20
    CXX_EXTENSIONS OFF
    INTERPROCEDURAL_OPTIMIZATION ON
)
target_compile_options(client PRIVATE $<$<COMPILE_LANGUAGE:CXX>:-Wextra -Werror>)
target_link_libraries(client PRIVATE
    MySuite::core
    ZLIB::ZLIB
    OpenSSL::SSL
    nlohmann_json::nlohmann_json
    ${CMAKE_DL_LIBS}
)

if(WIN32)
    add_compile_definitions(WIN32_LEAN_AND_MEAN)
    target_sources(client PRIVATE src/plat_win32.cpp)
    target_link_libraries(client PRIVATE ws2_32)
elseif(APPLE)
    target_sources(client PRIVATE src/plat_mac.cpp)
    target_link_libraries(client PRIVATE "-framework Cocoa")
else()
    target_sources(client PRIVATE src/plat_linux.cpp)
    target_link_libraries(client PRIVATE pthread)
endif()
]=])
		io.writefile(path.join(tmpRoot, "src/core.cpp"), "int core() { return 1; }\n")
		io.writefile(path.join(tmpRoot, "src/main.cpp"), "int main() { return 0; }\n")
		io.writefile(path.join(tmpRoot, "src/plat_win32.cpp"), "int plat() { return 1; }\n")
		io.writefile(path.join(tmpRoot, "src/plat_mac.cpp"), "int plat() { return 2; }\n")
		io.writefile(path.join(tmpRoot, "src/plat_linux.cpp"), "int plat() { return 3; }\n")

		local imported = init.buildscan.detect(tmpRoot)
		test.isnotnil(imported)
		test.isequal("CrossPlatformSuite", imported.step1.workspace.name)
		test.isequal(2, #imported.step1.targets)

		local clientTarget = imported.step1.targets[2]
		test.isequal("client", clientTarget.name)
		test.isequal("c++20", clientTarget.langKey)
		-- On Linux host, only plat_linux.cpp is added (never plat_win32.cpp or plat_mac.cpp)
		if os.istarget("linux") then
			test.istrue(table.contains(clientTarget.sources, "src/plat_linux.cpp"))
			test.isfalse(table.contains(clientTarget.sources, "src/plat_win32.cpp"))
			test.isfalse(table.contains(clientTarget.sources, "src/plat_mac.cpp"))
		end

		-- Cross-platform OS link branches & imported targets are all preserved
		local cdeps = imported.step2.deps.client
		test.istrue(table.contains(cdeps.links, "core_impl"))
		test.istrue(table.contains(cdeps.links, "z"))
		test.istrue(table.contains(cdeps.links, "ssl"))
		test.istrue(table.contains(cdeps.windowsLinks, "ws2_32"))
		test.istrue(table.contains(cdeps.macosLinks, "Cocoa.framework"))
		test.istrue(table.contains(cdeps.linuxLinks, "pthread"))
		test.istrue(table.contains(cdeps.linuxLinks, "dl"))
		test.istrue(table.contains(imported.step3.platforms.windows.defines, "WIN32_LEAN_AND_MEAN"))
	end


	function suite.reconcileImportedState_preservesDataAcrossTargetRenameAndPrunesDeletedSibling()
		local imported = {
			step1 = {
				workspace = { name = "Demo", buildDir = "build", modes = { "Debug", "Release" }, archs = { "x86_64" } },
				targets = {
					{ name = "old_lib", rawType = "static_lib", kind = "StaticLib", sources = { "lib/a.c" }, includes = { "lib" } },
					{ name = "dead_lib", rawType = "static_lib", kind = "StaticLib", sources = { "dead/d.c" }, includes = {} },
					{ name = "old_app", rawType = "exe", kind = "ConsoleApp", sources = { "src/main.c" }, includes = {} },
				}
			},
			step2 = {
				exports = {
					old_lib  = { publicIncludes = { "lib" }, publicDefines = { "LIB_API=1" } },
					dead_lib = { publicIncludes = { "dead" }, publicDefines = {} },
				},
				deps = {
					old_lib  = { links = {}, systemIncludes = {}, libDirs = {}, windowsLinks = {}, linuxLinks = {}, macosLinks = {} },
					dead_lib = { links = {}, systemIncludes = {}, libDirs = {}, windowsLinks = {}, linuxLinks = {}, macosLinks = {} },
					old_app  = { links = { "old_lib", "dead_lib", "m" }, systemIncludes = {}, libDirs = {}, windowsLinks = {}, linuxLinks = {}, macosLinks = {} },
				},
				subprojects = {},
			},
			step3 = {
				compiler = {},
				platforms = {},
				targetOverrides = {
					old_app = { defines = { "KEEP_ME=1" }, excludeSources = {}, compilerFlags = { "-Wall" }, linkerFlags = {} },
				},
			},
			step4 = { debug = {}, hooks = {} },
		}

		-- User renames `old_lib` -> `new_lib`, `old_app` -> `new_app`, and deletes `dead_lib` in Step 1
		local editedStep1, errs = init.steps.validateStep1(p.toml.parse([=[
[workspace]
name = "Demo"

[[targets]]
name = "new_lib"
type = "static_lib"
lang = "c17"
sources = ["lib/a.c"]

[[targets]]
name = "new_app"
type = "exe"
lang = "c17"
sources = ["src/main.c"]
]=]))
		test.isnil(errs)

		local s2, s3 = init.steps.reconcileImportedState(editedStep1, imported)
		test.isnotnil(s2.exports.new_lib)
		test.isequal({ "LIB_API=1" }, s2.exports.new_lib.publicDefines)
		test.isnil(s2.exports.dead_lib)
		test.isequal({ "new_lib", "m" }, s2.deps.new_app.links)
		test.isequal({ "KEEP_ME=1" }, s3.targetOverrides.new_app.defines)
	end


	function suite.buildscan_cascadesThroughMesonVcxprojCompileCommandsAndCMakeMacros()
		-- 1) Meson (`meson.build`) fallback
		local mesonDir = path.join(tmpRoot, "meson_proj")
		io.writefile(path.join(mesonDir, "meson.build"), [=[
project('meson_demo', 'c', default_options : ['c_std=c11', 'warning_level=3', 'werror=true'])
inc = include_directories('include')
zlib_dep = dependency('zlib')
util_lib = static_library('util', 'src/util.c', include_directories : inc)
executable('demo_cli', 'src/main.c', include_directories : inc, link_with : [util_lib], dependencies : [zlib_dep])
]=])
		io.writefile(path.join(mesonDir, "include/util.h"), "int util(void);\n")
		io.writefile(path.join(mesonDir, "src/util.c"), "int util(void) { return 42; }\n")
		io.writefile(path.join(mesonDir, "src/main.c"), "#include \"util.h\"\nint main(void) { return util(); }\n")

		local mesonState = init.buildscan.detect(mesonDir)
		test.isnotnil(mesonState)
		test.isequal("meson_demo", mesonState.step1.workspace.name)
		test.isequal(2, #mesonState.step1.targets)
		test.isequal("c11", mesonState.step1.targets[2].langKey)
		test.isequal("Extra", mesonState.step3.compiler.warnings)
		test.istrue(mesonState.step3.compiler.warningsAsErrors)
		test.istrue(table.contains(mesonState.step2.deps.demo_cli.links, "util"))
		test.istrue(table.contains(mesonState.step2.deps.demo_cli.links, "z"))

		-- 2) Visual Studio (`.vcxproj`) fallback
		local vsDir = path.join(tmpRoot, "vs_proj")
		io.writefile(path.join(vsDir, "App.vcxproj"), [=[
<Project xmlns="http://schemas.microsoft.com/developer/msbuild/2003">
  <PropertyGroup>
    <ConfigurationType>Application</ConfigurationType>
    <LanguageStandard>stdcpp20</LanguageStandard>
  </PropertyGroup>
  <ItemDefinitionGroup>
    <ClCompile>
      <AdditionalIncludeDirectories>$(ProjectDir)inc;%(AdditionalIncludeDirectories)</AdditionalIncludeDirectories>
      <PreprocessorDefinitions>WIN32;APP_FEATURE=1;%(PreprocessorDefinitions)</PreprocessorDefinitions>
    </ClCompile>
    <Link>
      <AdditionalDependencies>ws2_32.lib;kernel32.lib;%(AdditionalDependencies)</AdditionalDependencies>
    </Link>
  </ItemDefinitionGroup>
  <ItemGroup>
    <ClCompile Include="src\main.cpp" />
    <ClInclude Include="inc\app.hpp" />
  </ItemGroup>
</Project>
]=])
		io.writefile(path.join(vsDir, "src/main.cpp"), "int main() { return 0; }\n")
		io.writefile(path.join(vsDir, "inc/app.hpp"), "#pragma once\n")

		local vsState = init.buildscan.detect(vsDir)
		test.isnotnil(vsState)
		test.isequal("App", vsState.step1.targets[1].name)
		test.isequal("c++20", vsState.step1.targets[1].langKey)
		test.istrue(table.contains(vsState.step1.targets[1].includes, "inc"))
		test.istrue(table.contains(vsState.step3.targetOverrides.App.defines, "APP_FEATURE=1"))
		test.istrue(table.contains(vsState.step2.deps.App.windowsLinks, "ws2_32"))
		test.isfalse(table.contains(vsState.step2.deps.App.windowsLinks, "kernel32"))

		-- 3) compile_commands.json fallback
		local ccDir = path.join(tmpRoot, "cc_proj")
		io.writefile(path.join(ccDir, "src/app.cpp"), "int main() { return 0; }\n")
		io.writefile(path.join(ccDir, "build/compile_commands.json"), string.format([=[
[
  {
    "directory": "%s",
    "command": "clang++ -std=c++23 -DFROM_COMPDB=1 -Icustom_inc -c src/app.cpp -o build/app.o",
    "file": "src/app.cpp"
  }
]
]=], ccDir:gsub("\\", "/")))

		local ccState = init.buildscan.detect(ccDir)
		test.isnotnil(ccState)
		test.isequal("exe", ccState.step1.targets[1].rawType)
		test.isequal("c++23", ccState.step1.targets[1].langKey)
		test.istrue(table.contains(ccState.step3.targetOverrides.cc_proj.defines, "FROM_COMPDB=1"))
		test.istrue(table.contains(ccState.step1.targets[1].includes, "custom_inc"))

		-- 4) CMake custom user `macro(...)` wrapper around add_executable
		local macroDir = path.join(tmpRoot, "cmake_macro")
		io.writefile(path.join(macroDir, "CMakeLists.txt"), [=[
project(MacroSuite)
macro(define_my_tool tool_name)
    add_executable(${tool_name} ${ARGN})
    target_compile_definitions(${tool_name} PRIVATE MACRO_DEFINED=1)
endmacro()
define_my_tool(custom_cli src/cli.cpp)
]=])
		io.writefile(path.join(macroDir, "src/cli.cpp"), "int main() { return 0; }\n")

		local macroState = init.buildscan.detect(macroDir)
		test.isnotnil(macroState)
		test.isequal("custom_cli", macroState.step1.targets[1].name)
		test.istrue(table.contains(macroState.step3.targetOverrides.custom_cli.defines, "MACRO_DEFINED=1"))
	end


	function suite.scanner_solvesNestedIncludesInfersLibsAndSplitsMultipleMains()
		local multiDir = path.join(tmpRoot, "multi_net")
		io.writefile(path.join(multiDir, "vendor/proto/nested/wire.h"), "#pragma once\nint wire_ping(void);\n")
		io.writefile(path.join(multiDir, "src/wire.c"), "#include \"wire.h\"\n#include <math.h>\nint wire_ping(void) { return 0; }\n")
		io.writefile(path.join(multiDir, "src/client.c"), "#include \"wire.h\"\n#include <pthread.h>\n#include <zlib.h>\nint main(void) { return wire_ping(); }\n")
		io.writefile(path.join(multiDir, "src/server.c"), "#include \"wire.h\"\n#include <pthread.h>\nint main(void) { return wire_ping(); }\n")

		local okImport, tomlPath = init.importExistingBuild({
			workDir     = multiDir,
			emitToml    = true,
			skipBackend = true,
			force       = true,
		})
		test.istrue(okImport)

		local state = init.loadTomlState(tomlPath)
		test.isnotnil(state)
		-- Automatically created 3 targets: shared `multi_net_common` static_lib + `client` exe + `server` exe!
		test.isequal(3, #state.step1.targets)
		test.isequal("multi_net_common", state.step1.targets[1].name)
		test.isequal("StaticLib", state.step1.targets[1].kind)
		test.isequal("client", state.step1.targets[2].name)
		test.isequal("server", state.step1.targets[3].name)
		-- Solved `#include "wire.h"` -> `vendor/proto/nested`!
		test.istrue(table.contains(state.step1.targets[1].includes, "vendor/proto/nested"))
		-- Inferred `<zlib.h>`, `<pthread.h>`, `<math.h>` + sibling `multi_net_common` link!
		test.istrue(table.contains(state.step2.deps.client.links, "multi_net_common"))
		test.istrue(table.contains(state.step2.deps.client.links, "z"))
		test.istrue(table.contains(state.step2.deps.client.linuxLinks, "pthread"))
		test.istrue(table.contains(state.step2.deps.client.linuxLinks, "m"))
	end


	function suite.minimalForgivingToml_infersOmittedFieldsAndExpandsDirectorySources()
		local minDir = path.join(tmpRoot, "minimal_app")
		io.writefile(path.join(minDir, "src/hello.cpp"), "int main() { return 0; }\n")
		local tomlPath = path.join(minDir, "cmake-bns.toml")
		-- Ultra-minimal 2-line TOML with scalar string directory source and omitted workspace/name/type/lang!
		io.writefile(tomlPath, [=[
[[targets]]
sources = "src"
]=])

		p.api.reset()
		p.action.set("gmake")
		test.istrue(init.applyTomlToBackend(tomlPath))
		p.oven.bake()
		p.container.validate(p.api.rootContainer())

		local wks = nil
		for w in p.global.eachWorkspace() do wks = w; break end
		test.isnotnil(wks)
		local prj = wks.projects[1]
		test.isnotnil(prj)
		test.isequal("ConsoleApp", prj.kind)
		test.isequal("C++", prj.language)
		local cfg = nil
		for c in p.project.eachconfig(prj) do cfg = c; break end
		test.isnotnil(cfg)
		test.isequal(1, #cfg.files)
	end
