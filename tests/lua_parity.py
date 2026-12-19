"""Checks that the Lua player's gateway normalization gives the same answers as tests/gateway_cases.json
(the same table tests/gateway.test.mjs checks the Node side against). Needs: pip install lupa"""
import json, re, sys, pathlib
import lupa.luajit21 as L

root = pathlib.Path(__file__).resolve().parent.parent
src = (root / "rmm-flix/scripts/dhakaflix.lua").read_text(encoding="utf-8")
m = re.search(r"local function normalize_gateway\(g\).*?\nend\n", src, re.S)
if not m:
    sys.exit("normalize_gateway not found in dhakaflix.lua")
lua = L.LuaRuntime()
lua.execute(m.group(0).replace("local function normalize_gateway", "function normalize_gateway"))
fn = lua.globals().normalize_gateway
bad = 0
for raw, want in json.loads((root / "tests/gateway_cases.json").read_text(encoding="utf-8")):
    got = fn(raw)
    if got != want:
        bad += 1
        print(f"FAIL {raw!r}: got {got!r}, want {want!r}")
print("lua normalize_gateway:", "all cases pass" if not bad else f"{bad} failing")
sys.exit(1 if bad else 0)
