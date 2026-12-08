#!/usr/bin/env python3
"""go-runner self-test: the plugin's own exercise template must work end to end.

Run by `b2course plugin-test go-runner` with the private Go (B2COURSE_TOOL_PATH) and Python.
"""
import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

PLUGIN = Path(__file__).resolve().parent.parent
RUNNER = PLUGIN / "backend" / "runner.py"
TEMPLATE = PLUGIN / "templates" / "exercise"


def call_rpc(method: str, params: dict) -> dict:
    payload = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}) + "\n"
    proc = subprocess.run([sys.executable, str(RUNNER)], input=payload, capture_output=True, text=True, timeout=300)
    assert proc.returncode == 0, f"runner crashed: {proc.stderr}"
    resp = json.loads(proc.stdout.strip().splitlines()[0])
    assert "result" in resp, f"RPC error: {resp}"
    return resp["result"]


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="b2c_go_test_") as tmp:
        root = Path(tmp)
        env_dir = root / "env"
        cache = root / "cache"
        cache.mkdir()

        setup = call_rpc("env/setup", {"env_dir": str(env_dir)})
        assert setup["ready"], f"env/setup did not finish: {setup}"

        def test(workspace: Path) -> dict:
            return call_rpc("runner/test", {
                "workspace_dir": str(workspace),
                "tests_dir": str(TEMPLATE / "tests"),
                "cache_dir": str(cache),
                "env_dir": str(env_dir),
                "profile": "default",
                "mode": "test",
            })

        sol = test(TEMPLATE / "solution")
        assert sol["passed"] is True, f"solution failed: {sol}"
        assert [c["name"] for c in sol["test_cases"]] == ["TestAdd"], sol

        st = test(TEMPLATE / "starter")
        assert st["passed"] is False and st["status"] == "failed", f"starter should fail: {st}"

        broken = root / "broken"
        shutil.copytree(TEMPLATE / "solution", broken)
        (broken / "exercise.go").write_text("package exercise\n\nfunc Add(a, b int) int { return missing }\n", encoding="utf-8")
        err = test(broken)
        assert err["status"] == "compile_error", f"expected a compile error: {err}"
        assert err["compile_diagnostics"], f"expected structured diagnostics: {err}"

        run = call_rpc("runner/run", {
            "workspace_dir": str(PLUGIN / "templates" / "playground"),
            "cache_dir": str(cache),
            "env_dir": str(env_dir),
            "profile": "default",
            "mode": "run",
        })
        assert run["passed"] is True, f"playground did not run: {run}"

    print("go-runner self-test PASSED (solution, starter, diagnostics, playground)")


if __name__ == "__main__":
    main()
