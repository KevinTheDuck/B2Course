#!/usr/bin/env python3
"""B2Course Go runner plugin (JSON-RPC over stdio).

Methods: runner/detect, runner/run, runner/test, runner/snippet, env/check, env/setup, env/cleanup.
Go comes from B2Course's private tools (B2COURSE_TOOL_PATH); env/check and env/setup cover only this
plugin's own preparation (the course's Go workspace).
Exercises are Go modules: workspace (starter/solution copy) + tests/*_test.go are combined in a
temporary folder and run with `go test -json`. Network is off (GOPROXY=off): standard library only.
"""
from __future__ import annotations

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

DIAG_RE = re.compile(r"^(?:\./)?([^\s:]+\.go):(\d+):(\d+):\s*(.*)$")
SKIP_DIRS = {".git", ".b2c_build"}


def go_bin() -> str | None:
    """Go from B2Course's private tools only (B2COURSE_TOOL_PATH), never the system PATH."""
    tool_path = os.environ.get("B2COURSE_TOOL_PATH", "")
    return shutil.which("go", path=tool_path) if tool_path else None


def go_version() -> str:
    g = go_bin()
    if not g:
        return ""
    try:
        out = subprocess.run([g, "version"], capture_output=True, text=True, timeout=10)
        return out.stdout.strip()
    except Exception:
        return ""


def go_env(cache_dir: str, env_dir: str) -> dict[str, str]:
    env = dict(os.environ)
    cache = Path(cache_dir or tempfile.gettempdir()) / "go-build"
    gopath = Path(env_dir or tempfile.gettempdir()) / "gopath"
    cache.mkdir(parents=True, exist_ok=True)
    gopath.mkdir(parents=True, exist_ok=True)
    env.update({
        "GOCACHE": str(cache),
        "GOPATH": str(gopath),
        "GOPROXY": "off",
        "GOFLAGS": "-mod=mod",
        "GOTOOLCHAIN": "local",
        "GOTELEMETRY": "off",
        "CGO_ENABLED": "0",
    })
    return env


def copy_tree(src: Path, dst: Path) -> None:
    if not src.is_dir():
        return
    for root, dirs, files in os.walk(src):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS]
        rel = Path(root).relative_to(src)
        (dst / rel).mkdir(parents=True, exist_ok=True)
        for f in files:
            shutil.copy2(Path(root) / f, dst / rel / f)


def ensure_go_mod(work: Path) -> None:
    if not (work / "go.mod").exists():
        (work / "go.mod").write_text("module exercise\n\ngo 1.22\n", encoding="utf-8")


def parse_diagnostics(text: str) -> list[dict[str, Any]]:
    diags = []
    for line in text.splitlines():
        m = DIAG_RE.match(line.strip())
        if m:
            f, ln, col, msg = m.groups()
            diags.append({"file": f, "line": int(ln), "column": int(col), "severity": "error", "message": msg})
    return diags[:50]


def result(status: str, passed: bool, profile: str, t0: float, **kw: Any) -> dict[str, Any]:
    base = {
        "status": status,
        "passed": passed,
        "profile": profile,
        "compile_exit_code": 0,
        "run_exit_code": 0,
        "duration_ms": int((time.monotonic() - t0) * 1000),
        "stdout": "",
        "stderr": "",
        "compile_diagnostics": [],
        "test_cases": [],
    }
    base.update(kw)
    return base


def run_exercise(params: dict[str, Any], test_mode: bool) -> dict[str, Any]:
    t0 = time.monotonic()
    profile = params.get("profile") or "default"
    g = go_bin()
    if not g:
        return result("runner_error", False, profile, t0, compile_exit_code=-1, run_exit_code=-1,
                      stderr="Go is not installed yet. Set up the course to install it.")
    timeout_s = 90
    env = go_env(params.get("cache_dir", ""), params.get("env_dir", ""))
    with tempfile.TemporaryDirectory(prefix="b2c-go-") as tmp:
        work = Path(tmp)
        copy_tree(Path(params["workspace_dir"]), work)
        tests_dir = Path(params.get("tests_dir") or "/nonexistent")
        if test_mode:
            copy_tree(tests_dir, work)
        ensure_go_mod(work)

        if test_mode:
            cmd = [g, "test", "-json", "-count=1", "./..."]
        else:
            cmd = [g, "run", "."] + [str(a) for a in params.get("args") or []]
        try:
            proc = subprocess.run(cmd, cwd=work, env=env, input=params.get("stdin") or "",
                                  capture_output=True, text=True, timeout=timeout_s)
        except subprocess.TimeoutExpired as exc:
            return result("timeout", False, profile, t0, run_exit_code=-1,
                          stdout=(exc.stdout or "") if isinstance(exc.stdout, str) else "",
                          stderr="Timed out after %ds." % timeout_s)

        if not test_mode:
            diags = parse_diagnostics(proc.stderr)
            ok = proc.returncode == 0
            build_failed = bool(diags) and not ok
            return result("passed" if ok else ("compile_error" if build_failed else "failed"), ok, profile, t0,
                          compile_exit_code=proc.returncode if build_failed else 0,
                          run_exit_code=proc.returncode, stdout=proc.stdout, stderr=proc.stderr,
                          compile_diagnostics=diags)

        cases: dict[str, dict[str, Any]] = {}
        outputs: dict[str, list[str]] = {}
        plain: list[str] = []
        build_output: list[str] = []
        for line in proc.stdout.splitlines():
            try:
                ev = json.loads(line)
            except json.JSONDecodeError:
                plain.append(line)
                continue
            action = ev.get("Action")
            test = ev.get("Test")
            if action == "build-output":
                build_output.append(ev.get("Output", ""))
            elif action == "output":
                if test:
                    outputs.setdefault(test, []).append(ev.get("Output", ""))
                else:
                    out = ev.get("Output", "")
                    if not out.startswith(("ok ", "FAIL", "PASS", "?")):
                        plain.append(out.rstrip("\n"))
            elif action in ("pass", "fail", "skip") and test:
                msg = "".join(o for o in outputs.get(test, []) if not o.lstrip().startswith(("=== RUN", "--- PASS", "--- FAIL", "=== PAUSE", "=== CONT")))
                cases[test] = {"name": test, "passed": action != "fail", "message": msg.strip()[:2000]}
        stderr = (proc.stderr + "".join(build_output)).strip()
        diags = parse_diagnostics(stderr)
        if not cases and proc.returncode != 0:
            return result("compile_error" if diags else "failed", False, profile, t0,
                          compile_exit_code=proc.returncode, run_exit_code=-1,
                          stdout="\n".join(plain), stderr=stderr, compile_diagnostics=diags)
        all_pass = proc.returncode == 0 and all(c["passed"] for c in cases.values())
        return result("passed" if all_pass else "failed", all_pass, profile, t0,
                      run_exit_code=proc.returncode, stdout="\n".join(plain), stderr=stderr,
                      compile_diagnostics=diags, test_cases=list(cases.values()))


COMMON_PKGS = ["fmt", "strings", "strconv", "math", "errors", "os", "time", "sort", "slices", "maps", "unicode", "bytes"]


def handle_snippet(params: dict[str, Any]) -> dict[str, Any]:
    code = str(params.get("code", "")).replace("\r\n", "\n").strip("\n")
    if not re.search(r"^\s*package\s+\w+", code, re.M):
        has_main = re.search(r"^\s*func\s+main\s*\(", code, re.M)
        has_imports = re.search(r"^\s*import\s", code, re.M)
        body = code
        if not has_main:
            decls = re.search(r"^\s*(func|type)\s", code, re.M)
            if not decls:
                body = "func main() {\n" + "\n".join(("\t" + l) if l.strip() else "" for l in code.split("\n")) + "\n}"
        header = "package main\n\n"
        if not has_imports:
            used = [p for p in COMMON_PKGS if re.search(r"\b%s\." % re.escape(p), body)]
            if used:
                header += "import (\n" + "".join('\t"%s"\n' % p for p in used) + ")\n\n"
        code = header + body
    return {
        "files": [
            {"path": "main.go", "content": code.rstrip("\n") + "\n"},
            {"path": "go.mod", "content": "module playground\n\ngo 1.22\n"},
        ],
        "open": "main.go",
    }


def dir_size(path: Path) -> int:
    total = 0
    for root, _, files in os.walk(path):
        for f in files:
            try:
                total += (Path(root) / f).stat().st_size
            except OSError:
                pass
    return total


def handle_env_check(params: dict[str, Any]) -> dict[str, Any]:
    """Only this plugin's own preparation. B2Course itself installs and checks Go."""
    env_dir = Path(params.get("env_dir") or tempfile.gettempdir())
    ready = (env_dir / "gopath").is_dir()
    items = [{
        "id": "go-workspace",
        "label": "Go workspace for this course",
        "status": "ready" if ready else "needs_setup",
        "detail": str(env_dir / "gopath") if ready else "Created in the course environment folder.",
    }]
    return {
        "ready": ready,
        "sandbox_mode": "none",
        "env_dir": str(env_dir),
        "disk_bytes": dir_size(env_dir) if env_dir.exists() else 0,
        "items": items,
        "actions_needed": [] if ready else ["Create the Go workspace"],
    }


def handle_env_setup(params: dict[str, Any]) -> dict[str, Any]:
    env_dir = Path(params.get("env_dir") or tempfile.gettempdir())
    (env_dir / "gopath").mkdir(parents=True, exist_ok=True)
    res = handle_env_check(params)
    res["logs"] = [f"Prepared Go workspace cache at {env_dir}"]
    return res


def handle_env_cleanup(params: dict[str, Any]) -> dict[str, Any]:
    env_dir = Path(params.get("env_dir") or "")
    freed = dir_size(env_dir) if env_dir.exists() else 0
    if env_dir.exists():
        # Go marks module cache files read-only; make them writable before removal.
        for root, dirs, files in os.walk(env_dir):
            for n in dirs + files:
                try:
                    os.chmod(Path(root) / n, 0o755)
                except OSError:
                    pass
        shutil.rmtree(env_dir, ignore_errors=True)
    return {"ok": True, "freed_bytes": freed}


def main() -> None:
    for raw in sys.stdin:
        line = raw.strip()
        if not line:
            continue
        req_id = None
        try:
            req = json.loads(line)
            req_id = req.get("id")
            method = req.get("method", "")
            params = req.get("params") or {}
            if method == "runner/detect":
                v = go_version()
                result_obj: Any = {"available": bool(v), "version": v}
            elif method == "runner/run":
                result_obj = run_exercise(params, test_mode=False)
            elif method == "runner/test":
                result_obj = run_exercise(params, test_mode=params.get("mode") != "run")
            elif method == "runner/snippet":
                result_obj = handle_snippet(params)
            elif method == "env/check":
                result_obj = handle_env_check(params)
            elif method == "env/setup":
                result_obj = handle_env_setup(params)
            elif method == "env/cleanup":
                result_obj = handle_env_cleanup(params)
            else:
                raise ValueError(f"Unknown RPC method: {method}")
            resp = {"jsonrpc": "2.0", "id": req_id, "result": result_obj}
        except Exception as exc:  # noqa: BLE001
            resp = {"jsonrpc": "2.0", "id": req_id, "error": {"code": -32000, "message": str(exc)}}
        sys.stdout.write(json.dumps(resp) + "\n")
        sys.stdout.flush()


if __name__ == "__main__":
    main()
