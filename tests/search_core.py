"""Unit tests for the Lua player's search core (the block between SEARCH-CORE-BEGIN/END in dhakaflix.lua), run under
LuaJIT like mpv's. Needs: pip install lupa"""
import re, sys, pathlib
import lupa.luajit21 as L

root = pathlib.Path(__file__).resolve().parent.parent
src = (root / "rmm-flix/scripts/dhakaflix.lua").read_text(encoding="utf-8")
m = re.search(r"-- SEARCH-CORE-BEGIN.*?-- SEARCH-CORE-END", src, re.S)
if not m:
    sys.exit("search core markers not found")
lua = L.LuaRuntime()
lua.execute(m.group(0).replace("local SK =", "SK ="))
SK = lua.globals().SK

def line(kind, title, path, q=""):
    return "\t".join([kind, q, "192.0.2.11", title, path, "http://192.0.2.11" + path.replace(" ", "%20")])

E = "/DHAKA-FLIX-7/English Movies/"
rows = [
    line("D", "Black Swan (2010) 720p", E + "(2010)/Black Swan (2010) 720p"),
    line("V", "Black.Swan.720p.x264.BrRip.YIFY.mkv", E + "(2010)/Black Swan (2010) 720p/Black.Swan.720p.x264.BrRip.YIFY.mkv"),
    line("I", "black_swan_xlg.jpg", E + "(2010)/Black Swan (2010) 720p/black_swan_xlg.jpg"),
    line("D", "Black Swan Collection (1990-2020) 1080p", E + "Black Swan Collection (1990-2020) 1080p"),
    line("D", "Spider-Man (2002) 720p", E + "(2002)/Spider-Man (2002) 720p"),
    line("D", "The Amazing Spider-Man (2012) 720p", E + "(2012)/The Amazing Spider-Man (2012) 720p"),
    line("D", "Cats & Dogs-The Revenge of Kitty Galore (2010) 720p [Dual Audio]", E + "(2010)/Cats & Dogs-The Revenge of Kitty Galore (2010) 720p [Dual Audio]"),
    line("D", "Don't Be Afraid of the Dark (2010) 720p [Dual Audio]", E + "(2010)/Don't Be Afraid of the Dark (2010) 720p [Dual Audio]"),
    line("D", "WALL-E (2008) 720p", E + "(2008)/WALL-E (2008) 720p"),
    line("V", "Tom_&_Jerry.2021.1080p.mkv", E + "(2021)/Tom & Jerry (2021) 1080p/Tom_&_Jerry.2021.1080p.mkv"),
    line("D", "Alice in Wonderland (2010) 720p [Dual Audio]", E + "(2010)/Alice in Wonderland (2010) 720p [Dual Audio]"),
    line("D", "Quand les jeunes filles dorment \u00e9t\u00e9 (2010)", E + "(2010)/Quand \u00e9t\u00e9 (2010)"),
]
lua_rows = lua.table_from(rows)
SK.reset(lua_rows)
while not SK.build(5): pass

def search(q, limit=20000):
    nq = SK.nkey(q.lower()).strip()
    terms = lua.table_from([w for w in nq.split() if w])
    cands, truncated, warming = SK.scan(terms, limit)
    SK.rank(cands, nq)
    return [rows[i - 1] for i in cands.values()], truncated, warming

bad = 0
def check(name, cond, extra=""):
    global bad
    if not cond:
        bad += 1; print("FAIL", name, extra)

r, _, _ = search("black swan")
check("black swan: the movie folder ranks first", r[0].split("\t")[3] == "Black Swan (2010) 720p", r[:2])
check("black swan: video after folder", [x[0] for x in r][:2] == ["D", "D"] or r[1].startswith("D") , r)
check("black swan: picture ranks last", r[-1].startswith("I"), r)
check("spiderman words: 'spider man' finds Spider-Man", any("Spider-Man (2002)" in x for x in search("spider man")[0]))
check("spider man: exact-prefix title before 'The Amazing…'", search("spider man")[0][0].split("\t")[3].startswith("Spider-Man"))
check("tom and jerry finds 'Tom_&_Jerry'", any("Tom_&_Jerry" in x for x in search("tom and jerry")[0]))
check("tom & jerry typed with ampersand", any("Tom_&_Jerry" in x for x in search("tom & jerry")[0]))
check("dont be afraid finds Don't", len(search("dont be afraid")[0]) == 1)
check("don't (with apostrophe) finds it too", len(search("don't be afraid")[0]) == 1)
check("wall-e finds WALL-E", any("WALL-E" in x for x in search("wall-e")[0]))
check("wall e finds WALL-E", any("WALL-E" in x for x in search("wall e")[0]))
check("year search", len(search("2010")[0]) >= 5)
check("extension search 'jpg' finds the picture", any(x.startswith("I") for x in search("jpg")[0]))
check("non-ascii letters kept", len(search("\u00e9t\u00e9")[0]) == 1)
check("no match", search("zzzqqq")[0] == [])
check("dual audio words are matched like any word", len(search("dual audio")[0]) == 3)

# truncation flag and warm-up
big = lua.table_from([line("D", f"Batman {i}", f"/x/Batman {i}") for i in range(300)])
SK.reset(big)
SK.build(100)
_, trunc, warm = SK.scan(lua.table_from(["batman"]), 20000)
check("warming up is reported while keys are still being built", warm and not trunc)
while not SK.build(100): pass
c, trunc, warm = SK.scan(lua.table_from(["batman"]), 50)
check("limit reached is reported", trunc and len(list(c.values())) == 50 and not warm)

print("search core:", "all checks pass" if not bad else f"{bad} failing")
sys.exit(1 if bad else 0)
