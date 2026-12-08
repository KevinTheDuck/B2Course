"""Runs a Python test script, mapping a literal "python3" in its subprocess calls to this
interpreter. Windows has no python3 command, and the private Python from the catalog only
ships python.exe there.

usage: python py3shim.py <script.py> [args...]
"""
import runpy
import subprocess
import sys

_popen_init = subprocess.Popen.__init__


def _init(self, args, *rest, **kw):
    if isinstance(args, (list, tuple)) and args and args[0] == "python3":
        args = [sys.executable, *args[1:]]
    _popen_init(self, args, *rest, **kw)


subprocess.Popen.__init__ = _init
script = sys.argv[1]
sys.argv = sys.argv[1:]
runpy.run_path(script, run_name="__main__")
