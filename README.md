# Atlas

**Atlas is a fast command-line tool for exploring and understanding software projects.**

Atlas analyzes a codebase and builds a map of its **structure, composition, and dependencies**, giving developers a quick overview of what a project contains and how it is put together.

<p align="center">
  <img src="https://img.shields.io/badge/status-in_development-orange?style=for-the-badge" alt="Status">
  <img src="https://img.shields.io/badge/version-0.3.0-blue?style=for-the-badge" alt="Version">
  <a href="https://vlang.io/"><img src="https://img.shields.io/badge/language-Vlang-5C6BC0?style=for-the-badge&logo=v" alt="V"></a>
  <a href="https://github.com/ChrizzzDev/Atlas/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/ChrizzzDev/Atlas/ci.yml?branch=main&style=for-the-badge&label=CI" alt="CI"></a>
  <img src="https://img.shields.io/badge/license-MIT-green?style=for-the-badge" alt="License">
</p>

---

## What is Atlas?

Large codebases can become difficult to understand.

Before changing a project, developers often need to answer simple questions:

* How large is this project?
* What languages does it use?
* How many files and lines does it contain?
* How is the directory hierarchy organized?
* What internal and external dependencies does each file have?
* What parts of the project are the largest?

Atlas answers these questions directly from the command line.

```bash
atlas .
```

### Example

```text
ATLAS 🗺️
────────────────────
Project      atlas
Root         /home/ttomer/projects/atlas
Files        26
Directories  0
Size         48.20 KB
Lines        2 140

Languages
  V      21 files (80.77%)
  Other  5 files (19.23%)
```

The goal is simple:

> **Understand the project before diving into the code.**

---

## Why Atlas?

Modern development environments provide powerful tools for working with individual files and symbols.

Atlas approaches the problem from a different direction. Instead of asking *"What does this function do?"*, Atlas starts with:

> **"What is this project made of, and how is it put together?"**

Atlas is not intended to replace IDEs, linters, formatters, or version control systems. It is a lightweight, zero-dependency **codebase exploration and intelligence tool** built for speed.

---

## Features

### Current (`v0.3.0`)

* **Fast project scanning** — Parallel worker pool, Linux `openat`/`read` fast paths, SIMD `memchr` binary detection, and borrow-free 64-bit SWAR line counting
* **$O(1)$-memory summary mode** — Streams project stats without retaining file lists in RAM
* **Composition metrics** — File count, directory count, project size, physical line count, programming language breakdown, file type distribution, top-level directory summaries, and optional extension stats (`--extensions`)
* **Project tree (`atlas tree`)** — Direct-built directory hierarchy with configurable depth (`--depth N`)
* **Dependency analysis (`atlas deps`)** — Single-pass, chunk-safe import & export detection and internal/external dependency resolution across **V, TypeScript/JavaScript, Go, Python, Rust, C/C++, Java, and C#**
* **Extensible language specs (`*.atlas`)** — Declarative language definitions (bundled presets for **Kotlin, Swift, PHP**) and per-language `ignore = true` overrides
* **`.atlasignore` support** — Gitignore-style patterns (`*`, `?`, `[...]`, `**`, `!negation`, directory rules)
* **Machine-readable output** — `--format json` across `atlas` and `atlas deps`

### Coming later

* Symbol detection (`atlas symbols`: functions, classes, structs, constants, methods)
* Internal dependency graphs (`atlas graph`)
* Circular dependency detection (`atlas cycles`)
* Codebase hotspots (`atlas hotspots`)
* Route detection (`atlas routes`)
* Structural file explanations (`atlas explain`)

---

## Performance

Benchmarked with `hyperfine` (`v -prod .`) against both small projects and the [V compiler repository](https://github.com/vlang/v) (including `thirdparty/` C codebases):

| Command | Target | Mean Time | Memory |
| :--- | :--- | ---: | ---: |
| `atlas .` | Small repo (Atlas) | **2.3 ms** | **4.2 MiB** |
| `atlas ~/develop/v` | Full V repo scan | **56.4 ms** | **6.5 MiB** |
| `atlas tree ~/develop/v > /dev/null` | Full V directory tree | **34.9 ms** | **8.9 MiB** |
| `atlas deps .` | Small repo deps | **3.7 ms** | **4.5 MiB** |
| `atlas deps ~/develop/v` | V + `thirdparty/` C deps | **~356 ms** | **42.4 MiB** |

---

## Installation

### Option 1: Prebuilt Binaries

Download the latest archive for **Linux**, **macOS**, or **Windows** from the [Releases](https://github.com/ChrizzzDev/Atlas/releases) page, extract it, and place `atlas` (and the optional `langs/` presets folder) on your `PATH`.

### Option 2: Build from Source

You will need [V](https://vlang.io/) and Git.

```bash
git clone https://github.com/ChrizzzDev/Atlas.git
cd Atlas
v -prod -o atlas .
```

Run it:

```bash
./atlas .
```

For quick development runs without building a release binary:

```bash
v run .
```

---

## Usage

### Project Summary

```bash
atlas .
atlas /path/to/project
atlas /path/to/project --extensions
atlas /path/to/project --format json
```

### Directory Tree

```bash
atlas tree .
atlas tree --depth 2 /path/to/project
```

### Dependency Analysis (`atlas deps`)

```bash
atlas deps .
atlas deps /path/to/project --files --exports
atlas deps /path/to/project --internal
atlas deps /path/to/project --external
atlas deps /path/to/project --format json
```

Example output:

```text
ATLAS 🗺️
────────────────────
Project   atlas
Root      /home/ttomer/projects/atlas
Files     26
Analyzed  19
Imports   24
Internal  0
External  24
Exports   36

External Dependencies
  os       11 files
  term     3 files
  runtime  2 files
  ...
```

---

## Configuration

### `.atlasignore`

Place a `.atlasignore` file in a project root to customize what Atlas skips using gitignore-style rules:

```gitignore
# Ignore generated or vendor folders
docs/
*.generated.v

# Re-include a directory ignored by default
!bin
```

### Custom Language Specs (`*.atlas`)

For languages without a built-in compiled dependency parser—or to ignore a language during `atlas deps`—Atlas loads `*.atlas` spec files in order from:

1. `<atlas_executable_dir>/langs/*.atlas` (bundled presets: `kotlin.atlas`, `swift.atlas`, `php.atlas`)
2. `~/.config/atlas/langs/*.atlas` (or `$XDG_CONFIG_HOME/atlas/langs/*.atlas`)
3. `<project_root>/.atlas/langs/*.atlas` (project-local overrides)

Example `kotlin.atlas`:

```ini
name = Kotlin
extensions = .kt, .kts
ignore = false

line_comment = //
block_comment = /* */
multiline_quotes = "

package_prefix = package
import_prefix = import
import_trim_after =  as 
match_package_root = true
export_prefixes = public class, public interface, public object, public fun, class, interface, object, fun
```

Set `ignore = true` in any `.atlas` spec to skip dependency analysis for those extensions in a project.

---

## Supported Languages

Atlas detects file languages across all extensions in [`languages.v`](languages.v) and supports dependency/export analysis (`atlas deps`) for:

| Language | Extensions | `atlas deps` Support |
| :--- | :--- | :--- |
| V | `.v` | Built-in |
| TypeScript / JavaScript | `.ts`, `.tsx`, `.js`, `.jsx`, `.mjs`, `.cjs` | Built-in |
| Go | `.go` | Built-in |
| Python | `.py` | Built-in |
| Rust | `.rs` | Built-in |
| C / C++ | `.c`, `.h`, `.cpp`, `.cc`, `.cxx`, `.hpp`, `.hh` | Built-in |
| Java | `.java` | Built-in |
| C# | `.cs` | Built-in |
| Kotlin | `.kt`, `.kts` | Preset (`langs/kotlin.atlas`) |
| Swift | `.swift` | Preset (`langs/swift.atlas`) |
| PHP | `.php` | Preset (`langs/php.atlas`) |
| Other detected languages | `.html`, `.svelte`, `.css`, `.dart`, `.lua`, `.ps1`, `.zig`, `.hs`, `.ml`, `.rb`, `.sql`, `.asm`, `.wasm`, `.f90`–`.for`, `.txt` | Language stats & file types (extensible via `*.atlas`) |

---

## Roadmap

Atlas is being developed incrementally, starting with deterministic analysis before layering deeper code intelligence.

```text
      ATLAS
        │
        ▼
┌───────────────┐
│     v0.1      │
│    Explorer   │
└───────┬───────┘
        │
        ▼
┌───────────────┐
│     v0.2      │
│   Structure   │
└───────┬───────┘
        │
        ▼
┌───────────────┐
│     v0.3      │
│  Dependencies │
└───────┬───────┘
        │
        ▼
┌───────────────┐
│     v0.4      │
│    Symbols    │
└───────┬───────┘
        │
        ▼
┌───────────────┐
│     v0.5+     │
│ Relationships │
└───────┬───────┘
        │
        ▼
┌───────────────┐
│     v1.0      │
│     Atlas     │
└───────────────┘
```

### v0.1 • Explorer

- [x] Scan project
- [x] Detect files
- [x] Detect directories
- [x] Detect programming languages
- [x] Calculate project size
- [x] Count physical lines
- [x] Display language statistics
- [x] Improve generated-file detection
- [x] Improve edge-case handling

### v0.2 • Structure

- [x] Project tree
- [x] Directory hierarchy
- [x] `atlas tree`
- [x] File type distribution
- [x] Better project structure summaries
- [x] `.atlasignore` support

### v0.3 • Dependencies

- [x] Import detection
- [x] Export detection
- [x] Internal dependencies
- [x] External dependencies
- [x] `atlas deps`
- [x] Extensible `*.atlas` language specifications

### v0.4 • Symbols

- [ ] Function detection
- [ ] Class detection
- [ ] Struct detection
- [ ] Constants
- [ ] Methods
- [ ] Symbol relationships
- [ ] `atlas symbols`

### v0.5+ • Relationships

- [ ] Dependency graphs
- [ ] Circular dependency detection
- [ ] Codebase hotspots
- [ ] Relationship analysis
- [ ] Route detection
- [ ] `atlas graph`
- [ ] `atlas cycles`
- [ ] `atlas hotspots`

### v1.0 • Codebase Intelligence

The first stable release aims to provide a complete high-level representation of a software project:

```text
atlas .
atlas tree
atlas deps
atlas symbols
atlas graph
atlas hotspots
atlas cycles
atlas routes
atlas explain
```

---

## Project Structure

```text
atlas/
├── main.v               # CLI entry point and subcommands
├── scanner.v            # Parallel filesystem scanner & SWAR line counter
├── scanner_linux.c.v    # Linux openat/readdir fast path
├── ignore.v             # .atlasignore parser and glob matcher
├── project.v            # Project & streaming summary models
├── tree.v               # Direct directory tree builder & buffered renderer
├── deps.v               # Dependency analyzer & parallel worker pool
├── deps_parsers.v       # Built-in comment/string-aware dependency parsers
├── deps_langs_extra.v   # C/C++, Java, and C# parsers
├── deps_resolve.v       # Internal vs. external dependency resolution
├── lang_spec.v          # Declarative *.atlas language specification loader
├── languages.v          # Language extension mapping & statistics
├── file_types.v         # File category classification
├── extension_stats.v    # Extension aggregation & sorting
├── statistics.v         # Language statistics helpers
├── output.v             # Terminal & JSON output formatting
├── utils.v              # Formatting utilities
├── constants.v          # Shared CLI constants
├── langs/               # Bundled *.atlas language presets (Kotlin, Swift, PHP)
├── *_test.v             # Unit & integration tests
└── v.mod                # V module definition
```

---

## Development

Run tests:

```bash
v test .
```

Format and verify:

```bash
v fmt -w .
v vet .
```

---

## Contributing

Contributions, ideas, bug reports, and discussions are welcome! See [`CONTRIBUTING.md`](CONTRIBUTING.md) for guidelines.

When contributing, try to keep changes:

* Focused
* Small
* Deterministic
* Fast on large codebases
* Consistent with Atlas's CLI-first philosophy

---

## License

Atlas is released under the **MIT License**.

See [`LICENSE`](LICENSE) for the complete license text.

---

<p align="center">
  <strong>Atlas 🗺️</strong>
  <br>
  <sub>Map your codebase. Understand your project.</sub>
</p>
