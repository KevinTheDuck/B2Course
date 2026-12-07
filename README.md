# B2Course

A lightweight, local, plugin-driven interactive learning platform built with **Zig 0.17.1**, **Vue 3 + TypeScript**, **OpenAPI 3.1**, and an **MCP + CLI agent conversion pipeline** that transfers technical books **uncompressed and verbatim** into interactive courses with active checks, labs, and diagrams.

## Download and run (Linux, Windows, macOS)

Get the archive for your system from the [Releases page](https://github.com/KevinTheDuck/B2Course/releases), unpack it, and start it:

| System | Download | Start |
|---|---|---|
| Linux (any distro, x86_64 / ARM64) | `b2course-<version>-linux-x86_64.tar.gz` / `-linux-arm64.tar.gz` | `./start.sh`, or `./install-linux.sh` for an app-menu entry |
| Windows (x86_64) | `b2course-<version>-windows-x86_64.zip` | `start.bat`, or right-click `install-windows.ps1` > Run with PowerShell for shortcuts |
| macOS (Apple Silicon / Intel) | `b2course-<version>-macos-arm64.tar.gz` / `-macos-x86_64.tar.gz` | `start.command` (first time: right-click > Open) |

The app is a single ~3 MB binary with nothing else to install. It opens in your browser. Courses are added from the Library (**Import .b2c** or **Clone Git**); the plugins a course needs come with it. Running a course's labs may need tools such as Go, a C++ compiler or Python; the course's **Environment** dialog lists them and installs what it can (see below).

## Dependencies

Plugins and courses declare what they need in a `requires` list (`plugin.json`, `course.json`). The host knows nothing about specific tools: Go, a C++ compiler, Node, Blender or a Python package all use the same schema, so a new kind of course only needs a plugin that declares its own tools.

```json
"requires": [{
  "id": "go", "label": "Go toolchain", "min_version": "1.22",
  "check": { "command": ["go", "version"], "version_after": "go" },
  "install": [
    { "type": "archive", "version": "1.27.4", "platforms": { "linux-x86_64": { "url": "https://go.dev/dl/…", "sha256": "…", "size": 70680823, "bin": ["go/bin"] } } },
    { "type": "package", "winget": "GoLang.Go", "brew": "go", "apt": "golang-go" },
    { "type": "manual", "url": "https://go.dev/dl/" }
  ]
}]
```

- **Effective list** for a course: its own `requires`, plus those of every plugin it uses, plus Python for plugins with a Python backend. Entries are merged by id (the highest `min_version` wins). Carried plugins bring their declarations along, so imported courses describe themselves.
- **Install recipes:**
  - `archive`: B2Course downloads it over https, checks the pinned `sha256`, unpacks it into `<data>/deps/<id>-<version>/` and puts its `bin` folders on `PATH` for every plugin process.
  - `package`: shows the package-manager command for this OS for you to run.
  - `plugin`: calls the plugin's own `deps/install` with a private `install_dir`, for tools that need their own installer (for example `rustup`). The `bin` folders and environment variables the plugin reports are applied to every plugin process afterwards.
  - `manual`: a download link.
  - Unknown types are skipped.
- **Python:** a plugin command that starts with `python3`/`python` runs on a managed copy (python-build-standalone, if installed), then `B2COURSE_PYTHON`, then the system Python (3.9 or newer; the Windows Store placeholder is skipped).
- **Built-in catalog:** `backend/src/features/deps/catalog.json` currently covers Python. A declaration without recipes is completed from it.
- **Nothing is dropped silently.** Parts of a declaration this version can't handle are ignored, and each one shows as a warning in the Environment dialog. That covers unknown install types, archive formats, package managers, platforms and fields. The ones a newer version might support are also recorded as reported limitations.
- **API:**
  - `GET /api/v1/courses/{id}/deps`
  - `GET /api/v1/deps`
  - `POST /api/v1/deps/install`
  - `GET /api/v1/deps/jobs/{n}`
  - `DELETE /api/v1/deps/{id}`

## Reported limitations

When the in-app assistants (plugin builder, course author, tutor) meet something B2Course doesn't support, they don't work around it silently. They call the `report_limitation` MCP tool with the area, what's missing, details and the workaround used. Examples: an install method, a lesson feature, a plugin capability, a platform. The dependency checker records ignored declarations the same way.

Entries are deduplicated, counted and stored in `<data>/limitations.json`. They show on the **Plugins** page under *Reported limitations*, each with a "Copy report" button for filing an issue. API: `GET /api/v1/limitations`, `POST /api/v1/limitations/{id}/dismiss`. A dismissed entry comes back if it is reported again.

## Releases and CI

- Every push and pull request runs `.github/workflows/ci.yml`: backend tests, frontend typecheck, builds for all five targets, and a smoke test (start, import a course with a carried plugin, open, install a declared dependency from a local server, export) on real Linux x86_64/ARM64, Windows and macOS machines.
- Pushing a tag like `v0.2.0` also publishes the downloads and `SHA256SUMS` as a GitHub Release.
- Build the same downloads locally: `ZIG=/path/to/zig scripts/package-release.sh 0.2.0` (output in `dist/`). Smoke-test one: `scripts/smoke-test.sh <unpacked-folder> <course.b2c>`.

## Repository Layout (Feature-First)

- `openapi/openapi.yaml` — Single-source-of-truth OpenAPI 3.1 API & SSE contract
- `packages/api-client/` — Typed TypeScript REST + SSE client (`@b2course/api-client`)
- `packages/plugin-sdk/` — Typed Frontend & Backend Plugin SDK (`@b2course/plugin-sdk`)
- `backend/` — Zig `0.17.1` server, SQLite persistence, course parser/validator, workspace manager, plugin RPC host, book ingestor, and MCP stdio server
  - `src/core/` — `config`, `http_server`, `json_util`, `sqlite`, `process_runner`, `zip_util`
  - `src/features/` — `courses`, `workspaces`, `runner`, `plugins`, `progress`, `pipeline`, `mcp`
- `plugins/`
  - `cpp-runner/` — Dual-mode C++23 runner supporting both `modules` (`import std;` + `.cppm`) and `headers` (`#include`) profiles with cached `std` module builds
  - `interview-drill/` — Reusable deep-theory interview question plugin (`:::plugin:interview-drill:question`) with rubric self-check, model answer, and interviewer follow-up traps
- `courses/` — Git-native courses (`course.json`, `ledger.json`, `chapters/*/lesson.md`, `exercises/`)

## Quick Start

```bash
# Build & test the Zig 0.17.1 backend
cd backend && zig build && zig build test

# Run the C++23 dual-mode runner self-test
python3 plugins/cpp-runner/tests/test_cpp_runner.py

# Start the local HTTP + SSE API server
./backend/zig-out/bin/b2course serve --port 7420

# Ingest a book deterministically (0 LLM tokens)
./backend/zig-out/bin/b2course ingest "docs/sample_book/Professional C++ (Marc Gregoire).pdf" --book-id professional-cpp-6e

# Validate and run all exercise tests for a chapter
./backend/zig-out/bin/b2course validate professional-cpp-6e --chapter 01-crash-course
```
