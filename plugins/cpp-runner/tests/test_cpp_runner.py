#!/usr/bin/env python3
import json
import subprocess
import sys
import tempfile
from pathlib import Path

RUNNER = Path(__file__).resolve().parent.parent / "backend" / "runner.py"


def call_rpc(method: str, params: dict) -> dict:
    payload = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}) + "\n"
    proc = subprocess.run(
        [sys.executable, str(RUNNER)],
        input=payload,
        capture_output=True,
        text=True,
        timeout=120,
    )
    assert proc.returncode == 0, f"runner crashed: {proc.stderr}"
    resp = json.loads(proc.stdout.strip().splitlines()[0])
    assert "result" in resp, f"RPC error: {resp}"
    return resp["result"]


def main() -> None:
    tc = call_rpc("runner/detect", {})
    assert tc["supports_modules"], f"Expected C++23 module support: {tc}"

    with tempfile.TemporaryDirectory(prefix="b2c_cpp_test_") as tmp:
        root = Path(tmp)
        ws = root / "ws"
        tests = root / "tests"
        cache = root / "cache"
        ws.mkdir()
        tests.mkdir()
        cache.mkdir()

        # Dual-mode multi-file & module exercise!
        (ws / "math_ops.cppm").write_text(
            """export module math_ops;
import std;
export int add_values(int a, int b) { return a + b; }
""",
            encoding="utf-8",
        )
        (ws / "math_ops.hpp").write_text(
            """#pragma once
inline int add_values(int a, int b) { return a + b; }
""",
            encoding="utf-8",
        )
        (tests / "test_math.cpp").write_text(
            """#if B2C_USE_MODULES
import std;
import math_ops;
#else
#include "math_ops.hpp"
#endif
#include "b2c_test.hpp"

B2C_TEST("adds positive numbers") {
    B2C_ASSERT_EQ(add_values(2, 3), 5);
}

B2C_TEST("adds negative numbers") {
    B2C_ASSERT_EQ(add_values(-4, 1), -3);
}

B2C_RUN_ALL_TESTS()
""",
            encoding="utf-8",
        )

        manifest = {
            "id": "dual-mode-test",
            "profiles": ["modules", "headers"],
            "default_profile": "modules",
            "build": {
                "modules": {
                    "module_interfaces": ["math_ops.cppm"],
                    "shared_sources": [],
                    "test_sources": ["test_math.cpp"],
                },
                "headers": {
                    "shared_sources": [],
                    "test_sources": ["test_math.cpp"],
                },
            },
        }

        for profile in ["modules", "headers"]:
            res = call_rpc(
                "runner/test",
                {
                    "workspace_dir": str(ws),
                    "tests_dir": str(tests),
                    "cache_dir": str(cache),
                    "exercise_manifest": manifest,
                    "profile": profile,
                    "mode": "test",
                },
            )
            assert res["passed"] is True, f"{profile} failed: {res}"
            assert len(res["test_cases"]) == 2, f"Expected 2 test cases: {res}"
            assert all(t["passed"] for t in res["test_cases"])
            # A linker older than the system's C runtime reports skipped SFrame sections; not shown.
            assert "no .sframe will be created" not in res.get("stderr", ""), f"{profile}: {res['stderr']}"

        # Verify compile error produces structured diagnostics
        (ws / "math_ops.hpp").write_text("inline int add_values(int a, int b) { return missing_sym; }\n", encoding="utf-8")
        err_res = call_rpc(
            "runner/test",
            {
                "workspace_dir": str(ws),
                "tests_dir": str(tests),
                "cache_dir": str(cache),
                "exercise_manifest": manifest,
                "profile": "headers",
                "mode": "test",
            },
        )
        assert err_res["status"] == "compile_error"
        assert err_res["passed"] is False
        assert len(err_res["compile_diagnostics"]) > 0, f"Expected structured diagnostics: {err_res}"

    print("cpp-runner self-test PASSED (modules + headers + diagnostics)")


if __name__ == "__main__":
    main()
