# B2Course

A lightweight, local, plugin-driven interactive learning platform built with **Zig 0.17.1**, **Vue 3 + TypeScript**, **OpenAPI 3.1**, and an **MCP + CLI agent conversion pipeline** that transfers technical books **uncompressed and verbatim** into interactive courses with active checks, labs, and diagrams.

## Quick Start (Non-Technical Users — Linux & Windows)

- **Portable / Repo Double-Click Launch**:
  - **Linux**: Double-click [start.sh](file:///home/zenith/Documents/B2Course/start.sh) (or run `./start.sh`), or double-click the `b2course` binary directly — it starts the local app and opens your web browser automatically.
  - **Windows**: Double-click `start.bat` or `b2course.exe`.
- **One-Click App Menu / Desktop Shortcut Installers**:
  - **Linux**: Run `./scripts/install-linux.sh` to install into `~/.local/share/b2course-app` and add **B2Course** to your application launcher.
  - **Windows**: Right-click `scripts/install-windows.ps1` -> *Run with PowerShell* to install to `%LOCALAPPDATA%\B2Course` with Start Menu and Desktop shortcuts.
- **Create a Shareable Portable Folder**: Run `./scripts/package-portable.sh` to generate a self-contained folder (`dist/b2course-linux-x86_64/`) and `.tar.gz` archive ready to copy and run anywhere.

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
