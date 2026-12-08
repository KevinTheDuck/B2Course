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
- **Learn by doing.** Lessons, checks and labs sit side by side, and labs run in a real toolchain that B2Course sets up with one click.
- **Plugin driven.** Runners, lesson blocks and writing styles are plugins. A course carries the plugins it needs.
- **Assistant ready.** Optional tutor, course author and plugin builder assistants run through Claude Code, Codex or Antigravity.

## Screenshots

<table>
  <tr>
    <td width="50%"><img src=".github/assets/library.webp" alt="Library with courses, learning stats and activity"></td>
    <td width="50%"><img src=".github/assets/course.webp" alt="Course page with chapters, progress and setup status"></td>
  </tr>
  <tr>
    <td align="center"><b>Library</b><br><sub>Courses, learning time, streak and activity</sub></td>
    <td align="center"><b>Course</b><br><sub>Chapters, progress and setup status</sub></td>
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

Open the **Library** and choose **Open file** for a course file (`.b2c`) or **Add from link** for a course repository (add an access token for a private one). Plugins bundled with the course are installed with it.

### Install lab tools

Labs need the toolchain for their language, such as Go, a C++23 compiler or Python. Open a course and choose **Set up**: one list shows what will be downloaded, and one click installs it all. B2Course downloads its own private copy of each tool, verifies it and keeps it in its data folder; it never uses or changes the tools installed on your computer, and needs no admin rights. **More → Free space** removes a course's tools and caches again.

### Enable the assistants (optional)

Install and sign in to one of the supported CLIs. B2Course detects it automatically.

| Provider | CLI |
| --- | --- |
| Anthropic | [Claude Code](https://docs.claude.com/en/docs/claude-code) (`claude`) |
| OpenAI | [Codex CLI](https://github.com/openai/codex) (`codex`) |
| Google | [Antigravity](https://antigravity.google) (`agy`), experimental |

Antigravity uses your own Antigravity account, under [Google's terms](https://antigravity.google/terms).

### Updates

B2Course checks for updates when it opens and every few hours while it runs. Turn this off in **Settings → Updates**, which also has **Check now**. Nothing is installed without a click.

- **The app.** When a new version is out, the status bar shows **Update available**. The downloaded (portable) version updates itself with **Update**, then **Restart now**; your courses, progress and code are kept. Copies installed with an installer get a **Download** button instead, and a source checkout is updated with `git pull`.
- **Courses added from a link.** A course with a new version shows **Update available** in the Library and in **Settings → Updates**. Updating keeps your progress and code. A course you changed on this computer is never overwritten. A private course shows **Private** in Settings → Updates: **Add token** takes an access token that can read it (used once, not saved). If the new version needs more tools, **Set up** opens.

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
| `b2course ci <course-folder>` | Set a course up and check every exercise (used by course CI) |
| `b2course deps <list\|install\|check\|verify>` | Work with the tool catalog |
| `b2course plugin-test <plugin-id>… \| --all` | Run plugins' self-tests |
| `b2course ingest <book.pdf> --book-id <id>` | Extract a book for authoring |
| `b2course mcp` | Run the MCP server used by the assistants |
| `b2course delete-course <course-id>` | Remove a course and its data |

Run `b2course --help` for every option.

## Dependencies

Courses and plugins list the tools they need in `requires` in `course.json` or `plugin.json`, by id from the built-in catalog (`backend/src/features/deps/tools.json`). A course built on a plugin inherits the plugin's list.

```json
"requires": ["cxx", "ffmpeg", "blender@4.5"]
```

Every catalog entry is the publisher's own portable build (zip, tar.gz, tar.xz, dmg or AppImage), pinned by version and SHA-256 for each platform. B2Course downloads it over HTTPS (resuming interrupted downloads and falling back to identical mirrors), checks the checksum and unpacks it into its data folder. Plugins and setup commands get these tools only, never ones found on the computer. Available ids: python, uv, node, go, cxx (GCC on Windows and Linux, Clang on macOS), cmake, ninja, ffmpeg, blender, godot, pandoc and tectonic.

| Entry | Behavior |
| --- | --- |
| `"id"` or `"id@version"` | A catalog tool; `blender@4.5` picks the newest 4.5.x. |
| `{"id": …, "optional": true, "min_version": …}` | The same, with options. |
| An object with `version` and `files` | A tool the catalog lacks, in the catalog's own format. |
| `install: [{"type": "manual", "url": …}]` | Installer-only software (for example MATLAB): a download page and a `check` command. |

A course can also run setup commands with its tools, for example `"setup": [{"label": "Python packages", "command": ["uv", "sync"]}]`. In arguments, `${env}` is the course's environment folder and `${course}` the course folder. Setting up a course is one job: Apple's Command Line Tools when a macOS tool needs them, the downloads, the setup commands and the runner plugin's own preparation. Plugins with a Python backend run on the catalog's Python, and find the tools through `B2COURSE_TOOL_PATH`. Anything a declaration contains that this version cannot handle is shown as a warning instead of being ignored silently.

Before publishing a course or plugin that defines its own tool, check every platform's file: `b2course deps verify --from course.json --all-platforms` downloads each one, checks the SHA-256, unpacks it and reads the program's header to confirm the OS and architecture.

## Checking a course

Copy [`templates/course-ci.yml`](templates/course-ci.yml) into a course repository as `.github/workflows/b2course.yml`. On every push it downloads a pinned B2Course release on Windows, macOS and Linux and runs `b2course ci`, which sets the course up like the **Set up** button and checks that every exercise's `solution/` passes its `tests/` and its `starter/` does not. A fourth job checks the tools the course defines itself for every platform.

Run the same check locally with `b2course ci path/to/course`.

A plugin declares its own test in `plugin.json`, for example `"self_test": {"command": ["python3", "tests/test_cpp_runner.py"]}`. `b2course plugin-test <id>` installs the plugin's tools and runs it with only those tools.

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
| `templates/` | CI workflow for course repositories |
| `tests/fixtures/` | Small courses used by the smoke test and CI |
| `courses/` | Local course folder (courses live in their own repositories) |

## Releases and CI

Every push and pull request runs the backend tests, the frontend typecheck, builds for all five targets and a smoke test on Linux, Windows and macOS. It also builds the desktop installers for Linux (x86_64, ARM64), Windows (x86_64) and macOS (Apple Silicon). Pushing a version tag such as `v0.2.0` publishes the archives, the installers and `SHA256SUMS` as a GitHub Release.

Two more workflows cover the tools, with no tool-specific code. **Tools** installs every catalog entry on Windows, macOS and Linux, runs each one's `check`, runs every plugin's self-test and checks a small course with `b2course ci`. **Catalog** downloads every entry for every platform and verifies it without running it, when the catalog changes and once a week.

To build the release archives locally:

```bash
ZIG=/path/to/zig scripts/package-release.sh 0.2.0
```

The archives are written to `dist/`.
