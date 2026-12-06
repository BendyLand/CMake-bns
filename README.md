# cmake-bns

> **Fork Notice:** `cmake-bns` is a custom fork of [**Premake 5 (`premake/premake-core`)**](https://github.com/premake/premake-core). It retains 100% of Premake's build-file generation backends (`gmake`, `ninja`, `vs2022`, `xcode4`, `codelite`, `compilecommands`, etc.) and Lua scripting engine while making **`cmake-bns.toml`** the primary, self-documenting project configuration—complete with an **interactive human-readable `edit` mode**, a **guided `$EDITOR` setup wizard**, and an **existing CMake / Makefile importer**.

---

## Overview

Upstream Premake uses imperative Lua scripts to configure workspaces and targets. While flexible, writing or updating a configuration typically requires looking up Premake's API documentation to know which fields are required, what valid values they accept, and how filters and usage requirements are structured.

`cmake-bns` puts a clean, declarative **`cmake-bns.toml`** front-end in front of Premake's backends and populates the backend directly from `cmake-bns.toml` every time you generate build files:

- **TOML-First Backend Pipeline:** `cmake-bns.toml` is the primary source of truth. Running `cmake-bns gmake`, `cmake-bns ninja`, or `cmake-bns vs2022` parses `cmake-bns.toml` and populates Premake's backend directly in memory—no intermediate `.lua` file required (though `--emit-lua` / `--from` can export one anytime).
- **Interactive `edit` Mode (`cmake-bns edit`):** Update any part of an existing `cmake-bns.toml` (add/modify/remove targets, tweak C/C++ standards, incrementally `+add`/`-remove` libraries or defines, toggle sanitizers/LTO/warnings, or fill in a `--blank` config) through plain-English menus and numbered choices.
- **Guided `$EDITOR` Wizard (`cmake-bns init`):** `git commit`-style staged TOML skeletons in `$VISUAL` / `$EDITOR` with inline comments showing valid choices, only prompting for optional stages if you need them.
- **Blank Self-Documenting Config (`cmake-bns init --blank`):** Skip interactive prompts and emit a single `cmake-bns.toml` divided into `# --- REQUIRED ---` and `# --- OPTIONAL ---` sections.
- **Existing Build System & Source Import:** Cascades automatically through Autotools/GNU `Makefile`s, `CMakeLists.txt` (including custom macros/functions), `Makefile.am`, `Makefile.in`, `meson.build`, Visual Studio `.sln`/`.vcxproj`, `compile_commands.json`, subdirectory build files, and deep C/C++ `#include` graph scanning (solving non-standard header roots, inferring system/3rd-party libraries, and splitting multi-`main()` projects into separate targets).
- **One-Command Build & Run (`cmake-bns build` / `cmake-bns run`):** Drop into any existing or brand-new C/C++ folder and run `cmake-bns build` (or `cmake-bns run`) to auto-detect, configure, generate native build files, and compile/execute in one step.

---

## Building from Source

Build the standalone `cmake-bns` binary (with all Lua modules embedded) using the bootstrap scripts:

```bash
# Linux / macOS / BSD
./Bootstrap.sh

# Windows (Developer Command Prompt)
Bootstrap.bat
```

The resulting executable is written to `bin/release/cmake-bns` (or `bin\release\cmake-bns.exe` on Windows).

If you modify any `.lua` files under `src/`, re-embed them and rebuild:

```bash
./bin/release/cmake-bns embed
make -C build/bootstrap config=release
```

Run the test suite:

```bash
./bin/release/cmake-bns test
```

---

## Usage & Workflows

### 1. Create a Configuration (`cmake-bns init`)

```bash
# Guided $EDITOR wizard (writes cmake-bns.toml):
cmake-bns init

# Or skip interactive prompts and write a blank template:
cmake-bns init --blank

# Or import an existing CMakeLists.txt / Makefile into cmake-bns.toml:
cmake-bns init --import
```

### 2. Update a Configuration Interactively (`cmake-bns edit`)

Run `cmake-bns edit` (aliases: `configure`, `config`) anytime to update `cmake-bns.toml` via human-readable prompts:

```bash
cmake-bns edit
# Or edit and immediately regenerate native build files:
cmake-bns edit --backend=gmake
```

- Press `Enter` at any prompt to keep the current value.
- Pick enums (`exe` / `static_lib` / `shared_lib`, `c17` / `c++20`, warning levels, RTTI/exceptions) by number.
- Update lists incrementally with `+item` / `-item` (e.g. `+pthread +m -ssl`) or replace them with a comma/space-separated list.
- Also works directly on an unfilled `cmake-bns init --blank` file by guiding you through the missing required fields first.

### 3. Generate Native Build Files or Compile Directly

Invoke `cmake-bns` with zero arguments to generate native build files for your host's default backend, pick a specific backend (friendly aliases like `make`, `vs`, `xcode`, `clangd` also work), or compile/run directly:

```bash
cmake-bns                  # Auto-selects default host backend (gmake / vs2022 / ninja)
cmake-bns build            # Auto-configure (if needed) + generate + compile
cmake-bns run              # Auto-configure + compile + launch executable
cmake-bns gmake
cmake-bns ninja
cmake-bns vs2022
cmake-bns xcode4
cmake-bns compilecommands
```

---

## Front-End CLI Options

| Flag / Action | Description |
| :--- | :--- |
| `cmake-bns` | Generate native build files using the host's default backend (prompts 1-keypress auto-setup if unconfigured). |
| `cmake-bns build` | Auto-configure (if needed), generate build files, and invoke the native compiler/build tool. |
| `cmake-bns run` | Auto-configure (if needed), compile, and execute the workspace's runnable binary. |
| `cmake-bns init` (or `wizard`) | Launch the interactive `$EDITOR` TOML wizard to create `cmake-bns.toml` (falls back to `edit` if no `$EDITOR` is found). |
| `cmake-bns edit` (or `configure`) | Interactively update `cmake-bns.toml` via human-readable menus and prompts. |
| `--mode=MODE` | Select build configuration (`debug`, `release`, etc.) for `cmake-bns build` / `run`. |
| `--target=NAME` | Build or run a specific target during `cmake-bns build` / `run`. |
| `--blank` | Skip interactive prompts and write a blank `cmake-bns.toml` with `# --- REQUIRED ---` and `# --- OPTIONAL ---` sections. |
| `--import` | Scan existing CMake / Makefile / Meson / `.vcxproj` / `compile_commands.json` structure and write `cmake-bns.toml`. |
| `--auto` | Non-interactively scan existing build files (or directory sources/`#include`s) and write `cmake-bns.toml`. |
| `--open-editor` | Open `cmake-bns.toml` directly in `$EDITOR` with validation retry during `cmake-bns edit`. |
| `--emit-lua` | Also write a standalone `cmake-bns.lua` script alongside `cmake-bns.toml`. |
| `--from=FILE` | Export a standalone `cmake-bns.lua` script from `FILE` (e.g. `cmake-bns.toml`). |
| `--backend=ACTION` | Immediately invoke backend `ACTION` (`gmake`, `ninja`, `vs2022`, `xcode4`, `compilecommands`) after `init` or `edit`. |
| `--editor=CMD` | Override `$CMAKE_BNS_EDITOR` / `$VISUAL` / `$EDITOR` for TOML editor steps. |
| `--force` | Overwrite an existing `cmake-bns.toml` or `cmake-bns.lua` without confirmation. |
| `--file=FILE` | Pass a custom `.toml` or `.lua` configuration file to any action. |

---

## Upstream Premake Compatibility

Full compatibility with Lua project scripts (`cmake-bns.lua`, with automatic fallback to `premake5.lua` / `premake4.lua` for subprojects) and Premake modules is preserved:

* **Upstream Repository:** [github.com/premake/premake-core](https://github.com/premake/premake-core)
* **Upstream Documentation:** [premake.github.io/docs](https://premake.github.io/docs/)
* **Upstream Issue Tracker:** [github.com/premake/premake-core/issues](https://github.com/premake/premake-core/issues)

---

## License

[BSD 3-Clause](https://opensource.org/licenses/BSD-3-Clause) (same license as upstream Premake).

The Lua language and runtime library is &copy; TeCGraf, PUC-Rio.
See their website at http://www.lua.org/
