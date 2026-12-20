"""Compile the entire player script with LuaJIT without running mpv bindings."""

from pathlib import Path
import re

from lupa import luajit21


root = Path(__file__).resolve().parents[1]
script = root / "rmm-flix" / "scripts" / "dhakaflix.lua"
runtime = luajit21.LuaRuntime()
compiled = runtime.eval("loadfile")(str(script))
if isinstance(compiled, tuple) and compiled[0] is None:
    raise AssertionError(compiled[1])
print("LuaJIT full-script syntax: pass")

text = script.read_text(encoding="utf-8")
match = re.search(r"function H\.direct_url\(url\).*?\nend", text, re.S)
if not match:
    raise AssertionError("direct URL encoder is missing")
runtime.execute("H = {}\n" + match.group())
actual = runtime.eval("H.direct_url")("http://172.16.50.7/A & B/বাংলা é's Movie.mkv")
expected = "http://172.16.50.7/A%20%26%20B/%E0%A6%AC%E0%A6%BE%E0%A6%82%E0%A6%B2%E0%A6%BE%20%C3%A9%27s%20Movie.mkv"
if actual != expected:
    raise AssertionError(f"encoded direct URL mismatch: {actual!r}")
print("LuaJIT direct URL encoding: pass")
assert runtime.eval("H.direct_url")("http://172.16.50.7/A (2026)/clip%20one.mp4") == "http://172.16.50.7/A%20%282026%29/clip%20one.mp4"
