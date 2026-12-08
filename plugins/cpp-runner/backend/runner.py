#!/usr/bin/env python3
"""
B2Course C++23 Dual-Mode Runner & Isolated Environment Plugin (JSON-RPC 2.0 over stdio).
Supports:
  - `modules` profile: C++23 `import std;` + custom `.cppm` modules. The `std` module is built once
    per course environment: from libstdc++'s bits/std.cc with GCC, from libc++'s std.cppm with Clang.
  - `headers` profile: C++23 `#include` headers fallback.
  - Per-course isolated environment check/setup/cleanup (`env/check`, `env/setup`, `env/cleanup`).
    These cover this plugin's preparation only; B2Course installs the compiler itself.
  - Compilers come from B2Course's private tools only (B2COURSE_TOOL_PATH), never the system PATH.
  - Cross-platform sandboxed execution (`bwrap` / POSIX `rlimit` on Linux, Job Object / process limits on Windows).
"""

from __future__ import annotations

import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any

B2C_TEST_HPP = r"""#pragma once
#if !defined(B2C_USE_MODULES) || !B2C_USE_MODULES
#include <exception>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>
#endif

namespace b2c_test {

struct TestCase {
    std::string name;
    void (*fn)();
};

inline std::vector<TestCase>& registry() {
    static std::vector<TestCase> cases;
    return cases;
}

inline int register_case(const char* name, void (*fn)()) {
    registry().push_back({name, fn});
    return 0;
}

struct AssertionError : std::exception {
    std::string msg;
    explicit AssertionError(std::string m) : msg(std::move(m)) {}
    const char* what() const noexcept override { return msg.c_str(); }
};

inline std::string sanitize_msg(std::string s) {
    for (char& c : s) {
        if (c == '\n' || c == '\r' || c == '|') c = ' ';
    }
    return s;
}

inline int run_all() {
    int failures = 0;
    for (const auto& tc : registry()) {
        try {
            tc.fn();
            std::cout << "B2C_TEST_CASE|" << tc.name << "|PASS|ok\n";
        } catch (const AssertionError& e) {
            ++failures;
            std::cout << "B2C_TEST_CASE|" << tc.name << "|FAIL|" << sanitize_msg(e.msg) << "\n";
        } catch (const std::exception& e) {
            ++failures;
            std::cout << "B2C_TEST_CASE|" << tc.name << "|FAIL|Unexpected exception: " << sanitize_msg(e.what()) << "\n";
        } catch (...) {
            ++failures;
            std::cout << "B2C_TEST_CASE|" << tc.name << "|FAIL|Unknown non-std exception\n";
        }
    }
    return failures == 0 ? 0 : 1;
}

} // namespace b2c_test

#define B2C_CONCAT_INNER(a, b) a##b
#define B2C_CONCAT(a, b) B2C_CONCAT_INNER(a, b)

#define B2C_TEST(test_name) \
    static void B2C_CONCAT(b2c_test_fn_, __LINE__)(); \
    static int B2C_CONCAT(b2c_test_reg_, __LINE__) = \
        ::b2c_test::register_case(test_name, &B2C_CONCAT(b2c_test_fn_, __LINE__)); \
    static void B2C_CONCAT(b2c_test_fn_, __LINE__)()

#define B2C_ASSERT_TRUE(cond) \
    do { \
        if (!(cond)) { \
            std::ostringstream oss; \
            oss << "Expected true: " << #cond << " (line " << __LINE__ << ")"; \
            throw ::b2c_test::AssertionError(oss.str()); \
        } \
    } while (0)

#define B2C_ASSERT_FALSE(cond) B2C_ASSERT_TRUE(!(cond))

#define B2C_ASSERT_EQ(a, b) \
    do { \
        const auto& _b2c_a = (a); \
        const auto& _b2c_b = (b); \
        if (!(_b2c_a == _b2c_b)) { \
            std::ostringstream oss; \
            oss << "Expected " << #a << " == " << #b << " (got " << _b2c_a << " vs " << _b2c_b << ", line " << __LINE__ << ")"; \
            throw ::b2c_test::AssertionError(oss.str()); \
        } \
    } while (0)

#define B2C_ASSERT_NE(a, b) \
    do { \
        const auto& _b2c_a = (a); \
        const auto& _b2c_b = (b); \
        if (!(_b2c_a != _b2c_b)) { \
            std::ostringstream oss; \
            oss << "Expected " << #a << " != " << #b << " (line " << __LINE__ << ")"; \
            throw ::b2c_test::AssertionError(oss.str()); \
        } \
    } while (0)

#define B2C_ASSERT_NEAR(a, b, eps) \
    do { \
        auto _b2c_diff = ((a) > (b)) ? ((a) - (b)) : ((b) - (a)); \
        if (_b2c_diff > (eps)) { \
            std::ostringstream oss; \
            oss << "Expected " << #a << " near " << #b << " within " << #eps << " (line " << __LINE__ << ")"; \
            throw ::b2c_test::AssertionError(oss.str()); \
        } \
    } while (0)

#define B2C_ASSERT_THROWS(expr, exc_type) \
    do { \
        bool _b2c_caught = false; \
        try { \
            (void)(expr); \
        } catch (const exc_type&) { \
            _b2c_caught = true; \
        } \
        if (!_b2c_caught) { \
            std::ostringstream oss; \
            oss << "Expected " << #expr << " to throw " << #exc_type << " (line " << __LINE__ << ")"; \
            throw ::b2c_test::AssertionError(oss.str()); \
        } \
    } while (0)

#define B2C_RUN_ALL_TESTS() \
    int main() { \
        return ::b2c_test::run_all(); \
    }
"""

DIAG_RE = re.compile(r"^(.+?):(\d+):(\d+):\s*(fatal error|error|warning|note):\s*(.+)$")
_CACHED_SANDBOX_MODE: str | None = None


def dir_size_bytes(path: Path) -> int:
    if not path.exists():
        return 0
    if path.is_file():
        return path.stat().st_size
    total = 0
    for root, _, files in os.walk(path):
        for fname in files:
            try:
                total += (Path(root) / fname).stat().st_size
            except OSError:
                pass
    return total


def bwrap_ro_system_args() -> list[str]:
    args: list[str] = []
    if Path("/usr").is_dir():
        args.extend(["--ro-bind", "/usr", "/usr"])
    for sys_link in ("/lib", "/lib64", "/bin", "/sbin"):
        p = Path(sys_link)
        if p.is_symlink():
            args.extend(["--symlink", os.readlink(sys_link), sys_link])
        elif p.is_dir():
            args.extend(["--ro-bind", sys_link, sys_link])
    for ro_file in ("/etc/ld.so.cache", "/etc/ld.so.conf"):
        if Path(ro_file).exists():
            args.extend(["--ro-bind", ro_file, ro_file])
    return args


def detect_sandbox_mode() -> str:
    global _CACHED_SANDBOX_MODE
    if _CACHED_SANDBOX_MODE is not None:
        return _CACHED_SANDBOX_MODE

    if os.name == "nt":
        try:
            import ctypes
            kernel32 = ctypes.windll.kernel32  # type: ignore[attr-defined]
            handle = kernel32.CreateJobObjectW(None, None)
            if handle:
                kernel32.CloseHandle(handle)
                _CACHED_SANDBOX_MODE = "windows-job"
                return _CACHED_SANDBOX_MODE
        except Exception:
            pass
        _CACHED_SANDBOX_MODE = "process"
        return _CACHED_SANDBOX_MODE

    bwrap = shutil.which("bwrap")
    if bwrap:
        probe_cmd = [
            bwrap,
            "--die-with-parent",
            "--unshare-net",
            "--new-session",
            *bwrap_ro_system_args(),
            "--dev", "/dev",
            "--proc", "/proc",
            "--tmpfs", "/tmp",
            "--",
            "/bin/true",
        ]
        try:
            probe = subprocess.run(probe_cmd, capture_output=True, text=True, timeout=3)
            if probe.returncode == 0:
                _CACHED_SANDBOX_MODE = "bwrap"
                return _CACHED_SANDBOX_MODE
        except Exception:
            pass

    try:
        import resource  # noqa: F401
        _CACHED_SANDBOX_MODE = "rlimit"
    except ImportError:
        _CACHED_SANDBOX_MODE = "process"
    return _CACHED_SANDBOX_MODE


def _apply_posix_rlimits() -> None:
    try:
        import resource
        # Cap CPU seconds, virtual memory (768 MB for C++ std::println/libstdc++ mappings), file writes (16 MB), and FDs
        resource.setrlimit(resource.RLIMIT_CPU, (15, 15))
        resource.setrlimit(resource.RLIMIT_AS, (768 * 1024 * 1024, 768 * 1024 * 1024))
        resource.setrlimit(resource.RLIMIT_FSIZE, (16 * 1024 * 1024, 16 * 1024 * 1024))
        resource.setrlimit(resource.RLIMIT_NOFILE, (64, 64))
    except Exception:
        pass


def exec_sandboxed(
    exe_path: Path,
    run_args: list[str],
    work_dir: Path,
    env_dir: Path | None,
    stdin_data: str,
    timeout_s: float,
    sandbox_pref: str = "auto",
) -> tuple[subprocess.CompletedProcess[str], str]:
    mode = "process" if sandbox_pref == "process" else detect_sandbox_mode()

    if mode == "bwrap":
        bwrap = shutil.which("bwrap")
        if bwrap:
            safe_env = {
                "PATH": "/env/toolchain/bin:/usr/bin:/bin",
                "HOME": "/tmp",
                "TERM": "xterm-256color",
            }
            if env_dir and (env_dir / "lib").is_dir():
                safe_env["LD_LIBRARY_PATH"] = "/env/lib"
            cmd = [
                bwrap,
                "--die-with-parent",
                "--unshare-net",
                "--new-session",
                *bwrap_ro_system_args(),
                "--dev", "/dev",
                "--proc", "/proc",
                "--tmpfs", "/tmp",
            ]
            if env_dir and env_dir.is_dir():
                cmd.extend(["--ro-bind", str(env_dir), "/env"])
            cmd.extend([
                "--bind", str(work_dir), "/work",
                "--chdir", "/work",
                "--",
                f"/work/{exe_path.name}",
                *run_args,
            ])
            proc = subprocess.run(
                cmd,
                input=stdin_data,
                capture_output=True,
                text=True,
                timeout=timeout_s,
                env=safe_env,
                preexec_fn=_apply_posix_rlimits,
            )
            return proc, "bwrap"

    if os.name == "nt" and mode == "windows-job":
        import ctypes
        import ctypes.wintypes as wt

        safe_env = {
            "PATH": os.environ.get("PATH", ""),
            "SYSTEMROOT": os.environ.get("SYSTEMROOT", "C:\\Windows"),
            "TEMP": str(work_dir),
            "TMP": str(work_dir),
        }
        proc_obj = subprocess.Popen(
            [str(exe_path), *run_args],
            cwd=str(work_dir),
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=safe_env,
        )
        job_handle = None
        try:
            kernel32 = ctypes.windll.kernel32  # type: ignore[attr-defined]
            job_handle = kernel32.CreateJobObjectW(None, None)
            if job_handle:
                # Set JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE (0x2000) via JobObjectExtendedLimitInformation (9)
                class _IO_COUNTERS(ctypes.Structure):
                    _fields_ = [("ReadOperationCount", ctypes.c_uint64), ("WriteOperationCount", ctypes.c_uint64),
                                ("OtherOperationCount", ctypes.c_uint64), ("ReadTransferCount", ctypes.c_uint64),
                                ("WriteTransferCount", ctypes.c_uint64), ("OtherTransferCount", ctypes.c_uint64)]
                class _BASIC(ctypes.Structure):
                    _fields_ = [("PerProcessUserTimeLimit", ctypes.c_int64), ("PerJobUserTimeLimit", ctypes.c_int64),
                                ("LimitFlags", wt.DWORD), ("MinimumWorkingSetSize", ctypes.c_size_t),
                                ("MaximumWorkingSetSize", ctypes.c_size_t), ("ActiveProcessLimit", wt.DWORD),
                                ("Affinity", ctypes.c_size_t), ("PriorityClass", wt.DWORD), ("SchedulingClass", wt.DWORD)]
                class _EXT(ctypes.Structure):
                    _fields_ = [("BasicLimitInformation", _BASIC), ("IoInfo", _IO_COUNTERS),
                                ("ProcessMemoryLimit", ctypes.c_size_t), ("JobMemoryLimit", ctypes.c_size_t),
                                ("PeakProcessMemoryUsed", ctypes.c_size_t), ("PeakJobMemoryUsed", ctypes.c_size_t)]
                ext = _EXT()
                ext.BasicLimitInformation.LimitFlags = 0x2000 | 0x0100  # KILL_ON_JOB_CLOSE | PROCESS_MEMORY
                ext.ProcessMemoryLimit = 512 * 1024 * 1024
                kernel32.SetInformationJobObject(job_handle, 9, ctypes.byref(ext), ctypes.sizeof(ext))
                kernel32.AssignProcessToJobObject(job_handle, int(proc_obj._handle))
        except Exception:
            pass
        try:
            out_s, err_s = proc_obj.communicate(input=stdin_data, timeout=timeout_s)
            return subprocess.CompletedProcess([str(exe_path), *run_args], proc_obj.returncode, out_s, err_s), "windows-job"
        except subprocess.TimeoutExpired as exc:
            proc_obj.kill()
            proc_obj.communicate()
            raise exc
        finally:
            if job_handle:
                try:
                    ctypes.windll.kernel32.CloseHandle(job_handle)  # type: ignore[attr-defined]
                except Exception:
                    pass

    safe_env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": str(work_dir)}
    if env_dir and (env_dir / "lib").is_dir():
        safe_env["LD_LIBRARY_PATH"] = str(env_dir / "lib")
    preexec = _apply_posix_rlimits if (os.name == "posix" and mode == "rlimit") else None
    proc = subprocess.run(
        [str(exe_path), *run_args],
        cwd=str(work_dir),
        input=stdin_data,
        capture_output=True,
        text=True,
        timeout=timeout_s,
        env=safe_env,
        preexec_fn=preexec,
    )
    return proc, mode


def compiler_version_line(binary: str | None) -> str:
    if not binary:
        return ""
    try:
        res = subprocess.run([binary, "--version"], capture_output=True, text=True, timeout=10)
        first = (res.stdout or res.stderr or "").splitlines()[0] if (res.stdout or res.stderr) else ""
        return first.strip()
    except Exception:
        return ""


def find_tool(name: str) -> str | None:
    """A program from B2Course's private tools only (B2COURSE_TOOL_PATH), never the system PATH."""
    tool_path = os.environ.get("B2COURSE_TOOL_PATH", "")
    return shutil.which(name, path=tool_path) if tool_path else None


def gcc_std_cc(gxx: str) -> str | None:
    # libstdc++ keeps bits/std.cc beside its headers, relative to the compiler
    # (xPack bin -> include/c++/N, WinLibs mingw64/bin -> mingw64/include/c++/N).
    prefix = Path(os.path.realpath(gxx)).parent.parent
    matches = sorted(glob.glob(str(prefix / "include" / "c++" / "*" / "bits" / "std.cc")), reverse=True)
    return matches[0] if matches else None


def clang_std_cppm(clangxx: str) -> str | None:
    """libc++'s `std` module source, from the compiler's module manifest."""
    try:
        res = subprocess.run([clangxx, "-stdlib=libc++", "-print-library-module-manifest-path"],
                             capture_output=True, text=True, timeout=10)
        manifest = Path(res.stdout.strip())
        if res.returncode != 0 or not manifest.is_file():
            return None
        data = json.loads(manifest.read_text(encoding="utf-8"))
        for mod in data.get("modules", []):
            if mod.get("logical-name") == "std":
                src = (manifest.parent / mod["source-path"]).resolve()
                return str(src) if src.is_file() else None
    except Exception:
        return None
    return None


def detect_toolchain(env_dir: Path | None = None) -> dict[str, Any]:
    """The private C++ compiler: g++ when it ships bits/std.cc, else clang++ with libc++'s std.cppm."""
    gxx = find_tool("g++")
    clangxx = find_tool("clang++")
    gxx_std = gcc_std_cc(gxx) if gxx else None
    clang_std = clang_std_cppm(clangxx) if clangxx and not gxx_std else None
    if gxx and (gxx_std or not clang_std):
        kind, compiler, std_source = "gcc", gxx, gxx_std
    elif clangxx:
        kind, compiler, std_source = "clang", clangxx, clang_std
    else:
        kind, compiler, std_source = None, None, None
    return {
        "kind": kind,
        "compiler": compiler,
        "version": compiler_version_line(compiler),
        "gxx": gxx,
        "clangxx": clangxx,
        "std_source": std_source,
        "supports_modules": bool(compiler and std_source),
        "sandbox_mode": detect_sandbox_mode(),
    }


def macos_sdk_flags() -> list[str]:
    if sys.platform != "darwin":
        return []
    res = subprocess.run(["xcrun", "--show-sdk-path"], capture_output=True, text=True, timeout=30)
    sdk = res.stdout.strip()
    return ["-isysroot", sdk] if res.returncode == 0 and sdk else []


def base_flags(tc: dict[str, Any]) -> list[str]:
    if tc["kind"] == "clang":
        # Module flags also reach the link step, where they are unused.
        return ["-std=c++23", "-stdlib=libc++", "-Wno-unused-command-line-argument", *macos_sdk_flags()]
    return ["-std=c++23"]


PROBE_SOURCE = "#include <print>\nint main() { std::println(\"ok {}\", 42); }\n"


def link_flags_for(tc: dict[str, Any], cache_root: Path) -> list[str]:
    """How programs link against the compiler's C++ library, so they run without it installed on the
    computer. GCC: statically. Clang: the system libc++ when it is new enough, else the compiler's
    own. Found once by building and running a probe; cached in the course environment."""
    if tc["kind"] == "gcc":
        return ["-static"] if os.name == "nt" else ["-static-libstdc++", "-static-libgcc"]
    cache = cache_root / "cpp-clang"
    info_file = cache / "link.json"
    sig = f"{tc['compiler']}|{tc['version']}"
    try:
        info = json.loads(info_file.read_text(encoding="utf-8"))
        if info.get("sig") == sig:
            return info["flags"]
    except Exception:
        pass
    cache.mkdir(parents=True, exist_ok=True)
    (cache / "probe.cpp").write_text(PROBE_SOURCE, encoding="utf-8")
    candidates: list[list[str]] = [[]]
    lib_root = Path(tc["compiler"]).resolve().parent.parent / "lib"
    triple = subprocess.run([tc["compiler"], "-print-target-triple"], capture_output=True, text=True, timeout=10).stdout.strip()
    # The compiler's own target first (lib/x86_64-unknown-linux-gnu, not lib/i386-…).
    dirs = [lib_root / triple, lib_root] if triple else [lib_root]
    for d in [*dirs, *sorted(p for p in lib_root.glob("*") if p.is_dir() and p not in dirs)]:
        if (d / "libc++.a").exists() and (d / "libc++abi.a").exists():
            candidates.append(["-nostdlib++", str(d / "libc++.a"), str(d / "libc++abi.a")])
        for dylib in ("libc++.dylib", "libc++.so"):
            if (d / dylib).exists():
                candidates.append(["-nostdlib++", f"-L{d}", "-lc++", f"-Wl,-rpath,{d}"])
    exe = cache / ("probe.exe" if os.name == "nt" else "probe")
    errors: list[str] = []
    for flags in candidates:
        proc = subprocess.run([tc["compiler"], *base_flags(tc), "probe.cpp", *flags, "-o", str(exe)],
                              cwd=str(cache), capture_output=True, text=True, timeout=120)
        if proc.returncode == 0:
            run = subprocess.run([str(exe)], capture_output=True, text=True, timeout=30)
            if run.returncode == 0 and run.stdout.strip() == "ok 42":
                info_file.write_text(json.dumps({"sig": sig, "flags": flags}), encoding="utf-8")
                return flags
            errors.append(f"{flags}: probe exited {run.returncode} {run.stderr.strip()}")
        else:
            errors.append(f"{flags}: {proc.stderr.strip()[-400:]}")
    raise RuntimeError("No way to link C++ programs with this compiler:\n" + "\n".join(errors))


def ensure_std_module(tc: dict[str, Any], cache_root: Path) -> dict[str, Any]:
    """Builds the `std` module once per course environment. Returns the flags every compile needs,
    the objects to link, and (GCC) the gcm.cache folder compiles must find in their working folder."""
    if tc["kind"] == "gcc":
        std_obj, gcm_dir = ensure_gcc_std_module(tc["compiler"], tc["std_source"], cache_root)
        return {"compile_flags": ["-fmodules"], "link_objs": [str(std_obj)], "gcm_dir": gcm_dir}
    return ensure_clang_std_module(tc, cache_root)


def ensure_gcc_std_module(gxx: str, std_cc: str, cache_root: Path) -> tuple[Path, Path]:
    std_cache = cache_root / "cpp-std-gcm"
    std_cache.mkdir(parents=True, exist_ok=True)
    std_obj = std_cache / "std.o"
    gcm_dir = std_cache / "gcm.cache"
    stamp = std_cache / "std.stamp"
    expected_sig = f"{gxx}|{std_cc}"

    if std_obj.exists() and gcm_dir.exists() and stamp.exists():
        if stamp.read_text(encoding="utf-8", errors="ignore").strip() == expected_sig:
            return std_obj, gcm_dir

    for item in [std_obj, gcm_dir, stamp]:
        if item.is_dir():
            shutil.rmtree(item, ignore_errors=True)
        elif item.exists():
            item.unlink(missing_ok=True)

    proc = subprocess.run(
        [gxx, "-std=c++23", "-fmodules", "-fsearch-include-path", "-c", std_cc, "-o", str(std_obj)],
        cwd=str(std_cache),
        capture_output=True,
        text=True,
        timeout=180,
    )
    if proc.returncode != 0:
        raise RuntimeError(f"Failed to compile C++23 std module ({std_cc}):\n{proc.stderr}")

    stamp.write_text(expected_sig, encoding="utf-8")
    return std_obj, gcm_dir


def ensure_clang_std_module(tc: dict[str, Any], cache_root: Path) -> dict[str, Any]:
    cache = cache_root / "cpp-std-pcm"
    pcm, obj, stamp = cache / "std.pcm", cache / "std.o", cache / "std.stamp"
    flags = base_flags(tc)
    sig = f"{tc['compiler']}|{tc['std_source']}|{' '.join(flags)}"
    result = {"compile_flags": [f"-fmodule-file=std={pcm}"], "link_objs": [str(obj)], "gcm_dir": None}
    if pcm.exists() and obj.exists() and stamp.exists() and stamp.read_text(encoding="utf-8").strip() == sig:
        return result
    cache.mkdir(parents=True, exist_ok=True)
    for cmd in (
        [tc["compiler"], *flags, "-Wno-reserved-module-identifier", "--precompile", tc["std_source"], "-o", str(pcm)],
        [tc["compiler"], *flags, "-c", str(pcm), "-o", str(obj)],
    ):
        proc = subprocess.run(cmd, cwd=str(cache), capture_output=True, text=True, timeout=300)
        if proc.returncode != 0:
            raise RuntimeError(f"Failed to build the C++23 std module ({tc['std_source']}):\n{proc.stderr}")
    stamp.write_text(sig, encoding="utf-8")
    return result


MODULE_DECL = re.compile(r"^\s*export\s+module\s+([\w.]+(?::[\w.]+)?)\s*;", re.M)


def module_name(path: Path) -> str | None:
    m = MODULE_DECL.search(path.read_text(encoding="utf-8", errors="ignore"))
    return m.group(1) if m else None


# A linker older than the system's C runtime can't read the runtime's newer SFrame (stack trace)
# sections, e.g. the bundled binutils 2.45 against glibc built with binutils 2.46+. It leaves that
# optional section out of the program, says so, and still links; the program is unaffected.
HARMLESS_LINK_LINE = re.compile(r"ld(\.bfd)?(\.exe)?: error in .*\(\.sframe\); no \.sframe will be created\s*$")


def drop_harmless_link_lines(stderr_text: str) -> str:
    lines = stderr_text.splitlines(keepends=True)
    kept = [l for l in lines if not HARMLESS_LINK_LINE.search(l)]
    return stderr_text if len(kept) == len(lines) else "".join(kept)


def parse_diagnostics(stderr_text: str, workspace_dir: str, tests_dir: str) -> list[dict[str, Any]]:
    diags: list[dict[str, Any]] = []
    ws_prefix = str(Path(workspace_dir).resolve()) + os.sep
    ts_prefix = str(Path(tests_dir).resolve()) + os.sep if tests_dir and Path(tests_dir).exists() else ""

    for line in stderr_text.splitlines():
        m = DIAG_RE.match(line.strip())
        if not m:
            continue
        file_path, line_no, col_no, sev_raw, msg = m.groups()
        try:
            resolved = str(Path(file_path).resolve())
            if resolved.startswith(ws_prefix):
                file_path = resolved[len(ws_prefix):]
            elif ts_prefix and resolved.startswith(ts_prefix):
                file_path = "tests/" + resolved[len(ts_prefix):]
        except Exception:
            pass
        sev = "error" if "error" in sev_raw else ("warning" if sev_raw == "warning" else "note")
        diags.append({
            "file": file_path.replace("\\", "/"),
            "line": int(line_no),
            "column": int(col_no),
            "severity": sev,
            "message": msg,
        })
    return diags[:50]


def parse_test_cases(stdout_text: str) -> tuple[list[dict[str, Any]], str]:
    cases: list[dict[str, Any]] = []
    clean_lines: list[str] = []
    for line in stdout_text.splitlines():
        if line.startswith("B2C_TEST_CASE|"):
            parts = line.split("|", 3)
            if len(parts) == 4:
                _, name, status, msg = parts
                cases.append({
                    "name": name,
                    "passed": status == "PASS",
                    "message": msg,
                })
                continue
        clean_lines.append(line)
    return cases, "\n".join(clean_lines)


def resolve_files(base_dirs: list[Path], rel_list: list[str]) -> list[Path]:
    resolved: list[Path] = []
    for rel in rel_list:
        found = None
        for b in base_dirs:
            cand = b / rel
            if cand.exists():
                found = cand
                break
        if found is None:
            raise FileNotFoundError(f"Source file not found: {rel}")
        resolved.append(found)
    return resolved


def run_exercise(params: dict[str, Any]) -> dict[str, Any]:
    t0 = time.monotonic()
    workspace_dir = params["workspace_dir"]
    tests_dir = params.get("tests_dir", "")
    cache_dir = Path(params.get("cache_dir") or tempfile.gettempdir())
    env_dir_raw = params.get("env_dir")
    env_dir = Path(env_dir_raw) if env_dir_raw else None
    env_cache_root = env_dir if env_dir else cache_dir

    manifest = params.get("exercise_manifest", {})
    profile = params.get("profile") or manifest.get("default_profile") or "modules"
    mode = params.get("mode", "test")
    run_args = params.get("args") or []
    stdin_data = params.get("stdin") or ""
    sandbox_pref = params.get("sandbox") or "auto"
    timeout_s = max(1.0, float(params.get("timeout_ms", 10000)) / 1000.0)

    tc = detect_toolchain(env_dir)
    compiler = tc["compiler"]
    if not compiler:
        return {
            "status": "runner_error",
            "passed": False,
            "profile": profile,
            "sandbox_mode": tc["sandbox_mode"],
            "compile_exit_code": -1,
            "run_exit_code": -1,
            "duration_ms": int((time.monotonic() - t0) * 1000),
            "stdout": "",
            "stderr": "The C++ compiler is not installed yet. Set up the course to install it.",
            "compile_diagnostics": [],
            "test_cases": [],
        }

    if profile == "modules" and not tc["supports_modules"]:
        return {
            "status": "runner_error",
            "passed": False,
            "profile": profile,
            "sandbox_mode": tc["sandbox_mode"],
            "compile_exit_code": -1,
            "run_exit_code": -1,
            "duration_ms": int((time.monotonic() - t0) * 1000),
            "stdout": "",
            "stderr": "This compiler has no C++23 `std` module (bits/std.cc or libc++ std.cppm); use the `headers` profile.",
            "compile_diagnostics": [],
            "test_cases": [],
        }

    ws_path = Path(workspace_dir)
    tests_path = Path(tests_dir) if tests_dir else ws_path
    build_spec = (manifest.get("build") or {}).get(profile)

    with tempfile.TemporaryDirectory(prefix="b2c_cpp_") as tmp_str:
        tmp_dir = Path(tmp_str)
        inc_dir = tmp_dir / "_b2c_inc"
        inc_dir.mkdir(parents=True, exist_ok=True)
        (inc_dir / "b2c_test.hpp").write_text(B2C_TEST_HPP, encoding="utf-8")

        extra_flags: list[str] = [*base_flags(tc), "-Wall", "-Wextra"]
        link_objs: list[str] = []
        # Clang writes each module interface's .pcm here; importers find them by name.
        mods_dir = tmp_dir / "_b2c_mods"
        if profile == "modules":
            std_mod = ensure_std_module(tc, env_cache_root)
            extra_flags.extend([*std_mod["compile_flags"], "-DB2C_USE_MODULES=1"])
            if tc["kind"] == "clang":
                mods_dir.mkdir()
                extra_flags.append(f"-fprebuilt-module-path={mods_dir}")
            if std_mod["gcm_dir"]:
                shutil.copytree(std_mod["gcm_dir"], tmp_dir / "gcm.cache")
            link_objs.extend(std_mod["link_objs"])
        else:
            extra_flags.append("-DB2C_USE_MODULES=0")

        module_ifaces: list[Path] = []
        compile_units: list[Path] = []

        if build_spec:
            extra_flags.extend(build_spec.get("flags", []))
            if build_spec.get("module_interfaces"):
                module_ifaces = resolve_files([ws_path, tests_path], build_spec["module_interfaces"])
            shared = resolve_files([ws_path, tests_path], build_spec.get("shared_sources", []))
            compile_units.extend(shared)
            if mode == "test":
                compile_units.extend(resolve_files([tests_path, ws_path], build_spec.get("test_sources", [])))
            else:
                compile_units.extend(resolve_files([ws_path], build_spec.get("run_sources", build_spec.get("sources", []))))
        else:
            ws_cppms = sorted(ws_path.rglob("*.cppm"))
            ws_cpps = sorted(ws_path.rglob("*.cpp"))
            if profile == "modules":
                module_ifaces = ws_cppms
            if mode == "test" and tests_path.exists():
                test_cpps = sorted(tests_path.rglob("*.cpp"))
                compile_units.extend([p for p in ws_cpps if p.name != "main.cpp"])
                compile_units.extend(test_cpps)
            else:
                compile_units.extend(ws_cpps)

        include_flags = [
            f"-I{ws_path}",
            f"-I{inc_dir}",
        ]
        if tests_path.exists():
            include_flags.append(f"-I{tests_path}")
        if env_dir and (env_dir / "include").is_dir():
            include_flags.append(f"-I{env_dir / 'include'}")

        link_flags: list[str] = list(link_flags_for(tc, env_cache_root))
        if env_dir and (env_dir / "lib").is_dir():
            link_flags.append(f"-L{env_dir / 'lib'}")

        all_stderr: list[str] = []

        # Step 1: Compile module interfaces in order
        for idx, mod_file in enumerate(module_ifaces):
            obj = tmp_dir / f"mod_{idx}_{mod_file.stem}.o"
            cmd = [compiler, *extra_flags, *include_flags, "-c", str(mod_file), "-o", str(obj)]
            if tc["kind"] == "clang":
                name = module_name(mod_file) or mod_file.stem
                cmd[2:2] = ["-x", "c++-module", f"-fmodule-output={mods_dir / (name.replace(':', '-') + '.pcm')}"]
            c_proc = subprocess.run(cmd, cwd=str(tmp_dir), capture_output=True, text=True, timeout=30)
            if c_proc.stderr:
                all_stderr.append(c_proc.stderr)
            if c_proc.returncode != 0:
                stderr_joined = "\n".join(all_stderr)
                return {
                    "status": "compile_error",
                    "passed": False,
                    "profile": profile,
                    "sandbox_mode": tc["sandbox_mode"],
                    "compile_exit_code": c_proc.returncode,
                    "run_exit_code": -1,
                    "duration_ms": int((time.monotonic() - t0) * 1000),
                    "stdout": c_proc.stdout,
                    "stderr": stderr_joined,
                    "compile_diagnostics": parse_diagnostics(stderr_joined, workspace_dir, tests_dir),
                    "test_cases": [],
                }
            link_objs.append(str(obj))

        # Step 2: Compile implementation & test translation units
        for idx, src_file in enumerate(compile_units):
            obj = tmp_dir / f"unit_{idx}_{src_file.stem}.o"
            cmd = [compiler, *extra_flags, *include_flags, "-c", str(src_file), "-o", str(obj)]
            c_proc = subprocess.run(cmd, cwd=str(tmp_dir), capture_output=True, text=True, timeout=30)
            if c_proc.stderr:
                all_stderr.append(c_proc.stderr)
            if c_proc.returncode != 0:
                stderr_joined = "\n".join(all_stderr)
                return {
                    "status": "compile_error",
                    "passed": False,
                    "profile": profile,
                    "sandbox_mode": tc["sandbox_mode"],
                    "compile_exit_code": c_proc.returncode,
                    "run_exit_code": -1,
                    "duration_ms": int((time.monotonic() - t0) * 1000),
                    "stdout": c_proc.stdout,
                    "stderr": stderr_joined,
                    "compile_diagnostics": parse_diagnostics(stderr_joined, workspace_dir, tests_dir),
                    "test_cases": [],
                }
            link_objs.append(str(obj))

        # Step 3: Link executable
        exe_path = tmp_dir / ("a.exe" if os.name == "nt" else "a.out")
        link_cmd = [compiler, *extra_flags, *link_objs, *link_flags, "-o", str(exe_path)]
        l_proc = subprocess.run(link_cmd, cwd=str(tmp_dir), capture_output=True, text=True, timeout=30)
        link_stderr = l_proc.stderr if l_proc.returncode != 0 else drop_harmless_link_lines(l_proc.stderr)
        if link_stderr:
            all_stderr.append(link_stderr)
        if l_proc.returncode != 0:
            stderr_joined = "\n".join(all_stderr)
            return {
                "status": "compile_error",
                "passed": False,
                "profile": profile,
                "sandbox_mode": tc["sandbox_mode"],
                "compile_exit_code": l_proc.returncode,
                "run_exit_code": -1,
                "duration_ms": int((time.monotonic() - t0) * 1000),
                "stdout": l_proc.stdout,
                "stderr": stderr_joined,
                "compile_diagnostics": parse_diagnostics(stderr_joined, workspace_dir, tests_dir),
                "test_cases": [],
            }

        # Step 4: Execute compiled binary inside OS/resource sandbox (isolated temp work_dir)
        compile_stderr = "\n".join(all_stderr)
        diags = parse_diagnostics(compile_stderr, workspace_dir, tests_dir)
        active_sandbox = tc["sandbox_mode"]
        try:
            r_proc, active_sandbox = exec_sandboxed(
                exe_path,
                run_args,
                tmp_dir,
                env_dir,
                stdin_data,
                timeout_s,
                sandbox_pref=sandbox_pref,
            )
        except subprocess.TimeoutExpired as exc:
            return {
                "status": "timeout",
                "passed": False,
                "profile": profile,
                "sandbox_mode": active_sandbox,
                "compile_exit_code": 0,
                "run_exit_code": -1,
                "duration_ms": int((time.monotonic() - t0) * 1000),
                "stdout": exc.stdout or "",
                "stderr": compile_stderr + "\nExecution timed out.",
                "compile_diagnostics": diags,
                "test_cases": [],
            }

        combined_stderr = (compile_stderr + "\n" + r_proc.stderr).strip()
        if mode == "test":
            cases, clean_stdout = parse_test_cases(r_proc.stdout)
            all_pass = (r_proc.returncode == 0) and (len(cases) == 0 or all(c["passed"] for c in cases))
            return {
                "status": "passed" if all_pass else "failed",
                "passed": all_pass,
                "profile": profile,
                "sandbox_mode": active_sandbox,
                "compile_exit_code": 0,
                "run_exit_code": r_proc.returncode,
                "duration_ms": int((time.monotonic() - t0) * 1000),
                "stdout": clean_stdout,
                "stderr": combined_stderr,
                "compile_diagnostics": diags,
                "test_cases": cases,
            }
        else:
            ok = r_proc.returncode == 0
            return {
                "status": "passed" if ok else "failed",
                "passed": ok,
                "profile": profile,
                "sandbox_mode": active_sandbox,
                "compile_exit_code": 0,
                "run_exit_code": r_proc.returncode,
                "duration_ms": int((time.monotonic() - t0) * 1000),
                "stdout": r_proc.stdout,
                "stderr": combined_stderr,
                "compile_diagnostics": diags,
                "test_cases": [],
            }


def std_module_ready(tc: dict[str, Any], env_dir: Path) -> bool:
    if tc["kind"] == "gcc":
        return (env_dir / "cpp-std-gcm" / "std.o").exists() and (env_dir / "cpp-std-gcm" / "gcm.cache").exists()
    return (env_dir / "cpp-std-pcm" / "std.pcm").exists() and (env_dir / "cpp-std-pcm" / "std.o").exists()


def handle_env_check(params: dict[str, Any]) -> dict[str, Any]:
    """Only this plugin's own preparation steps. B2Course itself installs and checks the compiler."""
    env_dir = Path(params["env_dir"])
    course_dir = Path(params.get("course_dir") or "")
    environment = params.get("environment") or {}
    profiles = params.get("profiles") or ["modules", "headers"]

    tc = detect_toolchain(env_dir)
    items: list[dict[str, Any]] = []
    actions_needed: list[str] = []

    if "modules" in profiles:
        label = "C++23 `import std` module"
        if not tc["compiler"]:
            items.append({"id": "cpp23-std-module", "label": label, "status": "needs_setup",
                          "detail": "Built once the C++ compiler is installed."})
            actions_needed.append("Set up the course to install the C++ compiler")
        elif not tc["supports_modules"]:
            items.append({"id": "cpp23-std-module", "label": label, "status": "missing",
                          "detail": "This compiler has no `std` module; exercises can use the `headers` profile."})
            actions_needed.append("Use the `headers` runner profile")
        elif std_module_ready(tc, env_dir):
            items.append({"id": "cpp23-std-module", "label": label, "status": "ready",
                          "detail": f"Built from {tc['std_source']}"})
        else:
            items.append({"id": "cpp23-std-module", "label": label, "status": "needs_setup",
                          "detail": f"Builds from {tc['std_source']} into the course environment."})
            actions_needed.append("Build the C++23 `std` module")

    # Check any declarative libraries in environment.libraries
    libs = environment.get("libraries") or []
    for lib in libs:
        lib_id = lib.get("id") if isinstance(lib, dict) else str(lib)
        inc_candidate = env_dir / "include" / lib_id
        header_candidate = env_dir / "include" / f"{lib_id}.hpp"
        vendor_candidate = course_dir / "vendor" / "include" / lib_id if course_dir else None
        if inc_candidate.exists() or header_candidate.exists():
            items.append({
                "id": f"lib-{lib_id}",
                "label": f"Library: {lib_id}",
                "status": "ready",
                "detail": "Provisioned in course-local include directory.",
            })
        elif vendor_candidate and vendor_candidate.exists():
            items.append({
                "id": f"lib-{lib_id}",
                "label": f"Library: {lib_id}",
                "status": "needs_setup",
                "detail": "Bundled in course vendor/ — click Set Up Environment to stage into course env.",
            })
            actions_needed.append(f"Stage bundled library `{lib_id}` into course env")
        else:
            items.append({
                "id": f"lib-{lib_id}",
                "label": f"Library: {lib_id}",
                "status": "missing",
                "detail": f"Expected under {env_dir / 'include'}",
            })
            actions_needed.append(f"Provide header/library `{lib_id}`")

    sb_mode = tc["sandbox_mode"]
    ready = all(it["status"] == "ready" for it in items)
    return {
        "ready": ready,
        "sandbox_mode": sb_mode,
        "env_dir": str(env_dir),
        "disk_bytes": dir_size_bytes(env_dir),
        "items": items,
        "actions_needed": actions_needed,
    }


def handle_env_setup(params: dict[str, Any]) -> dict[str, Any]:
    env_dir = Path(params["env_dir"])
    course_dir = Path(params.get("course_dir") or "")
    profiles = params.get("profiles") or ["modules", "headers"]
    logs: list[str] = []

    (env_dir / "include").mkdir(parents=True, exist_ok=True)
    (env_dir / "lib").mkdir(parents=True, exist_ok=True)
    logs.append(f"Initialized isolated environment directory at {env_dir}")

    # Copy any course-bundled vendor headers/libs cleanly into env_dir
    if course_dir and course_dir.exists():
        for sub in ("include", "lib"):
            src = course_dir / "vendor" / sub
            dst = env_dir / sub
            if src.is_dir():
                shutil.copytree(src, dst, dirs_exist_ok=True)
                logs.append(f"Copied course vendor/{sub} into isolated env/{sub}")

    tc = detect_toolchain(env_dir)
    if tc["compiler"]:
        flags = link_flags_for(tc, env_dir)
        logs.append(f"Programs link with: {' '.join(flags) or 'the system C++ library'}")
    if "modules" in profiles and tc["supports_modules"]:
        logs.append(f"Building the C++23 `std` module from {tc['std_source']}...")
        ensure_std_module(tc, env_dir)
        logs.append("Built the `std` module.")

    state_file = env_dir / "env_state.json"
    state_file.write_text(
        json.dumps({"setup_at": int(time.time()), "sandbox_mode": tc["sandbox_mode"]}, indent=2),
        encoding="utf-8",
    )

    res = handle_env_check(params)
    res["logs"] = logs
    return res


def handle_env_cleanup(params: dict[str, Any]) -> dict[str, Any]:
    env_dir = Path(params["env_dir"])
    freed = dir_size_bytes(env_dir)
    if env_dir.exists():
        shutil.rmtree(env_dir, ignore_errors=False)
    return {
        "ok": True,
        "freed_bytes": freed,
    }


DUAL_PREAMBLE = "\n".join([
    "#if defined(B2C_USE_MODULES) && B2C_USE_MODULES",
    "import std;",
    "#else",
    "#include <algorithm>",
    "#include <array>",
    "#include <cmath>",
    "#include <compare>",
    "#include <format>",
    "#include <iostream>",
    "#include <limits>",
    "#include <optional>",
    "#include <print>",
    "#include <string>",
    "#include <string_view>",
    "#include <vector>",
    "#endif",
])


def handle_snippet(params: dict[str, Any]) -> dict[str, Any]:
    """Turn a lesson code snippet into a runnable playground file (works for both profiles)."""
    code = str(params.get("code", "")).replace("\r\n", "\n").strip()
    if re.search(r"^\s*import\s+std\s*;", code, re.M) and "B2C_USE_MODULES" not in code:
        code = re.sub(r"^\s*import\s+std\s*;", DUAL_PREAMBLE, code, count=1, flags=re.M)
    has_entry = re.search(r"\b(int\s+main\s*\(|export\s+module\s+|module\s*;)", code)
    if has_entry:
        if not re.search(r"B2C_USE_MODULES|#include|import\s+std\s*;", code):
            code = f"{DUAL_PREAMBLE}\n\n{code}"
        content = code + "\n"
    else:
        body = "\n".join(f"    {ln}" if ln.strip() else "" for ln in code.split("\n"))
        content = f"{DUAL_PREAMBLE}\n\nint main()\n{{\n    using namespace std;\n{body}\n    return 0;\n}}\n"
    return {"files": [{"path": "main.cpp", "content": content}], "open": "main.cpp"}


def main() -> None:
    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line:
            continue
        req_id = None
        try:
            req = json.loads(line)
            req_id = req.get("id")
            method = req.get("method", "")
            params = req.get("params") or {}

            if method == "runner/detect":
                result = detect_toolchain()
            elif method in ("runner/run", "runner/test"):
                result = run_exercise(params)
            elif method == "runner/snippet":
                result = handle_snippet(params)
            elif method == "env/check":
                result = handle_env_check(params)
            elif method == "env/setup":
                result = handle_env_setup(params)
            elif method == "env/cleanup":
                result = handle_env_cleanup(params)
            else:
                raise ValueError(f"Unknown RPC method: {method}")

            resp = {"jsonrpc": "2.0", "id": req_id, "result": result}
        except Exception as exc:
            resp = {
                "jsonrpc": "2.0",
                "id": req_id,
                "error": {"code": -32000, "message": str(exc)},
            }
        sys.stdout.write(json.dumps(resp) + "\n")
        sys.stdout.flush()


if __name__ == "__main__":
    main()
