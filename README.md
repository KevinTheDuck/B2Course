<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/logo-dark.svg">
    <img src=".github/assets/logo-light.svg" width="80" height="80" alt="B2Course logo">
  </picture>
</p>

<h1 align="center">B2Course</h1>

<p align="center">
  Turn technical books into interactive courses and learn them locally.
</p>

<p align="center">
  <a href="https://github.com/KevinTheDuck/B2Course/actions/workflows/ci.yml"><img src="https://github.com/KevinTheDuck/B2Course/actions/workflows/ci.yml/badge.svg" alt="CI status"></a>
  <img src="https://img.shields.io/badge/platforms-Linux%20%7C%20Windows%20%7C%20macOS-555" alt="Platforms: Linux, Windows, macOS">
  <img src="https://img.shields.io/badge/Zig-0.17.1-f7a41d" alt="Zig 0.17.1">
  <img src="https://img.shields.io/badge/Vue-3-42b883" alt="Vue 3">
</p>

<p align="center">
  <a href="#getting-started">Getting started</a> ·
  <a href="#using-the-app">Using the app</a> ·
  <a href="#building-from-source">Building from source</a> ·
  <a href="#command-line">Command line</a> ·
  <a href="https://github.com/KevinTheDuck/B2Course/releases">Download</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: light)" srcset=".github/assets/studio-light.webp">
    <img src=".github/assets/studio-dark.webp" width="100%" alt="The B2Course desktop app: chapter steps, a lesson and a Go lab with passing tests">
  </picture>
</p>

## Overview

B2Course turns technical books into interactive courses and runs them locally. Each chapter becomes a sequence of focused steps with quick checks, diagrams and coding labs that compile and test in a real toolchain. Everything runs on your machine from a single binary and opens in your browser.

- **Local first.** One small executable, no account, no cloud service. Progress is stored on your machine.
- **Learn by doing.** Lessons, checks and labs sit side by side, and labs run against your installed compiler.
- **Plugin driven.** Runners, lesson blocks and writing styles are plugins. A course carries the plugins it needs.
- **Assistant ready.** Optional tutor, course author and plugin builder assistants run through the Claude Code, Codex or Gemini CLI.

## Screenshots

<table>
  <tr>
    <td width="50%"><img src=".github/assets/library.webp" alt="Library with courses, learning stats and activity"></td>
    <td width="50%"><img src=".github/assets/course.webp" alt="Course page with chapters, progress and environment status"></td>
  </tr>
  <tr>
    <td align="center"><b>Library</b><br><sub>Courses, learning time, streak and activity</sub></td>
    <td align="center"><b>Course</b><br><sub>Chapters, progress and environment status</sub></td>
  </tr>
  <tr>
    <td width="50%"><img src=".github/assets/reader-sidebar-hidden.webp" alt="Reader showing a diagram step with the sidebar hidden"></td>
    <td width="50%"><img src=".github/assets/settings.webp" alt="Settings with theme packs, accent colors and fonts"></td>
  </tr>
  <tr>
    <td align="center"><b>Reader</b><br><sub>Focused steps and diagrams, sidebar hidden</sub></td>
    <td align="center"><b>Settings</b><br><sub>Theme packs, accents, fonts, density and corners</sub></td>
  </tr>
</table>

<sub>Screenshots show a small sample course written for this README.</sub>

## Getting started

Download the archive for your system from the [Releases page](https://github.com/KevinTheDuck/B2Course/releases), unpack it and run the start script.

| System | Archive | Start |
| --- | --- | --- |
| Linux (x86_64, ARM64) | `b2course-<version>-linux-<arch>.tar.gz` | `./start.sh` |
| Windows (x86_64) | `b2course-<version>-windows-x86_64.zip` | `start.bat` |
| macOS (Apple Silicon, Intel) | `b2course-<version>-macos-<arch>.tar.gz` | `start.command` (first launch: right-click, then **Open**) |

The app starts a local server on `127.0.0.1:7420` and opens it in your browser. To add a menu entry or desktop shortcut, run `install-linux.sh` on Linux or `install-windows.ps1` (right-click, **Run with PowerShell**) on Windows.

### Desktop app

The same app also comes as a desktop installer that opens in its own window instead of a browser tab. On Windows and Linux the top bar is the title bar: drag it to move the window, and use the buttons on its right to minimize, maximize or close.

| System | Installer |
| --- | --- |
| Linux x86_64 | `.AppImage`, `.deb` or `.rpm` |
| Linux ARM64 | `.deb` or `.rpm` |
| Windows x86_64 | `-setup.exe` or `.msi` |
| macOS Apple Silicon | `.dmg` |

The installers are not signed yet. On Windows, SmartScreen asks for confirmation (**More info**, then **Run anyway**). On macOS, right-click the app and choose **Open** on first launch, or run `xattr -dr com.apple.quarantine /Applications/B2Course.app`.

The desktop app keeps its courses, plugins and progress in its own folder, separate from the archive version: `~/.local/share/com.b2course.desktop` on Linux, `~/Library/Application Support/com.b2course.desktop` on macOS and `%APPDATA%\com.b2course.desktop` on Windows. Links to other sites open in your browser, and exported courses are saved to your Downloads folder.

### Add a course

Open the **Library** and choose **Import .b2c** for a course file or **Clone Git** for a course repository. Plugins bundled with the course are installed with it.

### Install lab tools

Labs need the toolchain for their language, such as Go, a C++23 compiler or Python. Open a course and choose **Environment** to see what is missing. B2Course downloads and verifies what it can and shows the package manager command for the rest.

### Enable the assistants (optional)

Install and sign in to one of the supported CLIs. B2Course detects it automatically.

| Provider | CLI |
| --- | --- |
| Anthropic | [Claude Code](https://docs.claude.com/en/docs/claude-code) (`claude`) |
| OpenAI | [Codex CLI](https://github.com/openai/codex) (`codex`) |
| Google | [Gemini CLI](https://github.com/google-gemini/gemini-cli) (`gemini`) |

### Where data is stored

| System | Location |
| --- | --- |
| Linux, macOS | `$XDG_DATA_HOME/b2course`, or `~/.local/share/b2course` |
| Windows | `%APPDATA%\b2course` |

Use `--data-dir <path>` to keep data somewhere else.

## Using the app

| Area | Purpose |
| --- | --- |
| **Library** | Your courses, learning time, streak and activity. |
| **Course** | Chapter list, progress ledger and the course environment. |
| **Studio** | Read a chapter step by step beside an editor, file tree and test output. |
| **Plugins** | Installed plugins and any reported limitations. |
| **Author** | Convert a book into a course with the authoring pipeline. |

Navigation lives in the sidebar on the left. Hide it with the button at its bottom or **Ctrl+\\**; it remembers your choice. On narrow windows it opens as a drawer. Appearance, including theme, theme pack, fonts, density, corner radius and motion, is set in **Settings**.

### Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| `Ctrl+K` | Jump to a course, chapter or command |
| `Ctrl+J` | Open the assistant |
| `Ctrl+\` | Show or hide the sidebar |
| `Ctrl+Shift+H` | Focus mode (hide headers and sidebar) |
| `Ctrl+,` | Settings |
| `Ctrl+S` | Save the open file (Studio) |
| `Ctrl+Enter` | Test the current lab (Studio) |

Vim motions are on by default: `Space` is the leader key and `:` opens the command bar. Turn them off in **Settings** or with `:set novim`.

## Building from source

Requirements: [Zig 0.17.1](https://ziglang.org/download/) and [Bun](https://bun.sh).

```bash
git clone https://github.com/KevinTheDuck/B2Course.git
cd B2Course
./start.sh
```

On first run, `start.sh` builds the backend and frontend, then starts the app. On Windows, build the frontend once (`cd frontend && bun install && bun run build`), then run `start.bat`.

### Development

Run the backend and the frontend dev server in two terminals. The dev server proxies `/api` to the backend.

```bash
cd backend && zig build && ./zig-out/bin/b2course serve --no-open
```

```bash
cd frontend && bun install && bun run dev
```

Then open `http://localhost:5173`.

### Desktop shell

`desktop/` is a thin [Tauri 2](https://v2.tauri.app) shell. It does not replace the frontend or the backend: on launch it starts the bundled `b2course` binary on a free localhost port (47420 when available), waits for it to answer, then shows it in a native window. On Windows and Linux the window has no native title bar; the frontend draws the window controls when it runs inside the shell (`frontend/src/features/shell/WindowControls.vue`). Closing the app stops the backend and the processes it started.

Extra requirements: Rust (stable) and, on Linux, the WebKitGTK 4.1 development packages (`libwebkit2gtk-4.1-dev` on Debian and Ubuntu, `webkit2gtk-4.1` on Arch).

```bash
cd desktop && bun install && bun run dev
```

`bun run dev` runs `tauri dev`. With the Rust CLI installed (`cargo install tauri-cli --version "^2"`), `cargo tauri dev` from `desktop/` does the same. Either one first runs `desktop/scripts/prepare.sh`, which builds the frontend and the backend sidecar and stages the built-in plugins. Set `ZIG=/path/to/zig` if the `zig` on your `PATH` is older than 0.17.1. To build installers for your system, run `bun run build`; they are written to `desktop/target/release/bundle/`.

### Checks

```bash
cd backend && zig build test
```

```bash
cd frontend && bun run typecheck && bun run build
```

## Command line

Running `b2course` with no arguments starts the app and opens the browser.

| Command | Description |
| --- | --- |
| `b2course serve [--port 7420] [--host 127.0.0.1] [--no-open] [--data-dir <path>]` | Start the server |
| `b2course import <file.b2c>` | Import a course |
| `b2course export <course-id> <file.b2c>` | Export a course |
| `b2course validate <course-id> [--chapter <id>]` | Validate a course and run its exercise tests |
| `b2course env <check\|setup\|clean> <course-id>` | Manage a course environment |
| `b2course ingest <book.pdf> --book-id <id>` | Extract a book for authoring |
| `b2course mcp` | Run the MCP server used by the assistants |
| `b2course delete-course <course-id>` | Remove a course and its data |

Run `b2course --help` for every option.

## Dependencies

Courses and plugins declare the tools they need in a `requires` list in `course.json` or `plugin.json`. The schema is generic, so any toolchain can be described the same way.

```json
"requires": [{
  "id": "go", "label": "Go toolchain", "min_version": "1.22",
  "check": { "command": ["go", "version"], "version_after": "go" },
  "install": [
    { "type": "archive", "version": "1.27.4", "platforms": { "linux-x86_64": { "url": "https://go.dev/dl/...", "sha256": "...", "size": 70680823, "bin": ["go/bin"] } } },
    { "type": "package", "winget": "GoLang.Go", "brew": "go", "apt": "golang-go" },
    { "type": "manual", "url": "https://go.dev/dl/" }
  ]
}]
```

| Install type | Behavior |
| --- | --- |
| `archive` | Downloaded over HTTPS, checked against the pinned `sha256` and unpacked into the data folder. Its `bin` folders are added to `PATH` for plugins. |
| `package` | Shows the package manager command for your system. |
| `plugin` | The plugin runs its own installer into a private folder and reports the paths and variables to apply. |
| `manual` | A download link. |

A course's effective list combines its own entries with those of its plugins; the highest `min_version` wins. Plugins with a Python backend use a managed Python, then `B2COURSE_PYTHON`, then the system Python (3.9 or newer). Anything a declaration contains that this version cannot handle is shown as a warning instead of being ignored silently.

## Reported limitations

When an assistant meets something B2Course does not support yet, it records it with the `report_limitation` MCP tool instead of working around it silently. The dependency checker records ignored declarations the same way. Entries are deduplicated and listed on the **Plugins** page, each with a **Copy report** button for filing an issue. The sidebar shows the number of open entries.

## Repository layout

| Path | Contents |
| --- | --- |
| `backend/` | Zig server: HTTP API, SQLite storage, course parser, workspaces, plugin host, dependency installer, MCP server |
| `frontend/` | Vue 3 and TypeScript app |
| `desktop/` | Tauri desktop shell that runs the backend as a sidecar |
| `packages/api-client/` | Typed REST and SSE client |
| `packages/plugin-sdk/` | Plugin SDK for frontend and backend plugins |
| `plugins/` | Bundled plugins: `cpp-runner`, `go-runner`, `interview-drill`, `condensed-style` |
| `openapi/openapi.yaml` | OpenAPI 3.1 contract for the API |
| `scripts/` | Release packaging, smoke test and installers |
| `courses/` | Local course folder (courses live in their own repositories) |

## Releases and CI

Every push and pull request runs the backend tests, the frontend typecheck, builds for all five targets and a smoke test on Linux, Windows and macOS. It also builds the desktop installers for Linux (x86_64, ARM64), Windows (x86_64) and macOS (Apple Silicon). Pushing a version tag such as `v0.2.0` publishes the archives, the installers and `SHA256SUMS` as a GitHub Release.

To build the release archives locally:

```bash
ZIG=/path/to/zig scripts/package-release.sh 0.2.0
```

The archives are written to `dist/`.
