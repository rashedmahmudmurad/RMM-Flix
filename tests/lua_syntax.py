"""Compile the entire player script with LuaJIT without running mpv bindings."""

from pathlib import Path

from lupa import luajit21


root = Path(__file__).resolve().parents[1]
script = root / "rmm-flix" / "scripts" / "dhakaflix.lua"
runtime = luajit21.LuaRuntime()
compiled = runtime.eval("loadfile")(str(script))
if isinstance(compiled, tuple) and compiled[0] is None:
    raise AssertionError(compiled[1])
print("LuaJIT full-script syntax: pass")
