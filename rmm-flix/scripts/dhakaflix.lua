local mp = require("mp")
local utils = require("mp.utils")
local input = require("mp.input")

-- Paths: the packaged launcher sets DFX_DATA_DIR / DFX_CACHE_DIR (portable mode: <app>\data).
-- Without them (development) the original locations are used.
local function env_dir(k) local v = os.getenv(k) return (v and v ~= "") and v or nil end
local temp_dir = os.getenv("TEMP") or "C:\\Windows\\Temp"
local CACHE_DIR = env_dir("DFX_CACHE_DIR") or (temp_dir .. "\\rmmflix_cache")
-- TSV_PATH / META_PATH (this gateway's own index folder) are defined below, once GATEWAY_URL is known.
local local_app_dir = os.getenv("LOCALAPPDATA")
local BOOKMARK_DIR = env_dir("DFX_DATA_DIR") or (local_app_dir and local_app_dir ~= "" and (local_app_dir .. "\\RMMFlix")) or CACHE_DIR
local BOOKMARK_PATH = BOOKMARK_DIR .. "\\bookmarks.json"

-- Product branding shown in the UI and the window title (internal identifiers keep their names)
local BRAND = "RMM"
local APP_NAME = "RMM Flix"

-- Per-user configuration. The gateway is fixed; old saved addresses are ignored.
local function read_user_config()
    local f = io.open(BOOKMARK_DIR .. "\\config.json", "rb")
    if not f then return {} end
    local s = f:read("*a") or ""
    f:close()
    s = s:gsub("^\239\187\191", "")
    local t = utils.parse_json(s)
    return type(t) == "table" and t or {}
end
local USER_CONFIG = read_user_config()
-- Gateway address rules: same as normalizeGatewayUrl() in dfx_paths.mjs and UserConfig.NormalizeUrl in the launcher
-- (all three must produce the same string): trim; drop query/fragment and a trailing index/default file
-- (https://media.example/index.html -> https://media.example/); end with "/". Also used by H.cfg_sig below.
local function normalize_gateway(g)
    if type(g) ~= "string" then return "" end
    g = g:match("^%s*(.-)%s*$")
    if g == "" then return "" end
    if not g:find("://", 1, true) then g = "http://" .. g end
    local scheme = (g:match("^(%a[%w+.-]*)://") or ""):lower()
    if scheme ~= "http" and scheme ~= "https" then return "" end
    g = g:gsub("[?#].*$", "")
    local path_start = g:find("/", g:find("://", 1, true) + 3, true)
    local last = g:match("([^/]*)$"):lower()
    local base, ext = last:match("^(%a+)%.(%a+)$")
    if path_start and (base == "index" or base == "default") and (ext == "html" or ext == "htm" or ext == "php" or ext == "asp" or ext == "aspx") then
        g = g:sub(1, #g - #last)
    end
    if g:sub(-1) ~= "/" then g = g .. "/" end
    return g
end
local GATEWAY_URL = "http://172.16.50.4/"
-- Per-gateway folders, same rules as gatewayKey() in dfx_paths.mjs: lower case; scheme dropped ("https_" prefix for
-- https); every run of characters other than a-z 0-9 . - becomes "_"; leading/trailing . _ - trimmed; at most 80
-- characters. http://192.168.1.10/ -> 192.168.1.10. Index: cache\indexes\<key>\ , homepage: home\<key>\ (H.HOME_DIR).
local GW_KEY = (function(url)
    local scheme, rest = url:gsub("^%s+", ""):gsub("%s+$", ""):lower():match("^(https?)://(.+)$")
    if not scheme then return "_none" end
    local key = (scheme == "https" and "https_" or "") .. (rest:gsub("[^a-z0-9%.%-]+", "_"))
    key = key:gsub("^[%._%-]+", ""):gsub("[%._%-]+$", "")
    key = key:sub(1, 80):gsub("[%._%-]+$", "")
    return key ~= "" and key or "_none"
end)(GATEWAY_URL)
local TSV_PATH = CACHE_DIR .. "\\indexes\\" .. GW_KEY .. "\\search_index.tsv"
local META_PATH = CACHE_DIR .. "\\indexes\\" .. GW_KEY .. "\\index_meta.json"
mp.msg.verbose("gateway key: " .. GW_KEY .. " index: " .. TSV_PATH)
-- Media servers: the gateway's own host, the hosts listed in config.json serverHosts, otherwise hosts on the
-- gateway's network (same /24 for an IP gateway, same domain otherwise). Same rules as isServerHost() in
-- indexer_tsv.mjs; no address is built in.
local GW_HOST = (GATEWAY_URL:match("^https?://([^/:]+)") or ""):lower()
local SERVER_HOSTS = {}
-- Configured host overrides are intentionally ignored in the one-gateway edition.
local function is_server_host(h)
    h = (h or ""):lower()
    if h == "" or GW_HOST == "" then return false end
    if h == GW_HOST then return true end
    if next(SERVER_HOSTS) then return SERVER_HOSTS[h] == true end
    local ip4 = "^%d+%.%d+%.%d+%.%d+$"
    if GW_HOST:match(ip4) and h:match(ip4) then
        return GW_HOST:match("^(%d+%.%d+%.%d+)%.") == h:match("^(%d+%.%d+%.%d+)%.")
    end
    local dom = GW_HOST:match("([^%.]+%.[^%.]+)$") or GW_HOST
    return not h:match(ip4) and (h == dom or h:sub(-(#dom + 1)) == "." .. dom)
end
-- folder captions: a server on the gateway's /24 is shown by its last number (".7")
local function short_server(s)
    s = s or ""
    local pre = GW_HOST:match("^(%d+%.%d+%.%d+%.)%d+$")
    if pre and s:sub(1, #pre) == pre then return "." .. s:sub(#pre + 1) end
    return s
end

-- Everything mpv/FFmpeg plays (keep in sync with MEDIA_EXTS in indexer_tsv.mjs)
local MEDIA_EXTS = {}
for e in ([[.mkv .mp4 .avi .mov .webm .m4v .ts .m3u8 .wmv .iso .flv .f4v .mpg .mpeg .mpe .m2v .vob .m2ts .mts .3gp .3g2
    .ogv .ogm .divx .xvid .asf .rm .rmvb .qt .mxf .wtv .dv .y4m .mp3 .flac .m4a .aac .ogg .oga .opus .wav .wma .ac3 .dts
    .mka .ape .wv .aiff]]):gmatch("%S+") do MEDIA_EXTS[e] = true end
local SUB_EXTS = { [".srt"] = true, [".ass"] = true, [".ssa"] = true, [".vtt"] = true, [".sub"] = true }
local IMG_EXTS = { [".jpg"] = true, [".jpeg"] = true, [".png"] = true, [".webp"] = true, [".gif"] = true, [".bmp"] = true, [".avif"] = true }

local overlay = mp.create_osd_overlay("ass-events")
local playback_overlay = mp.create_osd_overlay("ass-events")

local active = true
local grid_mode = true
local raw_lines = {}
local index_meta = { totalEntries = 0, status = "Updating", updatedText = "Scanning..." }
local loaded_index_sig = ""

-- SEARCH-CORE-BEGIN (pure Lua, no mpv API: unit-tested by tests/search_core.py under LuaJIT)
-- Search works on a normalized KEY per index line, built once in small slices after the index loads (so typing never
-- re-lowercases 600k lines): lower case, apostrophes dropped ("Don't" -> "dont"), "&" -> " and ", every other run of
-- punctuation -> one space ("Spider-Man", "Black.Swan", "Tom_&_Jerry" all become words). Query terms get the same
-- treatment, so "tom and jerry", "black swan" and "wall-e" find what is on the server.
local SK = { src = {}, keys = {}, built = 0 }
function SK.nkey(str)
    str = str:lower():gsub("\226\128\153", ""):gsub("'", ""):gsub("&", " and ")
    str = str:gsub("[^%w\128-\255]+", " ")
    return str
end
-- key of one TSV line (kind, quality, server, title, folder, url): the decoded path plus the title when it differs
function SK.key_of(line)
    local title, path = line:match("^[^\t]*\t[^\t]*\t[^\t]*\t([^\t]*)\t([^\t]*)")
    if not title then return "" end
    local k, t = SK.nkey(path), SK.nkey(title)
    if t ~= "" and not k:find(t, 1, true) then k = k .. " " .. t end
    return k
end
function SK.reset(lines)
    if SK.timer then SK.timer:kill() SK.timer = nil end
    SK.src, SK.keys, SK.built = lines or {}, {}, 0
end
-- builds up to n more keys; true when all are built
function SK.build(n)
    local lines, keys, from = SK.src, SK.keys, SK.built
    local last = from + n
    if last > #lines then last = #lines end
    for j = from + 1, last do keys[j] = SK.key_of(lines[j]) end
    SK.built = last
    return last >= #lines
end
function SK.ready() return SK.built >= #SK.src end
-- row numbers whose key contains every term, in index order; stops at limit (second value true). While the keys are
-- still being built only the finished part is searched (third value true).
function SK.scan(terms, limit)
    local keys, nt, out, n = SK.keys, #terms, {}, 0
    for i = 1, SK.built do
        local k, ok = keys[i], true
        for t = 1, nt do
            if not k:find(terms[t], 1, true) then ok = false break end
        end
        if ok then
            n = n + 1
            out[n] = i
            if n >= limit then return out, true, not SK.ready() end
        end
    end
    return out, false, not SK.ready()
end
-- higher is better: exact title, then title starting with the query, then a word starting with it, then containing it;
-- folders (the cards with a poster) before video files before pictures; shorter titles before long collection names
function SK.score(line, q)
    local kind, title = line:match("^([^\t]*)\t[^\t]*\t[^\t]*\t([^\t]*)")
    local t = SK.nkey(title or "")
    local sc = 0
    if t == q then sc = 300
    elseif t:sub(1, #q) == q then sc = 200
    elseif (" " .. t):find(" " .. q, 1, true) then sc = 120
    elseif t:find(q, 1, true) then sc = 60 end
    sc = sc - math.min(#t, 200) / 10
    if kind == "D" then sc = sc + 25 elseif kind == "V" then sc = sc + 10 elseif kind == "I" then sc = sc - 20 end
    return sc
end
-- candidate rows ordered best first (ties keep index order)
function SK.rank(rows, q)
    local lines, sc = SK.src, {}
    for _, i in ipairs(rows) do sc[i] = SK.score(lines[i], q) end
    table.sort(rows, function(a, b)
        local x, y = sc[a], sc[b]
        if x ~= y then return x > y end
        return a < b
    end)
    return rows
end
-- SEARCH-CORE-END

local items = {}
local selected = 1
local scroll_offset = 0
local scroll_target = 0
local scroll_anim = nil
local current_url = GATEWAY_URL
local search_query = ""
local caret_pos = 0
local select_all = false
local search_focused = true
local caret_visible = true
local searching = false
local search_timer = nil
local status_msg = "Ready"
local last_click_row = 0
local last_click_time = 0
local last_mouse_x = -1
local last_mouse_y = -1
local last_flash_time = 0
local hovering_back_btn = false
local view_mode = "browse"
local bookmarks = {}
local bookmark_map = {}
local confirm_clear_all = false
local playing_bookmark_url = nil
local avail_check_gen = 0

-- get_script_directory() is nil for a single-file script (--script=...\dhakaflix.lua): use the file's folder
local script_dir = mp.get_script_directory()
    or (((debug.getinfo(1, "S") or {}).source or ""):match("^@(.*)[/\\][^/\\]*$")) or ""
local WORKER_JS = script_dir .. "\\..\\tmdb_worker.mjs"
local WORKER_URL = "http://127.0.0.1:" .. (env_dir("DFX_PORT") or "47821") .. "/resolve" -- DFX_PORT: tests only (the launcher clears it)
local TMDB_REQ_PATH = CACHE_DIR .. "\\tmdb_req.json"
local poster_cache = {}
local active_overlay_ids = {}
local rendered_overlays = {}
local poster_req_inflight = false
local poster_req_dirty = false
local poster_force_refresh = false
local poster_poll_timer = nil
local worker_launch_attempted = false

local function normalize_bookmark_key(it)
    if not it then return "" end
    if it.url and it.url ~= "" then
        return it.url:gsub("[#%?].*$", "")
    end
    return (it.server or "") .. "|" .. (it.folder or "") .. "|" .. (it.title or "")
end

local function rebuild_bookmark_map()
    bookmark_map = {}
    for i = 1, #bookmarks do
        local key = normalize_bookmark_key(bookmarks[i])
        if key ~= "" then bookmark_map[key] = i end
    end
end

local function is_bookmarked(it)
    if not it then return false end
    local key = normalize_bookmark_key(it)
    return key ~= "" and bookmark_map[key] ~= nil
end

local function save_bookmarks()
    mp.command_native({
        name = "subprocess",
        playback_only = false,
        capture_stdout = true,
        args = { "powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", script_dir .. "\\bridge.ps1", "mkdir", BOOKMARK_DIR },
    })
    local payload = utils.format_json({ version = 1, items = bookmarks })
    if not payload then return end
    local f = io.open(BOOKMARK_PATH, "w")
    if not f then return end
    f:write(payload)
    f:close()
end

local function load_bookmarks()
    local f = io.open(BOOKMARK_PATH, "r")
    if not f then
        bookmarks = {}
        rebuild_bookmark_map()
        return
    end
    local raw = f:read("*a")
    f:close()
    raw = (raw or ""):gsub("^\239\187\191", "")
    local parsed = utils.parse_json(raw or "")
    local list = (parsed and parsed.items) or parsed
    bookmarks = {}
    if type(list) == "table" then
        for i = 1, #list do
            local b = list[i]
            if type(b) == "table" and b.url and b.title then
                b.isDir = (b.kind == "D")
                b.isMedia = (b.kind == "V")
                b.isSub = (b.kind == "S")
                b.isImg = (b.kind == "I")
                b.availability = b.availability or "Checking"
                bookmarks[#bookmarks + 1] = b
            end
        end
    end
    rebuild_bookmark_map()
end

local function make_bookmark_entry(it)
    return {
        kind = it.kind or (it.isDir and "D" or (it.isMedia and "V" or (it.isSub and "S" or "I"))),
        quality = it.quality or "",
        server = it.server or "",
        title = it.title or "",
        folder = it.folder or "",
        url = it.url or "",
        isDir = it.isDir == true,
        isMedia = it.isMedia == true,
        isSub = it.isSub == true,
        isImg = it.isImg == true,
        addedAt = os.time(),
        availability = "Available",
    }
end

local function load_meta()
    local mf = io.open(META_PATH, "r")
    if not mf then return end
    local mraw = mf:read("*a")
    mf:close()
    local parsed = utils.parse_json(mraw)
    if parsed then index_meta = parsed end
end

local function load_index()
    load_meta()
    -- an index built for another gateway (changed in Settings) is not shown; the indexer is rebuilding it
    if type(index_meta.gatewayUrl) == "string" and index_meta.gatewayUrl ~= GATEWAY_URL then
        index_meta = { totalEntries = 0, status = "Updating", updatedText = "Rebuilding for the new gateway..." }
        raw_lines = {}
        SK.reset(raw_lines)
        loaded_index_sig = ""
        return
    end
    -- Re-read only when the index on disk changed (a new commit: tsvSha256, or the file's size/mtime). Never while a
    -- video is loaded (reading a large index would stall playback) or while a commit is half done (the metadata is
    -- written last and records the size). It is picked up when browsing resumes.
    local info = utils.file_info(TSV_PATH)
    if not info or not info.is_file then return end
    local sig = tostring(index_meta.tsvSha256 or "") .. "|" .. tostring(info.size) .. "|" .. tostring(info.mtime)
    if sig == loaded_index_sig and #raw_lines > 0 then return end
    if #raw_lines > 0 then
        if not mp.get_property_bool("idle-active", true) then return end
        local want = tonumber(index_meta.tsvBytes)
        if want and want ~= info.size then return end
    end
    local f = io.open(TSV_PATH, "r")
    if not f then return end
    local lines = {}
    for line in f:lines() do
        lines[#lines + 1] = line
    end
    f:close()
    raw_lines = lines
    loaded_index_sig = sig
    mp.msg.verbose("index loaded: " .. #lines .. " entries")
    -- search keys are built in small slices so the player never freezes; the search covers the finished part meanwhile
    SK.reset(lines)
    SK.pump = function()
        SK.timer = nil
        if SK.build(4000) then
            mp.msg.verbose("search keys built: " .. SK.built)
            if SK.on_ready then SK.on_ready() end
        else
            SK.timer = mp.add_timeout(0.015, SK.pump)
        end
    end
    SK.timer = mp.add_timeout(0.05, SK.pump)
end

local function parse_tsv_line(line)
    local kind, quality, server, title, folder, url =
        line:match("^([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)$")
    if not url then return nil end
    return {
        kind = kind,
        quality = quality,
        server = server,
        title = title,
        folder = folder,
        url = url,
        isDir = (kind == "D"),
        isMedia = (kind == "V"),
        isSub = (kind == "S"),
        isImg = (kind == "I"),
    }
end

local function fetch_url(url)
    local res = mp.command_native({
        name = "subprocess",
        playback_only = false,
        capture_stdout = true,
        args = { "curl.exe", "-s", "-L", "--proto", "=http,https", "--proto-redir", "=http,https", "--max-time", "6", url },
    })
    if res and res.status == 0 and res.stdout then return res.stdout end
    return nil
end

local function resolve_url(base, href)
    if href:match("^https?://") then return href
    elseif href:sub(1, 1) == "/" then
        local origin = base:match("^(https?://[^/]+)")
        return origin and (origin .. href) or href
    else
        local dir = base:match("^(https?://.*/)") or base
        return dir .. href
    end
end

local function get_ext(path)
    local ext = path:match("(%.[^%.%?#/]+)$")
    return ext and ext:lower() or ""
end

local function parse_folder(base_url, html)
    local list, seen = {}, {}
    local server = base_url:match("^https?://([^/]+)") or ""
    for href, text in html:gmatch('<a[^>]+href="([^"]+)"[^>]*>(.-)</a>') do
        local clean = text:gsub("<[^>]+>", ""):gsub("%s+", " "):match("^%s*(.-)%s*$")
        if href ~= ".." and href ~= "../" and not href:match("^/_h5ai") and not href:match("^[%?%#]") then
            local full = resolve_url(base_url, href)
            if is_server_host(full:match("^https?://([^/:]+)")) and not seen[full] then
                seen[full] = true
                local is_dir = full:sub(-1) == "/"
                local ext = get_ext(full)
                local is_media = (not is_dir) and (MEDIA_EXTS[ext] == true)
                local is_sub = (not is_dir) and (SUB_EXTS[ext] == true)
                local is_img = (not is_dir) and (IMG_EXTS[ext] == true)
                if is_dir or is_media or is_sub or is_img then
                    local q = ""
                    if full:lower():find("2160p") or full:lower():find("4k") then q = "4K"
                    elseif full:lower():find("1080p") then q = "1080p"
                    elseif full:lower():find("720p") then q = "720p" end
                    table.insert(list, {
                        kind = is_dir and "D" or (is_media and "V" or (is_sub and "S" or "I")),
                        title = clean ~= "" and clean or full,
                        url = full,
                        folder = base_url:gsub("^https?://[^/]+", ""),
                        server = server,
                        quality = q,
                        isDir = is_dir,
                        isMedia = is_media,
                        isSub = is_sub,
                        isImg = is_img,
                    })
                end
            end
        end
    end
    return list
end

local function ass_rect(x1, y1, x2, y2, color, alpha)
    return string.format(
        "{\\an7\\pos(0,0)\\p1\\bord0\\shad0\\1c%s\\1a%s}m %d %d l %d %d l %d %d l %d %d{\\p0}",
        color, alpha or "&H00&", x1, y1, x2, y1, x2, y2, x1, y2
    )
end

local function ass_escape(s)
    return s:gsub("\\", "\\\\"):gsub("{", "\\{"):gsub("}", "\\}")
end

local function truncate(s, max_len)
    if #s <= max_len then return s end
    -- never cut inside a UTF-8 sequence (e.g. "Shippûden")
    local cut = math.max(0, max_len - 2)
    while cut > 0 do
        local b = s:byte(cut + 1)
        if not b or b < 0x80 or b >= 0xC0 then break end
        cut = cut - 1
    end
    return s:sub(1, cut) .. ".."
end

local H
local function get_osd_size()
    if H and H.logical_size then return H.logical_size() end
    local dims = mp.get_property_native("osd-dimensions")
    if dims and dims.w and dims.w > 100 and dims.h and dims.h > 100 then
        return dims.w, dims.h
    end
    local w = mp.get_property_number("osd-width") or 1280
    local h = mp.get_property_number("osd-height") or 720
    if w < 100 then w = 1280 end
    if h < 100 then h = 720 end
    return w, h
end

local function get_max_rows(osd_h)
    local avail = osd_h - 175
    return math.max(5, math.floor(avail / 46))
end

local function clear_poster_overlays()
    for id = 1, 41 do
        if active_overlay_ids[id] then
            mp.commandv("overlay-remove", id)
            active_overlay_ids[id] = nil
            rendered_overlays[id] = nil
        end
    end
    -- 44 = poster inside the details popup (42 belongs to thumbfast)
    if active_overlay_ids[44] then
        mp.commandv("overlay-remove", 44)
        active_overlay_ids[44] = nil
        rendered_overlays[44] = nil
    end
end

local function set_poster_overlay(id, x, y, bgra_path, w, h)
    x,y=H.pixel(x),H.pixel(y)
    local sig = string.format("%d|%d|%d|%d|%s", x, y, w, h, bgra_path)
    if active_overlay_ids[id] and rendered_overlays[id] == sig then
        return
    end
    mp.commandv("overlay-add", id, x, y, bgra_path, 0, "bgra", w, h, w * 4)
    active_overlay_ids[id] = true
    rendered_overlays[id] = sig
end

-- Gateway browsing in the library style: hooks set further below (H is declared after this function), so the
-- browse grid's keyboard navigation, scrolling, card clicks and poster sizes share the library grid geometry.
local GW = {}
local function get_grid_layout(osd_w, osd_h)
    if GW.layout then
        local g = GW.layout()
        if g then return g end
    end
    local pad = 36
    local start_y = 170
    local bottom_reserved = 88
    local avail_w = math.max(300, osd_w - pad * 2)
    local avail_h = math.max(200, osd_h - start_y - bottom_reserved)
    local gap_x = 16
    local gap_y = 14
    local target_rows = (osd_h >= 980) and 3 or 2
    local max_card_h = math.floor((avail_h - gap_y * (target_rows - 1)) / target_rows)
    local poster_h = math.max(108, math.min(234, max_card_h - 62))
    poster_h = poster_h - (poster_h % 2)
    local poster_w = math.floor(poster_h * 2 / 3)
    poster_w = poster_w - (poster_w % 2)
    local card_w = poster_w + 16
    local card_h = poster_h + 62
    local cols = math.max(3, math.min(8, math.floor((avail_w + gap_x) / (card_w + gap_x))))
    local rows = math.max(1, math.floor((avail_h + gap_y) / (card_h + gap_y)))
    local total_grid_w = cols * card_w + (cols - 1) * gap_x
    local grid_x0 = pad + math.floor((avail_w - total_grid_w) / 2)
    return {
        pad = pad,
        start_y = start_y,
        gap_x = gap_x,
        gap_y = gap_y,
        poster_w = poster_w,
        poster_h = poster_h,
        card_w = card_w,
        card_h = card_h,
        cols = cols,
        rows = rows,
        max_cards = math.min(40, cols * rows),
        grid_x0 = grid_x0,
    }
end

local function clamp_grid_scroll(layout)
    if #items == 0 then
        scroll_offset = 0
        return
    end
    if selected < 1 then selected = 1 end
    if selected > #items then selected = #items end
    local cols = layout.cols
    scroll_offset = math.floor(scroll_offset / cols) * cols
    local max_scroll = math.max(0, (math.ceil(#items / cols) - layout.rows) * cols)
    if scroll_offset > max_scroll then scroll_offset = max_scroll end
    if scroll_offset < 0 then scroll_offset = 0 end
end

local function ensure_grid_scroll(layout)
    clamp_grid_scroll(layout)
    if #items == 0 then return end
    local cols = layout.cols
    local sel_row = math.floor((selected - 1) / cols)
    local top_row = math.floor(scroll_offset / cols)
    if sel_row < top_row then
        scroll_offset = sel_row * cols
    elseif sel_row >= top_row + layout.rows then
        scroll_offset = (sel_row - layout.rows + 1) * cols
    end
end

local render

-- Homepage state (view_mode == "home"); functions are attached further below.
H = {
    data = nil, mtime = nil, rows = {}, row = 0, vscroll = 0, min_band = 0,
    cols = {}, hscroll = {}, hits = {}, phits = {}, popup = nil, hover = nil, hover_timer = nil,
    details = {}, details_tries = {}, details_inflight = false, details_want = nil, feat_url = nil,
    watch = {}, watch_map = {}, now = nil, now_loaded = false, last_pos = 0, last_dur = 0, tick = 0,
    qpick = {}, featured = {}, featured_title = "", feat_idx = 1, pw = 0, ph = 0, vis = {},
}

overlay,playback_overlay=dofile(script_dir .. '/ui_pixels.lua')(H, mp, overlay, playback_overlay)
local function request_visible_posters(force)
    local src, first, limit, pw, ph
    if view_mode == "home" then
        if not active or #H.vis == 0 then return end
        src, first, limit, pw, ph = H.vis, 1, math.min(#H.vis, 40), H.pw, H.ph
    else
        if not active or not grid_mode or #items == 0 then return end
        local osd_w, osd_h = get_osd_size()
        local layout = get_grid_layout(osd_w, osd_h)
        pw, ph = layout.poster_w, layout.poster_h
        src, first = items, scroll_offset + 1
        limit = math.min(#items, scroll_offset + layout.max_cards + layout.cols)
        if limit - scroll_offset > 40 then limit = scroll_offset + 40 end
    end
    local req_items = {}
    local need_fetch = (force == true)
    -- TMDB request policy: homepage cards and the results of a search the user has finished typing (unchanged for
    -- about a second) may be looked up on TMDB; folder browsing and everything else is answered from the cache only.
    local ctx = (view_mode == "home") and "home" or "cache"
    if view_mode == "browse" and search_query ~= "" and H.sq_t and mp.get_time() - H.sq_t >= 0.9 then ctx = "search" end
    -- library layout: its own TMDB context (only the first page of the unfiltered Home view is "home") and
    -- rounded poster corners
    local radius = nil
    if view_mode == "home" and H.lib_active then ctx, radius = H.lctx or "cache", H.LRAD end
    if view_mode == "browse" and GW.on and GW.on() then radius = H.LRAD end

    for i = first, limit do
        local it = src[i]
        if it and it.url then
            local raster = H.raster_sizes and H.raster_sizes[it.url]
            local rw,rh = raster and raster.w or H.pixel(pw),raster and raster.h or H.pixel(ph)
            local sizes,missing = {},false
            local cached = poster_cache[it.url]
            for key,size in pairs(raster and raster.sizes or {}) do
                sizes[#sizes+1]=size
                if not cached or not cached.rasters or not H.file_ok(cached.rasters[key],size.w*size.h*4) then missing=true end
            end
            if force or missing or not cached or cached.status ~= "ready" or cached.persisted or cached.w ~= rw or cached.h ~= rh
                or cached.r ~= radius or (cached.tmdbPending and ctx ~= "cache") then
                need_fetch = true
            end
            req_items[#req_items + 1] = {
                title = it.title,
                folder = it.folder,
                url = it.url,
                isDir = it.isDir == true,
                isMedia = it.isMedia == true,
                isImg = it.isImg == true,
                isSub = it.isSub == true,
                width = rw, height = rh, rasters = sizes,
            }
        end
    end

    if not need_fetch or #req_items == 0 then return end
    -- worker unreachable: back off instead of spawning curl on every render
    if not force and H.poster_fail_at and mp.get_time() - H.poster_fail_at < 5 then return end

    if poster_req_inflight then
        poster_req_dirty = true
        if force then poster_force_refresh = true end
        return
    end

    local payload = utils.format_json({
        width = pw,
        height = ph,
        forceRefresh = (force == true),
        tmdb = ctx,
        radius = radius,
        items = req_items,
    })
    if not payload then return end

    local f = io.open(TMDB_REQ_PATH, "w")
    if not f then
        mp.command_native({
            name = "subprocess",
            playback_only = false,
            capture_stdout = true,
            args = { "powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", script_dir .. "\\bridge.ps1", "mkdir", CACHE_DIR },
        })
        f = io.open(TMDB_REQ_PATH, "w")
    end
    if not f then return end
    f:write(payload)
    f:close()

    poster_req_inflight = true
    mp.command_native_async({
        name = "subprocess",
        playback_only = false,
        capture_stdout = true,
        args = {
            "curl.exe", "-s", "--max-time", "2",
            "-X", "POST", "-H", "Content-Type: application/json",
            "--data-binary", "@" .. TMDB_REQ_PATH,
            WORKER_URL,
        },
    }, function(success, res)
        poster_req_inflight = false
        local ok = success and res and res.status == 0 and res.stdout and res.stdout ~= ""
        if not ok then
            H.poster_fail_at = mp.get_time()
            if not H.poster_retry_timer then
                H.poster_retry_timer = mp.add_timeout(5.5, function()
                    H.poster_retry_timer = nil
                    if active and (grid_mode or view_mode == "home") then request_visible_posters(false) end
                end)
            end
            if not worker_launch_attempted then
                worker_launch_attempted = true
                mp.command_native_async({
                    name = "subprocess",
                    playback_only = false,
                    detach = true,
                    -- packaged builds set DFX_NODE to the bundled node.exe; dev uses node on PATH
                    args = { env_dir("DFX_NODE") or "node", WORKER_JS },
                }, function() end)
                if poster_poll_timer then poster_poll_timer:kill() end
                poster_poll_timer = mp.add_timeout(0.8, function()
                    request_visible_posters(false)
                end)
            end
            return
        end

        local parsed = utils.parse_json(res.stdout)
        H.poster_fail_at = nil
        if parsed and type(parsed.results) == "table" then
            local changed = false
            for url, info in pairs(parsed.results) do
                local prev = poster_cache[url]
                if not prev or prev.status ~= info.status or prev.bgraPath ~= info.bgraPath or prev.w ~= info.w or prev.h ~= info.h or prev.title ~= info.title then
                    changed = true
                end
                poster_cache[url] = info
            end
            if changed then H.pc_save_soon() end
            if changed and active and (grid_mode or view_mode == "home") then
                render()
            end
            if parsed.pending and parsed.pending > 0 and active and (grid_mode or view_mode == "home") then
                if poster_poll_timer then poster_poll_timer:kill() end
                poster_poll_timer = mp.add_timeout(0.35, function()
                    request_visible_posters(false)
                end)
            end
        end

        if poster_req_dirty then
            local do_force = poster_force_refresh
            poster_req_dirty = false
            poster_force_refresh = false
            request_visible_posters(do_force)
        end
    end)
end

-- ---------- playback title bar ----------
-- Native-pixel title/Back overlay: reveal on movement, hide after three seconds.
-- The video always uses the full viewport; no permanent margin is reserved.
local TB_H = 40
local TB_BACK = { 8, 6, 170, 34 }
local tb = { title = "", shown = false, hide_timer = nil }
local render_playback_bar

local function tb_visible()
    if active then return false end
    return tb.shown
end

local function tb_set_margin()
    local m = 0
    local cur = mp.get_property_number("video-margin-ratio-top", 0) or 0
    if math.abs(cur - m) > 0.00005 then mp.set_property_number("video-margin-ratio-top", m) end
end

local function tb_kill_timer()
    if tb.hide_timer then tb.hide_timer:kill() tb.hide_timer = nil end
end

local function tb_hide_later(delay)
    if tb.hide_timer then return end
    tb.hide_timer = mp.add_timeout(delay, function()
        tb.hide_timer = nil
        if tb.shown then
            tb.shown = false
            render_playback_bar()
        end
    end)
end

render_playback_bar = function()
    mp.set_property_bool('user-data/rmm/player-title-visible', not active and tb_visible())
    tb_set_margin()
    if active or not tb_visible() then
        playback_overlay:remove()
        if hovering_back_btn then
            hovering_back_btn = false
            mp.remove_key_binding("df-play-mouse-back")
        end
        return
    end
    local osd_w, osd_h = get_osd_size()
    local mid = math.floor(TB_H / 2)
    local lx = TB_BACK[3] + 16
    local sx = lx + math.floor(#APP_NAME * 16 * 0.6) + 12
    local tx = sx + 14
    local max_chars = math.max(8, math.floor((osd_w - tx - 16) / (16 * 0.55)))
    local title = (tb.title ~= "" and tb.title) or mp.get_property("media-title", "") or ""
    local lines = {
        ass_rect(0, 0, osd_w, TB_H, "&H120D10&", "&H00&"),
        ass_rect(0, TB_H - 1, osd_w, TB_H, "&H2C2228&", "&H00&"),
        H.rrect(TB_BACK[1], TB_BACK[2], TB_BACK[3], TB_BACK[4], 9, hovering_back_btn and "&H3C2E36&" or "&H261C22&", "00"),
        H.f("{#an5#pos(%d,%d)#fs16#b1#bord0#shad0#c&HFFFFFF&}< Back to library", math.floor((TB_BACK[1] + TB_BACK[3]) / 2), mid),
        H.f("{#an4#pos(%d,%d)#fs16#b1#bord0#shad0#c&H1414E5&}%s {#c&HF5F0F0&}Player", lx, mid, BRAND),
        ass_rect(sx, 11, sx + 1, TB_H - 11, "&H4A3C44&", "&H00&"),
        H.f("{#an4#pos(%d,%d)#fs16#b1#bord0#shad0#c&HF2ECEE&}%s", tx, mid, (ass_escape(truncate(title, max_chars)))),
    }
    playback_overlay.res_x = osd_w
    playback_overlay.res_y = osd_h
    playback_overlay.data = table.concat(lines, "\n")
    playback_overlay:update()
end

local function get_card_display_title(it, meta)
    if meta and meta.source == "tmdb" and meta.title and meta.title ~= "" then
        if it.isMedia then
            local ep = it.title:match("([Ss]%d+[Ee]%d+)") or it.title:match("([Ee]pisode%s*%d+)")
            if ep then return meta.title .. " " .. ep:upper() end
        end
        return meta.title
    end
    return it.title or ""
end

-- Clean title for the title bar and window title: the TMDB title when known, otherwise the
-- file name without release tags (the year and SxxEyy are kept).
local function clean_file_title(name)
    local s = (name or ""):gsub("%.[%w]+$", "")
    s = s:gsub("%[[^%]]*%]", " "):gsub("[%._%(%)]", " "):gsub("%s+", " ")
    s = s:gsub("^%s+", ""):gsub("%s+$", "")
    local sn, en = s:match("[Ss](%d%d?)%s*[Ee](%d%d?%d?)")
    local cut = #s + 1
    local function at(pat)
        local i = s:find(pat, 2)
        if i and i < cut then cut = i end
        return i
    end
    local yi = at("%f[%d]19%d%d%f[%D]") or at("%f[%d]20%d%d%f[%D]")
    for _, pat in ipairs({ "%f[%w][Ss]%d%d?%s*[Ee]%d", "%f[%w]%d%d%d%d?[pP]%f[%W]", "%f[%w][Ww][Ee][Bb]",
        "%f[%w][Bb][Ll][Uu][Rr][Aa][Yy]", "%f[%w][Hh][Dd][Rr][Ii][Pp]", "%f[%w][Xx]26[45]", "%f[%w][Hh][Ee][Vv][Cc]" }) do
        at(pat)
    end
    local t = s:sub(1, cut - 1):gsub("[%s%-]+$", "")
    if t == "" then t = s end
    if sn then return string.format("%s · S%02dE%02d", t, tonumber(sn), tonumber(en)) end
    if yi and yi == cut then return string.format("%s (%s)", t, s:sub(yi, yi + 3)) end
    return t
end

local function media_display_title(it)
    local meta = poster_cache[it.url]
    if it.isMedia and meta and meta.source == "tmdb" and meta.title and meta.title ~= "" then
        local sn, en = (it.title or ""):match("[Ss](%d%d?)[%s%._%-]*[Ee](%d%d?%d?)")
        if sn then return string.format("%s · S%02dE%02d", meta.title, tonumber(sn), tonumber(en)) end
        local yr = tonumber(meta.year)
        if yr and not meta.title:find(tostring(yr), 1, true) then return string.format("%s (%d)", meta.title, yr) end
        return meta.title
    end
    if it.isImg then return it.title or "" end
    return clean_file_title(it.title)
end

render = function()
    H.raster_sizes = {}
    -- screen state for the GUI tests (user-data/orbit/ui), published only when it changes
    local ui = string.format('%s|%s|%s', active and view_mode or 'player', search_focused and 'search' or '-', H.libmode and 'lib' or 'classic')
    if ui ~= H.ui_pub then H.ui_pub = ui pcall(mp.set_property, 'user-data/orbit/ui', ui) end
    if not active then
        H.nav_ov:remove()
        clear_poster_overlays()
        overlay:remove()
        render_playback_bar()
        return
    end
    if H.action then H.action_draw() else H.nav_draw() end
    playback_overlay:remove()
    if H.browser_active() then H.browser_draw() return end
    if view_mode == "home" then H.render_home() return end
    if view_mode == "browse" then H.sync_view() end
    if H.gw_on() then H.render_gw() return end

    local osd_w, osd_h = get_osd_size()
    local pad = 36
    local max_rows = get_max_rows(osd_h)
    local max_chars = math.max(32, math.floor((osd_w - pad * 2 - 250) / 10))
    local home_x1, home_x2 = osd_w - pad - 90, osd_w - pad
    local bms_x1, bms_x2 = home_x1 - 154, home_x1 - 8
    local bm_x1, bm_x2 = bms_x1 - 144, bms_x1 - 8
    local view_x1, view_x2 = bm_x1 - 92, bm_x1 - 8
    local ref_x1, ref_x2 = view_x1 - 98, view_x1 - 8
    local set_x1, set_x2 = ref_x1 - 52, ref_x1 - 8
    local sel_item = items[selected]
    local sel_bookmarked = is_bookmarked(sel_item)
    local bm_btn_bg = sel_bookmarked and "&H3E2F1A&" or "&H2A2028&"
    local bm_btn_fg = sel_bookmarked and "&H44CCFF&" or "&HFFFFFF&"
    local bm_btn_label = sel_bookmarked and "★ Bookmarked" or "☆ Bookmark"
    local bms_btn_bg = (view_mode == "bookmarks") and "&H1414E5&" or "&H2A2028&"
    local view_btn_label = grid_mode and "☰ List" or "▦ Grid"

    local lines = { ass_rect(0, 0, osd_w, osd_h, "&H120D0D&", "&H08&") }
    if H.legacy_toolbar_visible(osd_w) then
        local toolbar = {
        ass_rect(set_x1, 51, set_x2, 81, "&H2A2028&", "&H00&"),
        H.txt(set_x1 + 13, 57, 17, "&HFFFFFF&", "⚙", true),
        ass_rect(ref_x1, 51, ref_x2, 81, "&H2A2028&", "&H00&"),
        string.format("{\\an7\\pos(%d,57)\\fs14\\b1\\c&HFFFFFF&}↻ Refresh", ref_x1 + 12),
        ass_rect(view_x1, 51, view_x2, 81, "&H2A2028&", "&H00&"),
        string.format("{\\an7\\pos(%d,57)\\fs14\\b1\\c&HFFFFFF&}%s", view_x1 + 15, view_btn_label),
        ass_rect(bm_x1, 51, bm_x2, 81, bm_btn_bg, "&H00&"),
        string.format("{\\an7\\pos(%d,57)\\fs14\\b1\\c%s}%s", bm_x1 + 12, bm_btn_fg, bm_btn_label),
        ass_rect(bms_x1, 51, bms_x2, 81, bms_btn_bg, "&H00&"),
        string.format("{\\an7\\pos(%d,57)\\fs14\\b1\\c&HFFFFFF&}★ Bookmarks (%d)", bms_x1 + 12, #bookmarks),
        ass_rect(home_x1, 51, home_x2, 81, "&H2A2028&", "&H00&"),
        string.format("{\\an7\\pos(%d,57)\\fs14\\b1\\c&HFFFFFF&}⌂ Home", home_x1 + 16),
        }
        for _, line in ipairs(toolbar) do lines[#lines + 1] = line end
    end

    if view_mode == "bookmarks" then
        table.insert(lines, ass_rect(pad - 2, 88, osd_w - pad + 2, 136, "&H44CCFF&", "&H00&"))
        table.insert(lines, ass_rect(pad, 90, osd_w - pad, 134, "&H221A1A&", "&H00&"))
        if confirm_clear_all then
            table.insert(lines, string.format(
                "{\\an7\\pos(%d,101)\\fs18\\b1\\c&H6677FF&}Clear all %d saved bookmarks? This cannot be undone.",
                pad + 16, #bookmarks
            ))
            table.insert(lines, ass_rect(osd_w - pad - 252, 96, osd_w - pad - 102, 128, "&H2A269E&", "&H00&"))
            table.insert(lines, string.format("{\\an7\\pos(%d,103)\\fs14\\b1\\c&HFFFFFF&}Confirm Clear [Y]", osd_w - pad - 238))
            table.insert(lines, ass_rect(osd_w - pad - 94, 96, osd_w - pad - 10, 128, "&H342C2C&", "&H00&"))
            table.insert(lines, string.format("{\\an7\\pos(%d,103)\\fs14\\b1\\c&HFFFFFF&}Cancel [N]", osd_w - pad - 82))
        else
            table.insert(lines, ass_rect(pad + 10, 96, pad + 104, 128, "&H34282E&", "&H00&"))
            table.insert(lines, string.format("{\\an7\\pos(%d,103)\\fs14\\b1\\c&HFFFFFF&}← Back", pad + 22))
            table.insert(lines, string.format(
                "{\\an7\\pos(%d,101)\\fs18\\b1\\c&H44CCFF&}★ Bookmarks {\\b0\\fs15\\c&HDCDCE6&}(%d saved locally — persists across restarts)",
                pad + 118, #bookmarks
            ))
            table.insert(lines, ass_rect(osd_w - pad - 224, 96, osd_w - pad - 114, 128, "&H34282E&", "&H00&"))
            table.insert(lines, string.format("{\\an7\\pos(%d,103)\\fs14\\b1\\c&HFFFFFF&}✕ Remove", osd_w - pad - 208))
            table.insert(lines, ass_rect(osd_w - pad - 106, 96, osd_w - pad - 10, 128, "&H262044&", "&H00&"))
            table.insert(lines, string.format("{\\an7\\pos(%d,103)\\fs14\\b1\\c&HFF99AA&}Clear All", osd_w - pad - 92))
        end
        table.insert(lines, string.format(
            "{\\an7\\pos(%d,146)\\fs14\\c&H88CCFF&}[Enter/Double-Click] Play or Open   [B / Del] Remove Selected   [Backspace / Esc] Back to Browse",
            pad
        ))
        if #items == 0 then
            table.insert(lines, string.format(
                "{\\an7\\pos(%d,190)\\fs17\\c&HA0A0B4&}No bookmarks saved yet. Select any movie, episode, or folder and press [B] / [Ctrl+B] or click [☆ Bookmark].",
                pad + 12
            ))
        end
    else
        local search_border_color = search_focused and "&H1414E5&" or "&H342828&"
        local search_x = pad
        local before_caret = search_query:sub(1, caret_pos)
        local after_caret = search_query:sub(caret_pos + 1)
        local caret_char = (search_focused and caret_visible) and "|" or " "
        local display_text
        if search_query == "" and not search_focused then
            display_text = "{\\c&H88889A&}Click here or press [/] to search all servers..."
        elseif search_query == "" then
            display_text = string.format("{\\c&HFFFFFF&}%s{\\c&H88889A&}Type to search %d entries...", caret_char, #raw_lines)
        else
            display_text = string.format("{\\c&HFFFFFF&}%s{\\c&H00D4FF&}%s{\\c&HFFFFFF&}%s", ass_escape(before_caret), caret_char, ass_escape(after_caret))
        end

        table.insert(lines, ass_rect(search_x - 2, 88, osd_w - pad + 2, 136, search_border_color, "&H00&"))
        table.insert(lines, ass_rect(search_x, 90, osd_w - pad, 134, "&H221A1A&", "&H00&"))

        if select_all and #search_query > 0 then
            local sel_w = math.min(osd_w - pad - 20, search_x + 16 + #search_query * 11)
            table.insert(lines, ass_rect(search_x + 14, 97, sel_w, 127, "&H7A3E2E&", "&H00&"))
        end

        table.insert(lines, string.format("{\\an7\\pos(%d,101)\\fs19\\b0}%s", search_x + 16, display_text))
        local browse_status = searching and 'Searching…' or status_msg
        table.insert(lines, string.format(
            "{\\an7\\pos(%d,146)\\fs13\\c&H88CCFF&}%s",
            pad, ass_escape(truncate(browse_status, max_chars))
        ))
    end

    if grid_mode then
        local layout = get_grid_layout(osd_w, osd_h)
        clamp_grid_scroll(layout)
        local end_i = math.min(#items, scroll_offset + layout.max_cards)
        local ov_id = 0
        local card_title_max = math.max(12, math.floor((layout.card_w - 14) / 7))
        local card_sub_max = math.max(12, math.floor((layout.card_w - 14) / 6))
        -- hover/details popup (browse & search) reuses the homepage popup
        H.phits, H.hits = {}, {}
        local pp = H.popup
        if pp and (view_mode ~= "browse" or not pp.bi or pp.bi ~= selected or not items[pp.bi] or pp.scroll ~= scroll_offset) then
            H.kill_popup()
            H.nav_draw()
        end
        local bpr = H.popup and H.popup_rect({ w = osd_w, h = osd_h, pad = pad, top = layout.start_y }) or nil
        H.prect = bpr

        for i = scroll_offset + 1, end_i do
            local it = items[i]
            local slot = i - scroll_offset - 1
            local col = slot % layout.cols
            local row = math.floor(slot / layout.cols)
            local cx = layout.grid_x0 + col * (layout.card_w + layout.gap_x)
            local cy = layout.start_y + row * (layout.card_h + layout.gap_y)
            H.phits[#H.phits + 1] = { cx, cy, cx + layout.card_w, cy + layout.card_h, r = -1, i = i }
            local is_sel = (i == selected)
            local starred = is_bookmarked(it)
            local meta = poster_cache[it.url]

            if is_sel then
                table.insert(lines, ass_rect(cx - 2, cy - 2, cx + layout.card_w + 2, cy + layout.card_h + 2, "&H1414E5&", "&H00&"))
                table.insert(lines, ass_rect(cx, cy, cx + layout.card_w, cy + layout.card_h, "&H261A20&", "&H00&"))
            else
                table.insert(lines, ass_rect(cx - 1, cy - 1, cx + layout.card_w + 1, cy + layout.card_h + 1,
                    (H.hover_draw == ('-1:' .. i)) and "&H9A8C94&" or "&H2E2228&", "&H00&"))
                table.insert(lines, ass_rect(cx, cy, cx + layout.card_w, cy + layout.card_h, "&H191318&", "&H00&"))
            end

            local tag = it.isDir and "DIR" or (it.isMedia and "VID" or (it.isSub and "SUB" or "IMG"))
            local tag_color = it.isDir and "&HFFCC44&" or (it.isMedia and "&H80DE4A&" or (it.isSub and "&HCCAAFF&" or "&HFFAA66&"))
            local q_badge = it.qlabel and (" " .. it.qlabel) or ((it.quality and it.quality ~= "") and (" " .. it.quality) or "")
            table.insert(lines, string.format(
                "{\\an7\\pos(%d,%d)\\fs11\\b1\\c%s}%s{\\c&H88CCFF&}%s",
                cx + 8, cy + 4, tag_color, tag, q_badge
            ))
            -- DUAL AUDIO pill in the card header, right of the type/quality tag (short form on narrow cards)
            if H.item_dual(it) then
                local room = (cx + layout.card_w - 26) - (cx + 8 + math.floor((#tag + #q_badge) * 5.7) + 4)
                local lbl = (room >= H.pill_w('DUAL AUDIO', 9)) and 'DUAL AUDIO' or ((room >= H.pill_w('DUAL', 9)) and 'DUAL' or nil)
                if lbl then H.dual_pill(lines, cx + layout.card_w - 26, cy + 11, 9, lbl, true) end
            end
            table.insert(lines, string.format(
                "{\\an7\\pos(%d,%d)\\fs14\\b1\\c%s}%s",
                cx + layout.card_w - 22, cy + 2, starred and "&H44CCFF&" or "&H77778A&", starred and "★" or "☆"
            ))

            local px = cx + 8
            local py = cy + 23
            local pw, ph = layout.poster_w, layout.poster_h
            table.insert(lines, ass_rect(px, py, px + pw, py + ph, "&H120E14&", "&H00&"))

            ov_id = ov_id + 1
            if meta and meta.bgraPath and meta.bgraPath ~= "" and tonumber(meta.w) and tonumber(meta.h)
                and not H.overlap({ px, py, px + pw, py + ph }, bpr) then
                -- cached artwork of another size is scaled until the worker delivers this size
                H.ov(ov_id, px, py, meta, meta.w, meta.h, pw, ph)
            else
                if active_overlay_ids[ov_id] then
                    mp.commandv("overlay-remove", ov_id)
                    active_overlay_ids[ov_id] = nil
                    rendered_overlays[ov_id] = nil
                end
                local loading = (not meta or meta.status == "loading") and not H.offline_posters()
                local icon_lbl = it.isDir and "FOLDER" or (it.isMedia and "VIDEO" or (it.isSub and "SUBTITLE" or "IMAGE"))
                H.tile(lines, px, py, pw, ph, get_card_display_title(it, meta), loading, icon_lbl)
            end

            local disp_title = get_card_display_title(it, meta)
            table.insert(lines, string.format(
                "{\\an7\\pos(%d,%d)\\fs13\\b1\\c%s}%s",
                cx + 8, py + ph + 5, is_sel and "&HFFFFFF&" or "&HE4E4EE&", ass_escape(truncate(disp_title, card_title_max))
            ))
            local yr_str = (meta and meta.year) and tostring(meta.year) or ""
            local sub_parts = {}
            if yr_str ~= "" then sub_parts[#sub_parts + 1] = yr_str end
            if it.quality and it.quality ~= "" then sub_parts[#sub_parts + 1] = it.quality end
            if view_mode == "bookmarks" and it.availability == "Unavailable" then
                sub_parts[#sub_parts + 1] = "Unavailable"
            elseif it.server and it.server ~= "" then
                sub_parts[#sub_parts + 1] = short_server(it.server)
            end
            local sub_line = table.concat(sub_parts, " • ")
            local sub_color = (view_mode == "bookmarks" and it.availability == "Unavailable") and "&H6666FF&" or "&H8E8EA4&"
            table.insert(lines, string.format(
                "{\\an7\\pos(%d,%d)\\fs11\\b0\\c%s}%s",
                cx + 8, py + ph + 22, sub_color, ass_escape(truncate(sub_line, card_sub_max))
            ))
            if it.isMedia or it.isSub or it.isDir then
                table.insert(lines, H.txt(cx + layout.card_w - 47, py + ph + 20, 18, '&HFFFFFF&', '↓', true))
                table.insert(lines, H.txt(cx + layout.card_w - 25, py + ph + 20, 18, '&HFFFFFF&', '⧉', true))
            end
        end

        for id = ov_id + 1, 41 do
            if active_overlay_ids[id] then
                mp.commandv("overlay-remove", id)
                active_overlay_ids[id] = nil
                rendered_overlays[id] = nil
            end
        end

        local bar_y1, bar_y2 = osd_h - 76, osd_h - 14
        table.insert(lines, ass_rect(pad, bar_y1, osd_w - pad, bar_y2, "&H1A1419&", "&H00&"))
        if sel_item then
            local smeta = poster_cache[sel_item.url]
            local stitle = get_card_display_title(sel_item, smeta)
            local syr = (smeta and smeta.year) and (" (" .. tostring(smeta.year) .. ")") or ""
            local sgenres = (smeta and type(smeta.genres) == "table" and #smeta.genres > 0) and ("  •  " .. table.concat(smeta.genres, ", ")) or ""
            local squal = (sel_item.quality and sel_item.quality ~= "") and ("  [" .. sel_item.quality .. "]") or ""
            local ssrc = (smeta and smeta.source == "tmdb") and "TMDB" or ((smeta and smeta.source == "gateway") and "Gateway Art" or (sel_item.isDir and "Folder" or "File"))
            local hdr_max = math.max(36, math.floor((osd_w - pad * 2 - 40) / 8))
            local desc_max = math.max(48, math.floor((osd_w - pad * 2 - 40) / 5.5))
            local hdr_text = stitle .. syr .. squal .. sgenres .. "  [" .. ssrc .. " | " .. (sel_item.server or "") .. "]"
            local desc_text = (smeta and smeta.overview and smeta.overview ~= "") and smeta.overview or (sel_item.folder or sel_item.url or "")
            table.insert(lines, string.format(
                "{\\an7\\pos(%d,%d)\\fs16\\b1\\c&HFFFFFF&}%s",
                pad + 14, bar_y1 + 8, ass_escape(truncate(hdr_text, hdr_max))
            ))
            table.insert(lines, string.format(
                "{\\an7\\pos(%d,%d)\\fs12\\b0\\c&HA8A8BC&}%s",
                pad + 14, bar_y1 + 33, ass_escape(truncate(desc_text, desc_max))
            ))
        end
    else
        clear_poster_overlays()
        local start_y = 176
        local row_h = 46
        local end_i = math.min(#items, scroll_offset + max_rows)

        for i = scroll_offset + 1, end_i do
            local it = items[i]
            local y = start_y + (i - scroll_offset - 1) * row_h
            local is_sel = (i == selected)
            local starred = is_bookmarked(it)

            if is_sel then
                table.insert(lines, ass_rect(pad, y, osd_w - pad, y + row_h - 4, "&H3A242E&", "&H00&"))
            end

            local tag = it.isDir and "[DIR]" or (it.isMedia and "[VID]" or (it.isSub and "[SUB]" or "[IMG]"))
            local tag_color = it.isDir and "&HFFCC44&" or (it.isMedia and "&H80DE4A&" or (it.isSub and "&HCCAAFF&" or "&HFFAA66&"))
            local qual = (it.quality and it.quality ~= "") and (" [" .. it.quality .. "]") or ""
            local star_prefix = starred and "{\\c&H44CCFF&}★ " or ""
            local unavail_badge = (view_mode == "bookmarks" and it.availability == "Unavailable") and " {\\c&H6666FF&}[Unavailable]" or ""
            if H.item_dual(it) then unavail_badge = "  {\\fs13\\c&H5CC8F7&}DUAL AUDIO{\\fs18}" .. unavail_badge end
            local title_color = is_sel and "&HFFFFFF&" or "&HDCDCE6&"
            local path_info = string.format("[%s] %s", it.server or "", truncate(it.folder or "", max_chars + 10))

            table.insert(lines, string.format(
                "{\\an7\\pos(%d,%d)\\fs18\\b1}%s{\\c%s}%s {\\b%d\\c%s}%s{\\c&H88CCFF&}%s%s",
                pad + 12, y + 3, star_prefix, tag_color, tag, is_sel and 1 or 0, title_color, ass_escape(truncate(it.title, max_chars)), qual, unavail_badge
            ))
            table.insert(lines, string.format(
                "{\\an7\\pos(%d,%d)\\fs12\\b0\\c&H88889A&}%s",
                pad + (starred and 88 or 68), y + 25, ass_escape(path_info)
            ))
            if view_mode == "bookmarks" then
                table.insert(lines, ass_rect(osd_w - pad - 90, y + 8, osd_w - pad - 10, y + row_h - 12, "&H2E222A&", "&H00&"))
                table.insert(lines, string.format("{\\an7\\pos(%d,%d)\\fs12\\b1\\c&HFF99AA&}✕ Remove", osd_w - pad - 78, y + 13))
            elseif it.isMedia or it.isSub or it.isDir then
                table.insert(lines, H.txt(osd_w - pad - 70, y + 9, 18, '&HFFFFFF&', '↓', true))
                table.insert(lines, H.txt(osd_w - pad - 38, y + 9, 18, '&HFFFFFF&', '⧉', true))
            end
        end
    end

    overlay.res_x = osd_w
    overlay.res_y = osd_h
    if grid_mode and view_mode == "browse" and H.popup and H.prect then
        local want, need = {}, {}
        H.draw_popup({ w = osd_w, h = osd_h, pad = pad, top = 0 }, H.prect, lines, {}, want)
        for _, u in ipairs(want) do if not H.ready(H.details[u]) then need[#need + 1] = u end end
        if #need > 0 then H.queue_details(need) end
    end
    H.pop_ov_finish()
    overlay.data = table.concat(lines, "\n")
    overlay:update()

    if grid_mode then
        request_visible_posters(false)
    end
end

local function check_bookmarks_availability()
    avail_check_gen = avail_check_gen + 1
    local gen = avail_check_gen
    local idx = 1
    local function check_next()
        if gen ~= avail_check_gen or view_mode ~= "bookmarks" or idx > #bookmarks then return end
        local b = bookmarks[idx]
        local cur_idx = idx
        idx = idx + 1
        mp.command_native_async({
            name = "subprocess",
            playback_only = false,
            capture_stdout = true,
            args = { "curl.exe", "-s", "-o", "NUL", "-w", "%{http_code}", "-I", "--max-time", "2", b.url },
        }, function(success, res)
            if gen ~= avail_check_gen then return end
            local code = success and res and res.status == 0 and tonumber(res.stdout or "") or 0
            if code >= 200 and code < 400 then
                b.availability = "Available"
            else
                b.availability = "Unavailable"
            end
            if view_mode == "bookmarks" and items[cur_idx] then
                items[cur_idx].availability = b.availability
                render()
            end
            check_next()
        end)
    end
    check_next()
end

local function open_bookmarks()
    if H.nav_page == 'bookmarks' then return end
    H.nav_push('bookmarks')
    H.nav_clear_layers()
    view_mode = "bookmarks"
    search_focused, searching = false, false
    confirm_clear_all = false
    local bf = io.open(BOOKMARK_PATH, "r")
    if bf then
        bf:close()
        load_bookmarks()
    end
    items = {}
    for i = 1, #bookmarks do items[i] = bookmarks[i] end
    selected = #items > 0 and 1 or 0
    scroll_offset = 0
    status_msg = string.format("%d bookmarks", #items)
    update_keybindings()
    render()
    check_bookmarks_availability()
end

local function close_bookmarks()
    if view_mode ~= "bookmarks" then return end
    avail_check_gen = avail_check_gen + 1
    H.nav_back()
end

local function toggle_bookmarks_view()
    if view_mode == "bookmarks" then
        close_bookmarks()
    else
        open_bookmarks()
    end
end

local function remove_bookmark_at(idx)
    if idx < 1 or idx > #bookmarks then return end
    local removed = table.remove(bookmarks, idx)
    rebuild_bookmark_map()
    save_bookmarks()
    if view_mode == "bookmarks" then
        items = {}
        for i = 1, #bookmarks do items[i] = bookmarks[i] end
        selected = math.min(math.max(1, idx), #items)
        if #items == 0 then selected = 0 end
        scroll_offset = math.min(scroll_offset, math.max(0, #items - 1))
        status_msg = string.format("%d bookmarks", #items)
    end
    if removed then status_msg = "Removed bookmark: " .. truncate(removed.title, 36) end
    render()
end

local function toggle_bookmark_selected()
    local it = items[selected]
    if not it then return end
    local key = normalize_bookmark_key(it)
    if key == "" then return end
    local existing_idx = bookmark_map[key]
    if existing_idx then
        remove_bookmark_at(existing_idx)
    else
        table.insert(bookmarks, 1, make_bookmark_entry(it))
        rebuild_bookmark_map()
        save_bookmarks()
        status_msg = "Bookmarked: " .. truncate(it.title, 36)
        render()
    end
end

local function clear_all_bookmarks()
    bookmarks = {}
    rebuild_bookmark_map()
    save_bookmarks()
    confirm_clear_all = false
    if view_mode == "bookmarks" then
        items = {}
        selected = 0
        scroll_offset = 0
    end
    status_msg = "Cleared all bookmarks"
    render()
end

local function load_folder(url)
    if not H.browser_disabled and H.browser_open then return H.browser_open(url) end
    if not url or url == "" then
        -- no gateway: the homepage panel offers Settings
        H.net_err = ""
        H.go_home()
        return false
    end
    local html = fetch_url(url)
    if not html then
        -- nothing to show (first folder from the homepage): the homepage panel offers Retry and Settings
        if H.nav_page == 'home' and #items == 0 then
            H.net_err = url
            H.go_home()
            return false
        end
        status_msg = "Server unreachable: " .. url
        render()
        return false
    end
    H.net_err, H.net_note = nil, nil
    if H.nav_page ~= 'folder' or current_url ~= url then
        H.nav_push('folder')
    end
    H.nav_clear_layers()
    view_mode = "browse"
    confirm_clear_all, search_focused, searching = false, false, false
    current_url = url
    search_query = ""
    caret_pos = 0
    select_all = false
    local raw = parse_folder(url, html) or {}
    H.cache_dir(url, raw)
    items = H.view(raw)
    selected = 1
    scroll_offset = 0
    status_msg = string.format("%d items", #items) .. H.hid_note(items)
    update_keybindings()
    render()
    return true
end

local function do_search(q)
    search_query = q
    if q == "" then
        searching = false
        items, selected, scroll_offset = {}, 1, 0
        status_msg = 'Search the index'
        render()
        return
    end

    searching = true
    render()

    -- "dual audio" / "multi audio" (any spacing) become a filter matching every naming variant
    local qlow, want_dual = q:lower(), false
    for _, pat in ipairs(H.DUAL_Q) do
        local a, b = qlow:find(pat)
        if a then
            want_dual = true
            qlow = qlow:sub(1, a - 1) .. ' ' .. qlow:sub(b + 1)
        end
    end
    local terms = {}   -- raw terms: only used to spot image / subtitle types below
    for w in qlow:gmatch("%S+") do
        terms[#terms + 1] = w
    end

    -- images are left out of search results unless the query names an image type ("jpg", ".png", ...);
    -- subtitles are listed last unless the query names a subtitle type
    local IMG_EXT = { jpg = true, jpeg = true, png = true, webp = true, gif = true, bmp = true, avif = true, svg = true, tif = true, tiff = true }
    local SUB_EXT = { srt = true, ass = true, ssa = true, vtt = true, sub = true }
    local want_img, want_sub = false, false
    for _, w in ipairs(terms) do
        local e = w:gsub('^%.', '')
        if IMG_EXT[e] then want_img = true elseif SUB_EXT[e] then want_sub = true end
    end
    local want_aux = want_img or want_sub

    -- Matching terms are normalized like the index keys (SK.nkey: punctuation -> spaces, "&" -> "and", apostrophes
    -- dropped). The WHOLE index is scanned (no early stop at the first 150 hits), candidates are ranked (SK.rank: exact
    -- title, title prefix, word prefix, folders before files) and only the best are parsed and filtered.
    local nq = SK.nkey(qlow):gsub("^%s+", ""):gsub("%s+$", "")
    local nterms = {}
    for w in nq:gmatch("%S+") do nterms[#nterms + 1] = w end
    local cands, truncated, warming = {}, false, false
    if #nterms > 0 then
        cands, truncated, warming = SK.scan(nterms, 20000)
        SK.rank(cands, nq)
    end
    local v_matches, d_matches, o_matches = {}, {}, {}
    local n3d = 0
    for ci = 1, #cands do
        local line = raw_lines[cands[ci]]
        -- cheap prefilter (folders may be dual through dual_dirs.json), exact per-item check below
        if not want_dual or H.is_dual(line:lower()) or line:sub(1, 2) == 'D\t' then
            local parsed = parse_tsv_line(line)
            -- 3D releases are excluded before the result cap so they never use up result slots
            if parsed and H.is3d(parsed) then n3d = n3d + 1 parsed = nil end
            if parsed and parsed.isImg and not want_img then parsed = nil end
            if parsed and want_dual and not H.item_dual(parsed) then parsed = nil end
            if parsed then
                if parsed.isMedia then
                    if #v_matches < 100 then v_matches[#v_matches + 1] = parsed end
                elseif parsed.isDir then
                    if #d_matches < 100 then d_matches[#d_matches + 1] = parsed end
                else
                    if #o_matches < 60 then o_matches[#o_matches + 1] = parsed end
                end
                if #v_matches + #d_matches >= 150 and not want_aux then break end
            end
        end
    end

    -- folders (the poster cards) first, then video files, then the rest; pictures / subtitles first only when asked for
    local matches = {}
    local function take(list) for _, m in ipairs(list) do if #matches < 150 then matches[#matches + 1] = m end end end
    if want_aux then take(o_matches) end
    take(d_matches)
    take(v_matches)
    if not want_aux then take(o_matches) end

    searching = false
    items = H.view(matches)
    items.h3d = (items.h3d or 0) + n3d
    selected = 1
    scroll_offset = 0
    if H.restore_search and H.restore_search.query == q then
        selected, scroll_offset = H.saved_selection(H.restore_search, items)
        if not warming then H.restore_search = nil end
    end
    local more = ''
    if warming then more = string.format(' - search index still preparing (%d%%)', math.floor(SK.built * 100 / math.max(#raw_lines, 1)))
    elseif truncated then more = string.format(' - best of %d+, add words to narrow', #cands)
    elseif #cands > #items then more = string.format(' - best of %d, add words to narrow', #cands) end
    status_msg = string.format("%d matches", #items) .. more .. (want_dual and ' (dual/multi audio)' or '') .. H.hid_note(items)
    render()
    -- the results may be looked up on TMDB once the query has stayed the same for about a second
    H.sq_t = mp.get_time()
    if H.sq_timer then H.sq_timer:kill() end
    H.sq_timer = mp.add_timeout(1.0, function()
        H.sq_timer = nil
        if active and view_mode == "browse" and search_query == q then request_visible_posters(false) end
    end)
end

local function schedule_search(q)
    search_query = q
    searching = true
    H.sq_t = nil
    render()
    if search_timer then search_timer:kill() end
    search_timer = mp.add_timeout(0.08, function()
        search_timer = nil
        if H.nav_page == 'search' then do_search(q) end
    end)
end

-- the keys finished while a search was open: run it again over the whole index
SK.on_ready = function()
    if active and H.nav_page == 'search' and search_query ~= '' then schedule_search(search_query) end
end

local function sync_uosc()
    if H.player_bind then H.player_bind() end
    if active then
        mp.commandv("script-message-to", "uosc", "disable-elements", "dhakaflix", "idle_indicator,buffering_indicator,pause_indicator,timeline,controls,top_bar,volume,audio_indicator")
    else
        -- our own title bar replaces uosc's top bar during playback (no duplicate bars)
        mp.commandv("script-message-to", "uosc", "disable-elements", "dhakaflix", "top_bar")
    end
    tb_set_margin()
    if active then playback_overlay:remove() end
end

local function activate_item(it, start, disp)
    if not it then return end
    if it.isMedia and H.vlc_play(it, start, disp) then return end
    if it.isMedia or it.isImg then
        playing_bookmark_url = (view_mode == "bookmarks") and normalize_bookmark_key(it) or nil
        H.cur = it.isMedia and { url = it.url, title = it.title, folder = it.folder, server = it.server } or nil
        tb.title = (type(disp) == "string" and disp ~= "") and disp or media_display_title(it)
        tb.url, tb.shown = it.url, false
        tb_kill_timer()
        mp.set_property("force-media-title", tb.title)
        H.last_pos, H.last_dur = 0, 0
        clear_poster_overlays()
        active = false
        hovering_back_btn = false
        local mx, my = mp.get_mouse_pos()
        last_mouse_x = mx or -1
        last_mouse_y = my or -1
        sync_uosc()
        update_keybindings()
        render()
        mp.set_property("referrer", GATEWAY_URL)
        if start and tonumber(start) and tonumber(start) > 5 then
            mp.commandv("loadfile", it.url, "replace", "-1", "start=" .. math.floor(tonumber(start)))
        else
            mp.commandv("loadfile", it.url, "replace")
        end
        if it.isMedia then pcall(H.series_start, it) end
    elseif it.isSub then
        mp.commandv("sub-add", it.url, "select")
        status_msg = "Loaded subtitle: " .. it.title
        render()
    elseif it.isDir then
        if view_mode == "bookmarks" then
            if not load_folder(it.url) then
                local bidx = bookmark_map[normalize_bookmark_key(it)]
                if bidx and bookmarks[bidx] then
                    bookmarks[bidx].availability = "Unavailable"
                    it.availability = "Unavailable"
                end
                status_msg = "Unavailable: " .. truncate(it.title, 36)
                render()
                return
            end
        else
            load_folder(it.url)
        end
    end
end

local function return_to_browse_from_playback()
    playing_bookmark_url = nil
    mp.commandv("stop")
    pcall(H.series_reset)
    mp.set_property("force-media-title", "")
    tb.title, tb.url = "", nil
    active = true
    hovering_back_btn = false
    sync_uosc()
    update_keybindings()
    render()
end

-- ===================== RMM Flix homepage (view_mode == 'home') =====================
-- this gateway's homepage folder: home\<gateway-key>\ (written by home_builder.mjs; DFX_HOME_DIR overrides, as there)
H.HOME_DIR = env_dir('DFX_HOME_DIR') or (BOOKMARK_DIR .. '/home/' .. GW_KEY)
H.JSON = H.HOME_DIR .. '/home.json'
H.WATCH = BOOKMARK_DIR .. '/history.json'
H.DETAILS_URL = (WORKER_URL:gsub('/resolve$', '/details'))
H.DETAILS_REQ = CACHE_DIR .. '/details_req.json'
H.NL = string.char(10)
H.ROW_ORDER = { '@continue', 'uploaded', 'recent_movies', 'tv', '@bookmarks' }
H.THEME = { background = '&H141414&', panel = '&H1B1B1B&', red = '&H1414E5&', white = '&HFFFFFF&', muted = '&HB3B3B3&' }

function H.f(fmt, ...) return string.format((fmt:gsub('#', '\\')), ...) end
function H.in_rect(x, y, r) return r ~= nil and x >= r[1] and x <= r[3] and y >= r[2] and y <= r[4] end
function H.join(t)
    if type(t) == 'string' then return t ~= '' and t or nil end
    if type(t) ~= 'table' then return nil end
    local o = {}
    for _, v in ipairs(t) do
        if type(v) == 'string' then o[#o + 1] = v elseif type(v) == 'table' and v.name then o[#o + 1] = tostring(v.name) end
    end
    return #o > 0 and table.concat(o, ', ') or nil
end
function H.hms(s)
    s = math.floor(tonumber(s) or 0)
    if s >= 3600 then return string.format('%d:%02d:%02d', math.floor(s / 3600), math.floor(s / 60) % 60, s % 60) end
    return string.format('%d:%02d', math.floor(s / 60), s % 60)
end
function H.read_json(path)
    local fh = io.open(path, 'r')
    if not fh then return nil end
    local raw = fh:read('*a') or ''
    fh:close()
    return utils.parse_json(raw)
end
function H.write_json(path, obj)
    local payload = utils.format_json(obj)
    if not payload then return false end
    local fh = io.open(path, 'w')
    if not fh then return false end
    fh:write(payload)
    fh:close()
    return true
end

-- ---------- persistent artwork cache (display only; the worker stays the source of truth) ----------
-- Ready posters/backdrops are remembered across launches so the homepage is complete at once and
-- still shows artwork when the TMDB worker is down. Entries are re-validated with the worker the
-- first time they are shown in a session; missing files are dropped on load.
H.PCACHE = BOOKMARK_DIR .. '/art_cache.json'
H.BD_URL = (WORKER_URL:gsub('/resolve$', '/backdrop'))
H.BD_REQ = CACHE_DIR .. '/backdrop_req.json'
H.bd, H.bd_tries = {}, {}
function H.file_ok(p, size)
    if type(p) ~= 'string' or p == '' then return false end
    local fi = utils.file_info(p)
    return fi ~= nil and fi.is_file == true and (not size or fi.size == size)
end
function H.offline_posters()
    return H.poster_fail_at ~= nil and (mp.get_time() - H.poster_fail_at) < 30
end
function H.pc_load()
    local j = H.read_json(H.PCACHE)
    if type(j) ~= 'table' then return end
    for u, m in pairs(type(j.posters) == 'table' and j.posters or {}) do
        if type(m) == 'table' and m.status == 'ready' and not poster_cache[u] and tonumber(m.w) and tonumber(m.h)
            and H.file_ok(m.bgraPath, m.w * m.h * 4) then
            m.persisted = true
            poster_cache[u] = m
        end
    end
    for k, b in pairs(type(j.backdrops) == 'table' and j.backdrops or {}) do
        if type(b) == 'table' and b.status == 'ready' and tonumber(b.w) and tonumber(b.h)
            and H.file_ok(b.bgraPath, b.w * b.h * 4) then
            H.bd[k] = b
        end
    end
end
function H.pc_save()
    if H.pc_timer then H.pc_timer:kill() end
    H.pc_timer = nil
    local posters, n = {}, 0
    for u, m in pairs(poster_cache) do
        if n >= 3000 then break end
        if type(m) == 'table' and m.status == 'ready' and type(m.bgraPath) == 'string' and m.bgraPath ~= '' then
            local e = {}
            for k2, v in pairs(m) do if k2 ~= 'persisted' then e[k2] = v end end
            if type(e.overview) == 'string' and #e.overview > 600 then e.overview = e.overview:sub(1, 600) end
            posters[u] = e
            n = n + 1
        end
    end
    local bds = {}
    for k, b in pairs(H.bd) do
        if b.status == 'ready' then bds[k] = { status = 'ready', bgraPath = b.bgraPath, w = b.w, h = b.h } end
    end
    H.write_json(H.PCACHE, { version = 1, posters = posters, backdrops = bds })
end
function H.pc_save_soon()
    if H.pc_timer then return end
    H.pc_timer = mp.add_timeout(4, H.pc_save)
end
function H.bd_key(url, w, h) return url .. '|' .. H.pixel(w) .. 'x' .. H.pixel(h) end
function H.bd_request(url, w, h)
    local k = H.bd_key(url, w, h)
    local b = H.bd[k]
    if b and (b.status == 'ready' or b.status == 'none') then return end
    if H.bd_inflight or (H.bd_tries[k] or 0) >= 25 then return end
    if H.poster_fail_at and mp.get_time() - H.poster_fail_at < 5 then return end
    if not H.write_json(H.BD_REQ, { url = url, width = H.pixel(w), height = H.pixel(h) }) then return end
    H.bd_tries[k] = (H.bd_tries[k] or 0) + 1
    H.bd_inflight = true
    mp.command_native_async({
        name = 'subprocess', playback_only = false, capture_stdout = true,
        args = { 'curl.exe', '-s', '--max-time', '2', '-X', 'POST', '-H', 'Content-Type: application/json',
            '--data-binary', '@' .. H.BD_REQ, H.BD_URL },
    }, function(success, res)
        H.bd_inflight = false
        local d = success and res and res.status == 0 and res.stdout and res.stdout ~= '' and utils.parse_json(res.stdout)
        if type(d) ~= 'table' or type(d.status) ~= 'string' then return end
        if d.status == 'ready' and not H.file_ok(d.bgraPath, H.pixel(w) * H.pixel(h) * 4) then d.status = 'loading' end
        local prev = H.bd[k]
        H.bd[k] = d
        if d.status == 'ready' then H.pc_save_soon() end
        if not active or view_mode ~= 'home' then return end
        if d.status == 'loading' or d.status == 'unknown' then
            mp.add_timeout(0.8, function() if active and view_mode == 'home' then render() end end)
        elseif d.status ~= (prev and prev.status) then
            render()
        end
    end)
end

-- Continue Watching history (own file; never touches mpv watch_later)
function H.load_watch()
    local j = H.read_json(H.WATCH)
    H.watch, H.watch_map = {}, {}
    if type(j) == 'table' and type(j.items) == 'table' then
        for _, w in ipairs(j.items) do
            if type(w) == 'table' and type(w.url) == 'string' and tonumber(w.pos) and not H.watch_map[w.url] then
                H.watch[#H.watch + 1] = w
                H.watch_map[w.url] = w
            end
        end
    end
end
function H.save_watch()
    table.sort(H.watch, function(a, b) return (a.at or 0) > (b.at or 0) end)
    while #H.watch > 60 do
        local r = table.remove(H.watch)
        H.watch_map[r.url] = nil
    end
    H.write_json(H.WATCH, { version = 1, items = H.watch })
end
function H.record_progress()
    local cur = H.cur
    if not cur or not cur.url then return end
    local pos, dur = H.last_pos or 0, H.last_dur or 0
    if dur < 60 then return end
    local frac = pos / dur
    local w = H.watch_map[cur.url]
    if frac >= 0.95 then
        if w then
            for i = #H.watch, 1, -1 do if H.watch[i].url == cur.url then table.remove(H.watch, i) end end
            H.watch_map[cur.url] = nil
            H.save_watch()
        end
        return
    end
    if frac < 0.02 then return end
    if not w then
        w = { url = cur.url }
        H.watch[#H.watch + 1] = w
        H.watch_map[cur.url] = w
    end
    w.title, w.folder, w.server = cur.title or w.title, cur.folder or w.folder, cur.server or w.server
    w.pos, w.dur, w.at = math.floor(pos), math.floor(dur), os.time()
    H.save_watch()
    H.player_saved_pos = pos
    H.player_saved_url = cur.url
end

-- Release parsing shared by search grouping (same rules as home_builder.mjs)
function H.rel_info(name)
    local s = name or ''
    local ext = s:match('(%.[%w]+)$')
    if ext and (MEDIA_EXTS[ext:lower()] or SUB_EXTS[ext:lower()] or IMG_EXTS[ext:lower()]) then s = s:sub(1, #s - #ext) end
    local low = s:lower()
    local r = { base = s }
    r.ep = (low:find('s%d+%s*e%d+') or low:find('episode%s*%d') or low:find('%f[%w]e%d%d+%f[%W]') or low:find('%f[%w]%d+x%d%d%f[%W]')) ~= nil
    local p = 1
    while true do
        local a, b, y = low:find('%f[%d](%d%d%d%d)%f[%D]', p)
        if not a then break end
        local n = tonumber(y)
        if a > 1 and n >= 1920 and n <= 2035 then r.year, r.ypos = n, a break end
        p = b + 1
    end
    r.res = low:match('%f[%d](%d%d%d%d?)p%f[%W]')
    if not r.res and low:find('%f[%w]4k%f[%W]') then r.res = '2160' end
    if r.year then
        -- strip list-rank prefixes such as "078. Inception (2010)" (IMDb Top-250 folders)
        local t = low:sub(1, r.ypos - 1):gsub('^%s*%d+%.%s+', ''):gsub('[^%w]+', ' '):gsub('^%s+', ''):gsub('%s+$', '')
        r.key = t .. '|' .. r.year .. (low:find('%f[%w]3d%f[%W]') and '|3d' or '')
    end
    local sc = 0
    if low:find('blu%-?ray') or low:find('bdrip') or low:find('brrip') then sc = 40
    elseif low:find('web%-?dl') then sc = 30
    elseif low:find('web%-?rip') then sc = 25
    elseif low:find('hdrip') then sc = 15 end
    if low:find('cam%f[%W]') or low:find('hdtc') or low:find('%f[%w]hdts%f[%W]') or low:find('%f[%w]tc%f[%W]') or low:find('%f[%w]ts%f[%W]') then sc = sc - 50 end
    if low:find('dual') then sc = sc + 5 end
    if low:find('esub') or low:find('%f[%w]subs?%f[%W]') then sc = sc + 3 end
    r.score = sc
    return r
end
function H.clean(name)
    local r = H.rel_info(name)
    local t = r.year and r.base:sub(1, r.ypos - 1) or r.base
    t = t:gsub('[%._]', ' '):gsub('[%s%(%[%-]+$', ''):gsub('^%s+', '')
    if r.year then t = t .. ' (' .. r.year .. ')' end
    return t ~= '' and t or (name or '')
end
-- [3D-FILTER BEGIN] Stereoscopic 3D exclusion: display filter only (server files and the index are untouched).
-- Applied to homepage cards, search results and folder listings, including Show All Releases mode.
-- Strong indicators: a [3D]/(3D) tag; HSBS, or H-/Half-/Full- + SBS/OU/TAB; a "3D" token after the
-- year/resolution; a "3D Movies" category folder. Weak tokens (SBS, OU, HOU, TAB, HTAB, MVC) count only
-- together with a 3D token: they also occur in ordinary names (anime "...no Ou", "Hou Lai De Wo Men",
-- ASP.NET MVC, SBS-WEB broadcaster sources). A "3D" before the year is a title word (Piranha 3D,
-- Step Up 3D, Street Dancer 3D) and such normal releases stay visible.
H.S3D = { hsbs = true, halfsbs = true, fullsbs = true, halfou = true, fullou = true, halftab = true, fulltab = true,
    ['3dsbs'] = true, ['3dhsbs'] = true, ['3dou'] = true, ['3dhou'] = true, ['3dtab'] = true, ['3dmvc'] = true }
H.W3D = { sbs = true, ou = true, hou = true, tab = true, htab = true, mvc = true }
H.P3D = { h = true, half = true, full = true }
H.m3d, H.m3dn = {}, 0
function H.name_is3d(name)
    local low = (name or ''):lower()
    if not (low:find('3d', 1, true) or low:find('sbs', 1, true) or low:find('ou', 1, true) or low:find('tab', 1, true)
        or low:find('mvc', 1, true)) then return false end
    if low:find('[%[%(]%s*3d%s*[%]%)]') then return true end
    local toks, rs = {}, nil
    for pos, w in low:gmatch('()(%w+)') do
        toks[#toks + 1] = { pos, w }
        if not rs and pos > 1 then
            local n = #w == 4 and tonumber(w)
            if (n and n >= 1920 and n <= 2035) or w:match('^%d%d%d%d?p$') then rs = pos end
        end
    end
    local any3d, weak = false, false
    for i, t in ipairs(toks) do
        local w = t[2]
        if w == '3d' then
            any3d = true
            if rs and t[1] > rs then return true end
        elseif H.S3D[w] then
            return true
        elseif H.W3D[w] then
            local p = toks[i - 1] and toks[i - 1][2]
            if p and H.P3D[p] and (w == 'sbs' or w == 'ou' or w == 'tab') then return true end
            weak = true
        end
    end
    return any3d and weak
end
function H.seg_is3d(seg)
    local c = H.m3d[seg]
    if c == nil then
        c = (seg:lower():match('^%s*3d[%s%-_]*movies') ~= nil) or H.name_is3d(seg)
        H.m3dn = H.m3dn + 1
        if H.m3dn > 4000 then H.m3d, H.m3dn = {}, 0 end
        H.m3d[seg] = c
    end
    return c
end
function H.is3d(it)
    if type(it) ~= 'table' then return false end
    if H.seg_is3d(it.title or it.name or '') then return true end
    local f = it.folder or ''
    if f:find('%', 1, true) then f = f:gsub('%%(%x%x)', function(h) return string.char(tonumber(h, 16)) end) end
    for seg in f:gmatch('[^/]+') do
        if H.seg_is3d(seg) then return true end
    end
    return false
end
function H.hid_note(it)
    local p = {}
    if (it.hidden or 0) > 0 then p[#p + 1] = string.format('%d releases hidden, F2 shows all', it.hidden) end
    if (it.h3d or 0) > 0 then p[#p + 1] = string.format('%d 3D hidden', it.h3d) end
    return #p > 0 and (' (' .. table.concat(p, ', ') .. ')') or ''
end
-- [3D-FILTER END]

-- Dual/multi-audio detection from release names (same rules as home_builder.mjs isDual).
H.DUAL_Q = { '%f[%w]dual[%s%-_]*audio%f[%W]', '%f[%w]multi[%s%-_]*audio%f[%W]' }
H.LANGS = {}
for w in ('hin hindi eng english tam tamil tel telugu mal malayalam kan kannada jap jpn japanese kor korean bengali bangla urdu chinese mandarin spanish french german italian russian'):gmatch('%a+') do H.LANGS[w] = true end
function H.is_dual(low)
    if low:find('%f[%a]dual[%s%._%-]*audio') or low:find('%f[%a]multi[%s%._%-]*audio') or low:find('%f[%a]tri[%s%._%-]*audio')
        or low:find('%f[%a]triple[%s%._%-]*audio') or low:find('[%[%(]%s*dual%s*[%]%)]') then return true end
    local pos = 1
    while true do
        local s, e, a = low:find('%f[%a](%a+)%s*[%-%+&/]%s*', pos)
        if not s then return false end
        if H.LANGS[a] then
            local b = low:match('^(%a+)', e + 1)
            if b and H.LANGS[b] then
                -- "Hindi-Eng Subs" / "Tamil-Hindi dubbed": subtitles or one dub, not two audio tracks
                local tail = low:sub(e + 1 + #b)
                local w = tail:match('^[%s%._%-]*(%a+)')
                if not (w == 'sub' or w == 'subs' or w == 'subtitle' or w == 'subtitles' or w == 'dub' or w == 'dubbed') then return true end
            end
        end
        pos = e + 1
    end
end
-- Folder tags are unreliable (many "[Dual Audio]" folders hold single-track files), so a folder is dual
-- only when home_builder.mjs lists it: at least half of the video files under it are tagged by their
-- own names. Keys are host + decoded path, e.g.
-- "<server-host>/<server-root>/.../Name (2020)/".
H.dual_dirs, H.dual_dirs_mtime, H.dual_dirs_at = {}, nil, -100
function H.load_dual_dirs()
    local now = mp.get_time()
    if now - H.dual_dirs_at < 5 then return end
    H.dual_dirs_at = now
    local p = H.HOME_DIR .. '/dual_dirs.json'
    local info = utils.file_info(p)
    if not info or not info.is_file or info.mtime == H.dual_dirs_mtime then return end
    local j = H.read_json(p)
    if type(j) ~= 'table' or type(j.dirs) ~= 'table' then return end
    local set = {}
    for _, k in ipairs(j.dirs) do if type(k) == 'string' then set[k] = true end end
    H.dual_dirs, H.dual_dirs_mtime = set, info.mtime
end
function H.url_key(u)
    local s = tostring(u or ''):gsub('^%a+://', ''):gsub('[?#].*$', '')
    return (s:gsub('%%(%x%x)', function(h) return string.char(tonumber(h, 16)) end))
end
-- Dual/multi audio for one browse/search/bookmark item, same rules as the homepage: a file by its own
-- name only (never by its folder's tag); a folder only through the builder's list. A file that names a
-- different year than its folder is a misplaced release and is not trusted.
function H.calc_dual(it)
    if not it.url or not (it.isMedia or it.isDir) then return false end
    local key = H.url_key(it.url)
    local path = key:gsub('^[^/]*/', '/')
    if it.isDir then
        if not key:find('/$') then key = key .. '/' end
        H.load_dual_dirs()
        return H.dual_dirs[key] == true
    end
    local dir, file = path:match('^(.*/)([^/]*)$')
    if not dir then return false end
    local low_file = file:lower()
    if H.is_dual(low_file) then
        local dname = dir:match('([^/]+)/$') or ''
        local dy = dname:match('%f[%d]([12][09]%d%d)%f[%D]')
        if dy and (dy:sub(1, 2) == '19' or dy:sub(1, 2) == '20') then
            local any, match = false, false
            for y in low_file:gmatch('%f[%d]([12][09]%d%d)%f[%D]') do
                if y:sub(1, 2) == '19' or y:sub(1, 2) == '20' then
                    any = true
                    if y == dy then match = true end
                end
            end
            if any and not match then return false end
        end
        return true
    end
    return false
end
function H.item_dual(it)
    if type(it) ~= 'table' then return false end
    if it.dual ~= nil then return it.dual == true end
    if it._dual == nil then it._dual = H.calc_dual(it) end
    return it._dual
end
-- Display-only grouping: one entry per title+year+resolution; episodes/TV untouched.
-- One card per movie (clean title + year; folders and files kept apart). Default view keeps the best
-- 720p and 1080p release; TV/anime/episodes and undated names pass through untouched.
H.show_all = false
function H.mk_group(g, q)
    local it = {}
    for k, v in pairs(g.v[q]) do it[k] = v end
    it.group, it.pick, it.versions = g, q, {}
    it.dual, it._dual = false, nil
    local qs = {}
    for _, rq in ipairs({ '1080', '720' }) do
        local s = g.v[rq]
        if s then
            local d = H.item_dual(s)
            it.versions[rq .. 'p'] = { title = s.title, folder = s.folder, url = s.url, server = s.server, isDir = s.isDir, dual = d or nil }
            if d then it.dual = true end
            qs[#qs + 1] = rq .. 'p'
        end
    end
    it.qlabel = table.concat(qs, '/')
    return it
end
-- Episode identity for duplicate detection inside one folder: show prefix + SxxEyy / 1x02 / Episode N /
-- "Name - 072" + resolution. nil when the name has no episode marker.
function H.ep_key(title)
    local low = tostring(title or ''):lower()
    local s, e, k, a, b
    -- ".5" specials (S01E18.5) are separate episodes; ".1080p" is not a decimal
    local function dec(pos) return low:match('^%.(%d)%f[%D]', pos + 1) and ('.' .. low:match('^%.(%d)', pos + 1)) or '' end
    s, e, a, b = low:find('s(%d+)[%s%._%-]*e(%d+)')
    if s then k = tonumber(a) .. 'x' .. tonumber(b) .. dec(e) end
    if not k then
        s, e, a, b = low:find('%f[%d](%d+)x(%d%d)%f[%D]')
        if s then k = tonumber(a) .. 'x' .. tonumber(b) .. dec(e) end
    end
    if not k then
        s, e, a = low:find('episode[%s%._%-]*(%d+)')
        if not s then s, e, a = low:find('%f[%w]ep?[%s%.]*(%d%d+)%f[%D]') end
        if not s then s, e, a = low:find('%s%-%s(%d%d%d?%d?)%f[%D]') end
        if s then k = 'e' .. tonumber(a) .. dec(e) end
    end
    if not k then return nil end
    local pre = low:sub(1, s - 1):gsub('%b[]', ' '):gsub('%b()', ' '):gsub('[^%w]+', ' '):gsub('^%s+', ''):gsub('%s+$', '')
    return pre .. '|' .. k .. '|' .. (low:match('(%d%d%d%d?)p') or '')
end
-- Same episode at the same resolution as both a dual-audio and a normal file: list only the dual
-- file(s); F2 (All Releases) still shows every file.
function H.prefer_dual_eps(list)
    local by = {}
    for _, m in ipairs(list) do
        if m.isMedia and not m.group then
            local k = H.ep_key(m.title)
            if k then
                local e = by[k]
                if not e then e = { dual = false, items = {} } by[k] = e end
                e.items[#e.items + 1] = m
                if H.item_dual(m) then e.dual = true end
            end
        end
    end
    local drop = {}
    for _, e in pairs(by) do
        if e.dual and #e.items > 1 then
            for _, m in ipairs(e.items) do if not H.item_dual(m) then drop[m] = true end end
        end
    end
    if next(drop) == nil then return list, 0 end
    local out, n = {}, 0
    for _, m in ipairs(list) do
        if drop[m] then n = n + 1 else out[#out + 1] = m end
    end
    return out, n
end
function H.group_list(list)
    local out, groups, hidden = {}, {}, 0
    for _, m in ipairs(list) do
        local fl = (m.folder or ''):lower()
        local tvish = fl:find('series') or fl:find('tv') or fl:find('anime') or fl:find('documentary') or fl:find('season')
        local r = (not tvish and (m.isMedia or m.isDir)) and H.rel_info(m.title) or nil
        if not r or r.ep or not r.key then
            out[#out + 1] = m
        else
            local gk = r.key .. (m.isDir and '|d' or '|f')
            local g = groups[gk]
            if not g then
                g = { key = gk, v = {}, sc = {}, other = {}, n = 0 }
                groups[gk] = g
                out[#out + 1] = { __g = g }
            end
            g.n = g.n + 1
            local res = r.res
            if res == '720' or res == '1080' then
                local b = g.v[res]
                -- a verified dual/multi-audio copy beats a normal copy at the same resolution
                local d, bd = H.item_dual(m), b and H.item_dual(b)
                if not b or (d and not bd) or (d == bd and (r.score > g.sc[res] or (r.score == g.sc[res] and (m.url or '') < (b.url or '')))) then
                    g.v[res], g.sc[res] = m, r.score
                end
            else
                g.other[#g.other + 1] = { m = m, res = res }
            end
        end
    end
    local res = {}
    for _, x in ipairs(out) do
        local g = x.__g
        if not g then
            res[#res + 1] = x
        elseif g.v['1080'] or g.v['720'] then
            res[#res + 1] = H.mk_group(g, g.v['1080'] and '1080' or '720')
            hidden = hidden + g.n - (g.v['1080'] and 1 or 0) - (g.v['720'] and 1 or 0)
        else
            -- no 720p/1080p copy: never drop the movie; keep untagged copies, hide other tagged resolutions
            for _, o in ipairs(g.other) do
                if o.res then hidden = hidden + 1 else res[#res + 1] = o.m end
            end
        end
    end
    return res, hidden
end
function H.view(raw)
    local keep, n3d = {}, 0
    for _, m in ipairs(raw) do
        if H.is3d(m) then n3d = n3d + 1 else keep[#keep + 1] = m end
    end
    local out, hidden = {}, 0
    if H.show_all then
        for i, m in ipairs(keep) do out[i] = m end
    else
        out, hidden = H.group_list(keep)
        local nd
        out, nd = H.prefer_dual_eps(out)
        hidden = hidden + nd
    end
    out.raw, out.all, out.hidden, out.h3d = keep, H.show_all, hidden, n3d
    return out
end
-- Re-apply the current mode to the visible list (after toggling or a history pop); keeps folder,
-- query, history and the selected release.
function H.sync_view()
    if type(items) ~= 'table' or not items.raw or items.all == H.show_all then return end
    local cur = items[selected]
    local url = cur and cur.url
    local gk
    if cur and not cur.group then
        local r = H.rel_info(cur.title)
        gk = r.key and (r.key .. (cur.isDir and '|d' or '|f'))
    end
    local h3d = items.h3d or 0
    items = H.view(items.raw)
    items.h3d = (items.h3d or 0) + h3d
    local sel = nil
    for i, it in ipairs(items) do
        if url and it.url == url then sel = i break end
        if it.versions then
            for _, v in pairs(it.versions) do if v.url == url then sel = i end end
            if not sel and gk and it.group and it.group.key == gk then sel = i end
            if sel then break end
        end
    end
    selected = math.max(1, math.min(sel or selected, math.max(1, #items)))
    scroll_offset = math.max(0, math.min(scroll_offset, math.max(0, #items - 1)))
end
function H.toggle_all()
    H.show_all = not H.show_all
    H.kill_popup()
    if view_mode == 'browse' then H.sync_view() end
    status_msg = H.show_all and 'Showing ALL releases (F2 to group)' or string.format('%d items (grouped)', #items)
    mp.osd_message(H.show_all and 'All Releases: ON' or 'All Releases: OFF (720p/1080p grouped)', 2)
    render()
end
-- q in browse: switch the selected movie card between its 1080p/720p releases
function H.browse_cycle_q(i)
    local it = items[i]
    if not it or not it.group then return false end
    local g = it.group
    if not (g.v['1080'] and g.v['720']) then return false end
    items[i] = H.mk_group(g, it.pick == '1080' and '720' or '1080')
    if H.popup and H.popup.bi == i then H.popup.card = H.bcard(items[i]) end
    render()
    return true
end
-- browse/search item -> homepage-style card for the details popup
function H.bcard(it)
    if type(it) ~= 'table' or not it.url then return nil end
    if not (it.isMedia or it.isDir) then return nil end -- images/subtitles: no details popup
    local r = H.rel_info(it.title)
    local t = r.year and r.base:sub(1, r.ypos - 1) or r.base
    t = t:gsub('^%s*%d+%.%s+', ''):gsub('[%._]', ' '):gsub('[%s%(%[%-]+$', ''):gsub('^%s+', '')
    if t == '' then t = it.title or '' end
    local poster = { title = it.title, folder = it.folder, url = it.url, isMedia = it.isMedia, isDir = it.isDir, isImg = it.isImg }
    if it.versions and it.group then
        local key = 'b:' .. it.group.key
        H.qpick[key] = it.pick .. 'p'
        return { kind = 'movie', key = key, title = t, year = r.year, versions = it.versions, poster = poster, dual = it.dual == true }
    end
    return { kind = 'item', key = it.url, title = t, year = r.year, item = it, poster = poster, dual = H.item_dual(it) }
end
function H.btoggle_info()
    if H.popup then H.close_popup(true) return end
    for _, h in ipairs(H.phits or {}) do
        if h.r == -1 and h.i == selected then H.open_popup(h, true) return end
    end
end

-- home.json (written by home_builder.mjs) -> rows of cards
function H.reload(force)
    local info = utils.file_info(H.JSON)
    if not info or not info.is_file then return false end
    if not force and H.mtime == info.mtime then return false end
    local j = H.read_json(H.JSON)
    if type(j) ~= 'table' or type(j.rows) ~= 'table' then return false end
    -- a homepage built for another gateway (changed in Settings) is ignored until the builder replaces it
    if type(j.gatewayUrl) == 'string' and j.gatewayUrl ~= GATEWAY_URL then H.mtime = info.mtime return false end
    -- a homepage without any titles (built from an index that was still empty) shows the "Preparing" panel
    local n = 0
    for _, r in ipairs(j.rows) do if type(r) == 'table' and type(r.items) == 'table' then n = n + #r.items end end
    if n == 0 then H.data, H.mtime = nil, info.mtime return true end
    H.data, H.mtime = j, info.mtime
    return true
end
function H.card(it)
    if type(it) ~= 'table' then return nil end
    if it.type == 'movie' then
        local v = {}
        for q, x in pairs(type(it.versions) == 'table' and it.versions or {}) do
            if type(x) == 'table' and not H.is3d(x) then v[q] = x end -- drop 3D versions
        end
        local pv = v['1080p'] or v['720p'] or v['4K']
        if not pv or not pv.url then return nil end
        local dual = (v['1080p'] and v['1080p'].dual == true) or (v['720p'] and v['720p'].dual == true) or (v['4K'] and v['4K'].dual == true) or false
        return { kind = 'movie', key = it.key, title = it.title or pv.title, year = it.year, time = it.time, versions = v,
            poster = { title = pv.title, folder = pv.folder, url = pv.url, isMedia = true }, dual = dual }
    elseif it.type == 'series' and it.url then
        local item = { title = it.name or it.title, folder = it.folder, url = it.url, server = it.server, quality = it.quality, isDir = true }
        if H.is3d(item) then return nil end
        item.dual = it.dual == true
        return { kind = 'series', key = it.key, title = it.title or it.name, year = it.year, time = it.time,
            quality = it.quality, episodes = tonumber(it.episodes), item = item, poster = item, dual = item.dual }
    end
    return nil
end
-- Row title shown for a homepage row. The first row (id 'uploaded') is always "Trending": the newest and most recently
-- updated movies and series of the whole gateway. Homepages built earlier stored another title, and home_builder.mjs
-- replaces it only on a rebuild.
function H.row_title(r) if r.id == 'uploaded' then return 'Trending' end return r.title end
function H.build_rows()
    local byid = {}
    if H.data and type(H.data.rows) == 'table' then
        for _, r in ipairs(H.data.rows) do if type(r) == 'table' and r.id then byid[r.id] = r end end
    end
    local rows = {}
    for _, id in ipairs(H.ROW_ORDER) do
        local title, cards = nil, {}
        if id == '@continue' then
            title = 'Continue Watching'
            for _, w in ipairs(H.watch) do
                local it = { title = w.title, folder = w.folder, url = w.url, server = w.server, isMedia = true }
                cards[#cards + 1] = { kind = 'resume', title = H.clean(w.title), pos = w.pos, dur = w.dur, item = it, poster = it }
            end
        elseif id == '@bookmarks' then
            title = 'My List'
            for _, b in ipairs(bookmarks) do
                cards[#cards + 1] = { kind = 'bookmark', title = H.clean(b.title), item = b, poster = b }
            end
        elseif byid[id] then
            title = H.row_title(byid[id])
            for _, it in ipairs(byid[id].items or {}) do
                local c = H.card(it)
                if c then cards[#cards + 1] = c end
            end
        end
        if title and #cards > 0 then rows[#rows + 1] = { id = id, title = title, cards = cards } end
    end
    H.rows = rows
    H.featured = {}
    local src = byid['uploaded'] or byid['recent_movies']
    if src then
        H.featured_title = H.row_title(src) or 'Featured'
        for _, it in ipairs(src.items or {}) do
            local c = H.card(it)
            if c and #H.featured < 5 then H.featured[#H.featured + 1] = c end
        end
    end
    if H.feat_idx > #H.featured then H.feat_idx = 1 end
    if H.row > #H.rows then H.row = #H.rows end
    if H.row < 1 and #H.featured == 0 then H.row = math.min(1, #H.rows) end
end

-- TMDB extended details via the worker's /details endpoint (cached there per title id)
function H.fetch_details(urls)
    if H.details_inflight then H.details_want = urls return end
    local need = {}
    for _, u in ipairs(urls) do
        local d = H.details[u]
        local t = H.details_tries[u] or 0
        if u and (not d or d.status == 'loading' or d.status == 'unknown') and t < 30 then
            need[#need + 1] = u
            H.details_tries[u] = t + 1
            if #need >= 20 then break end
        end
    end
    if #need == 0 or not H.write_json(H.DETAILS_REQ, { urls = need }) then return end
    H.details_inflight = true
    mp.command_native_async({
        name = 'subprocess', playback_only = false, capture_stdout = true,
        args = { 'curl.exe', '-s', '--max-time', '3', '-X', 'POST', '-H', 'Content-Type: application/json',
            '--data-binary', '@' .. H.DETAILS_REQ, H.DETAILS_URL },
    }, function(success, res)
        H.details_inflight = false
        local parsed = success and res and res.status == 0 and res.stdout and res.stdout ~= '' and utils.parse_json(res.stdout)
        H.details_offline = (type(parsed) ~= 'table') and mp.get_time() or nil
        if type(parsed) == 'table' and type(parsed.results) == 'table' then
            for u, d in pairs(parsed.results) do if type(d) == 'table' then H.details[u] = d end end
            if active and (view_mode == 'home' or view_mode == 'browse') then render() end
        end
        -- worker unreachable/old, or still fetching: re-render later so the queue retries (tries are capped)
        if type(parsed) ~= 'table' or (tonumber(parsed.pending) or 0) > 0 then
            mp.add_timeout(1.0, function() if active and (view_mode == 'home' or view_mode == 'browse') then render() end end)
        end
        local want = H.details_want
        H.details_want = nil
        if want then H.fetch_details(want) end
    end)
end
function H.queue_details(urls)
    H.details_queue = urls
    if H.details_timer then return end
    H.details_timer = mp.add_timeout(0.35, function()
        H.details_timer = nil
        local q = H.details_queue
        H.details_queue = nil
        if q and active and (view_mode == 'home' or view_mode == 'browse') then H.fetch_details(q) end
    end)
end

-- ---------- homepage drawing ----------
function H.wrap(s, n, maxl)
    local out, line, cut = {}, '', false
    for word in (s or ''):gmatch('%S+') do
        if line ~= '' and #line + #word + 1 > n then
            if #out + 1 >= maxl then cut = true break end
            out[#out + 1] = line
            line = word
        else
            line = (line == '') and word or (line .. ' ' .. word)
        end
    end
    if line ~= '' then out[#out + 1] = cut and (line .. '…') or line end
    return out
end
function H.overlap(a, b) return a ~= nil and b ~= nil and a[1] < b[3] and a[3] > b[1] and a[2] < b[4] and a[4] > b[2] end
function H.txt(x, y, fs, col, s, bold, a, an)
    fs, col = H.font_size(fs), H.ink(col)
    s = '{\\fnSegoe UI\\bord0\\shad0}' .. s
    return H.f('{#an%d#pos(%d,%d)#fs%d#b%d#c%s#alpha&H%s&}%s', an or 7, x, y, fs, bold and 1 or 0, col, a or '00', s)
end
function H.ov(id, x, y, meta, w, h, dw, dh)
    x, y, dw, dh = H.pixel(x), H.pixel(y), H.pixel(dw), H.pixel(dh)
    w, h = meta.w or w, meta.h or h
    local raster = meta.rasters and meta.rasters[dw .. 'x' .. dh]
    if raster and H.file_ok(raster,dw*dh*4) then meta = {bgraPath=raster} w,h = dw,dh
    elseif w ~= dw or h ~= dh then return end
    local sig = string.format('%d|%d|%d|%d|%d|%d|%s', x, y, w, h, dw, dh, meta.bgraPath)
    if active_overlay_ids[id] and rendered_overlays[id] == sig then return end
    mp.commandv('overlay-add', id, x, y, meta.bgraPath, 0, 'bgra', w, h, w * 4, dw, dh)
    active_overlay_ids[id] = true
    rendered_overlays[id] = sig
end
-- DUAL AUDIO pill: OSD text in the caption/header area, never drawn over the poster artwork.
-- Dark lettering on gold with no outline/shadow (the default OSD border smears dark text).
function H.chip_text(x, y, fs, s, a)
    return H.f('{#an5#pos(%d,%d)#fs%d#b1#bord0#shad0#fsp0#c&H061626&#alpha&H%s&}%s', math.floor(x), math.floor(y), math.max(14,fs), a or '00', s)
end
function H.pill_w(label, fs)
    local n = select(2, label:gsub('[^\128-\191]', ''))
    return math.floor(n * fs * 0.66) + math.floor(fs * 1.4)
end
-- left edge at x (right edge when right == true), vertically centred on cy; returns the width
function H.dual_pill(o, x, cy, fs, label, right, a)
    fs = math.max(14,fs)
    label = label or 'DUAL AUDIO'
    local w, hh = H.pill_w(label, fs), fs + 6
    if right then x = x - w end
    x = math.floor(x)
    local y1 = math.floor(cy - hh / 2)
    local r = math.floor(hh / 2)
    o[#o + 1] = H.rrect(x, y1, x + w, y1 + hh, r, '&H5CC8F7&', a or '00')
    o[#o + 1] = H.rrect(x + 1, y1 + r + 1, x + w - 1, y1 + hh - 1, r - 1, '&H3A9CE2&', a or '00')
    o[#o + 1] = H.chip_text(x + w / 2, cy, fs, label, a)
    return w
end
function H.card_dual(c)
    if not c then return false end
    if c.dual ~= nil then return c.dual == true end
    return c.item ~= nil and H.item_dual(c.item)
end
-- rounded rectangle (ASS drawing, bezier corners); a = 2-digit hex alpha ('00' = opaque)
function H.rrect(x1, y1, x2, y2, r, col, a)
    x1, y1, x2, y2 = math.floor(x1 + 0.5), math.floor(y1 + 0.5), math.floor(x2 + 0.5), math.floor(y2 + 0.5)
    r = math.floor(math.max(0, math.min(r or 0, (x2 - x1) / 2, (y2 - y1) / 2)))
    local al = '&H' .. (a or '00') .. '&'
    if r < 2 then return ass_rect(x1, y1, x2, y2, col, al) end
    local k = math.floor(r * 0.448 + 0.5)
    return H.f('{#an7#pos(0,0)#p1#bord0#shad0#1c%s#1a%s}m %d %d l %d %d b %d %d %d %d %d %d l %d %d b %d %d %d %d %d %d l %d %d b %d %d %d %d %d %d l %d %d b %d %d %d %d %d %d{#p0}',
        col, al,
        x1 + r, y1, x2 - r, y1,
        x2 - k, y1, x2, y1 + k, x2, y1 + r,
        x2, y2 - r,
        x2, y2 - k, x2 - k, y2, x2 - r, y2,
        x1 + r, y2,
        x1 + k, y2, x1, y2 - k, x1, y2 - r,
        x1, y1 + r,
        x1, y1 + k, x1 + k, y1, x1 + r, y1)
end
-- combine two hex alpha values so faded popups stay consistent
function H.amix(a, b)
    local x, y = tonumber(a or '00', 16) or 0, tonumber(b or '00', 16) or 0
    return string.format('%02X', math.floor(255 - (255 - x) * (255 - y) / 255 + 0.5))
end
-- remove the popup poster overlay (44) when no popup drew it this frame
function H.pop_ov_finish()
    if active_overlay_ids[44] and not H.pop_ov_used then
        mp.commandv('overlay-remove', 44)
        active_overlay_ids[44] = nil
        rendered_overlays[44] = nil
    end
    H.pop_ov_used = false
end
function H.fmt_votes(v)
    v = tonumber(v) or 0
    if v <= 0 then return nil end
    if v >= 1e6 then return (string.format('%.1fM', v / 1e6):gsub('%.0M', 'M')) end
    if v >= 1e4 then return string.format('%dK', math.floor(v / 1000 + 0.5)) end
    if v >= 1000 then return (string.format('%.1fK', v / 1000):gsub('%.0K', 'K')) end
    return tostring(math.floor(v))
end
H.MONTHS = { 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec' }
function H.fmt_date(s)
    local y, m, d = tostring(s or ''):match('^(%d%d%d%d)%-(%d%d)%-(%d%d)')
    m = tonumber(m)
    if not y or not m or not H.MONTHS[m] then return nil end
    return string.format('%s %d, %s', H.MONTHS[m], tonumber(d), y)
end
function H.rt(m)
    m = math.floor(tonumber(m) or 0)
    if m <= 0 then return nil end
    return m >= 60 and string.format('%dh %02dm', math.floor(m / 60), m % 60) or (m .. 'm')
end
function H.ready(d) return d ~= nil and (d.status == 'ready' or d.status == 'none') end
function H.ver_item(card, q)
    local v = card.versions and card.versions[q]
    if not v then return nil end
    return { title = v.title, folder = v.folder, url = v.url, server = v.server, quality = q, isMedia = not v.isDir, isDir = v.isDir or nil, dual = v.dual == true }
end
function H.pick_q(card)
    if card.kind ~= 'movie' then return nil end
    local q = H.qpick[card.key]
    if q and card.versions[q] then return q end
    if card.versions['1080p'] then return '1080p' end
    if card.versions['720p'] then return '720p' end
    return card.versions['4K'] and '4K' or '720p'
end
function H.target(card)
    if not card then return nil end
    if card.kind == 'movie' then return H.ver_item(card, H.pick_q(card)) end
    return card.item
end
function H.sub_line(card, d)
    local p = {}
    if tonumber(card.year) then p[#p + 1] = string.format('%d', card.year) end
    if d and d.status == 'ready' and tonumber(d.rating) and d.rating > 0 then p[#p + 1] = string.format('★ %.1f', d.rating) end
    if card.kind == 'movie' then
        local q = {}
        if card.versions['4K'] then q[#q + 1] = '4K' end
        if card.versions['1080p'] then q[#q + 1] = '1080p' end
        if card.versions['720p'] then q[#q + 1] = '720p' end
        p[#p + 1] = table.concat(q, ' / ')
    elseif card.kind == 'series' then
        if card.quality and card.quality ~= '' then p[#p + 1] = card.quality end
        if card.episodes and card.episodes > 0 then p[#p + 1] = string.format('%d eps', card.episodes) end
    elseif card.kind == 'resume' and tonumber(card.dur) then
        p[#p + 1] = H.hms(card.pos) .. ' / ' .. H.hms(card.dur)
    end
    return table.concat(p, '  •  ')
end
-- Compact card caption: left = year / rating, right = available qualities or episodes
function H.card_meta(c, d)
    local l, rgt = {}, ''
    if tonumber(c.year) then l[#l + 1] = string.format('%d', c.year) end
    if d and d.status == 'ready' and tonumber(d.rating) and d.rating > 0 then l[#l + 1] = string.format('★ %.1f', d.rating) end
    if c.kind == 'movie' then
        local q = {}
        for _, x in ipairs({ '4K', '1080p', '720p' }) do if c.versions[x] then q[#q + 1] = x end end
        rgt = table.concat(q, '·')
    elseif c.kind == 'series' then
        if c.episodes and c.episodes > 0 then rgt = string.format('%d eps', c.episodes)
        elseif c.quality and c.quality ~= '' then rgt = c.quality end
    elseif c.kind == 'resume' and tonumber(c.dur) and c.dur > 0 then
        l = { string.format('%d%% watched', math.floor(100 * math.max(0, math.min(1, (c.pos or 0) / c.dur)))) }
    end
    return l, rgt
end
function H.layout()
    local w, h = get_osd_size()
    local L = { w = w, h = h, pad = 36, top = H.browser_disabled and 88 or 170, gap = 18 }
    L.ph = math.max(120, math.min(250, math.floor(h * 0.2)))
    L.pw = math.floor(L.ph * 2 / 3)
    L.band = 46 + L.ph + 118 -- caption and hover controls scale with typography
    L.fh = math.max(184, math.min(380, math.floor(h * 0.32)))
    L.fph = L.fh - 28
    L.fpw = math.floor(L.fph * 2 / 3)
    L.ncols = math.max(2, math.floor((w - 2 * L.pad - 40 + L.gap) / (L.pw + L.gap)))
    return L
end
function H.first_row() return (#H.featured > 0) and 0 or 1 end
function H.row_h(L, r) return r == 0 and (L.fh + 22) or L.band end
function H.ensure_vis(L)
    local fr = H.first_row()
    H.row = math.max(fr, math.min(#H.rows, H.row))
    if H.vscroll < fr then H.vscroll = fr end
    if H.row < H.vscroll then H.vscroll = H.row end
    while H.vscroll < H.row do
        local y = L.top
        for r = H.vscroll, H.row do y = y + H.row_h(L, r) end
        if y <= L.h - 8 then break end
        H.vscroll = H.vscroll + 1
    end
end
function H.finish(o, used, want_d)
    for id = 1, 41 do
        if active_overlay_ids[id] and not used[id] then
            mp.commandv('overlay-remove', id)
            active_overlay_ids[id] = nil
            rendered_overlays[id] = nil
        end
    end
    H.pop_ov_finish()
    overlay.res_x, overlay.res_y = H.L.w, H.L.h
    overlay.data = table.concat(o, H.NL)
    overlay:update()
    request_visible_posters(false)
    local need = {}
    for _, u in ipairs(want_d) do if not H.ready(H.details[u]) then need[#need + 1] = u end end
    if #need > 0 then H.queue_details(need) end
end

function H.poster(o, used, ov, it, x, y, w, h, pr, label, base_w, base_h)
    H.raster_need(it,base_w or w,base_h or h)
    H.raster_need(it,math.floor((base_w or w)*1.08),math.floor((base_h or h)*1.08))
    o[#o + 1] = ass_rect(x, y, x + w, y + h, '&H120E14&', '&H00&')
    H.vis[#H.vis + 1] = it
    local meta = poster_cache[it.url]
    -- under the details popup: draw only the dark tile (bitmap overlays would sit above the popup)
    if H.overlap({ x, y, x + w, y + h }, pr) then return ov end
    if ov < 39 and meta and meta.bgraPath and meta.bgraPath ~= '' and tonumber(meta.w) and tonumber(meta.h) then
        ov = ov + 1
        used[ov] = true
        H.ov(ov, x, y, meta, meta.w, meta.h, w, h)
    else
        local loading = (not meta or meta.status == 'loading') and not H.offline_posters()
        H.tile(o, x, y, w, h, label, loading, it.isDir and 'FOLDER' or nil)
    end
    return ov
end
-- Designed fallback tile shared by homepage, search and folders: the title typeset on a dark
-- card with a brand accent, so a missing or loading poster never looks like an empty box.
function H.tile(o, x, y, w, h, label, loading, kind)
    local cxm = x + math.floor(w / 2)
    o[#o + 1] = ass_rect(x, y, x + w, y + h, '&H221A22&', '&H00&')
    o[#o + 1] = ass_rect(x, y + math.floor(h * 0.62), x + w, y + h, '&H1A1419&', '&H00&')
    o[#o + 1] = ass_rect(x, y + h - 3, x + w, y + h, '&H1414E5&', loading and '&HA0&' or '&H20&')
    local fs = (w >= 120) and 14 or 12
    local cpl = math.max(6, math.floor((w - 12) / (fs * 0.56)))
    local tl = H.wrap(label or '', cpl, 3)
    local ly = y + math.floor(h * 0.42) - #tl * math.floor(fs * 0.6)
    if kind then o[#o + 1] = H.txt(cxm, ly - 24, 10, '&H8A7CF0&', kind, true, nil, 8) end
    for j, ln in ipairs(tl) do
        o[#o + 1] = H.txt(cxm, ly + (j - 1) * (fs + 3), fs, '&HE6E0E8&', ass_escape(truncate(ln, cpl + 1)), true, nil, 8)
    end
    o[#o + 1] = H.txt(cxm, y + h - 22, 10, loading and '&H9A90A0&' or '&H6A5AF2&', loading and 'Loading…' or BRAND:upper(), true, nil, 8)
end

function H.popup_rect(L)
    local p = H.popup
    if not p then return nil end
    -- placed beside the card, never over the header/search bar; shrinks with small windows
    local w, h = math.min(660, L.w - 2 * L.pad), math.min(440, L.h - L.top - 12)
    local c = p.crect
    local x = c[3] + 18
    if x + w > L.w - 12 then x = c[1] - 18 - w end
    if x < 12 then x = math.max(12, math.floor((L.w - w) / 2)) end
    local y = math.max(L.top, math.min(c[2] - 14, L.h - h - 12))
    return { x, y, x + w, y + h }
end

function H.draw_featured(L, y, o, used, want_d, ov, pr)
    local c = H.featured[H.feat_idx]
    if not c then return ov end
    local x1, y1, x2, y2 = L.pad, y, L.w - L.pad, y + L.fh
    local sel = (H.row == 0)
    o[#o + 1] = ass_rect(x1 - 2, y1 - 2, x2 + 2, y2 + 2, sel and '&H1414E5&' or '&H2C2228&', '&H00&')
    o[#o + 1] = ass_rect(x1, y1, x2, y2, '&H1C1419&', '&H00&')
    local px, py = x1 + 20, y1 + 14
    local tx = px + L.fpw + 30
    -- cinematic backdrop on the right; the worker fades its left/bottom edges into the panel colour
    local bw = math.floor(math.min(L.fh * 16 / 9 * 1.3, (x2 - x1) * 0.56) / 4) * 4
    local bx1 = x2 - bw
    local has_bd = false
    if bx1 - tx >= 300 and bw >= 240 then
        local b = H.bd[H.bd_key(c.poster.url, bw, L.fh)]
        if b and b.status == 'ready' and not H.overlap({ bx1, y1, x2, y2 }, pr) then
            used[41] = true
            H.ov(41, bx1, y1, b, bw, L.fh, bw, L.fh)
            has_bd = true
        end
        -- current backdrop first, then prefetch the other featured titles (one request at a time)
        for s = 0, #H.featured - 1 do
            local fc = H.featured[((H.feat_idx - 1 + s) % #H.featured) + 1]
            local fk = fc and H.bd_key(fc.poster.url, bw, L.fh)
            local fb = fk and H.bd[fk]
            if fc and not (fb and (fb.status == 'ready' or fb.status == 'none')) and (H.bd_tries[fk] or 0) < 25 then
                H.bd_request(fc.poster.url, bw, L.fh)
                break
            end
        end
    end
    ov = H.poster(o, used, ov, c.poster, px, py, L.fpw, L.fph, pr, c.title)
    H.phits[#H.phits + 1] = { px, py, px + L.fpw, py + L.fph, r = 0, i = H.feat_idx }
    local d = H.details[c.poster.url]
    local meta = poster_cache[c.poster.url] or {}
    want_d[#want_d + 1] = c.poster.url
    local tend = has_bd and (bx1 + math.floor(bw * 0.12)) or (x2 - 24)
    local tw = tend - tx
    -- eyebrow + pager
    o[#o + 1] = ass_rect(tx, y1 + 19, tx + 4, y1 + 33, '&H1414E5&', '&H00&')
    o[#o + 1] = H.txt(tx + 12, y1 + 18, 13, '&H6A5AF2&', ass_escape(truncate((H.featured_title or 'Featured'):upper(), math.max(12, math.floor((tw - 110) / 8)))), true)
    if #H.featured > 1 then
        o[#o + 1] = H.txt(tend, y1 + 16, 15, '&HC8C8D8&', string.format('‹   %d / %d   ›', H.feat_idx, #H.featured), true, nil, 9)
        H.hits[#H.hits + 1] = { tend - 96, y1 + 8, tend - 46, y1 + 42, act = 'feat_prev' }
        H.hits[#H.hits + 1] = { tend - 44, y1 + 8, tend + 8, y1 + 42, act = 'feat_next' }
    end
    local tfs = 56
    o[#o + 1] = H.txt(tx, y1 + 40, tfs, '&HFFFFFF&', ass_escape(truncate(c.title or '', math.max(12, math.floor(tw / (tfs * 0.56))))), true)
    local yy = y1 + 46 + tfs
    -- meta line: year • rating (gold) • quality / episodes
    local parts = {}
    if tonumber(c.year) then parts[#parts + 1] = string.format('%d', c.year) end
    if d and d.status == 'ready' and tonumber(d.rating) and d.rating > 0 then
        parts[#parts + 1] = string.format('{\\c&H3FC8FF&}★ %.1f{\\c&HD8D2DC&}', d.rating)
    end
    local _, qr = H.card_meta(c, d)
    if c.kind == 'series' and c.quality and c.quality ~= '' then parts[#parts + 1] = c.quality end
    if qr ~= '' then parts[#parts + 1] = qr:gsub('·', ' / ') end
    if #parts > 0 then o[#o + 1] = H.txt(tx, yy, 15, '&HD8D2DC&', table.concat(parts, '   •   '), true) yy = yy + 24 end
    if H.card_dual(c) then H.dual_pill(o, tx, yy + 9, 11) yy = yy + 26 end
    local g = {}
    local gs = H.join((d and d.genres) or meta.genres)
    if gs then g[#g + 1] = gs end
    local rt = d and H.rt(d.runtime)
    if rt then g[#g + 1] = rt end
    if #g > 0 then
        o[#o + 1] = H.txt(tx, yy, 13, '&HA8A0B0&', ass_escape(truncate(table.concat(g, '   •   '), math.max(16, math.floor(tw / 6.6)))))
        yy = yy + 22
    end
    local by = y2 - 52
    local ov_lines = math.max(0, math.floor((by - 10 - yy) / 19))
    local text = (d and d.overview and d.overview ~= '' and d.overview) or meta.overview or ''
    for k, ln in ipairs(H.wrap(text, math.max(20, math.floor(tw / 7.3)), ov_lines)) do
        o[#o + 1] = H.txt(tx, yy + (k - 1) * 19, 14, '&HD0CAD4&', ass_escape(ln))
    end
    local bm = is_bookmarked(H.target(c))
    local btns = { { 'play', (c.kind == 'series') and '▶  Open' or '▶  Play', 105, H.THEME.red },
        { 'details', 'Info', 92, '&H2E242C&' }, { 'bookmark', bm and '★ My List' or '+ My List', 102, '&H2E242C&' },
        { 'download', 'Download', 99, '&H2E242C&' }, { 'copy', 'Copy link', 99, '&H2E242C&' } }
    local bx = tw >= 280 and tx or x1 + 14
    local max_width = math.max(1, math.floor(((tw >= 280 and tend or x2) - bx - 40) / #btns))
    for _, b in ipairs(btns) do
        b[3] = math.min(b[3], max_width)
        if b[3] < 66 and b[1] == 'download' then b[2] = '↓' end
        if b[3] < 66 and b[1] == 'copy' then b[2] = 'Copy' end
        if b[3] < 66 and b[1] == 'bookmark' then b[2] = '★' end
        o[#o + 1] = ass_rect(bx, by, bx + b[3], by + 36, b[4], '&H00&')
        o[#o + 1] = H.txt(bx + math.floor(b[3] / 2), by + 18, 14, '&HFFFFFF&', b[2], true, nil, 5)
        H.hits[#H.hits + 1] = { bx, by, bx + b[3], by + 36, act = b[1], card = c }
        bx = bx + b[3] + 10
    end
    return ov
end

function H.draw_row(L, r, y, o, used, want_d, ov, pr)
    local row = H.rows[r]
    local n = #row.cards
    local col = math.max(1, math.min(n, H.cols[r] or 1))
    H.cols[r] = col
    local hs = H.hscroll[r] or 0
    if col <= hs then hs = col - 1 end
    if col > hs + L.ncols then hs = col - L.ncols end
    hs = math.max(0, math.min(hs, math.max(0, n - L.ncols)))
    H.hscroll[r] = hs
    local sel_row = (H.row == r)
    -- row header: accent bar, title, NEW badge for the Trending row, position counter
    o[#o + 1] = ass_rect(L.pad, y + 5, L.pad + 4, y + 25, sel_row and '&H1414E5&' or '&H4A3A44&', '&H00&')
    o[#o + 1] = H.txt(L.pad + 14, y + 2, 26, '&HFFFFFF&', ass_escape(row.title), true)
    local nx = L.pad + 28 + math.floor(#row.title * 14)
    if row.id == 'uploaded' then
        o[#o + 1] = ass_rect(nx, y + 7, nx + 42, y + 24, '&H1414E5&', '&H00&')
        o[#o + 1] = H.txt(nx + 21, y + 16, 11, '&HFFFFFF&', 'NEW', true, nil, 5)
        nx = nx + 54
    end
    o[#o + 1] = H.txt(nx, y + 9, 12, '&H8A8496&', (row.id == 'uploaded' and 'recently uploaded or updated   ' or '') .. string.format('%d / %d', col, n))
    local cy = y + 46
    if hs > 0 then
        o[#o + 1] = H.txt(L.pad + 4, cy + math.floor(L.ph / 2), 30, '&HFFFFFF&', '‹', true, nil, 4)
        H.hits[#H.hits + 1] = { L.pad - 4, cy, L.pad + 20, cy + L.ph, act = 'left', r = r }
    end
    local ax = L.pad + 22 + L.ncols * (L.pw + L.gap) - L.gap + 4
    if hs + L.ncols < n then
        o[#o + 1] = H.txt(ax, cy + math.floor(L.ph / 2), 30, '&HFFFFFF&', '›', true, nil, 4)
        H.hits[#H.hits + 1] = { ax - 4, cy, ax + 24, cy + L.ph, act = 'right', r = r }
    end
    local tmax = math.max(8, math.floor((L.pw - 2) / 7.0))
    for k = 0, L.ncols - 1 do
        local i = hs + k + 1
        local c = row.cards[i]
        if not c then break end
        local x = L.pad + 22 + k * (L.pw + L.gap)
        local sel = sel_row and i == col
        local hov = (not sel) and H.hover_draw == (r .. ':' .. i)
        local py = sel and (cy - 6) or cy -- selected card lifts slightly
        if sel then
            o[#o + 1] = ass_rect(x - 9, py - 9, x + L.pw + 9, py + L.ph + 9, '&H1414E5&', '&HD0&')
            o[#o + 1] = ass_rect(x - 3, py - 3, x + L.pw + 3, py + L.ph + 3, '&H1414E5&', '&H00&')
        elseif hov then
            o[#o + 1] = ass_rect(x - 2, py - 2, x + L.pw + 2, py + L.ph + 2, '&HC8C0C6&', '&H50&')
        end
        local zoom = (hov or sel) and 1.08 or 1
        local zw, zh = math.floor(L.pw * zoom), math.floor(L.ph * zoom)
        local zx, zy = x - math.floor((zw - L.pw) / 2), py - math.floor((zh - L.ph) / 2)
        if hov or sel then o[#o + 1] = H.rrect(zx - 6, zy - 6, zx + zw + 6, zy + zh + 6, 9, '&H000000&', '70') end
        ov = H.poster(o, used, ov, c.poster, zx, zy, zw, zh, pr, c.title, L.pw, L.ph)
        if c.kind == 'resume' and tonumber(c.dur) and c.dur > 0 then
            local f = math.max(0, math.min(1, (c.pos or 0) / c.dur))
            o[#o + 1] = ass_rect(x, py + L.ph + 1, x + L.pw, py + L.ph + 5, '&H3A3038&', '&H00&')
            o[#o + 1] = ass_rect(x, py + L.ph + 1, x + math.max(2, math.floor(L.pw * f)), py + L.ph + 5, '&H1414E5&', '&H00&')
        end
        local d = H.details[c.poster.url]
        local ty = cy + L.ph + 9
        local tl = H.wrap(c.title or '', tmax, 2)
        for j, ln in ipairs(tl) do
            o[#o + 1] = H.txt(x, ty + (j - 1) * 22, 17, '&HFFFFFF&', ass_escape(truncate(ln, tmax + 1)), true)
        end
        local ml, mr = H.card_meta(c, d)
        local lt = table.concat(ml, '  ')
        if (#lt + #mr) * 5.4 > L.pw - 6 and #ml > 1 then lt = ml[1] end
        if (#lt + #mr) * 5.4 > L.pw - 6 and mr == '1080p·720p' then mr = '1080p+' end
        local my = ty + 46
        if lt ~= '' then o[#o + 1] = H.txt(x, my, 11, '&H9A94A6&', ass_escape(lt)) end
        if mr ~= '' then o[#o + 1] = H.txt(x + L.pw, my + 1, 10, '&H7EB4E8&', ass_escape(mr), true, nil, 9) end
        if H.card_dual(c) and not (sel or hov) then H.dual_pill(o, x, my + 23, 10) end
        local iy = cy + L.ph + 78
        if sel or hov then
            o[#o + 1] = H.rrect(x + 4, iy - 4, x + L.pw - 4, iy + 29, 6, '&H141414&', '30')
            local icons = { { '▶', 'play' }, { '+', 'bookmark' }, { '↓', 'download' }, { '⧉', 'copy' } }
            for ii, icon in ipairs(icons) do
                local ix = x + 8 + (ii - 1) * (L.pw - 16) / 4
                o[#o + 1] = H.txt(ix + 9, iy + 3, 17, '&HFFFFFF&', icon[1], true, nil, 8)
                H.hits[#H.hits + 1] = { ix, iy, ix + (L.pw - 16) / 4, iy + 27, act = icon[2], card = c, icon = true }
            end
        end
        H.phits[#H.phits + 1] = { zx, zy, zx + zw, iy + 29, r = r, i = i }
        want_d[#want_d + 1] = c.poster.url -- ratings for visible cards (worker caches per title)
    end
    return ov
end

function H.render_home()
    -- library layout (default); the row homepage below stays for Ctrl+O, DFX_CLASSIC_HOME=1 and the
    -- gateway-unreachable panel
    if H.libmode and not ((H.net_err ~= nil) or (not H.data and not H.lib_has() and H.index_failed())) then return H.render_lib() end
    H.lib_active = false
    local L = H.layout()
    H.L = L
    H.build_rows()
    H.ensure_vis(L)
    local o, used, want_d = {}, {}, {}
    H.hits, H.phits, H.vis = {}, {}, {}
    H.pw, H.ph = L.pw, L.ph
    local pr = H.popup_rect(L)
    H.prect = pr
    o[#o + 1] = ass_rect(0, 0, L.w, L.h, H.THEME.background, '&H00&')
    if H.banner then
        o[#o + 1] = ass_rect(L.pad, 45, L.w - L.pad, 64, '&H120D0D&', '&H00&')
        o[#o + 1] = H.txt(L.pad, 47, 13, '&H44CCFF&', ass_escape(H.banner), true)
    end
    local y, ov = L.top, 0
    -- gateway or server unreachable (or none configured): Retry / Settings panel instead of the rows
    H.net_panel = (H.net_err ~= nil) or (not H.data and H.index_failed())
    if H.net_panel then
        H.hits = {}
        H.draw_net_panel(L, o)
        y = L.h
    elseif not H.data then
        -- empty state: the home builder has not produced a homepage yet
        local pw2 = math.min(620, L.w - 2 * L.pad)
        local px1 = math.floor((L.w - pw2) / 2)
        local py1 = math.max(L.top + 20, math.floor(L.h * 0.3))
        o[#o + 1] = ass_rect(px1 - 1, py1 - 1, px1 + pw2 + 1, py1 + 171, '&H2C2228&', '&H00&')
        o[#o + 1] = ass_rect(px1, py1, px1 + pw2, py1 + 170, '&H1C1419&', '&H00&')
        o[#o + 1] = ass_rect(px1, py1, px1 + pw2, py1 + 3, '&H1414E5&', '&H00&')
        local cxm = px1 + math.floor(pw2 / 2)
        o[#o + 1] = H.txt(cxm, py1 + 30, 22, '&HFFFFFF&', 'Preparing your ' .. APP_NAME .. ' home', true, nil, 8)
        o[#o + 1] = H.txt(cxm, py1 + 70, 14, '&HB8B0C0&', 'Reading the latest uploads from your media servers.', false, nil, 8)
        o[#o + 1] = H.txt(cxm, py1 + 92, 14, '&HB8B0C0&', 'This page fills in automatically — no restart needed.', false, nil, 8)
        o[#o + 1] = H.txt(cxm, py1 + 128, 13, '&H6A5AF2&', 'Browse the original folders now with the Gateway button   •   Search  [/]', true, nil, 8)
        y = L.h
    end
    if not H.browser_disabled then H.category_bar(o, L.w) end
    for r = H.vscroll, #H.rows do
        if y >= L.h - 20 then break end
        if r == 0 then
            if #H.featured > 0 then ov = H.draw_featured(L, y, o, used, want_d, ov, pr) end
        else
            ov = H.draw_row(L, r, y, o, used, want_d, ov, pr)
        end
        y = y + H.row_h(L, r)
    end
    if H.popup and pr then H.draw_popup(L, pr, o, used, want_d) end
    H.finish(o, used, want_d)
end

function H.card_title(c)
    if not c then return nil end
    local pu = c.poster and c.poster.url
    local d = pu and H.details[pu]
    local meta = (pu and poster_cache[pu]) or {}
    local rd = d and d.status == 'ready'
    local t = (rd and d.title) or (meta.source == 'tmdb' and meta.title) or c.title
    if type(t) ~= 'string' or t == '' then return nil end
    local yr = (rd and tonumber(d.year)) or tonumber(c.year)
    if yr and not t:find(tostring(yr), 1, true) then t = string.format('%s (%d)', t, yr) end
    return t
end

function H.genre_list(g)
    local out = {}
    if type(g) == 'table' then
        for _, s in ipairs(g) do if type(s) == 'string' and s ~= '' then out[#out + 1] = s end end
    elseif type(g) == 'string' then
        for s in g:gmatch('[^,/|]+') do
            s = s:match('^%s*(.-)%s*$')
            if s ~= '' then out[#out + 1] = s end
        end
    end
    return out
end

-- Details popup: rounded panel, poster (bitmap overlay 44), title, TMDB rating with its real vote count,
-- genre chips, labelled facts, cast, overview, quality + action buttons. Only data the worker returned is shown.
function H.draw_popup(L, pr, o, used, want_d)
    local p = H.popup
    local c = p.card
    local A = ({ 'B0', '60', '00' })[p.fade or 3] or '00'
    local function rr(a, b, c2, d2, r, col, al) return H.rrect(a, b, c2, d2, r, col, H.amix(A, al)) end
    local function tx_(x, y, fs, col, s, bold, an) return H.txt(math.floor(x), math.floor(y), fs, col, s, bold, A, an) end
    local function chars(fs, w) return math.max(6, math.floor(w / (fs * 0.53))) end
    local x1, y1, x2, y2 = math.floor(pr[1]), math.floor(pr[2]), math.floor(pr[3]), math.floor(pr[4])
    local P, LINE, MUTED, VAL = 18, '&H3A2C34&', '&HA89AA6&', '&HF2ECEE&'
    local cx1, cx2 = x1 + P, x2 - P
    local qs = {}
    if c.kind == 'movie' then
        for _, q in ipairs({ '4K', '1080p', '720p' }) do
            if c.versions[q] then qs[#qs + 1] = q end
        end
    end
    local by = y2 - P - 32 - (#qs > 1 and 36 or 0)
    -- soft shadow, thin purple frame, rounded panel
    o[#o + 1] = rr(x1 - 9, y1 - 5, x2 + 9, y2 + 13, 22, '&H000000&', 'DC')
    o[#o + 1] = rr(x1 - 4, y1 - 1, x2 + 4, y2 + 7, 18, '&H000000&', 'B4')
    o[#o + 1] = rr(x1 - 2, y1 - 2, x2 + 2, y2 + 2, 16, '&H1414E5&', '40')
    o[#o + 1] = rr(x1, y1, x2, y2, 14, '&H221618&', '00')
    local pu = c.poster and c.poster.url
    local d = pu and H.details[pu]
    local meta = (pu and poster_cache[pu]) or {}
    if pu then want_d[#want_d + 1] = pu end
    local rd = d and d.status == 'ready'
    local tv = (rd and d.mediaType == 'tv') or c.kind == 'series'
    -- close button (top-right)
    local cr = { x2 - 44, y1 + 12, x2 - 12, y1 + 44 }
    o[#o + 1] = rr(cr[1], cr[2], cr[3], cr[4], 9, LINE, '00')
    o[#o + 1] = tx_((cr[1] + cr[3]) / 2, (cr[2] + cr[4]) / 2, 16, VAL, '✕', true, 5)
    H.hits[#H.hits + 1] = { cr[1], cr[2], cr[3], cr[4], act = 'pclose', pop = true }
    -- poster (2:3); hidden in narrow windows
    local pw, ph = 0, 0
    if x2 - x1 >= 460 then
        pw = math.floor(math.min(160, (cx2 - cx1) * 0.28))
        ph = math.floor(pw * 1.5)
        local maxh = by - 14 - (y1 + P)
        if ph > maxh then ph = maxh pw = math.floor(ph / 1.5) end
        if pw < 70 then pw, ph = 0, 0 end
    end
    local tx = cx1
    if pw > 0 then
        local px, py = cx1, y1 + P
        o[#o + 1] = rr(px - 2, py - 2, px + pw + 2, py + ph + 2, 9, LINE, '00')
        o[#o + 1] = rr(px, py, px + pw, py + ph, 7, '&H120E14&', '00')
        local ok = meta.bgraPath and meta.bgraPath ~= '' and tonumber(meta.w) and tonumber(meta.h)
        if ok and A == '00' then
            H.raster_need(c.poster,pw,ph)
            H.ov(44, px, py, meta, meta.w, meta.h, pw, ph)
            H.pop_ov_used = true
        elseif not ok then
            o[#o + 1] = tx_(px + pw / 2, py + ph / 2, 12, '&H6A5E66&', (meta.status == 'loading') and 'Loading…' or BRAND:upper(), true, 5)
        end
        tx = cx1 + pw + 22
    end
    local rw = cx2 - tx
    local y = y1 + P - 2
    -- title (max 2 lines, clear of the close button)
    local tl = H.wrap(H.card_title(c) or '', chars(23, rw - 50), 2)
    for k, ln in ipairs(tl) do o[#o + 1] = tx_(tx, y + (k - 1) * 28, 23, '&HFFFFFF&', ass_escape(ln), true) end
    y = y + math.max(1, #tl) * 28 + 6
    -- TMDB rating with the real vote count
    local rating = rd and tonumber(d.rating)
    if rating and rating > 0 then
        local s = H.f('{#c&H07C1FF&}★ {#c&HFFFFFF&}%.1f{#c&HB4A8B0&}/10', rating)
        local v = H.fmt_votes(d.votes)
        if v then s = s .. H.f('{#b0#c&H9A8C96&}   (%s votes)', v) end
        o[#o + 1] = tx_(tx, y, 17, '&HFFFFFF&', s, true)
        y = y + 28
    end
    -- genre chips
    local gs = H.genre_list((rd and d.genres) or meta.genres)
    -- DUAL AUDIO chip: the selected release is dual, or names the other quality that is
    local dual_lbl
    if c.kind == 'movie' then
        local pv = c.versions[H.pick_q(c)]
        if pv and pv.dual then dual_lbl = 'DUAL AUDIO'
        else
            for _, q in ipairs({ '1080p', '720p' }) do
                if c.versions[q] and c.versions[q].dual then dual_lbl = 'DUAL AUDIO · ' .. q break end
            end
        end
    elseif H.card_dual(c) then
        dual_lbl = 'DUAL AUDIO'
    end
    if (#gs > 0 or dual_lbl) and y + 24 <= by - 10 then
        local gx = tx
        if dual_lbl then
            local nch = select(2, dual_lbl:gsub('[^\128-\191]', ''))
            local dw = math.floor(nch * 13 * 0.66) + 26
            o[#o + 1] = rr(gx, y, gx + dw, y + 24, 12, '&H5CC8F7&', '00')
            o[#o + 1] = rr(gx + 1, y + 13, gx + dw - 1, y + 23, 10, '&H3A9CE2&', '00')
            o[#o + 1] = H.chip_text(gx + dw / 2, y + 12, 13, dual_lbl, A)
            gx = gx + dw + 8
        end
        for i, g in ipairs(gs) do
            local gw = math.floor(#g * 13 * 0.56) + 24
            if i > 4 or gx + gw > cx2 then break end
            o[#o + 1] = rr(gx, y, gx + gw, y + 24, 12, '&H5A2E3C&', '00')
            o[#o + 1] = tx_(gx + gw / 2, y + 12, 13, '&HFFC6D2&', ass_escape(g), true, 5)
            gx = gx + gw + 8
        end
        y = y + 34
    end
    -- labelled facts
    local rows = {}
    if rd then
        local rel = H.fmt_date(d.released)
        local yr = tonumber(d.year) or tonumber(c.year)
        if rel then rows[#rows + 1] = { tv and 'First aired' or 'Release date', rel }
        elseif yr then rows[#rows + 1] = { 'Year', tostring(yr) } end
        local rt = H.rt(d.runtime)
        if rt then rows[#rows + 1] = { tv and 'Episode' or 'Runtime', rt } end
        local dir = H.join(d.director)
        if dir then rows[#rows + 1] = { tv and 'Created by' or 'Director', dir } end
        local ns, ne = tonumber(d.seasons) or 0, tonumber(d.episodes) or 0
        if ns > 0 then rows[#rows + 1] = { 'Seasons', ne > 0 and string.format('%d  (%d episodes)', ns, ne) or tostring(ns) } end
    else
        local msg = 'Loading details…'
        if d and d.status == 'none' then msg = 'No TMDB match for this title'
        elseif H.details_offline and (mp.get_time() - H.details_offline) < 30 then msg = 'Details unavailable (TMDB worker offline)' end
        o[#o + 1] = tx_(tx, y, 13, '&H8A8A9E&', msg, false)
        y = y + 22
        if tonumber(c.year) then rows[#rows + 1] = { 'Year', tostring(tonumber(c.year)) } end
    end
    local cast = rd and H.join(d.cast)
    local lmax = cast and 4 or 0
    for _, r in ipairs(rows) do lmax = math.max(lmax, #r[1]) end
    local lw = math.floor(lmax * 14 * 0.55) + 16
    local vw = chars(14, cx2 - tx - lw)
    if (#rows > 0 or cast) and y + 22 <= by - 10 then
        o[#o + 1] = rr(tx, y, cx2, y + 1, 0, LINE, '00')
        y = y + 10
    end
    for _, r in ipairs(rows) do
        if y + 20 > by - 10 then break end
        o[#o + 1] = tx_(tx, y, 14, MUTED, r[1], false)
        o[#o + 1] = tx_(tx + lw, y, 14, VAL, ass_escape(truncate(r[2], vw)), false)
        y = y + 21
    end
    if cast and y + 20 <= by - 10 then
        local cl = H.wrap(cast, vw, (y + 40 <= by - 10) and 2 or 1)
        o[#o + 1] = tx_(tx, y, 14, MUTED, 'Cast', false)
        for k, ln in ipairs(cl) do o[#o + 1] = tx_(tx + lw, y + (k - 1) * 19, 14, VAL, ass_escape(ln), false) end
        y = y + #cl * 19 + 2
    end
    -- overview: beside the poster or full width below it, whichever shows more
    local text = (rd and type(d.overview) == 'string' and d.overview ~= '' and d.overview) or (type(meta.overview) == 'string' and meta.overview) or ''
    if text ~= '' then
        local LH = 19
        local ya = y + 6
        local na, ca = math.max(0, math.floor((by - 12 - ya) / LH)), chars(14, rw)
        local yb = math.max(y, (pw > 0) and (y1 + P + ph) or y) + 12
        local nb, cb = math.max(0, math.floor((by - 12 - yb) / LH)), chars(14, cx2 - cx1)
        local ox, oy, n, cc = cx1, yb, nb, cb
        if pw > 0 and na * ca > nb * cb * 1.15 then ox, oy, n, cc = tx, ya, na, ca end
        if n > 0 then
            for k, ln in ipairs(H.wrap(text, cc, n)) do o[#o + 1] = tx_(ox, oy + (k - 1) * LH, 14, '&HD8D0D6&', ass_escape(ln), false) end
        end
    end
    -- action buttons + quality
    local tg = H.target(c)
    local bm = is_bookmarked(tg)
    local play_lbl = (c.kind == 'series' or (tg and tg.isDir)) and '▶  Open' or (c.kind == 'resume' and '▶  Resume' or '▶  Play')
    -- Keep the primary media actions together and readable; My List moves to its own second row.
    local btns = { { 'pplay', play_lbl, 132, '&H1414E5&' } }
    if H.video_target(c) or c.kind == 'series' or c.kind == 'movie' then
        btns[#btns + 1] = { 'pdownload', 'Download', 128, LINE }
        btns[#btns + 1] = { 'pcopy', 'Copy link', 128, LINE }
    end
    btns[#btns + 1] = { 'pbook', bm and '★  My List' or '☆  My List', 124, LINE }
    local button_gap, button_height = 8, 34
    local cell_width = math.floor((cx2 - cx1 - button_gap * 2) / 3)
    for i, b in ipairs(btns) do
        local row = math.floor((i - 1) / 3)
        local col = (i - 1) % 3
        local bx = cx1 + col * (cell_width + button_gap)
        local button_y = by - row * (button_height + 6)
        local button_width = math.min(cell_width, b[3])
        o[#o + 1] = rr(bx, button_y, bx + button_width, button_y + button_height, 9, b[4], '00')
        o[#o + 1] = tx_(bx + button_width / 2, button_y + button_height / 2, 14, '&HFFFFFF&', b[2], true, 5)
        H.hits[#H.hits + 1] = { bx, button_y, bx + button_width, button_y + button_height, act = b[1], pop = true }
    end
    if c.kind == 'movie' then
        local qw = 64
        local qx = cx2 - #qs * (qw + 8) + 8
        if #qs > 1 then
            local qy = by + 36
            local pick = H.pick_q(c)
            for _, q in ipairs(qs) do
                local on = (q == pick)
                local qd = c.versions[q].dual == true
                o[#o + 1] = rr(qx, qy + 3, qx + qw, qy + 29, 13, on and '&H1414E5&' or '&H2E2630&', '00')
                o[#o + 1] = tx_(qx + qw / 2, qy + 16, 13, on and '&HFFFFFF&' or (qd and '&H6CC8F5&' or '&HC8BEC6&'), q, true, 5)
                if qd then o[#o + 1] = rr(qx + qw / 2 - 9, qy + 25, qx + qw / 2 + 9, qy + 27, 1, '&H4CB4F0&', '00') end
                H.hits[#H.hits + 1] = { qx, qy + 3, qx + qw, qy + 29, act = 'pq', q = q, pop = true }
                qx = qx + qw + 8
            end
        end
    else
        local s = H.sub_line(c, nil)
        local room = cx2 - cx1 - 8
        if s ~= '' and room > 60 then o[#o + 1] = tx_(cx2, by + 16, 13, MUTED, ass_escape(truncate(s, chars(13, room))), false, 6) end
    end
end

function H.card_at(r, i)
    if r == -2 then
        local e = H.lcur_list and H.lcur_list[i]
        return e and H.lcard(e) or nil
    end
    if r == -1 then
        local c = H.browser_active() and H.browser_card(items[i]) or H.bcard(items[i])
        if c then c.bi = i end
        return c
    end
    if r == 0 then return H.featured[i] end
    local row = H.rows[r]
    return row and row.cards[i] or nil
end
function H.hit_card(x, y)
    for _, h in ipairs(H.phits or {}) do if H.in_rect(x, y, h) then return h end end
    return nil
end
function H.sel_hit()
    if view_mode == 'home' and H.lib_active then
        for _, h in ipairs(H.phits or {}) do if h.r == -2 and h.i == H.lsel then return h end end
        return nil
    end
    local i = (H.row == 0) and H.feat_idx or (H.cols[H.row] or 1)
    for _, h in ipairs(H.phits or {}) do if h.r == H.row and h.i == i then return h end end
    return nil
end
function H.fade_to(step, done)
    if H.fade_timer then H.fade_timer:kill() H.fade_timer = nil end
    local function tick()
        local p = H.popup
        if not p then return end
        if p.fade == step then
            if done then done() end
            render()
            return
        end
        p.fade = p.fade + ((step > p.fade) and 1 or -1)
        render()
        H.fade_timer = mp.add_timeout(0.06, tick)
    end
    H.fade_timer = mp.add_timeout(0.06, tick)
end
function H.open_popup(h, pinned)
    local c = h and H.card_at(h.r, h.i)
    if not c then return end
    if pinned and H.nav_page ~= 'detail' then H.nav_push('detail') end
    if H.close_timer then H.close_timer:kill() H.close_timer = nil end
    if h.r == -1 then
        selected = h.i
    elseif h.r == -2 then
        H.lsel, H.lfocus = h.i, 'grid'
    else
        H.row = h.r
        if h.r == 0 then H.feat_idx = h.i else H.cols[h.r] = h.i end
    end
    local key = h.r .. ':' .. h.i
    if H.popup and H.popup.key == key then
        H.popup.pinned = H.popup.pinned or pinned
        H.popup.closing = false
        H.fade_to(3)
        return
    end
    H.popup = { card = c, key = key, crect = { h[1], h[2], h[3], h[4] }, pinned = pinned, fade = 1,
        bi = (h.r == -1) and h.i or nil, scroll = scroll_offset }
    render()
    H.fade_to(3)
end
function H.close_popup(now)
    if H.close_timer then H.close_timer:kill() H.close_timer = nil end
    if not H.popup then return end
    if H.nav_page == 'detail' and H.nav_back() then return end
    H.clear_control_focus()
    if now then
        if H.fade_timer then H.fade_timer:kill() H.fade_timer = nil end
        H.popup = nil
        render()
        return
    end
    H.popup.closing = true
    H.fade_to(1, function() H.popup = nil end)
end

-- ---------- homepage interaction ----------
function H.cancel_hover()
    H.hover_key = nil
    if H.hover_timer then H.hover_timer:kill() H.hover_timer = nil end
end
function H.kill_popup(preserve_navigation)
    H.cancel_hover()
    if H.close_timer then H.close_timer:kill() H.close_timer = nil end
    if H.fade_timer then H.fade_timer:kill() H.fade_timer = nil end
    H.popup, H.prect = nil, nil
    if not preserve_navigation and H.nav_page == 'detail' then
        local parent = table.remove(H.nav_stack)
        H.nav_page = parent and parent.page or 'home'
    end
end
function H.schedule_close(delay)
    if not H.popup or H.popup.pinned or H.close_timer then return end
    H.close_timer = mp.add_timeout(delay, function()
        H.close_timer = nil
        if H.popup and not H.popup.pinned then H.close_popup(false) end
    end)
end
function H.mouse(pos)
    -- hover highlight only (never plays; the details popup still needs a 0.4 s dwell)
    local hk
    if pos.hover and pos.x then
        local hh = H.hit_card(pos.x, pos.y)
        hk = hh and (hh.r .. ':' .. hh.i) or nil
        if H.browser_active() then
            for _, hit in ipairs(H.hits or {}) do
                if hit.hover_card and H.in_rect(pos.x,pos.y,hit) then hk='-1:'..hit.index break end
            end
        end
        if H.prect and H.in_rect(pos.x, pos.y, H.prect) then hk = nil end
    end
    if hk ~= H.hover_draw then
        H.hover_draw = hk
        H.browser_hover = H.browser_active() and tonumber((hk or ''):match('^%-1:(%d+)$')) or nil
        if active and (view_mode == 'home' or (view_mode == 'browse' and grid_mode)) then render() end
    end
    -- Home hover reveals the action strip; details open on a click or [i].
    if view_mode == 'home' then return end
    if not pos.hover or not pos.x then H.cancel_hover() H.schedule_close(0.3) return end
    local x, y = pos.x, pos.y
    if H.prect and H.in_rect(x, y, H.prect) then
        H.cancel_hover()
        if H.close_timer then H.close_timer:kill() H.close_timer = nil end
        return
    end
    local h = H.hit_card(x, y)
    local key = h and (h.r .. ':' .. h.i) or nil
    if H.popup and H.popup.key == key then
        if H.close_timer then H.close_timer:kill() H.close_timer = nil end
        return
    end
    if H.popup and H.popup.pinned then return end
    if H.popup then H.schedule_close(0.25) end
    if key == H.hover_key then return end
    H.cancel_hover()
    if not h then return end
    H.hover_key = key
    H.hover_timer = mp.add_timeout(0.4, function()
        H.hover_timer = nil
        if H.hover_key == key and active and (view_mode == 'home' or view_mode == 'browse') then H.open_popup(h, false) end
    end)
end
function H.cur_card()
    if view_mode == 'home' and H.lib_active then return H.card_at(-2, H.lsel) end
    return H.card_at(H.row, H.row == 0 and H.feat_idx or (H.cols[H.row] or 1))
end
H.nav_stack, H.nav_page = {}, 'home'
H.nav_names = { home = 'Home', movies = 'Movies', tv = 'TV Series', search = 'Search',
    bookmarks = 'My List', downloads = 'Downloads', settings = 'Settings', download = 'Download', open_with = 'Open with',
    copy = 'Copy link', detail = 'Details', folder = 'Browse', anime = 'Anime',
    continue = 'Continue Watching', library = 'Library' }
H.nav_ov = mp.create_osd_overlay('ass-events')
H.nav_ov.z = 90
H.nav_tabs = { 'home', 'movies', 'tv', 'search', 'bookmarks', 'downloads', 'settings' }
function H.legacy_toolbar_visible(w) return w >= 830 end

function H.nav_label(page, url, popup, browser)
    if page == 'detail' and popup then return H.card_title(popup.card) or 'Details' end
    if page == 'folder' and browser and not browser.url then return browser.group or 'Browse' end
    if page == 'folder' and url and url ~= GATEWAY_URL then
        local host, tail = url:match('^https?://([^/]+)/(.*)$')
        local folder = tail and tail:match('([^/]+)/?$')
        if folder then return H.udec(folder) end
        if host then return 'Server ' .. short_server(host) end
    end
    return H.nav_names[page] or 'Home'
end

function H.nav_crumbs()
    if H.nav_page == 'home' then return 'Home' end
    return 'Home > ' .. H.nav_label(H.nav_page, current_url, H.popup, H.browser)
end

function H.nav_draw()
    if not active then H.nav_ov:remove() return end
    if H.debug_opts and H.debug_opts.debug then
        local state = H.nav_page .. ':' .. #H.nav_stack
        if state ~= H.nav_logged then
            H.nav_logged = state
            mp.msg.info(string.format('nav page=%s depth=%d selected=%d scroll=%d',
                H.nav_page, #H.nav_stack, selected, scroll_offset))
        end
    end
    local w, h = get_osd_size()
    local o = { ass_rect(0, 0, w, 46, '&H19141A&') }
    local compact = w < 830
    H.nav_hits = { { 8, 3, compact and 57 or 134, 43, act = 'home' } }
    o[#o + 1] = H.txt(14, 10, compact and 15 or 22, H.THEME.red, compact and 'RMM' or 'RMM Flix', true)
    local x = compact and 62 or 142
    local cw = compact and math.max(1, math.floor((w - x - 5) / #H.nav_tabs)) or nil
    local short = { tv = 'TV', bookmarks = 'List', downloads = 'DL', settings = 'Set' }
    local selected_page = H.nav_page
    local active_tab = selected_page
    if selected_page == 'folder' and H.browser then
        local group = H.browser.group
        if group == 'Movies' then active_tab = 'movies'
        elseif group == 'TV Series' then active_tab = 'tv' end
    end
    for _, page in ipairs(H.nav_tabs) do
        local label = compact and (short[page] or H.nav_names[page]) or H.nav_names[page]
        local width = cw or (#label * 8 + 24)
        local current = page == active_tab or (page == 'downloads' and selected_page == 'download')
        if current then
            o[#o + 1] = H.rrect(x, 4, x + width, 42, 5, '&H30222D&', '00')
            o[#o + 1] = ass_rect(x + 3, 42, x + width - 3, 45, H.THEME.red)
        end
        o[#o + 1] = H.txt(x + math.floor(width / 2), 14, compact and 11 or 15,
            current and '&HFFFFFF&' or '&HD0C8CE&', label, current, nil, 8)
        H.nav_hits[#H.nav_hits + 1] = { x, 4, x + width, 45, act = page }
        x = x + width
    end
    if selected_page ~= 'home' then
        local back = { 16, 50, 100, 80, act = selected_page == 'search' and 'search-back' or 'nav-back' }
        H.nav_hits[#H.nav_hits + 1] = back
        o[#o + 1] = H.rrect(back[1], back[2], back[3], back[4], 6, '&H34282E&', '00')
        o[#o + 1] = H.txt(28, 57, 15, '&HFFFFFF&', '< Back', true)
        local classic = view_mode ~= 'home' and not H.browser_active() and not H.gw_on() and H.legacy_toolbar_visible(w)
        local max_chars = math.max(4, math.floor((w - (classic and 790 or 130)) / 8))
        local current = H.nav_label(selected_page, current_url, H.popup, H.browser)
        local trail = H.nav_crumbs()
        local prefix = trail:sub(1, #trail - #current)
        if #trail > max_chars then
            current = truncate(current, math.max(4, max_chars - 10))
            prefix = 'Home > '
        end
        o[#o + 1] = H.txt(112, 57, 14, '&HE4DDE5&',
            ass_escape(prefix) .. '{\\u1\\c&HFFFFFF&}' .. ass_escape(current), true)
    end
    H.nav_ov.res_x, H.nav_ov.res_y = w, h
    H.nav_ov.data = table.concat(o, '\n')
    H.nav_ov:update()
end

function H.nav_click(x, y)
    for _, target in ipairs(H.nav_hits or {}) do
        if H.in_rect(x, y, target) then H.act(target) return true end
    end
    return false
end

function H.nav_copy(source)
    local copy = {}
    for key, value in pairs(source or {}) do copy[key] = value end
    return copy
end

function H.nav_snapshot()
    return {
        page = H.nav_page, mode = view_mode, url = current_url, items = items, selected = selected, scroll = scroll_offset, control_focus=H.control_focus,
        query = search_query, caret = caret_pos, select_all = select_all, focused = search_focused, pending = search_timer ~= nil,
        grid = grid_mode, status = status_msg, confirm = confirm_clear_all, popup = H.popup and H.popup.pinned and H.popup or nil,
        action = H.action, browser = H.browser, row = H.row, vscroll = H.vscroll, featured = H.feat_idx, cols = H.nav_copy(H.cols),
        hscroll = H.nav_copy(H.hscroll), lview = H.lview, lrow = H.lrow0, lsel = H.lsel, lfocus = H.lfocus,
        lside = H.lside, lsoff = H.lsoff, lfly = H.lfly, lsort = H.lsort, lflt = H.nav_copy(H.lflt),
    }
end

function H.nav_push(page)
    H.nav_stack[#H.nav_stack + 1] = H.nav_snapshot()
    H.nav_page = page
end

function H.nav_clear_layers()
    if H.action and H.debug_opts and H.debug_opts.debug then
        pcall(mp.set_property_native, 'user-data/rmm/downloads', { kind = 'closed' })
    end
    if search_timer then search_timer:kill() search_timer = nil end
    H.kill_popup(true)
    H.action, H.action_hits = nil, {}
    H.action_ov:remove()
    H.clear_control_focus()
    clear_poster_overlays()
end

function H.nav_back()
    local prev = table.remove(H.nav_stack)
    if not prev then return false end
    avail_check_gen = avail_check_gen + 1
    H.nav_clear_layers()
    H.nav_page, view_mode, current_url, items = prev.page, prev.mode, prev.url, prev.items
    if view_mode == 'bookmarks' then items = H.nav_copy(bookmarks) end
    selected, scroll_offset, search_query, caret_pos = prev.selected, prev.scroll, prev.query, prev.caret
    select_all, search_focused, grid_mode, status_msg = prev.select_all, prev.focused, prev.grid, prev.status
    confirm_clear_all, searching = prev.confirm, false
    H.popup, H.action, H.browser = prev.popup, prev.action, prev.browser
    if H.popup then H.popup.fade, H.popup.closing = 3, false end
    H.row, H.vscroll, H.feat_idx, H.cols, H.hscroll = prev.row, prev.vscroll, prev.featured, prev.cols, prev.hscroll
    H.lview, H.lrow0, H.lsel, H.lfocus = prev.lview, prev.lrow, prev.lsel, prev.lfocus
    H.lside, H.lsoff, H.lfly, H.lsort, H.lflt = prev.lside, prev.lsoff, prev.lfly, prev.lsort, prev.lflt
    H.control_focus = prev.control_focus
    update_keybindings()
    if prev.pending and H.nav_page == 'search' then schedule_search(search_query)
    elseif H.nav_page == 'folder' and H.browser and H.browser.restore then H.browser_fetch()
    else render() end
    if view_mode == 'bookmarks' then check_bookmarks_availability() end
    return true
end

function H.go_home()
    avail_check_gen = avail_check_gen + 1
    H.nav_clear_layers()
    H.nav_stack, H.nav_page = {}, 'home'
    confirm_clear_all = false
    view_mode = 'home'
    H.lview, H.lrow0, H.lsel = 'home', 0, 1
    H.row, H.vscroll, H.cols, H.hscroll = 0, 0, {}, {}
    search_focused, searching, search_query = false, false, ''
    update_keybindings()
    render()
end

function H.nav_section(page)
    if not H.browser_disabled and (page == 'movies' or page == 'tv') then
        return H.browser_open(nil, page == 'movies' and 'Movies' or 'TV Series')
    end
    if H.nav_page == page then return end
    H.nav_push(page)
    H.nav_clear_layers()
    view_mode, search_focused, searching = 'home', false, false
    if H.libmode then
        H.lview, H.lsel, H.lrow0 = page == 'library' and 'home' or page, 1, 0
    else
        H.build_rows()
        for index, row in ipairs(H.rows) do
            if row.id == (page == 'movies' and 'recent_movies' or 'tv') then
                H.row, H.vscroll = index, index
                break
            end
        end
    end
    update_keybindings()
    render()
end

-- ---- Settings button, settings-change restart, gateway-unreachable panel ----
-- The packaged launcher sets DFX_LAUNCHER; its --setup opens Settings in a separate process. Saving a changed
-- gateway or TMDB setting makes the player quit with code 75, and the launcher restarts it with the new settings.
-- The player never writes config.json.
H.CFG_FILE = BOOKMARK_DIR .. '/config.json'
function H.cfg_sig(c)
    local function s(v) return type(v) == 'string' and v:match('^%s*(.-)%s*$') or '' end
    return GATEWAY_URL .. '\n' .. s(c.tmdbReadToken) .. '\n' .. s(c.tmdbApiKey)
end
H.cfg_base = H.cfg_sig(USER_CONFIG)
H.cfg_mtime = (utils.file_info(H.CFG_FILE) or {}).mtime
function H.flash(msg, secs)
    H.banner, status_msg = msg, msg
    if H.banner_timer then H.banner_timer:kill() end
    H.banner_timer = mp.add_timeout(secs or 4, function()
        H.banner, H.banner_timer = nil, nil
        if active then render() end
    end)
    if active then render() end
end
function H.launch_settings()
    local exe = env_dir('DFX_LAUNCHER')
    if not exe then
        H.flash('Settings: run the launcher with --setup (not available in this development run)', 6)
        return
    end
    local args = { exe, '--setup' }
    local dd = env_dir('DFX_DATA_DIR')
    if dd then args[#args + 1] = '--data-dir=' .. dd end
    mp.command_native_async({ name = 'subprocess', playback_only = false, detach = true, args = args }, function() end)
    H.flash('Opening Settings…')
end
function H.open_settings()
    if H.nav_page == 'settings' then return end
    H.nav_push('settings')
    H.action = { kind = 'settings' }
    H.action_draw()
end
function H.check_config()
    if H.restarting then return end
    local info = utils.file_info(H.CFG_FILE)
    local mt = info and info.mtime
    if mt == H.cfg_mtime then return end
    local c = read_user_config()
    if next(c) == nil then return end -- missing or being replaced: look again on the next tick
    H.cfg_mtime = mt
    -- audio / subtitle preferences apply from the next file without a restart (they are not part of cfg_sig)
    if H.pref_list then
        H.PREF_AUDIO = H.pref_list(c.audioLang)
        if H.PREF_AUDIO == 'off' then H.PREF_AUDIO = nil end
        H.PREF_SUB = H.pref_list(c.subLang)
        H.REMEMBER_TRACKS = c.rememberTracks ~= false
    end
    local sig = H.cfg_sig(c)
    if sig == H.cfg_base then return end
    if not env_dir('DFX_LAUNCHER') then
        H.cfg_base = sig
        H.flash('Settings changed. Restart the player to use them.', 6)
        return
    end
    H.restarting = true
    pcall(H.record_progress)
    H.flash('Settings changed — restarting…', 10)
    mp.osd_message(APP_NAME .. ': settings changed — restarting…', 3)
    mp.add_timeout(1.2, function() mp.commandv('quit', '75') end)
end
-- the indexer could not read the gateway (or none is configured) and nothing was indexed
function H.index_failed()
    if GATEWAY_URL == '' then return true end
    if index_meta.status ~= 'Partial' or (tonumber(index_meta.totalEntries) or 0) > 0 then return false end
    for _, p in ipairs(type(index_meta.failedPaths) == 'table' and index_meta.failedPaths or {}) do
        if p == GATEWAY_URL then return true end
    end
    return false
end
-- Retry: --force makes a running indexer refresh now (refresh.request), or starts one that scans right away
function H.start_indexer()
    mp.command_native_async({ name = 'subprocess', playback_only = false, detach = true,
        args = { env_dir('DFX_NODE') or 'node', script_dir .. '/../indexer_tsv.mjs', '--force' } }, function() end)
    index_meta.status, index_meta.failedPaths, index_meta.updatedText = 'Updating', {}, 'Scanning...'
end
function H.retry()
    if H.net_busy then return end
    local url = H.net_err or GATEWAY_URL
    if url == '' then return H.open_settings() end
    local browse = H.net_err ~= nil
    H.net_busy, H.net_note = true, nil
    render()
    mp.command_native_async({ name = 'subprocess', playback_only = false, capture_stdout = true,
        args = { 'curl.exe', '-s', '-L', '--proto', '=http,https', '--proto-redir', '=http,https', '--max-time', '6', '-o', 'NUL', '-w', '%{http_code}', url } }, function(ok, res)
        H.net_busy = false
        local code = ok and type(res) == 'table' and tonumber(res.stdout) or nil
        if code and code >= 200 and code < 400 then
            H.net_err, H.net_note = nil, nil
            if H.index_failed() then H.start_indexer() end
            if browse and active and view_mode == 'home' then load_folder(url) return end
        else
            H.net_note = (code and code > 0) and string.format('The server answered HTTP %d.', code) or 'Still not reachable.'
        end
        if active and view_mode == 'home' then render() end
    end)
end
function H.draw_net_panel(L, o)
    local cxm, cy = math.floor(L.w / 2), math.floor(L.h / 2)
    o[#o + 1] = ass_rect(0, 0, L.w, L.h, '&H141414&', '&H00&')
    o[#o + 1] = H.txt(cxm, cy - 76, 25, '&HFFFFFF&', 'Cannot reach 172.16.50.4. Connect to the network and press R to retry', true, nil, 8)
    if H.net_note then o[#o + 1] = H.txt(cxm, cy - 28, 14, '&HCCCCCC&', H.net_note, true, nil, 8) end
    local bw, by1 = 190, cy + 24
    local rx1 = cxm - math.floor(bw / 2)
    o[#o + 1] = ass_rect(rx1, by1, rx1 + bw, by1 + 42, '&H2718C9&', '&H00&')
    o[#o + 1] = H.txt(cxm, by1 + 10, 16, '&HFFFFFF&', H.net_busy and 'Checking...' or 'Retry  [R]', true, nil, 8)
    H.hits[#H.hits + 1] = { rx1, by1, rx1 + bw, by1 + 42, act = 'retry' }
end

function H.play(it, start, disp)
    if not it or not it.url then return end
    if it.isDir then
        load_folder(it.url)
        return
    end
    if not (it.isMedia and H.vlc_enabled()) then H.kill_popup() end
    local w = H.watch_map[it.url]
    if not start and w and tonumber(w.pos) then start = w.pos end
    activate_item(it, start, disp)
end
function H.activate(c)
    if not c then return end
    if c.kind == 'resume' then H.play(c.item, c.pos)
    elseif c.kind == 'movie' then H.play(H.target(c), nil, H.card_title(c))
    else H.play(c.item) end
end
function H.bookmark(c)
    local t = c and H.target(c)
    if not t then return end
    local key = normalize_bookmark_key(t)
    if key == '' then return end
    local idx = bookmark_map[key]
    if idx then table.remove(bookmarks, idx) else table.insert(bookmarks, 1, make_bookmark_entry(t)) end
    rebuild_bookmark_map()
    save_bookmarks()
    render()
end
-- Per-video operations go through the guarded worker; Lua retains only their UI state.
function H.video_target(c)
    local t = c and H.target(c)
    return (t and (t.isMedia or t.isSub or t.isFile) and type(t.url) == 'string' and t.url ~= '') and t or nil
end
H.DOWNLOAD_STATE = BOOKMARK_DIR .. '/downloads.json'
H.download_folder = (os.getenv('USERPROFILE') or BOOKMARK_DIR) .. '\\Downloads\\RMM Flix'
H.action_ov = mp.create_osd_overlay('ass-events')
H.toast_ov = mp.create_osd_overlay('ass-events')
H.action = nil
H.action_hits = {}
function H.download_request(endpoint, payload, callback)
    local timeout = endpoint == 'folder-picker' and '120' or '20'
    local args = { 'curl.exe', '-fsS', '--connect-timeout', '5', '--max-time', timeout,
        WORKER_URL:gsub('/resolve$', '') .. '/download/' .. endpoint }
    if payload then
        args[#args + 1] = '-H' args[#args + 1] = 'Content-Type: application/json'
        args[#args + 1] = '--data-binary' args[#args + 1] = utils.format_json(payload)
    end
    mp.command_native_async({ name = 'subprocess', playback_only = false, capture_stdout = true, args = args }, function(ok, result)
        local data = ok and result and result.status == 0 and utils.parse_json(result.stdout or '')
        if type(data) == 'table' then callback(data)
        else callback({ error = endpoint == 'folder-picker' and 'Folder picker timed out or worker unavailable' or 'Download request timed out or worker unavailable' }) end
    end)
end
function H.download_jobs()
    if H.browser_disabled then return (H.read_json(H.DOWNLOAD_STATE) or {}).jobs or {} end -- isolated UI self-test
    return (H.download_state or {}).jobs or {}
end
function H.send_download_command(command, callback)
    local endpoint = command.action == 'enqueue' and 'start' or command.action
    H.download_request(endpoint, { url = command.url, name = command.name, dir = command.folder, id = command.id }, function(data)
        if data.error then H.download_toast('Download failed: ' .. data.error)
        elseif data.job and endpoint == 'start' then
            H.download_seen = H.download_seen or {} H.download_seen[data.job.id] = 'queued'
        end
        H.poll_downloads()
        if callback then callback(data) end
    end)
    return true
end
function H.choose_download_folder()
    local modal = H.action
    if not modal or modal.picking then return end
    modal.picking = true
    H.download_request('folder-picker', { dir = H.download_folder }, function(data)
        modal.picking = false
        if data.dir then H.download_folder = data.dir end
        if data.error then H.flash(data.error) end
        if H.action == modal then H.action_draw() end
    end)
end
function H.action_close()
    if H.action and H.action.copy_timer then H.action.copy_timer:kill() end
    if H.action and H.nav_page == H.action.kind and H.nav_back() then return end
    H.clear_control_focus()
    H.action = nil
    H.action_hits = {}
    H.action_ov:remove()
    H.nav_draw()
end
function H.action_button(o, x, y, w, label, command, color)
    o[#o + 1] = H.rrect(x, y, x + w, y + 34, 7, color or '&H383838&', '00')
    o[#o + 1] = H.txt(x + w / 2, y + 8, 14, '&HFFFFFF&', ass_escape(label), true, nil, 8)
    H.action_hits[#H.action_hits + 1] = { x, y, x + w, y + 34, command = command }
end
function H.direct_url(url)
    local origin, tail = tostring(url or ''):match('^(https?://[^/]+)(/.*)$')
    if not origin then return tostring(url or '') end
    return origin .. (tail:gsub('([^A-Za-z0-9%-%._~/%%])', function(char)
        return string.format('%%%02X', char:byte())
    end))
end
function H.link_lines(text, width)
    local out = {}
    for line in (text .. '\n'):gmatch('(.-)\n') do
        line = line:gsub('\r$', '')
        for offset = 1, math.max(1, #line), width do out[#out + 1] = line:sub(offset, offset + width - 1) end
    end
    return out
end
function H.action_draw()
    if not H.action then H.action_ov:remove() return end
    local a, w, h = H.action, get_osd_size()
    local sw, sh = w, h
    local section_page = a.kind == 'downloads' or a.kind == 'settings'
    local pw = section_page and (sw - 72) or math.min(680, sw - 40)
    local panel_h = section_page and math.max(460, sh - 54) or 460
    local x, y = section_page and 36 or math.floor((sw - pw) / 2), section_page and 50 or math.floor((sh - 460) / 2)
    local o = { ass_rect(0, section_page and 46 or 84, sw, sh, '&H171317&', '&H00&'), H.rrect(x, y, x + pw, y + panel_h, section_page and 0 or 14, '&H1B1B1B&', '00') }
    H.action_hits = {}
    o[#o + 1] = H.txt(x + 24, y + 23, 24, '&HFFFFFF&', H.nav_names[a.kind] or 'Download', true)
    H.action_button(o, x + pw - 62, y + 20, 38, 'X', 'close')
    if a.kind == 'settings' then
        o[#o + 1] = H.txt(x + 24, y + 88, 16, '&HFFFFFF&', 'Manage playback and metadata preferences.', false)
        H.action_button(o, x + 24, y + 126, 212, 'Open RMM Flix Settings', 'launch-settings')
        H.action_button(o, x + 24, y + 182, 300, 'Open with: '..H.external_player_name(), 'switch-engine')
    elseif a.kind == 'open_with' then
        o[#o+1] = H.txt(x+24,y+76,16,'&HFFFFFF&',ass_escape(a.card and H.card_title(a.card) or 'Choose a video player'),true)
        o[#o+1] = H.txt(x+24,y+110,14,'&HB3B3B3&','The library will remain open while the selected Windows player runs.',false)
        local targets={}
        if env_dir('RMM_VLC_EXE') then targets[#targets+1]={'VLC','vlc'} end
        if env_dir('RMM_POTPLAYER_EXE') then targets[#targets+1]={'PotPlayer','potplayer'} end
        targets[#targets+1]={'RMM Flix player','mpv'}
        for i,target in ipairs(targets) do
            H.action_button(o,x+24,y+150+(i-1)*52,pw-48,target[1], 'player:'..target[2],i==1 and '&H29204E&' or '&H383838&')
        end
    elseif a.kind == 'downloads' then
        local jobs = H.download_jobs()
        if #jobs == 0 then o[#o + 1] = H.txt(x + 24, y + 88, 16, '&HAAAAAA&', 'No downloads yet') end
        local visible_rows = math.max(1, math.floor((panel_h - 120) / 72))
        H.download_visible_rows = visible_rows
        for i = 1 + ((a.page or 0) * visible_rows), math.min(#jobs, visible_rows + ((a.page or 0) * visible_rows)) do
            local j, yy = jobs[i], y + 74 + ((i - 1) % visible_rows) * 72
            local pct = j.size and j.size > 0 and math.floor(100 * (j.bytes or 0) / j.size) or 0
            o[#o + 1] = H.txt(x + 24, yy, 15, '&HFFFFFF&', ass_escape(truncate(j.name or 'Video', 48)), true)
            o[#o + 1] = H.txt(x + 24, yy + 23, 12, '&HAAAAAA&', ass_escape((j.status or 'queued') .. '  ' .. pct .. '%  ' .. math.floor((j.speed or 0) / 1024) .. ' KB/s' .. (j.eta and ('  ETA ' .. j.eta .. 's') or '')))
            o[#o + 1] = H.rrect(x + 24, yy + 43, x + pw - 175, yy + 48, 2, '&H555555&', '00')
            if pct > 0 then o[#o + 1] = H.rrect(x + 24, yy + 43, x + 24 + (pw - 199) * math.min(pct, 100) / 100, yy + 48, 2, '&H1414E5&', '00') end
            if j.error and j.error ~= '' then o[#o + 1] = H.txt(x + 24, yy + 53, 10, '&H8888FF&', ass_escape(truncate(j.error, 65))) end
            local cmd = j.status == 'completed' and 'open:' .. j.id or (j.status == 'paused' or j.status == 'failed') and 'resume:' .. j.id or 'pause:' .. j.id
            if j.status ~= 'cancelled' then H.action_button(o, x + pw - 143, yy + 6, 116, j.status == 'completed' and 'Open folder' or (cmd:match('^resume') and 'Resume' or 'Pause'), cmd) end
            if j.status == 'completed' and MEDIA_EXTS[get_ext(j.name or '')] then H.action_button(o, x + pw - 143, yy + 40, 116, 'Play', 'play:' .. j.id)
            elseif j.status ~= 'completed' and j.status ~= 'cancelled' then H.action_button(o, x + pw - 143, yy + 40, 116, 'Cancel', 'cancel:' .. j.id) end
        end
        if #jobs > visible_rows then
            H.action_button(o, x + 24, y + panel_h - 48, 64, '<', 'prev')
            o[#o + 1] = H.txt(x + 100, y + panel_h - 40, 13, '&HAAAAAA&', string.format('%d / %d', (a.page or 0) + 1, math.ceil(#jobs / visible_rows)))
            H.action_button(o, x + 155, y + panel_h - 48, 64, '>', 'next')
        end
    else
        local files = a.files or {}
        local per_page = a.kind == 'copy' and 3 or (a.kind == 'downloads' and (H.download_visible_rows or 5) or 5)
        o[#o + 1] = H.txt(x + 24, y + 65, 13, '&HAAAAAA&', a.loading and 'Reading folder files...' or 'Select a direct file link')
        if not a.loading and #files == 0 then o[#o + 1] = H.txt(x + 24, y + 100, 15, '&HAAAAAA&', 'No video or subtitle files found in this folder') end
        for i = 1 + ((a.page or 0) * per_page), math.min(#files, per_page + ((a.page or 0) * per_page)) do
            local item, yy = files[i], y + 92 + ((i - 1) % per_page) * 49
            local checked = a.kind == 'download' and ((a.checked and a.checked[item.url] == false) and '[ ] ' or '[x] ') or ''
            o[#o + 1] = H.txt(x + 30, yy, 14, '&HFFFFFF&', checked .. ass_escape(truncate(item.title or item.url, 56)))
            local size = a.sizes and a.sizes[item.url]
            o[#o + 1] = H.txt(x + pw - 35, yy + 19, 11, '&HAAAAAA&',
                size and size >= 0 and string.format('%.1f MB', size / 1048576) or 'Size: unknown', false, nil, 9)
            H.action_hits[#H.action_hits + 1] = { x + 20, yy - 4, x + pw - 20, yy + 32, command = 'select:' .. i }
            o[#o + 1] = H.rrect(x + 24, yy + 34, x + pw - 24, yy + 35, 1, '&H383838&', '00')
        end
        if #files > per_page then
            local py = a.kind == 'copy' and 224 or 306
            H.action_button(o, x + 24, y + py, 64, '<', 'prev')
            o[#o + 1] = H.txt(x + 100, y + py + 9, 13, '&HAAAAAA&', string.format('%d / %d', (a.page or 0) + 1, math.ceil(#files / per_page)))
            H.action_button(o, x + 155, y + py, 64, '>', 'next')
        end
        local item = files[a.selected or 1]
        if item then
            if a.kind == 'download' then
                o[#o + 1] = H.txt(x + 24, y + 354, 13, '&HAAAAAA&', 'Destination: ' .. ass_escape(truncate(H.download_folder, 64)))
                H.action_button(o, x + 24, y + 396, 140, a.picking and 'Choosing...' or 'Change folder', 'folder')
                H.action_button(o, x + math.floor((pw - 110) / 2), y + 396, 110, 'Cancel', 'close')
                H.action_button(o, x + pw - 164, y + 396, 140, 'Download', 'confirm', '&H1414E5&')
            else
                local lines = H.link_lines(a.copied_text or H.direct_url(item.url), math.max(12, math.floor((pw - 64) / 8)))
                a.link_pages = math.max(1, math.ceil(#lines / 6))
                a.link_page = math.min(a.link_page or 1, a.link_pages)
                o[#o + 1] = H.rrect(x + 24, y + 274, x + pw - 24, y + 382, 5, '&H282828&', '00')
                for i = (a.link_page - 1) * 6 + 1, math.min(#lines, a.link_page * 6) do
                    o[#o + 1] = H.txt(x + 32, y + 282 + (i - (a.link_page - 1) * 6 - 1) * 16, 12, '&HFFFFFF&', '{\\fnConsolas}' .. ass_escape(lines[i]))
                end
                if a.link_pages > 1 then
                    H.action_button(o, x + pw - 230, y + 231, 64, 'URL <', 'url-prev')
                    H.action_button(o, x + pw - 94, y + 231, 64, 'URL >', 'url-next')
                    o[#o + 1] = H.txt(x + pw - 159, y + 242, 11, '&HFFFFFF&', a.link_page .. '/' .. a.link_pages)
                end
                if a.copied then o[#o + 1] = H.txt(x + 245, y + 242, 17, '&H80DE4A&', '✓ Copied!', true) end
                if a.copy_error then o[#o + 1] = H.txt(x + 24, y + 65, 12, '&H8888FF&', ass_escape(a.copy_error)) end
                H.action_button(o, x + 24, y + 396, 140, 'Copy all links', 'all')
                H.action_button(o, x + pw - 164, y + 396, 140, a.copying and 'Copying...' or (a.copied and 'Copied!' or 'Copy link'), 'confirm', '&H1414E5&')
            end
        end
    end
    H.action_ov.res_x, H.action_ov.res_y = sw, sh
    H.action_ov.data = table.concat(o, '\n')
    H.action_ov:update()
    H.nav_draw()
    if H.debug_opts and H.debug_opts.debug then
        local checked = 0
        for _, file in ipairs(a.files or {}) do if not a.checked or a.checked[file.url] ~= false then checked = checked + 1 end end
        local job_state = {}
        for _, job in ipairs(H.download_jobs()) do job_state[job.name] = job.status end
        pcall(mp.set_property_native, 'user-data/rmm/downloads', { kind = a.kind, files = #(a.files or {}), checked = checked,
            loading = a.loading == true, jobs = #H.download_jobs(), job_state = job_state, copied = a.copied == true, copying = a.copying == true,
            link_pages = a.link_pages or 0, link_page = a.link_page or 1 })
    end
    if a.kind == 'download' then
        for i = 1 + ((a.page or 0) * 5), math.min(#(a.files or {}), 5 + ((a.page or 0) * 5)) do H.action_probe(a.files[i]) end
    end
end
function H.action_open(kind, card, replace)
    H.clear_control_focus()
    if H.nav_page == kind then return end
    if kind == 'downloads' then
        if replace then H.nav_page = kind else H.nav_push(kind) end
        H.action = { kind = kind }
        H.action_draw()
        return
    end
    local target = H.video_target(card)
    local chosen = card and H.target(card)
    local folder = target and target.url:match('^(.*/)[^/]+$') or (chosen and chosen.isDir and chosen.url)
    if not folder then H.flash('No video folder is available') return end
    H.nav_push(kind)
    H.action = { kind = kind, files = target and { target } or {}, selected = 1, loading = true, sizes = {}, checked = {} }
    local modal = H.action
    local function retained()
        if H.action == modal then return true end
        for _, frame in ipairs(H.nav_stack) do
            if frame.action == modal then return true end
        end
        return false
    end
    local function redraw()
        if H.action == modal then H.action_draw() end
    end
    H.action_draw()
    if kind == 'copy' and target then modal.loading = false H.action_draw() return end
    if target then H.action_probe(target) end
    if target and target.isFile then modal.loading = false H.action_draw() return end
    H.download_request('files', { url = folder }, function(data)
        if not retained() then return end
        local files = data.files or {}
        table.sort(files, function(left, right)
            if left.isMedia ~= right.isMedia then return left.isMedia == true end
            return (left.title or ''):lower() < (right.title or ''):lower()
        end)
        if #files > 0 then
            modal.files = files
            for i, item in ipairs(files) do
                if target then modal.checked[item.url] = item.url == target.url end
                if target and item.url == target.url then modal.selected = i end
            end
            modal.page = math.floor((modal.selected - 1) / (kind == 'copy' and 3 or 5))
            if H.action == modal then H.action_probe(files[modal.selected]) end
        end
        modal.loading = false
        if data.error then H.flash('Could not list files: ' .. data.error)
        elseif #files == 0 and (data.folders or 0) > 0 then H.flash('Open a season or video folder to choose its files') end
        redraw()
        if kind == 'copy' and not target and #files == 1 and H.action == modal then H.copy_to_clipboard(H.direct_url(files[1].url)) end
    end)
end
function H.action_probe(item)
    local modal = H.action
    if not modal or not item or not item.url or modal.sizes[item.url] ~= nil then return end
    modal.sizes[item.url] = -1
    H.download_request('probe', { url = item.url }, function(data)
        modal.sizes[item.url] = tonumber(data.length) or -1
        if H.action == modal then H.action_draw() end
    end)
end
function H.copy_to_clipboard(value)
    local modal = H.action
    if not modal or modal.kind ~= 'copy' or modal.copying then return end
    if modal.copy_timer then modal.copy_timer:kill() end
    modal.copying, modal.copy_error, modal.copied = true, nil, false
    H.action_draw()
    H.browse_request('/clipboard', { text = value }, function(data)
        modal.copying = false
        if data.ok ~= true then modal.copy_error = data.error or 'Clipboard worker did not confirm the copy'
        else
            modal.copied, modal.copied_text, modal.link_page = true, data.text or value, 1
            H.download_toast('Copied')
            modal.copy_timer = mp.add_timeout(2, function()
                if H.action == modal and modal.copied then H.action_close() end
            end)
        end
        if H.action == modal then H.action_draw() end
    end)
end
function H.action_command(command)
    local a = H.action
    if not a then return end
    if command == 'close' then H.action_close() return end
    if command == 'launch-settings' then H.launch_settings() return end
    local player = command:match('^player:(%a+)$')
    if a.kind == 'open_with' and player then
        local target = H.target(a.card)
        if not target or not target.url then H.flash('No video URL is available') H.action_close() return end
        if player == 'mpv' then
            H.action_close()
            active=false H.cur=target sync_uosc() update_keybindings() render()
            mp.commandv('loadfile',target.url,'replace')
            return
        end
        local executable = player=='vlc' and env_dir('RMM_VLC_EXE') or player=='potplayer' and env_dir('RMM_POTPLAYER_EXE')
        if not executable then H.flash(player=='vlc' and 'VLC is not installed' or 'PotPlayer is not installed') H.action_close() return end
        local url=target.url
        H.action_close()
        mp.command_native_async({name='subprocess',playback_only=false,detach=true,args={executable,url}},function(ok,result)
            if not ok or not result or result.status~=0 then H.flash('Could not open '..player) end
        end)
        return
    end
    if command == 'switch-engine' then
    local modes={'auto','vlc','potplayer','mpv'}
        for i,mode in ipairs(modes) do if mode==H.external_player then H.external_player=modes[i%#modes+1] break end end
        H.write_json(BOOKMARK_DIR..'/playback-engine.json',{player=H.external_player})
        H.action_draw()
        return
    end
    local index = command:match('^select:(%d+)$')
    if index then
        if a.kind == 'copy' and a.copying then return end
        a.selected = tonumber(index)
        local chosen = a.files[a.selected]
        if not chosen then return end
        if a.kind == 'copy' then
            if a.copy_timer then a.copy_timer:kill() end
            a.copied, a.copied_text, a.link_page = false, nil, 1
        end
        if a.kind == 'download' then
            a.checked = a.checked or {}
            a.checked[chosen.url] = a.checked[chosen.url] == false
        end
        H.action_probe(chosen) H.action_draw() return
    end
    if command == 'prev' or command == 'next' then
        local total = a.kind == 'downloads' and #H.download_jobs() or #(a.files or {})
        local per_page = a.kind == 'copy' and 3 or (a.kind == 'downloads' and (H.download_visible_rows or 5) or 5)
        a.page = math.max(0, math.min(math.ceil(total / per_page) - 1, (a.page or 0) + (command == 'next' and 1 or -1)))
        H.action_draw()
        return
    end
    if command == 'url-prev' or command == 'url-next' then
        a.link_page = math.max(1, math.min(a.link_pages or 1, (a.link_page or 1) + (command == 'url-next' and 1 or -1)))
        H.action_draw() return
    end
    if a.kind == 'downloads' then
        local verb, id = command:match('^(%a+):(.+)$')
        if verb == 'open' or verb == 'play' then
            local jobs = H.download_jobs()
            for _, j in ipairs(jobs) do if j.id == id then
                if j.status == 'completed' and verb == 'play' and MEDIA_EXTS[get_ext(j.name or '')] then
                    if H.vlc_play({url=j.destination,title=j.name,isMedia=true}, nil, j.name) then return end
                    H.action_close() active = false H.cur = nil
                    sync_uosc() update_keybindings() render()
                    mp.commandv('loadfile', j.destination, 'replace')
                elseif j.status == 'completed' then H.send_download_command({ action = 'open', id = id }) end
                break
            end end
        elseif verb and id then H.send_download_command({ action = verb, id = id }) end
        H.action_draw()
        return
    end
    local item = a.files[a.selected or 1]
    if not item then return end
    if command == 'folder' then
        H.choose_download_folder()
    elseif command == 'all' and a.kind == 'copy' then
        local urls = {}
        for _, f in ipairs(a.files) do urls[#urls + 1] = H.direct_url(f.url) end
        H.copy_to_clipboard(table.concat(urls, '\r\n'))
    elseif command == 'confirm' and a.kind == 'copy' then H.copy_to_clipboard(H.direct_url(item.url))
    elseif command == 'confirm' and a.kind == 'download' then
        if a.loading then H.flash('Reading folder files; please wait') return end
        if a.submitting then return end
        local files = {}
        for _, file in ipairs(a.files) do if not a.checked or a.checked[file.url] ~= false then files[#files + 1] = file end end
        if #files == 0 then H.flash('Select at least one file') return end
        a.submitting = true
        local dir = H.download_folder
        local function queue_next(index)
            local file = files[index]
            if not file then return end
            H.send_download_command({ action = 'enqueue', url = file.url, name = file.title, folder = dir }, function(data)
                if not data.error then queue_next(index + 1) end
            end)
        end
        queue_next(1)
        if #files > 0 then
            H.action_open('downloads', nil, true)
            H.flash(string.format('Queuing %d download(s)', #files))
        end
    end
end
function H.copy_link(c)
    local previous = H.action
    H.action_open('copy', c)
    local target = H.video_target(c)
    if target and H.action and H.action ~= previous and H.action.kind == 'copy' then H.copy_to_clipboard(H.direct_url(target.url)) end
end
function H.download(c)
    local target = H.video_target(c)
    if target and target.isMedia and not target.isDir then
        H.send_download_command({ action='enqueue', url=target.url, name=target.title or H.card_title(c) or 'Video', folder=H.download_folder }, function(data)
            if not data.error then H.flash('Download started: '..(data.job and data.job.name or target.title or 'Video'), 3) end
        end)
        return
    end
    H.action_open('download', c)
end
function H.download_toast(message)
    if H.debug_opts and H.debug_opts.debug then pcall(mp.set_property, 'user-data/rmm/download-toast', message) end
    local w, h = get_osd_size()
    local tw = math.min(440, w - 30)
    local x, y = w - tw - 20, h - 80
    H.toast_ov.res_x, H.toast_ov.res_y = w, h
    H.toast_ov.data = H.rrect(x, y, x + tw, y + 54, 8, '&H252525&', '00') .. '\n' ..
        H.rrect(x, y, x + 4, y + 54, 2, H.THEME.red, '00') .. '\n' ..
        H.txt(x + 18, y + 17, 14, '&HFFFFFF&', ass_escape(truncate(message, 53)), true)
    H.toast_ov:update()
    if H.toast_timer then H.toast_timer:kill() end
    H.toast_timer = mp.add_timeout(message == 'Copied' and 2 or 6, function() H.toast_ov:remove() H.toast_timer = nil end)
end
H.download_seen = nil
function H.poll_downloads()
    if H.download_polling then return end
    H.download_polling = true
    H.download_request('list', nil, function(state)
    H.download_polling = false
    if type(state.jobs) ~= 'table' then return end
    H.download_state = state
    if not H.download_seen then
        H.download_seen = {}
        for _, j in ipairs(state.jobs) do H.download_seen[j.id] = j.status end
    else
        for _, j in ipairs(state.jobs) do
            local previous = H.download_seen[j.id]
            if previous and previous ~= j.status then
                if j.status == 'completed' then H.download_toast('Download finished: ' .. (j.name or 'video'))
                elseif j.status == 'failed' then H.download_toast('Download failed: ' .. (j.error or 'Unknown error')) end
            end
            H.download_seen[j.id] = j.status
        end
    end
    if H.action and H.action.kind == 'downloads' then H.action_draw() end
    end)
end
mp.add_periodic_timer(0.7, H.poll_downloads)
function H.cycle_q()
    local c = (H.popup and H.popup.card) or H.cur_card()
    if not c or c.kind ~= 'movie' then return end
    local qs = {}
    for _, q in ipairs({ '4K', '1080p', '720p' }) do if c.versions[q] then qs[#qs + 1] = q end end
    if #qs < 2 then return end
    local cur, k = H.pick_q(c), 1
    for j, q in ipairs(qs) do if q == cur then k = j end end
    H.qpick[c.key] = qs[k % #qs + 1]
    render()
end
function H.toggle_info()
    if H.popup then H.close_popup(true) return end
    local s = H.sel_hit()
    if s then H.open_popup(s, true) end
end
function H.start_search(ch)
    if H.nav_page ~= 'search' then
        H.nav_push('search')
        H.nav_clear_layers()
        view_mode = 'browse'
        items, selected, scroll_offset = {}, 1, 0
        search_query, caret_pos, select_all, searching = '', 0, false, false
        update_keybindings()
    end
    search_focused = true
    select_all = false
    status_msg = 'Search the index'
    if ch ~= '' then caret_pos = #ch schedule_search(ch)
    else caret_pos = #search_query render() end
end
function H.open_bm()
    open_bookmarks()
end
function H.feat_step(d)
    local n = #H.featured
    if n == 0 then return end
    H.feat_idx = ((H.feat_idx - 1 + d) % n) + 1
    H.row = 0
    render()
end
mp.add_periodic_timer(8, function()
    if active and H.row == 0 and view_mode == 'home' and #H.featured > 1 and not H.popup and not H.action
        and not (H.hover_draw and H.hover_draw:match('^0:')) then H.feat_step(1) end
end)
function H.page(r, d)
    local row, L = H.rows[r], H.L
    if not row or not L then return end
    local n = #row.cards
    local hs = math.max(0, math.min(math.max(0, n - L.ncols), (H.hscroll[r] or 0) + d * L.ncols))
    H.hscroll[r], H.cols[r], H.row = hs, hs + 1, r
    render()
end
function H.move(dr, dc)
    if view_mode == 'home' and H.lib_active then return H.lmove(dr, dc) end
    H.cancel_hover()
    local keep = H.popup and H.popup.pinned
    if H.popup then H.kill_popup() end
    if dr ~= 0 then
        H.row = math.max(H.first_row(), math.min(#H.rows, H.row + dr))
    elseif H.row == 0 then
        H.feat_step(dc)
    else
        local row = H.rows[H.row]
        if row then H.cols[H.row] = math.max(1, math.min(#row.cards, (H.cols[H.row] or 1) + dc)) end
    end
    render()
    if keep then local s = H.sel_hit() if s then H.open_popup(s, true) end end
end
H.debug_opts = { debug = false }
require('mp.options').read_options(H.debug_opts, 'rmm')
if H.debug_opts.debug then mp.msg.info('rmm debug enabled') end

function H.debug_hit(name)
    if H.debug_click_trace then H.debug_click_trace.hit = name end
end

function H.debug_mouse(handler, mx, my, source)
    local mode = active and view_mode or 'player'
    local scroll = view_mode == 'home' and (H.lib_active and H.lrow0 or H.vscroll) or scroll_offset
    local trace = { hit = 'none' }
    H.debug_click_trace = trace
    local ok, err = pcall(handler, mx, my)
    H.debug_click_trace = nil
    if not ok then mp.msg.error('action=' .. trace.hit .. ' err: ' .. tostring(err)) end
    if not H.debug_opts.debug then return end
    local w, h = mp.get_osd_size()
    local dims = mp.get_property_native('osd-dimensions') or {}
    local drawn_w, drawn_h = get_osd_size()
    mp.msg.info(string.format(
        'click x=%s y=%s osd=%sx%s window=%sx%s scroll=%s hit=%s view=%s osd-dimensions=%sx%s draw=%sx%s dpi=%s input-cursor=%s source=%s',
        tostring(mx), tostring(my), tostring(w), tostring(h),
        mp.get_property('osd-width', '?'), mp.get_property('osd-height', '?'), tostring(scroll), trace.hit, mode,
        tostring(dims.w), tostring(dims.h), tostring(drawn_w), tostring(drawn_h),
        mp.get_property('display-hidpi-scale', '?'), mp.get_property('input-cursor', '?'), source or 'mouse'))
    if ok and trace.hit ~= 'none' then mp.msg.info('action=' .. trace.hit .. ' ok') end
end

function H.bind_ui(register, key, name, handler, flags)
    return register(key, name, function(event)
        if H.debug_opts.debug then
            local kind = type(event) == 'table' and event.event or 'press'
            -- Do not log typed characters, clipboard contents, or search text.
            if key ~= 'ANY_UNICODE' or kind == 'down' or kind == 'repeat' or kind == 'press' then
                mp.msg.info('key=' .. key .. ' binding=' .. name .. ' event=' .. tostring(kind))
            end
        end
        local ok, err = pcall(handler, event)
        if not ok then mp.msg.error('action=' .. name .. ' err: ' .. tostring(err))
        elseif H.debug_opts.debug then mp.msg.info('action=' .. name .. ' ok') end
    end, flags)
end

function H.bind_mouse(handler, name)
    mp.add_forced_key_binding('MBTN_LEFT', name or 'df-mouse-left', function(event)
        if not event or (event.event ~= 'up' and event.event ~= 'press') or event.canceled then return end
        local mx, my = mp.get_mouse_pos()
        if not mx or not my then return end
        H.clear_control_focus()
        H.debug_mouse(handler, mx, my)
    end, { complex = true })
end

function H.act(h)
    local a = h.act
    H.debug_hit(a)
    if a == 'browse-hover' then return
    elseif a == 'browse-group' then H.browser_open(nil, h.group)
    elseif a == 'browse-open' then
        if h.index then selected = h.index end
        H.browser_open(h.url, nil, h.plain)
    elseif a == 'browse-sort' then H.browser.sort = h.sort H.browser.page = 1 H.browser.append = false H.browser.scroll = 0 H.browser_fetch()
    elseif a == 'browse-page' then H.browser.page = h.page H.browser.append = false H.browser_fetch()
    elseif a == 'browse-more' then
        local browser=H.browser
        if browser and not browser.loading and browser.page < (browser.data and browser.data.pages or 1) then
            browser.page=browser.page+1 browser.append=true H.browser_fetch()
        end
    elseif a == 'browse-filter' then H.browser.filtering = not H.browser.filtering H.clear_control_focus() render()
    elseif a == 'browse-filter-clear' then H.browser.filter = '' H.browser.page = 1 H.browser_fetch()
    elseif a == 'browse-play' then
        if h.index then selected = h.index end
        H.play(h.item)
    elseif a == 'browse-info' then
        selected = h.index
        H.open_popup({ h[1], h[2], h[3], h[4], r = -1, i = h.index }, true) render()
    elseif a == 'play' then H.activate(h.card)
    elseif a == 'details' then H.row = 0 render() local s = H.sel_hit() if s then H.open_popup(s, true) end
    elseif a == 'bookmark' then H.bookmark(h.card)
    elseif a == 'feat_prev' or a == 'feat_next' then H.feat_step(a == 'feat_next' and 1 or -1)
    elseif a == 'left' or a == 'right' then H.page(h.r, a == 'right' and 1 or -1)
    elseif a == 'search' then H.start_search('')
    elseif a == 'home' then H.go_home()
    elseif a == 'nav-back' or a == 'search-back' then H.nav_back()
    elseif a == 'movies' or a == 'tv' then H.nav_section(a)
    elseif a == 'downloads' then H.action_open('downloads')
    elseif a == 'download' then H.download(h.card)
    elseif a == 'copy' then H.copy_link(h.card)
    elseif a == 'bookmarks' then H.open_bm()
    elseif a == 'gateway' then if H.browser_disabled then load_folder(GATEWAY_URL) else H.browser_open() end
    elseif a == 'settings' then H.open_settings()
    elseif a == 'retry' then H.retry()
    elseif a == 'lnav' then
        if h.si then H.lside = h.si end
        H.lset_view(h.v)
    elseif a == 'lflt' then
        if view_mode ~= 'home' then H.nav_section('library') end
        if h.si then H.lside = h.si end
        H.ltoggle(h.f)
    elseif a == 'gsearch' then H.start_search('')
    elseif a == 'lsort' then H.lsort_cycle()
    elseif a == 'lfly' then H.lfly = not H.lfly if not H.lfly then H.lfocus = 'grid' end render()
    elseif a == 'pq' then
        if H.popup and H.popup.bi then
            local it = items[H.popup.bi]
            if it and it.pick and (it.pick .. 'p') ~= h.q then H.browse_cycle_q(H.popup.bi) end
        elseif H.popup then H.qpick[H.popup.card.key] = h.q render() end
    elseif a == 'pplay' then if H.popup then H.activate(H.popup.card) end
    elseif a == 'pbook' then if H.popup then H.bookmark(H.popup.card) end
    elseif a == 'pdownload' then if H.popup then H.download(H.popup.card) end
    elseif a == 'pcopy' then if H.popup then H.copy_link(H.popup.card) end
    elseif a == 'pclose' then H.close_popup(true) end
end
function H.click_card(h)
    H.debug_hit('card')
    local key = h.r .. ':' .. h.i
    if H.popup and H.popup.key == key then
        if H.popup.pinned then return H.activate(H.popup.card) end
        H.cancel_hover()
        H.nav_push('detail')
        H.popup.pinned = true
        render()
        return
    end
    H.kill_popup()
    H.open_popup(h, true)
end

function H.click(x, y)
    if H.nav_click(x, y) then return end
    if H.action then
        for k = #H.action_hits, 1, -1 do
            local b = H.action_hits[k]
            if H.in_rect(x, y, b) then
                H.debug_hit('dialog-' .. b.command:match('^[^:]+'))
                H.action_command(b.command)
                return
            end
        end
        return
    end
    if H.popup and H.prect and H.in_rect(x, y, H.prect) then
        for k = #H.hits, 1, -1 do
            local h = H.hits[k]
            if h.pop and H.in_rect(x, y, h) then return H.act(h) end
        end
        return
    end
    -- Buttons are drawn over cards; a card must not steal their clicks.
    for k = #H.hits, 1, -1 do
        local b = H.hits[k]
        if not b.pop and not b.hover_card and H.in_rect(x, y, b) then
            if H.popup then H.kill_popup() render() end
            return H.act(b)
        end
    end
    local h = H.hit_card(x, y)
    if h then return H.click_card(h) end
    if H.popup then H.kill_popup() render() end
end
-- ===================== Library layout (default homepage) =====================
-- Slim header, fixed sidebar (BROWSE: Home / Movies / TV Series / Anime; FILTERS: quality, audio, type; LIBRARY:
-- search, Continue Watching, bookmarks, gateway, settings) and a large 2:3 poster grid. Titles come from
-- library.json (home_builder.mjs: every grouped movie and series of the local index, anime by category); until it
-- exists the homepage rows are used. Browsing, filtering and sorting never ask TMDB: posters are requested with the
-- "cache" context, except the first page (30 titles) of the unfiltered Home view, which are the homepage items.
-- Ctrl+O switches to the previous row homepage (DFX_CLASSIC_HOME=1 starts with it).
H.libmode = os.getenv('DFX_LIBRARY_GRID') == '1'
H.LIB_JSON = H.HOME_DIR .. '/library.json'
H.LRAD = 12
H.lview, H.lsort, H.lsel, H.lrow0, H.lfocus, H.lside, H.lsoff = 'home', 'recent', 1, 0, 'grid', 1, 0
H.lflt = {}
-- colours measured from the reference design (ASS &HBBGGRR&). mpv's window output lifts dark values slightly
-- (measured: shown = 0.968 * v + 7.7), so the values are pre-compensated: page shows as (21,19,28), sidebar as
-- (33,29,44), header as (23,21,34), dividers as (81,71,95), exactly as in the reference.
H.LC = { page = '&H141414&', head = '&H1B0E10&', line = '&H5A414C&', side = '&H26161A&', text = '&HFFFFFF&', text2 = '&HB3B3B3&',
    muted = '&HB3B3B3&', label = '&HB3B3B3&', acc = '&HFFA5C3&', logo = '&HFF97B4&', selbg = '&H422A34&', tile = '&H32232A&', box = '&HEDEDED&' }
H.LNAV = { { 'home', 'Home' }, { 'movies', 'Movies' }, { 'tv', 'TV Series' }, { 'anime', 'Anime' } }
H.LFLT = {
    { 'QUALITY', { { 'q4', '4K' }, { 'q1', '1080p' }, { 'q7', '720p' } } },
    { 'AUDIO', { { 'dual', 'Dual Audio' }, { 'bn', 'Bengali' }, { 'en', 'English' } } },
    { 'TYPE', { { 'tm', 'Movies' }, { 'ts', 'Series' } } },
}
H.LFKEYS = { 'q4', 'q1', 'q7', 'dual', 'bn', 'en', 'tm', 'ts' }
H.LLIB = { { 'search', 'Search', 'search' }, { 'continue', 'Continue Watching', 'lnav' }, { 'bookmarks', 'Bookmarks', 'lnav' },
    { 'gateway', 'Gateway', 'gateway' }, { 'settings', 'Settings', 'settings' } }
H.LTITLE = { home = 'Recently Added', movies = 'Movies', tv = 'TV Series', anime = 'Anime', continue = 'Continue Watching', bookmarks = 'My Bookmarks' }
H.LSORTS = { recent = { 'title', 'Recent' }, title = { 'year', 'A–Z' }, year = { 'recent', 'Year' } }
-- keyboard order of the sidebar entries (also the 'si' of their click areas)
H.LSIDE = {}
for _, v in ipairs(H.LNAV) do H.LSIDE[#H.LSIDE + 1] = { act = 'lnav', v = v[1], si = #H.LSIDE + 1 } end
for _, g in ipairs(H.LFLT) do for _, f in ipairs(g[2]) do H.LSIDE[#H.LSIDE + 1] = { act = 'lflt', f = f[1], si = #H.LSIDE + 1 } end end
for _, v in ipairs(H.LLIB) do H.LSIDE[#H.LSIDE + 1] = { act = v[3], v = v[1], si = #H.LSIDE + 1 } end
H.ICONS = {
    home = 'm 7 1 l 14 7 l 12 7 l 12 14 l 9 14 l 9 10 l 5 10 l 5 14 l 2 14 l 2 7 l 0 7',
    anime = 'm 7 0 l 9 5 l 14 7 l 9 9 l 7 14 l 5 9 l 0 7 l 5 5',
    continue = 'm 3 1 l 13 7 l 3 13',
    bookmarks = 'm 2 0 l 12 0 l 12 14 l 7 10 l 2 14',
    gateway = 'm 0 2 l 5 2 l 7 4 l 14 4 l 14 13 l 0 13',
    filters = 'm 0 1 l 14 1 l 9 7 l 9 13 l 5 11 l 5 7',
    check = 'm 2 7 l 4 5 l 6 8 l 11 2 l 13 4 l 6 12',
}

function H.lt(x, y, fs, col, s, bold, an, sp)
    fs, col = H.font_size(fs), H.ink(col)
    return H.f('{#an%d#pos(%d,%d)#fs%d#b%d#bord0#shad0#fsp%s#c%s}%s', an or 7, math.floor(x), math.floor(y), fs, bold and 1 or 0, sp or '0', col, s)
end
function H.shape(o, x, y, col, path)
    o[#o + 1] = H.f('{#an7#pos(%d,%d)#p1#bord0#shad0#1c%s#1a&H00&}%s{#p0}', math.floor(x), math.floor(y), col, path)
end
function H.licon(o, id, x, y, col, bg)
    if id == 'tv' then
        H.shape(o, x, y, col, 'm 0 1 l 14 1 l 14 11 l 0 11')
        H.shape(o, x, y, bg, 'm 2 3 l 12 3 l 12 9 l 2 9')
        H.shape(o, x, y, col, 'm 4 13 l 10 13 l 10 14 l 4 14')
    elseif id == 'movies' then
        H.shape(o, x, y, col, 'm 0 5 l 14 5 l 14 14 l 0 14')
        H.shape(o, x, y, col, 'm 0 1 l 12 0 l 13 3 l 1 4')
    elseif id == 'search' then
        o[#o + 1] = H.rrect(x, y, x + 10, y + 10, 5, col, '00')
        o[#o + 1] = H.rrect(x + 2, y + 2, x + 8, y + 8, 3, bg, '00')
        H.shape(o, x, y, col, 'm 8 9 l 9 8 l 14 13 l 13 14')
    elseif id == 'settings' then
        o[#o + 1] = H.rrect(x + 1, y + 1, x + 13, y + 13, 6, col, '00')
        o[#o + 1] = H.rrect(x + 4, y + 4, x + 10, y + 10, 3, bg, '00')
    else
        H.shape(o, x, y, col, H.ICONS[id] or H.ICONS.home)
    end
end
function H.fmt_n(n)
    local s, k = tostring(math.floor(n or 0)), 0
    repeat s, k = s:gsub('^(%d+)(%d%d%d)', '%1,%2') until k == 0
    return s
end
function H.udec(s) return (s:gsub('%%(%x%x)', function(x) return string.char(tonumber(x, 16)) end)) end

-- ---- data: library.json (or the homepage rows until it exists) ----
function H.lib_load()
    local now = mp.get_time()
    if H.lib_chk and now - H.lib_chk < 3 then return end
    H.lib_chk = now
    pcall(H.reload, false)
    local info = utils.file_info(H.LIB_JSON)
    if info and info.is_file and info.mtime ~= H.lib_mt then
        H.lib_mt = info.mtime
        local t0 = mp.get_time()
        local j = H.read_json(H.LIB_JSON)
        -- a library built for another gateway (changed in Settings) is ignored until the builder replaces it
        if type(j) == 'table' and type(j.items) == 'table' and (type(j.gatewayUrl) ~= 'string' or j.gatewayUrl == GATEWAY_URL) then
            H.LIB, H.lkey = j.items, nil
            mp.msg.info(string.format('library: %d titles loaded in %.2f s', #j.items, mp.get_time() - t0))
        end
    end
    if not H.LIB and H.lfb_mt ~= H.mtime then H.lfb, H.lfb_mt, H.lkey = H.lfallback(), H.mtime, nil end
end
function H.lib_has() H.lib_load() return H.LIB ~= nil end
-- homepage rows as library entries (only until library.json exists; no audio-language flags there)
function H.lfallback()
    local out, seen = {}, {}
    for _, r in ipairs((H.data and type(H.data.rows) == 'table') and H.data.rows or {}) do
        if type(r) == 'table' and r.id ~= 'dual' and type(r.items) == 'table' then
            for _, it in ipairs(r.items) do
                if type(it) == 'table' and it.key and not seen[it.key] then
                    seen[it.key] = true
                    local v = nil
                    if it.type == 'movie' then
                        v = {}
                        for q in pairs(type(it.versions) == 'table' and it.versions or {}) do v[q] = true end
                    end
                    out[#out + 1] = { t = (it.type == 'movie') and 'm' or (it.anime and 'a' or 's'), k = it.key, n = it.title or it.name or '',
                        y = tonumber(it.year) or 0, ti = tonumber(it.time) or 0, v = v, q = it.quality or '', d = it.dual and 1 or 0, l = '', hi = it }
                end
            end
        end
    end
    table.sort(out, function(a, b) if a.ti ~= b.ti then return a.ti > b.ti end return a.k < b.k end)
    return out
end
-- library entry -> homepage card (same card model as the rows: playback, quality pick, popup, bookmarks)
function H.lcard(e)
    if not e then return nil end
    if e.card ~= nil then return e.card or nil end
    local it = e.hi
    if not it then
        local yr = (tonumber(e.y) or 0) > 0 and e.y or nil
        if e.t == 'm' then
            local vs = {}
            for q, x in pairs(type(e.v) == 'table' and e.v or {}) do
                local u = type(x) == 'table' and x[1]
                local host, p = (type(u) == 'string' and u or ''):match('^https?://([^/]+)(/.*)$')
                if p then
                    local d = H.udec(p)
                    vs[q] = { url = u, title = d:match('([^/]+)$') or d, folder = d, server = host, dual = (x[2] == 1) or nil }
                end
            end
            it = { type = 'movie', key = e.k, title = e.n, year = yr, time = e.ti, versions = vs }
        else
            local host, p = (e.u or ''):match('^https?://([^/]+)(/.*)$')
            if not p then e.card = false return nil end
            local d = H.udec(p)
            it = { type = 'series', key = e.k, title = e.n, name = d:match('([^/]+)/?$') or e.n, year = yr, time = e.ti, url = e.u,
                folder = (d:gsub('[^/]+/?$', '')), server = host, quality = e.q, episodes = e.e, anime = (e.t == 'a') or nil, dual = (e.d == 1) or nil }
        end
    end
    local c = H.card(it)
    e.card = c or false
    return c
end
function H.lfkey()
    local s = {}
    for _, k in ipairs(H.LFKEYS) do if H.lflt[k] then s[#s + 1] = k end end
    return table.concat(s, ',')
end
function H.lnf() local n = 0 for _, k in ipairs(H.LFKEYS) do if H.lflt[k] then n = n + 1 end end return n end
-- view and filters: OR inside a filter group, AND across groups (and with the view)
function H.lmatch(e, F, view)
    local t = e.t
    if (view == 'movies' and t ~= 'm') or (view == 'tv' and t ~= 's') or (view == 'anime' and t ~= 'a') then return false end
    if F.q4 or F.q1 or F.q7 then
        local v = e.v or {}
        if not ((F.q4 and (v['4K'] or e.q == '4K')) or (F.q1 and (v['1080p'] or e.q == '1080p')) or (F.q7 and (v['720p'] or e.q == '720p'))) then return false end
    end
    if F.dual or F.bn or F.en then
        local l = e.l or ''
        if not ((F.dual and e.d == 1) or (F.bn and l:find('b', 1, true)) or (F.en and l:find('e', 1, true))) then return false end
    end
    if (F.tm or F.ts) and not ((F.tm and t == 'm') or (F.ts and t ~= 'm')) then return false end
    return true
end
function H.llist()
    local v = H.lview
    if v == 'continue' or v == 'bookmarks' then
        local out = {}
        if v == 'continue' then
            for _, w in ipairs(H.watch) do
                local it = { title = w.title, folder = w.folder, url = w.url, server = w.server, isMedia = true }
                out[#out + 1] = { card = { kind = 'resume', title = H.clean(w.title), pos = w.pos, dur = w.dur, item = it, poster = it } }
            end
        else
            for _, b in ipairs(bookmarks) do out[#out + 1] = { card = { kind = 'bookmark', title = H.clean(b.title), item = b, poster = b } } end
        end
        return out, false
    end
    local src = H.LIB or H.lfb or {}
    local key = table.concat({ v, H.lsort, H.lfkey(), tostring(H.lib_mt), tostring(H.lfb_mt), tostring(#src) }, '|')
    if key ~= H.lkey or not H.lcur then
        local out = {}
        for _, e in ipairs(src) do if H.lmatch(e, H.lflt, v) then out[#out + 1] = e end end
        local function nm(e) e.nl = e.nl or tostring(e.n or ''):lower() return e.nl end
        if H.lsort == 'title' then
            table.sort(out, function(a, b) local x, y = nm(a), nm(b) if x ~= y then return x < y end return a.k < b.k end)
        elseif H.lsort == 'year' then
            table.sort(out, function(a, b)
                local x, y = tonumber(a.y) or 0, tonumber(b.y) or 0
                if x ~= y then return x > y end
                x, y = nm(a), nm(b)
                if x ~= y then return x < y end
                return a.k < b.k
            end)
        end
        H.lkey, H.lcur = key, out
    end
    return H.lcur, H.LIB == nil
end

-- ---- layout ----
-- Fixed 220 px sidebar (an icon rail below 560 px width); posters 2:3 without captions, at least 170 px wide (grows
-- with the window height up to 240), as many columns as fit: two 184 x 276 posters at 614 px (x 229 and 419, y 94).
function H.llayout()
    local w, h = get_osd_size()
    local L = { w = w, h = h, hh = H.browser_disabled and 84 or 170, gap = 6, rg = 6, cap = 0 }
    L.pad, L.top = 10, L.hh + 8 -- details popup placement
    L.collapsed = w < 560
    L.sw = L.collapsed and 52 or 220
    L.cx1, L.cx2 = L.sw + 9, w - 11
    local cw = math.max(120, L.cx2 - L.cx1)
    local minw = math.max(170, math.min(240, math.floor(h * 0.21)))
    if cw < 2 * minw + L.gap then minw = math.max(110, math.floor((cw - L.gap) / 2)) end
    L.cols = math.max(1, math.floor((cw + L.gap) / (minw + L.gap)))
    local pw = math.floor((cw - L.gap * (L.cols - 1)) / L.cols)
    pw = math.min(400, pw - pw % 2)
    local ph = math.floor(pw * 3 / 2)
    ph = ph - ph % 2
    if ph > 600 then ph, pw = 600, 400 end
    L.pw, L.ph = pw, ph
    L.gx0 = L.cx1 + math.floor((cw - (L.cols * pw + (L.cols - 1) * L.gap)) / 2)
    L.gx1 = L.gx0 + L.cols * pw + (L.cols - 1) * L.gap
    L.gy0 = L.hh + 56
    L.ch = ph + L.cap
    L.frows = math.max(1, math.floor((h - L.gy0 + L.rg) / (L.ch + L.rg)))
    L.vrows = math.max(1, math.ceil((h - L.gy0) / (L.ch + L.rg)))
    return L
end

-- ---- drawing ----
function H.ltile(o, x, y, w, h, label, loading, kind)
    local cxm = x + math.floor(w / 2)
    o[#o + 1] = H.rrect(x, y, x + w, y + h, H.LRAD, '&H2A1E26&', '00')
    local fs = (w >= 150) and 15 or 13
    local cpl = math.max(6, math.floor((w - 20) / (fs * 0.56)))
    local tl = H.wrap(label or '', cpl, 3)
    local ly = y + math.floor(h * 0.45) - #tl * math.floor(fs * 0.6)
    for j, ln in ipairs(tl) do o[#o + 1] = H.lt(cxm, ly + (j - 1) * (fs + 4), fs, '&HE6E0E8&', ass_escape(truncate(ln, cpl + 1)), true, 8) end
    o[#o + 1] = H.lt(cxm, y + h - 26, 10, loading and H.LC.muted or H.LC.acc, loading and 'Loading…' or (kind or BRAND:upper()), true, 8, '1')
end
function H.lposter(o, used, ov, c, e, x, y, L, hidden, sel, hov)
    local C = H.LC
    local w, h, R = L.pw, L.ph, H.LRAD
    if sel then
        o[#o + 1] = H.rrect(x - 3, y - 3, x + w + 3, y + h + 3, R + 3, C.acc, '00')
        o[#o + 1] = H.rrect(x - 1, y - 1, x + w + 1, y + h + 1, R + 1, C.page, '00')
    elseif hov then
        o[#o + 1] = H.rrect(x - 2, y - 2, x + w + 2, y + h + 2, R + 2, '&H6A5262&', '00')
        o[#o + 1] = H.rrect(x - 1, y - 1, x + w + 1, y + h + 1, R + 1, C.page, '00')
    end
    local label = (c and c.title) or (e and e.n) or ''
    local meta = c and c.poster and poster_cache[c.poster.url]
    if c and c.poster then H.vis[#H.vis + 1] = c.poster H.raster_need(c.poster,w,h) end
    if not hidden and ov < 39 and meta and meta.bgraPath and meta.bgraPath ~= '' and tonumber(meta.w) and tonumber(meta.h) then
        ov = ov + 1
        used[ov] = true
        -- rounded, cover-cropped bitmap from the worker: its transparent corners show the page, no tile behind it
        if not meta.r then o[#o + 1] = H.rrect(x, y, x + w, y + h, R, C.tile, '00') end
        H.ov(ov, x, y, meta, meta.w, meta.h, w, h)
    elseif not hidden then
        H.ltile(o, x, y, w, h, label, c ~= nil and (not meta or meta.status == 'loading') and not H.offline_posters())
    else
        o[#o + 1] = H.rrect(x, y, x + w, y + h, R, C.tile, '00')
    end
    return ov
end
-- one-line description of a card (title  ·  year  ·  qualities/episodes  ·  DUAL) for the heading line
function H.linfo(c, maxch)
    if not c then return '' end
    local l, rgt = H.card_meta(c, c.poster and H.details[c.poster.url])
    local parts = {}
    for _, s in ipairs(l or {}) do parts[#parts + 1] = s end
    if rgt and rgt ~= '' then parts[#parts + 1] = rgt end
    local dual = H.card_dual(c)
    local meta = table.concat(parts, '  ·  ')
    local room = math.max(4, maxch - #meta - (dual and 9 or 0) - 5)
    local s = '{\\c' .. H.LC.text .. '}' .. ass_escape(truncate(c.title or '', room)) .. '{\\c' .. H.LC.muted .. '}'
    if meta ~= '' then s = s .. '  ·  ' .. ass_escape(meta) end
    if dual then s = s .. '  ·  {\\c' .. H.LC.acc .. '}DUAL' end
    return s
end
-- full sidebar (x 0..x2), row metrics measured from the reference design. The library entries (Search, Continue
-- Watching, Bookmarks, Gateway, Settings) are a list below the filters when the window is tall enough, otherwise a
-- compact icon strip at the sidebar's foot; below ~630 px the list scrolls with the keyboard focus.
function H.ldraw_side(o, L, x2, fly)
    local C = H.LC
    local top = L.hh
    o[#o + 1] = ass_rect(0, top, x2, L.h, C.side, '&H00&')
    if fly then o[#o + 1] = ass_rect(x2, top, x2 + 1, L.h, C.line, '&H00&') end
    local rows, si = {}, 0
    local function add(r) rows[#rows + 1] = r end
    add({ 'head', 'BROWSE', 35, nil, 19 })
    for _, v in ipairs(H.LNAV) do si = si + 1 add({ 'nav', v, 30, si }) end
    add({ 'div', nil, 26 })
    add({ 'head', 'FILTERS', 26, nil, 13 })
    for gi, g in ipairs(H.LFLT) do
        if gi > 1 then add({ 'div', nil, 24 }) end
        add({ 'label', g[1], gi == 1 and 26 or 24, nil, gi == 1 and 14 or 11 })
        for _, f in ipairs(g[2]) do si = si + 1 add({ 'flt', f, 25, si }) end
    end
    local base = 0
    for _, r in ipairs(rows) do base = base + r[3] end
    local spare = L.h - top - base
    local strip = spare >= 62 and spare < 210
    if not strip then
        add({ 'div', nil, 24 })
        add({ 'head', 'LIBRARY', 26, nil, 13 })
        for _, v in ipairs(H.LLIB) do si = si + 1 add({ 'lib', v, 28, si }) end
    end
    local total, fy1, fy2 = 0, nil, nil
    for _, r in ipairs(rows) do
        if r[4] and H.lfocus == 'side' and r[4] == H.lside then fy1, fy2 = total, total + r[3] end
        total = total + r[3]
    end
    local avail = L.h - top
    local off = strip and 0 or (H.lsoff or 0)
    if fy1 then
        if fy1 - off < 0 then off = fy1 - 6 end
        if fy2 - off > avail then off = fy2 - avail + 6 end
    end
    off = math.max(0, math.min(off, math.max(0, total + 10 - avail)))
    H.lsoff = off
    local y, x0 = top - off, 9
    for _, r in ipairs(rows) do
        local k, v, rh, idx = r[1], r[2], r[3], r[4]
        if y + rh > top and y < L.h then
            local focus = idx ~= nil and H.lfocus == 'side' and H.lside == idx
            if k == 'head' then
                o[#o + 1] = H.lt(x0, y + r[5], 13, C.text, v, true, 4)
            elseif k == 'label' then
                o[#o + 1] = H.lt(x0, y + r[5], 9, C.label, v, false, 4, '0.4')
            elseif k == 'div' then
                local dy = y + math.floor(rh / 2)
                o[#o + 1] = ass_rect(x0, dy, x2 - 10, dy + 1, C.line, '&H00&')
            elseif k == 'nav' or k == 'lib' then
                local on = ((H.side_cur or H.lview) == v[1])
                local y1, y2 = y + 2, y + rh - 2
                if focus then
                    o[#o + 1] = H.rrect(3, y1, x2 - 6, y2, 7, C.acc, '00')
                    o[#o + 1] = H.rrect(4, y1 + 1, x2 - 7, y2 - 1, 6, C.side, '00')
                end
                local cy = y + math.floor(rh / 2)
                H.licon(o, v[1], 9, cy - 7, C.acc, C.side)
                o[#o + 1] = H.lt(30, cy, 13, on and C.text or C.text2, ass_escape(v[2]), on, 4)
                local cnt = (v[1] == 'continue' and #H.watch) or (v[1] == 'bookmarks' and #bookmarks) or 0
                if cnt > 0 then o[#o + 1] = H.lt(x2 - 14, cy, 10, C.muted, tostring(cnt), false, 6) end
                if y1 >= top then H.hits[#H.hits + 1] = { 3, y1, x2 - 6, y2, act = (k == 'nav') and 'lnav' or v[3], v = v[1], si = idx } end
            elseif k == 'flt' then
                local on = H.lflt[v[1]] == true
                local y1, y2 = y, y + rh
                if focus then
                    o[#o + 1] = H.rrect(3, y1 + 1, x2 - 6, y2 - 1, 6, C.acc, '00')
                    o[#o + 1] = H.rrect(4, y1 + 2, x2 - 7, y2 - 2, 5, C.side, '00')
                end
                local cy = y1 + 12
                if on then
                    o[#o + 1] = H.rrect(8, cy - 4, 17, cy + 5, 2, C.acc, '00')
                else
                    o[#o + 1] = ass_rect(9, cy - 3, 16, cy + 4, C.box, '&H00&')
                    o[#o + 1] = ass_rect(10, cy - 2, 15, cy + 3, C.side, '&H00&')
                end
                o[#o + 1] = H.lt(20, cy, 12, on and C.acc or C.text, v[2], on, 4)
                if y1 >= top then H.hits[#H.hits + 1] = { 3, y1, x2 - 6, y2, act = 'lflt', f = v[1], si = idx } end
            end
        end
        y = y + rh
    end
    if strip then
        local sy = L.h - 44
        o[#o + 1] = ass_rect(9, sy - 9, x2 - 10, sy - 8, C.line, '&H00&')
        local bw = math.floor((x2 - 18) / #H.LLIB)
        for j, v in ipairs(H.LLIB) do
            si = si + 1
            local bx = 9 + (j - 1) * bw
            local focus = H.lfocus == 'side' and H.lside == si
            local on = (H.side_cur or H.lview) == v[1]
            local bg = on and C.selbg or C.side
            if focus then
                o[#o + 1] = H.rrect(bx + 2, sy, bx + bw - 2, sy + 34, 8, C.acc, '00')
                o[#o + 1] = H.rrect(bx + 3, sy + 1, bx + bw - 3, sy + 33, 7, bg, '00')
                o[#o + 1] = H.lt(math.floor(x2 / 2), sy - 20, 10, C.muted, v[2], false, 5)
            elseif on then
                o[#o + 1] = H.rrect(bx + 2, sy, bx + bw - 2, sy + 34, 8, bg, '00')
            end
            H.licon(o, v[1], bx + math.floor(bw / 2) - 7, sy + 10, C.acc, bg)
            H.hits[#H.hits + 1] = { bx + 2, sy, bx + bw - 2, sy + 34, act = v[3], v = v[1], si = si }
        end
    end
end
-- narrow windows: icon rail; the filter icon (or Left / Tab) opens the full sidebar over the grid
function H.ldraw_rail(o, L)
    local C = H.LC
    o[#o + 1] = ass_rect(0, L.hh, L.sw, L.h, C.side, '&H00&')
    local y = L.hh + 10
    local cx = math.floor(L.sw / 2) - 7
    local function btn(id, act, v, on)
        if on then o[#o + 1] = H.rrect(8, y, L.sw - 8, y + 34, 8, C.selbg, '00') end
        H.licon(o, id, cx, y + 10, C.acc, on and C.selbg or C.side)
        H.hits[#H.hits + 1] = { 8, y, L.sw - 8, y + 34, act = act, v = v }
        y = y + 38
    end
    local cur = H.side_cur or H.lview
    for _, v in ipairs(H.LNAV) do btn(v[1], 'lnav', v[1], cur == v[1]) end
    o[#o + 1] = ass_rect(14, y + 2, L.sw - 14, y + 3, C.line, '&H00&')
    y = y + 10
    btn('filters', 'lfly', nil, H.lfly or H.lnf() > 0)
    for _, v in ipairs(H.LLIB) do btn(v[1], v[3], v[1], cur == v[1]) end
end
-- slim header: logo, RMM FLIX, CINEMATIC LIBRARY (shared by the library and gateway browsing)
function H.render_lib()
    H.lib_active, H.net_panel, H.side_cur = true, false, nil
    H.lib_load()
    local L = H.llayout()
    H.L = L
    local C = H.LC
    local o, used, want_d = {}, {}, {}
    H.hits, H.phits, H.vis = {}, {}, {}
    H.pw, H.ph = L.pw, L.ph
    local list, partial = H.llist()
    H.lcur_list = list
    local n = #list
    H.lsel = (n == 0) and 1 or math.max(1, math.min(n, H.lsel))
    local srow = math.floor((H.lsel - 1) / L.cols)
    if srow < H.lrow0 then H.lrow0 = srow elseif srow > H.lrow0 + L.frows - 1 then H.lrow0 = srow - L.frows + 1 end
    H.lrow0 = math.max(0, math.min(H.lrow0, math.max(0, math.ceil(n / L.cols) - L.frows)))
    local pr = H.popup_rect(L)
    H.prect = pr
    local fly = L.collapsed and (H.lfly or H.lfocus == 'side')
    local fr = fly and { 0, L.hh, 220, L.h } or nil
    o[#o + 1] = ass_rect(0, 0, L.w, L.h, C.page, '&H00&')
    if not H.browser_disabled then H.category_bar(o, L.w) end
    -- content heading (reference: title centred at y 57, subtitle at 81, nothing else in the default Home view)
    local special = (H.lview == 'continue' or H.lview == 'bookmarks')
    local SUB = { continue = 'Pick up where you left off', bookmarks = 'Saved for later' }
    o[#o + 1] = H.lt(L.gx0 + 1, L.hh + 19, 14, C.text, H.LTITLE[H.lview] or 'Recently Added', true, 4)
    o[#o + 1] = H.lt(L.gx0 + 1, L.hh + 43, 10, C.muted, SUB[H.lview] or 'Browse your collection', false, 4)
    -- count and sort only once the view is narrowed or re-sorted (Ctrl+S or a click cycles the sort)
    if not special and (H.lview ~= 'home' or H.lnf() > 0 or H.lsort ~= 'recent') then
        local info = ((n == 1) and '1 title' or (H.fmt_n(n) .. ' titles')) .. '  ·  ' .. H.LSORTS[H.lsort][2]
        o[#o + 1] = H.lt(L.gx1, L.hh + 19, 10, C.muted, info, false, 6)
        H.hits[#H.hits + 1] = { L.gx1 - 150, L.hh + 8, L.gx1, L.hh + 30, act = 'lsort' }
    end
    -- the hovered (or keyboard-selected) title, since the posters carry no captions
    local hi = tonumber((H.hover_draw or ''):match('^%-2:(%d+)$')) or ((H.lkbd and H.lfocus == 'grid') and H.lsel or nil)
    local room = math.floor((L.gx1 - L.gx0 - 130) / 5.4)
    if hi and list[hi] and room >= 12 then
        o[#o + 1] = H.lt(L.gx1, L.hh + 43, 10, C.muted, H.linfo(H.lcard(list[hi]), room), false, 6)
    elseif partial and not special and n > 0 then
        o[#o + 1] = H.lt(L.gx1, L.hh + 43, 10, C.label, 'Full library loading…', false, 6)
    end
    if n == 0 then
        local msg, sub
        if H.lview == 'continue' then msg, sub = 'Nothing to continue yet', 'Titles you start watching appear here.'
        elseif H.lview == 'bookmarks' then msg, sub = 'No bookmarks yet', 'Press B on a title to bookmark it.'
        elseif not H.LIB and not H.data then msg, sub = 'Preparing your library', 'Reading your media servers. This page fills in automatically.'
        else msg, sub = 'No titles match these filters', 'Clear a filter in the sidebar to see more.' end
        local cxm = math.floor((L.gx0 + L.gx1) / 2)
        o[#o + 1] = H.lt(cxm, L.gy0 + 60, 16, C.text, msg, true, 8)
        o[#o + 1] = H.lt(cxm, L.gy0 + 88, 12, C.muted, sub, false, 8)
    end
    -- poster grid (row-snapped scrolling, the last row may be cut by the window edge)
    local ov, maxi = 0, 0
    local first = H.lrow0 * L.cols
    for r = 0, L.vrows - 1 do
        local y = L.gy0 + r * (L.ch + L.rg)
        if y >= L.h then break end
        for k = 1, L.cols do
            local i = first + r * L.cols + k
            if i > n then break end
            local e = list[i]
            local c = H.lcard(e)
            local x = L.gx0 + (k - 1) * (L.pw + L.gap)
            maxi = i
            local rect = { x, y, x + L.pw, y + L.ph }
            local hidden = H.overlap(rect, pr) or H.overlap(rect, fr)
            ov = H.lposter(o, used, ov, c, e, x, y, L, hidden, i == H.lsel and H.lfocus == 'grid' and H.lkbd == true, H.hover_draw == ('-2:' .. i))
            if not H.overlap({ x, y, x + L.pw, y + L.ch }, fr) then H.phits[#H.phits + 1] = { x, y, x + L.pw, y + L.ch, r = -2, i = i } end
        end
    end
    H.lctx = (H.lview == 'home' and H.lnf() == 0 and H.lsort == 'recent' and maxi <= 30) and 'home' or 'cache'
    -- sidebar (or rail + flyout), then the header on top
    if L.collapsed then H.ldraw_rail(o, L) else H.ldraw_side(o, L, L.sw, false) end
    if fly then H.ldraw_side(o, L, 220, true) end
    if H.popup and pr then H.draw_popup(L, pr, o, used, want_d) end
    H.finish(o, used, want_d)
    -- state for the GUI tests (user-data/orbit/lib)
    local fl, vis = {}, {}
    for _, k in ipairs(H.LFKEYS) do if H.lflt[k] then fl[#fl + 1] = k end end
    for i = first + 1, math.min(maxi, first + 12) do
        local e = list[i]
        vis[#vis + 1] = (e and (e.k or (e.card and e.card.poster and e.card.poster.url))) or ''
    end
    local novl = 0
    for _ in pairs(used) do novl = novl + 1 end
    pcall(mp.set_property_native, 'user-data/orbit/lib', { view = H.lview, sort = H.lsort, filters = table.concat(fl, ','), count = n,
        cols = L.cols, pw = L.pw, ph = L.ph, sidebar = L.sw, collapsed = L.collapsed, fly = fly == true, focus = H.lfocus, side = H.lside,
        sel = H.lsel, row0 = H.lrow0, ctx = H.lctx, partial = H.LIB == nil, titles = H.LIB and #H.LIB or 0, visible = vis,
        overlays = novl, popup = H.popup ~= nil, w = L.w, h = L.h })
end

-- ---- interaction ----
function H.lset_view(v)
    if v == 'home' then return H.go_home() end
    if v == 'bookmarks' then return H.open_bm() end
    H.nav_section(v)
end

-- ===================== Gateway browsing in the library style =====================
-- The real server folders (h5ai) keep their own model (items, selected, scroll_offset, history, search); only the
-- drawing changes: the library header and sidebar, a breadcrumb heading (or the search field) and the same rounded
-- 2:3 poster grid, with a two-line caption because folders and files need their names. Ctrl+G (list view) and the
-- classic homepage (Ctrl+O) keep the previous browse screen.
function H.gw_on() return H.libmode == true and active == true and view_mode == 'browse' and grid_mode == true end
GW.on = H.gw_on
function H.gwlayout()
    local L = H.llayout()
    L.cap, L.rg = 40, 10
    L.ch = L.ph + L.cap
    L.frows = math.max(1, math.floor((L.h - L.gy0 + L.rg) / (L.ch + L.rg)))
    L.vrows = math.max(1, math.ceil((L.h - L.gy0) / (L.ch + L.rg)))
    return L
end
GW.layout = function()
    if not H.gw_on() then return nil end
    local L = H.gwlayout()
    return { pad = L.pad, start_y = L.gy0, gap_x = L.gap, gap_y = L.rg, poster_w = L.pw, poster_h = L.ph, card_w = L.pw,
        card_h = L.ch, cols = L.cols, rows = L.frows, max_cards = math.min(39, L.cols * L.vrows), grid_x0 = L.gx0, lib = L }
end
function H.gwcard(o, used, ov, it, i, x, y, L, pr)
    local C, w, h, R = H.LC, L.pw, L.ph, H.LRAD
    if i == selected and not search_focused then
        o[#o + 1] = H.rrect(x - 3, y - 3, x + w + 3, y + h + 3, R + 3, C.acc, '00')
        o[#o + 1] = H.rrect(x - 1, y - 1, x + w + 1, y + h + 1, R + 1, C.page, '00')
    elseif H.hover_draw == ('-1:' .. i) then
        o[#o + 1] = H.rrect(x - 2, y - 2, x + w + 2, y + h + 2, R + 2, '&H6A5262&', '00')
        o[#o + 1] = H.rrect(x - 1, y - 1, x + w + 1, y + h + 1, R + 1, C.page, '00')
    end
    local meta = poster_cache[it.url]
    local label = get_card_display_title(it, meta)
    local hidden = H.overlap({ x, y, x + w, y + h }, pr)
    local kind = it.isDir and 'FOLDER' or (it.isMedia and 'VIDEO' or (it.isSub and 'SUBTITLE' or 'IMAGE'))
    if not hidden and ov < 39 and meta and meta.bgraPath and meta.bgraPath ~= '' and tonumber(meta.w) and tonumber(meta.h) then
        ov = ov + 1
        used[ov] = true
        if not meta.r then o[#o + 1] = H.rrect(x, y, x + w, y + h, R, C.tile, '00') end
        H.ov(ov, x, y, meta, meta.w, meta.h, w, h)
    elseif not hidden then
        H.ltile(o, x, y, w, h, label, (not meta or meta.status == 'loading') and not H.offline_posters(), kind)
    else
        o[#o + 1] = H.rrect(x, y, x + w, y + h, R, C.tile, '00')
    end
    local cpl = math.max(6, math.floor((w - 4) / (12 * 0.55)))
    o[#o + 1] = H.lt(x + 2, y + h + 6, 12, (i == selected) and C.text or C.text2, ass_escape(truncate(label, cpl)), true)
    local parts = { kind:sub(1, 1) .. kind:sub(2):lower() }
    local q = it.qlabel or it.quality
    if q and q ~= '' then parts[#parts + 1] = q end
    if meta and tonumber(meta.year) then parts[#parts + 1] = tostring(meta.year) end
    if search_query ~= '' and it.server and it.server ~= '' then parts[#parts + 1] = short_server(it.server) end
    local dual = H.item_dual(it)
    local ms = ass_escape(truncate(table.concat(parts, '  ·  '), math.max(4, math.floor((w - 4) / (10 * 0.55)) - (dual and 9 or 0))))
    if dual then ms = ms .. '  ·  {\\c' .. C.acc .. '}DUAL' end
    if is_bookmarked(it) then ms = '{\\c' .. C.acc .. '}★  {\\c' .. C.muted .. '}' .. ms end
    o[#o + 1] = H.lt(x + 2, y + h + 23, 10, C.muted, ms)
    return ov
end
function H.render_gw()
    H.lib_active, H.net_panel = false, false
    local G = get_grid_layout()
    local L = G.lib
    H.L = L
    local C = H.LC
    local o, used, want_d = {}, {}, {}
    H.hits, H.phits, H.vis = {}, {}, {}
    clamp_grid_scroll(G)
    -- hover/details popup of the selected card, as in the classic browse grid
    local pp = H.popup
    if pp and (not pp.bi or pp.bi ~= selected or not items[pp.bi] or pp.scroll ~= scroll_offset) then
        H.kill_popup()
        H.nav_draw()
    end
    local pr = H.popup and H.popup_rect(L) or nil
    H.prect = pr
    local fly = L.collapsed and H.lfly
    local fr = fly and { 0, L.hh, 220, L.h } or nil
    o[#o + 1] = ass_rect(0, 0, L.w, L.h, C.page, '&H00&')
    -- The shared top bar owns Back and the breadcrumb; this heading owns the search field or folder title.
    local right = searching and 'Searching…' or (status_msg or '')
    if search_focused or search_query ~= '' then
        local x1, x2, y1, y2 = L.gx0, L.gx1, L.hh + 7, L.hh + 33
        o[#o + 1] = H.rrect(x1, y1, x2, y2, 8, search_focused and C.acc or C.line, '00')
        o[#o + 1] = H.rrect(x1 + 1, y1 + 1, x2 - 1, y2 - 1, 7, C.side, '00')
        H.licon(o, 'search', x1 + 10, y1 + 6, C.acc, C.side)
        local caret = (search_focused and caret_visible) and ('{\\c' .. C.acc .. '}|{\\c' .. C.text .. '}') or ''
        local txt
        if search_query == '' then txt = caret .. '{\\c' .. C.muted .. '}Search all servers (' .. H.fmt_n(#raw_lines) .. ' entries)…'
        else txt = ass_escape(search_query:sub(1, caret_pos)) .. caret .. ass_escape(search_query:sub(caret_pos + 1)) end
        o[#o + 1] = H.lt(x1 + 32, y1 + 13, 13, C.text, txt, false, 4)
        H.hits[#H.hits + 1] = { x1, y1, x2, y2, act = 'gsearch' }
        o[#o + 1] = H.lt(L.gx0 + 1, L.hh + 46, 10, C.muted, search_query ~= '' and 'Search results' or 'Type to search', false, 4)
    else
        local title = H.nav_label('folder', current_url)
        local tch = math.max(6, math.floor((L.gx1 - L.gx0 - 130) / 7.6))
        o[#o + 1] = H.lt(L.gx0 + 1, L.hh + 19, 14, C.text, ass_escape(truncate(title, tch)), true, 4)
    end
    o[#o + 1] = H.lt(L.gx1, (search_focused or search_query ~= '') and (L.hh + 46) or (L.hh + 19), 10, C.muted, ass_escape(right), false, 6)
    if #items == 0 then
        local cxm = math.floor((L.gx0 + L.gx1) / 2)
        local msg = searching and 'Searching…' or ((search_query ~= '') and 'No matches' or 'This folder is empty')
        o[#o + 1] = H.lt(cxm, L.gy0 + 60, 15, C.text, msg, true, 8)
    end
    -- poster grid (same geometry as get_grid_layout, so keyboard, wheel and clicks line up)
    local ov = 0
    local end_i = math.min(#items, scroll_offset + G.max_cards)
    for i = scroll_offset + 1, end_i do
        local slot = i - scroll_offset - 1
        local x = G.grid_x0 + (slot % G.cols) * (G.card_w + G.gap_x)
        local y = G.start_y + math.floor(slot / G.cols) * (G.card_h + G.gap_y)
        if y >= L.h then break end
        local rect = { x, y, x + L.pw, y + L.ph }
        if H.overlap(rect, fr) then
            o[#o + 1] = H.rrect(x, y, x + L.pw, y + L.ph, H.LRAD, C.tile, '00')
        else
            ov = H.gwcard(o, used, ov, items[i], i, x, y, L, pr)
            H.phits[#H.phits + 1] = { x, y, x + G.card_w, y + G.card_h, r = -1, i = i }
        end
    end
    -- sidebar (Gateway or Search highlighted), header on top
    H.side_cur = (search_focused or search_query ~= '') and 'search' or 'gateway'
    if L.collapsed then H.ldraw_rail(o, L) else H.ldraw_side(o, L, L.sw, false) end
    if fly then H.ldraw_side(o, L, 220, true) end
    H.side_cur = nil
    if H.popup and pr then H.draw_popup(L, pr, o, used, want_d) end
    H.finish(o, used, want_d)
    pcall(mp.set_property_native, 'user-data/orbit/gw', { url = current_url, count = #items, sel = selected, scroll = scroll_offset,
        dir = (items[selected] and items[selected].isDir) and true or false,
        cols = G.cols, rows = G.rows, pw = L.pw, ph = L.ph, sidebar = L.sw, overlays = ov, search = search_query, w = L.w, h = L.h })
end
-- mouse in gateway browsing: sidebar, heading and flyout first, then the cards (the shared grid geometry)
function H.gw_click(mx, my)
    for k = #H.hits, 1, -1 do
        local b = H.hits[k]
        if not b.pop and H.in_rect(mx, my, b) then H.act(b) return end
    end
    local L = H.L
    if not L or my < L.gy0 - 4 or mx < L.sw or (L.collapsed and H.lfly and mx < 220) then return end
    for _, c in ipairs(H.phits) do
        if c.r == -1 and H.in_rect(mx, my, c) and items[c.i] then
            H.debug_hit('gateway-card')
            search_focused = false
            selected = c.i
            render()
            activate_item(items[c.i])
            return
        end
    end
end
function H.ltoggle(f)
    H.kill_popup()
    H.lflt[f] = (not H.lflt[f]) or nil
    H.lsel, H.lrow0 = 1, 0
    render()
end
function H.lsort_cycle()
    H.kill_popup()
    H.lsort = H.LSORTS[H.lsort][1]
    H.lsel, H.lrow0 = 1, 0
    render()
end
function H.lback()
    if H.lfocus == 'side' or H.lfly then H.lfocus, H.lfly = 'grid', false render()
    elseif H.lview ~= 'home' then H.lset_view('home')
    else H.lsel, H.lrow0 = 1, 0 render() end
end
function H.lmove(dr, dc)
    H.cancel_hover()
    H.lkbd = true -- the selection ring appears once the keyboard is used
    local L = H.L or H.llayout()
    if H.lfocus == 'side' then
        if dc > 0 then H.lfocus, H.lfly = 'grid', false
        elseif dc == 0 then H.lside = math.max(1, math.min(#H.LSIDE, H.lside + dr)) end
        render()
        return
    end
    local keep = H.popup and H.popup.pinned
    if H.popup then H.kill_popup() end
    local n = #(H.lcur_list or {})
    local cols = L.cols or 1
    if dc < 0 and (n == 0 or (H.lsel - 1) % cols == 0) then
        H.lfocus = 'side'
        for i, s in ipairs(H.LSIDE) do if s.act == 'lnav' and s.v == H.lview then H.lside = i end end
        render()
        return
    end
    if n == 0 then render() return end
    local s = H.lsel + dc + dr * cols
    if dc > 0 and H.lsel % cols == 0 then s = H.lsel end -- right edge: no wrap
    if s > n then s = (dr > 0 and math.floor((H.lsel - 1) / cols) < math.floor((n - 1) / cols)) and n or H.lsel end
    if s < 1 then s = H.lsel end
    H.lsel = math.max(1, math.min(n, s))
    render()
    if keep then local h = H.sel_hit() if h then H.open_popup(h, true) end end
end
-- library.json replaced by the builder: reload it on the next render
mp.add_periodic_timer(5, function()
    if not (active and view_mode == 'home' and H.lib_active) then return end
    local info = utils.file_info(H.LIB_JSON)
    if info and info.mtime ~= H.lib_mt then H.lib_chk = nil render() end
end)

function H.bind()
    for _, n in ipairs({ 'df-play-back', 'df-play-esc', 'df-play-enter', 'df-ctrla', 'df-ctrlv', 'df-grid-toggle', 'df-tab', 'df-del', 'df-kp-del',
        'df-play-left', 'df-play-right', 'df-play-sleft', 'df-play-sright', 'df-play-up', 'df-play-down', 'df-play-downloads' }) do
        mp.remove_key_binding(n)
    end
    local function B(k, n, f, rep) H.bind_ui(mp.add_forced_key_binding, k, n, f, rep and { repeatable = true } or nil) end
    H.bind_mouse(H.click)
    B('UP', 'df-up', function() if not H.control_key('up') then H.move(-1, 0) end end, true)
    B('DOWN', 'df-down', function() if not H.control_key('down') then H.move(1, 0) end end, true)
    B('LEFT', 'df-left', function() if not H.control_key('left') then H.move(0, -1) end end, true)
    B('RIGHT', 'df-right', function() if not H.control_key('right') then H.move(0, 1) end end, true)
    B('WHEEL_UP', 'df-wheel-up', function()
        if H.action then return end
        if H.browser_active() then H.browser_scroll(-1) else H.move(-1, 0) end
    end)
    B('WHEEL_DOWN', 'df-wheel-down', function()
        if H.action then return end
        if H.browser_active() then H.browser_scroll(1) else H.move(1, 0) end
    end)
    B('ENTER', 'df-enter', function()
        if H.control_key('enter') then return end
        if H.net_panel then return H.retry() end
        if H.lib_active and H.lfocus == 'side' then
            local s = H.LSIDE[H.lside]
            if s then H.act(s) end
            return
        end
        H.activate((H.popup and H.popup.card) or H.cur_card())
    end)
    H.bind_back_keys()
    B('/', 'df-search', function() H.start_search('') end)
    B('CTRL+h', 'df-home', H.go_home)
    -- library layout: Tab = sidebar <-> grid, Ctrl+S = sort, Ctrl+O = classic row homepage <-> library
    B('TAB', 'df-tab', function() H.control_key('tab') end)
    B('Shift+TAB', 'df-prev-tab', function() H.control_key('shift-tab') end)
    B('CTRL+s', 'df-lsort', function() if H.lib_active then H.lsort_cycle() end end)
    B('CTRL+o', 'df-lclassic', function() H.kill_popup() H.libmode = not H.libmode clear_poster_overlays() render() end)
    B('CTRL+b', 'df-bookmark-ctrl', function() H.bookmark((H.popup and H.popup.card) or H.cur_card()) end)
    B('CTRL+m', 'df-bookmarks-view', H.open_bm)
    B('CTRL+r', 'df-refresh-posters', function() request_visible_posters(true) end)
    -- Ctrl+G = open the gateway (the original server folders, library style); in browsing Ctrl+G switches grid/list
    B('CTRL+g', 'df-grid-toggle', function() load_folder(GATEWAY_URL) end)
    H.bind_ui(mp.add_forced_key_binding, 'ANY_UNICODE', 'df-type', function(t)
        if not t or (t.event ~= 'down' and t.event ~= 'repeat' and t.event ~= 'press') then return end
        local ch = t.key_text or ''
        if ch == '' or ch:byte(1) < 32 or ch == ' ' then return end
        local lc = ch:lower()
        if H.net_panel and (lc == 'r' or lc == 's') then
            if lc == 'r' then H.retry() else H.open_settings() end
        elseif H.action then return
        elseif ch == '/' then H.start_search('')
        elseif lc == 'i' then H.toggle_info()
        elseif lc == 'q' then H.cycle_q()
        elseif lc == 'b' then H.bookmark((H.popup and H.popup.card) or H.cur_card())
        elseif lc == 'd' then H.download((H.popup and H.popup.card) or H.cur_card())
        elseif lc == 'c' then H.copy_link((H.popup and H.popup.card) or H.cur_card())
        elseif lc == 'j' then H.action_open('downloads')
        elseif lc == 'g' then
            if mp.get_property('path') then active = false sync_uosc() update_keybindings() render() end
        else H.start_search(ch) end
    end, { repeatable = true, complex = true })
end

H.control_ov = mp.create_osd_overlay('ass-events')
H.control_ov.z = 100
function H.clear_control_focus()
    if not H.control_focus then return end
    H.control_focus = nil
    H.control_ov:remove()
end

function H.control_regions()
    local w, h = get_osd_size()
    local regions = {}
    local function add(x1, y1, x2, y2)
        x1, y1 = math.max(0, x1), math.max(0, y1)
        x2, y2 = math.min(w, x2), math.min(h, y2)
        if x1 < x2 and y1 < y2 then regions[#regions + 1] = { x1, y1, x2, y2 } end
    end
    local function add_hits(hits, accept)
        for _, hit in ipairs(hits or {}) do
            if not accept or accept(hit) then add(hit[1], hit[2], hit[3], hit[4]) end
        end
    end
    add_hits(H.nav_hits)
    if H.action then add_hits(H.action_hits)
    elseif H.popup and H.popup.pinned then add_hits(H.hits, function(hit) return hit.pop end)
    elseif H.browser_active() then add_hits(H.hits)
    elseif view_mode == 'home' or H.gw_on() then
        add_hits(H.hits, function(hit) return not hit.pop end)
        if not H.net_panel then
            for _, card in ipairs(H.phits or {}) do
                -- The upper portion is the poster, separate from the action strip.
                add(card[1], card[2], card[3], math.min(card[4], card[2] + 96))
            end
        end
    else
        local edge = w - 36
        if H.legacy_toolbar_visible(w) then
            for _, span in ipairs({ {630,586}, {578,488}, {480,396}, {388,252}, {244,98}, {90,0} }) do
                add(edge - span[1], 51, edge - span[2], 81)
            end
        end
        if view_mode == 'bookmarks' then
            if confirm_clear_all then
                add(edge - 252, 96, edge - 102, 128)
                add(edge - 94, 96, edge - 10, 128)
            else
                add(46, 96, 140, 128)
                add(edge - 224, 96, edge - 114, 128)
                add(edge - 106, 96, edge - 10, 128)
            end
        else
            add(36, 88, edge, 136)
        end
        if grid_mode then
            local layout = get_grid_layout(w, h)
            for i = scroll_offset + 1, math.min(#items, scroll_offset + layout.max_cards) do
                local slot = i - scroll_offset - 1
                local x = layout.grid_x0 + slot % layout.cols * (layout.card_w + layout.gap_x)
                local y = layout.start_y + math.floor(slot / layout.cols) * (layout.card_h + layout.gap_y)
                local right, icons = x + layout.card_w, y + layout.poster_h + 43
                add(x, y + 27, right, icons)
                add(right - 30, y, right, y + 26)
                local item = items[i]
                if item.isMedia or item.isSub or item.isDir then
                    add(right - 50, icons, right - 27, icons + 22)
                    add(right - 27, icons, right, icons + 22)
                end
            end
        else
            for i = scroll_offset + 1, math.min(#items, scroll_offset + get_max_rows(h)) do
                local y = 144 + (i - scroll_offset - 1) * 46
                add(36, y, edge - 90, y + 42)
                local item = items[i]
                if view_mode == 'bookmarks' then add(edge - 90, y, edge - 10, y + 42)
                elseif item.isMedia or item.isSub or item.isDir then
                    add(edge - 76, y, edge - 43, y + 42)
                    add(edge - 43, y, edge, y + 42)
                end
            end
        end
    end
    table.sort(regions, function(a, b) return a[2] == b[2] and a[1] < b[1] or a[2] < b[2] end)
    return regions, w, h
end

function H.control_key(key)
    local modal = H.action or (H.popup and H.popup.pinned)
    local tab = key == 'tab' or key == 'shift-tab'
    if not H.control_focus and not modal and not tab and not H.browser_active() then return false end
    local regions, w, h = H.control_regions()
    local n = #regions
    if n == 0 then H.clear_control_focus() return true end
    local old = H.control_focus
    local i = old and math.min(old, n) or (key == 'shift-tab' and n or 1)
    if key == 'enter' then
        local r = regions[i]
        local x, y = math.floor((r[1] + r[3]) / 2), math.floor((r[2] + r[4]) / 2)
        H.clear_control_focus()
        local dispatch = view_mode == 'home' and H.click or function(mx, my) H.browse_mouse(mx, my, true) end
        H.debug_mouse(dispatch, x, y, 'keyboard')
        return true
    end
    if old and tab then
        i = (i - 1 + (key == 'tab' and 1 or -1)) % n + 1
    elseif old then
        local current, best = regions[i], math.huge
        for j, r in ipairs(regions) do
            local dx = (r[1] + r[3] - current[1] - current[3]) / 2
            local dy = (r[2] + r[4] - current[2] - current[4]) / 2
            local primary, cross
            if key == 'left' or key == 'right' then primary, cross = (key == 'left' and -dx or dx), math.abs(dy)
            else primary, cross = (key == 'up' and -dy or dy), math.abs(dx) end
            local distance = primary + cross * 3
            if primary > 1 and distance < best then i, best = j, distance end
        end
    end
    H.control_focus = i
    local r = regions[i]
    H.control_ov.res_x, H.control_ov.res_y = w, h
    H.control_ov.data = table.concat({
        ass_rect(r[1], r[2], r[3], r[2] + 2, '&HFFFFFF&'),
        ass_rect(r[1], r[4] - 2, r[3], r[4], '&HFFFFFF&'),
        ass_rect(r[1], r[2], r[1] + 2, r[4], '&HFFFFFF&'),
        ass_rect(r[3] - 2, r[2], r[3], r[4], '&HFFFFFF&'),
    }, '\n')
    H.control_ov:update()
    return true
end

-- Shared by the mouse path and the diagnostic's direct handler checks.
function H.browse_control(name)
    H.debug_hit(name)
    if name == 'browse-settings' then H.open_settings()
    elseif name == 'browse-refresh' then
        if grid_mode then
            status_msg = "Refreshing posters..."
            render()
            request_visible_posters(true)
        end
    elseif name == 'browse-view' then
        grid_mode = not grid_mode
        if not grid_mode then clear_poster_overlays() end
        render()
    elseif name == 'browse-home' then H.go_home()
    elseif name == 'browse-my-list' then toggle_bookmarks_view()
    elseif name == 'browse-bookmark' then toggle_bookmark_selected()
    elseif name == 'my-list-back' then close_bookmarks()
    elseif name == 'browse-search-field' then H.start_search('')
    end
end

function H.browse_grid_action(name, i)
    H.debug_hit(name)
    search_focused = false
    selected = i
    if name == 'browse-card-download' then
        H.download({ kind = 'file', item = items[i] })
    elseif name == 'browse-card-copy' then
        H.copy_link({ kind = 'file', item = items[i] })
    elseif name == 'browse-card-bookmark' then
        if view_mode == 'bookmarks' then remove_bookmark_at(i)
        else toggle_bookmark_selected() end
    else
        render()
        activate_item(items[i])
    end
end

function H.back_input()
    H.clear_control_focus()
    if H.browser_active() and H.browser.filtering and not H.action and not H.popup then H.browser.filtering = false render()
    elseif confirm_clear_all then confirm_clear_all = false render()
    elseif H.nav_back() then return
    elseif H.popup then H.close_popup(true)
    elseif H.action then H.action_close()
    elseif mp.get_property_bool('fullscreen') then mp.set_property_bool('fullscreen', false)
    elseif H.lib_active and (H.lfocus == 'side' or H.lfly) then H.lfocus, H.lfly = 'grid', false render()
    elseif mp.get_property('path') then active = false sync_uosc() update_keybindings() render() end
end

function H.bind_back_keys()
    for _, binding in ipairs({ { 'BS', 'df-back' }, { 'ESC', 'df-esc' },
        { 'Alt+LEFT', 'df-alt-back' }, { 'MBTN_BACK', 'df-mouse-back' } }) do
        local key = binding[1]
        H.bind_ui(mp.add_forced_key_binding, key, binding[2], function()
            if key == 'BS' and H.browser_active() and H.browser.filtering and not H.action and not H.popup then
                local b = H.browser
                local at = #b.filter
                while at > 1 and b.filter:byte(at) >= 128 and b.filter:byte(at) <= 191 do at = at - 1 end
                b.filter = b.filter:sub(1, math.max(0, at - 1)) b.page = 1 H.browser_fetch()
            else H.back_input() end
        end)
    end
end

local function handle_mouse_click(mx, my, keyboard)
    local osd_w, osd_h = get_osd_size()
    if not mx or not my then return end
    if active and H.nav_click(mx, my) then return end
    if H.action then return H.click(mx, my) end
    if H.browser_active() then return H.click(mx, my) end
    if active and view_mode == "browse" and H.popup then
        if H.prect and H.in_rect(mx, my, H.prect) then
            for k = #H.hits, 1, -1 do
                local h = H.hits[k]
                if h.pop and H.in_rect(mx, my, h) then H.act(h) return end
            end
            return
        end
        H.kill_popup()
    end

    if not active then
        if H.in_rect(mx, my, TB_BACK) then
            H.debug_hit('playback-back')
            if H.pixel_test or not H.player_back then return_to_browse_from_playback() else H.player_back() end
        end
        return
    end
    if H.gw_on() then return H.gw_click(mx, my) end

    local pad = 36
    local home_x1, home_x2 = osd_w - pad - 90, osd_w - pad
    local bms_x1, bms_x2 = home_x1 - 154, home_x1 - 8
    local bm_x1, bm_x2 = bms_x1 - 144, bms_x1 - 8
    local view_x1, view_x2 = bm_x1 - 92, bm_x1 - 8
    local ref_x1, ref_x2 = view_x1 - 98, view_x1 - 8
    local set_x1, set_x2 = ref_x1 - 52, ref_x1 - 8

    if H.legacy_toolbar_visible(osd_w) and my >= 51 and my <= 81 then
        if mx >= set_x1 and mx <= set_x2 then return H.browse_control('browse-settings')
        elseif mx >= ref_x1 and mx <= ref_x2 then return H.browse_control('browse-refresh')
        elseif mx >= view_x1 and mx <= view_x2 then return H.browse_control('browse-view')
        elseif mx >= home_x1 and mx <= home_x2 then return H.browse_control('browse-home')
        elseif mx >= bms_x1 and mx <= bms_x2 then return H.browse_control('browse-my-list')
        elseif mx >= bm_x1 and mx <= bm_x2 then return H.browse_control('browse-bookmark') end
    end

    if view_mode == "bookmarks" then
        if my >= 88 and my <= 136 then
            if confirm_clear_all then
                if mx >= osd_w - pad - 252 and mx <= osd_w - pad - 102 and my >= 96 and my <= 128 then
                    H.debug_hit('my-list-clear-confirm')
                    clear_all_bookmarks()
                elseif mx >= osd_w - pad - 94 and mx <= osd_w - pad - 10 and my >= 96 and my <= 128 then
                    H.debug_hit('my-list-clear-cancel')
                    confirm_clear_all = false
                    render()
                end
                return
            end
            if mx >= pad + 10 and mx <= pad + 104 and my >= 96 and my <= 128 then
                return H.browse_control('my-list-back')
            elseif mx >= osd_w - pad - 224 and mx <= osd_w - pad - 114 and my >= 96 and my <= 128 then
                H.debug_hit('my-list-remove-selected')
                if items[selected] then remove_bookmark_at(selected) end
                return
            elseif mx >= osd_w - pad - 106 and mx <= osd_w - pad - 10 and my >= 96 and my <= 128 then
                H.debug_hit('my-list-clear')
                if #bookmarks > 0 then
                    confirm_clear_all = true
                    render()
                end
                return
            end
            return
        end
    elseif mx >= pad and mx <= osd_w - pad and my >= 88 and my <= 136 then
        return H.browse_control('browse-search-field')
    end

    if grid_mode then
        local layout = get_grid_layout(osd_w, osd_h)
        local end_i = math.min(#items, scroll_offset + layout.max_cards)
        for i = scroll_offset + 1, end_i do
            local slot = i - scroll_offset - 1
            local col = slot % layout.cols
            local row = math.floor(slot / layout.cols)
            local cx = layout.grid_x0 + col * (layout.card_w + layout.gap_x)
            local cy = layout.start_y + row * (layout.card_h + layout.gap_y)
            if mx >= cx and mx <= cx + layout.card_w and my >= cy and my <= cy + layout.card_h then
                local icon_y = cy + 23 + layout.poster_h + 20
                if (items[i].isMedia or items[i].isSub or items[i].isDir) and my >= icon_y and my <= icon_y + 22 then
                    if mx >= cx + layout.card_w - 50 and mx < cx + layout.card_w - 27 then
                        return H.browse_grid_action('browse-card-download', i)
                    end
                    if mx >= cx + layout.card_w - 27 then
                        return H.browse_grid_action('browse-card-copy', i)
                    end
                end
                if mx >= cx + layout.card_w - 30 and my <= cy + 26 then
                    return H.browse_grid_action('browse-card-bookmark', i)
                end
                return H.browse_grid_action('browse-card', i)
            end
        end
    else
        local start_y = 176
        local row_h = 46
        if mx >= pad and mx <= osd_w - pad and my >= start_y then
            local vis_idx = math.floor((my - start_y) / row_h) + 1
            local target = scroll_offset + vis_idx
            if target >= 1 and target <= #items then
                H.debug_hit('browse-row')
                if view_mode == 'browse' and (items[target].isMedia or items[target].isSub or items[target].isDir) then
                    if mx >= osd_w - pad - 76 and mx < osd_w - pad - 43 then
                        H.debug_hit('browse-row-download')
                        H.download({ kind = 'file', item = items[target] })
                        return
                    end
                    if mx >= osd_w - pad - 43 then
                        H.debug_hit('browse-row-copy')
                        H.copy_link({ kind = 'file', item = items[target] })
                        return
                    end
                end
                if view_mode == "bookmarks" and mx >= osd_w - pad - 90 and mx <= osd_w - pad - 10 then
                    H.debug_hit('my-list-row-remove')
                    remove_bookmark_at(target)
                    return
                end
                search_focused = false
                local now = mp.get_time()
                if keyboard or (target == last_click_row and (now - last_click_time) < 0.45) then
                    activate_item(items[target])
                else
                    selected = target
                    last_click_row = target
                    last_click_time = now
                    render()
                end
            end
        end
    end
end
H.browse_mouse = handle_mouse_click

-- Exercise the real render/dispatch paths without playing files, changing the
-- clipboard, writing user data, or contacting a gateway.
function H.run_selftest(mode, width, height)
    if not H.debug_opts.debug then return mp.msg.warn('rmm-selftest requires rmm-debug=yes') end
    if mode ~= 'handlers' and mode ~= 'clicks' and mode ~= 'keyboard' and mode ~= 'navigation' and mode ~= 'all' then
        return mp.msg.error('Usage: rmm-selftest [handlers|clicks|keyboard|navigation|all] [width height]')
    end
    local w, h = get_osd_size()
    w, h = tonumber(width) or w, tonumber(height) or h
    if w < 320 or h < 240 or w > 16384 or h > 16384 or w % 1 ~= 0 or h % 1 ~= 0 then
        return mp.msg.error('Invalid self-test viewport')
    end
    local saved = {}
    for k, v in pairs(H) do saved[k] = v end
    H.browser_disabled = true
    H.pixel_test = true
    local saved_size, saved_render = get_osd_size, render
    local saved_active, saved_view, saved_grid = active, view_mode, grid_mode
    local saved_items, saved_selected, saved_scroll = items, selected, scroll_offset
    local saved_bookmarks, saved_bookmark_map = bookmarks, bookmark_map
    local saved_focus, saved_all, saved_caret, saved_status, saved_query = search_focused, select_all, caret_pos, status_msg, search_query
    local saved_clear = confirm_clear_all
    local saved_refresh, saved_clear_art = request_visible_posters, clear_poster_overlays
    local saved_toggle, saved_bookmark, saved_back = toggle_bookmarks_view, toggle_bookmark_selected, close_bookmarks
    local saved_activate, saved_playback_back, saved_input = activate_item, return_to_browse_from_playback, input.get
    local saved_command, saved_async, saved_timeout = mp.commandv, mp.command_native_async, mp.add_timeout
    local saved_bindings, saved_url, saved_fetch = update_keybindings, current_url, fetch_url
    local saved_timer, saved_searching, saved_generation = search_timer, searching, avail_check_gen
    local passed, failed = 0, 0
    local ok, err = pcall(function()
        local effect, dispatched, enqueued
        local function record(name) effect = name end
        local function effect_is(name)
            return function() return effect == name, 'effect=' .. tostring(effect) .. ', expected=' .. name end
        end
        local function stub(name) return function() record(name) end end
        local function equal(actual, expected)
            return actual == expected, 'got=' .. tostring(actual) .. ', expected=' .. tostring(expected)
        end
        local movies, files, jobs = {}, {}, {}
        for i = 1, 30 do
            local title = 'Fixture film ' .. i
            local url = 'http://172.16.50.7/selftest/film-' .. i .. '.mp4'
            local item = { title = title, url = url, quality = '1080p', isMedia = true, folder = '/selftest/' }
            files[i] = item
            movies[i] = { type = 'movie', key = 'test-' .. i, title = title, year = 2026,
                versions = { ['1080p'] = item, ['720p'] = item } }
            jobs[i] = { id = tostring(i), name = title .. '.mp4', destination = title .. '.mp4',
                status = ({ 'downloading', 'paused', 'completed' })[(i - 1) % 3 + 1], size = 100, bytes = 40 }
        end
        get_osd_size = function() return w, h end
        render, clear_poster_overlays = function() end, function() end
        update_keybindings, search_timer = function() end, nil
        request_visible_posters = stub('refresh')
        bookmarks, bookmark_map = {}, {}
        toggle_bookmarks_view, toggle_bookmark_selected, close_bookmarks =
            stub('my-list'), stub('bookmark'), stub('back')
        activate_item = function(it) record('play:' .. it.url) end
        return_to_browse_from_playback = stub('playback-back')
        input.get = stub('folder-picker')
        H.choose_download_folder = stub('folder-picker')
        mp.commandv = function(cmd) if cmd == 'loadfile' then record('play-local') end end
        mp.command_native_async = function(args)
            if args.args and args.args[1] == 'explorer.exe' then record('open-folder') end
        end
        H.fade_to, H.finish, H.bd_request, H.action_probe, H.flash =
            function() end, function() end, function() end, function() end, function() end
        H.activate = function(card) record('play:' .. H.target(card).url) end
        H.bookmark, H.go_home, H.open_bm, H.open_settings =
            stub('my-list-toggle'), stub('home'), stub('my-list'), stub('settings')
        H.start_search = function() search_focused = true record('search') end
        H.action_open = function(kind) record('open:' .. kind) end
        H.copy_to_clipboard = function(value) record(value:find('\r\n', 1, true) and 'copy-all' or 'copy-one') end
        H.send_download_command = function(cmd, callback)
            if cmd.action == 'enqueue' then enqueued = cmd record('download-start') else record(cmd.action == 'open' and 'open-folder' or cmd.action) end
            if callback then callback({ ok = true }) end
            return true
        end
        H.read_json = function(path) if path == H.DOWNLOAD_STATE then return { jobs = jobs } end end
        H.action_ov = { update = function() end, remove = function() end }
        H.control_ov = { update = function() end, remove = function() end }
        H.nav_ov = { update = function() end, remove = function() end }
        H.debug_opts = { debug = false }
        H.debug_hit = function(name) dispatched = name end

        local function prepare(scene)
            active, view_mode, grid_mode = true, 'home', true
            items, selected, scroll_offset = files, 1, 0
            search_focused, select_all, caret_pos, confirm_clear_all = false, false, 0, false
            H.control_focus, H.nav_stack, H.nav_page, search_query, H.browser = nil, {}, 'home', '', nil
            H.libmode, H.net_err, H.popup, H.action, H.banner = false, nil, nil, nil, nil
            H.close_timer, H.fade_timer, H.hover_timer, H.hover_draw = nil, nil, nil, nil
            H.rows, H.featured, H.cols, H.hscroll, H.qpick, H.watch = {}, {}, {}, {}, {}, {}
            H.bd, H.bd_tries = {}, {}
            H.row, H.vscroll, H.feat_idx = 0, 0, 1
            H.data = { rows = {
                { id = 'uploaded', title = 'Trending', items = movies },
                { id = 'recent_movies', title = 'Movies', items = movies },
                { id = 'tv', title = 'TV Series', items = movies },
            } }
            if scene == 'search' or scene == 'my-list' or scene == 'playback' then
                active = scene ~= 'playback'
                if scene == 'search' then H.nav_push('search') end
                if scene == 'my-list' then H.nav_push('bookmarks') end
                view_mode = scene == 'search' and 'browse' or 'bookmarks'
                if scene == 'search' then search_query = 'fixture' end
                H.nav_draw()
                if not active then H.nav_hits = {} end
                return
            end
            if scene == 'row' or scene == 'row-left' or scene == 'row-hover' then
                -- Draw at the scrolled row, independent of the hero height.
                H.row, H.vscroll = 1, 1
                if scene == 'row-left' then H.cols[1] = H.layout().ncols + 1 end
            end
            H.render_home()
            if scene == 'row-hover' then
                -- Drive hover like the app: moving from the poster into its
                -- action strip must keep that card's controls registered.
                local card = assert(H.phits[2], 'second row card unavailable')
                local previous_render = render
                render = H.render_home
                H.mouse({ x = (card[1] + card[3]) / 2, y = card[2] + 30, hover = true })
                local strip
                for _, hit in ipairs(H.hits) do
                    if hit.icon and hit.act == 'copy' and H.target(hit.card).url == files[2].url then strip = hit break end
                end
                if strip then H.mouse({ x = (strip[1] + strip[3]) / 2, y = (strip[2] + strip[4]) / 2, hover = true }) end
                render = previous_render
            elseif scene == 'detail' or scene == 'detail-overlap' then
                H.click_card(assert(H.hit_card(H.phits[1][1], H.phits[1][2]), 'no featured card'))
                H.render_home()
                if scene == 'detail-overlap' then
                    for _, hit in ipairs(H.hits) do
                        if hit.act == 'pclose' then
                            H.hits[#H.hits + 1] = { hit[1], hit[2], hit[3], hit[4],
                                act = 'copy', icon = true, card = H.popup.card }
                            break
                        end
                    end
                end
            elseif scene == 'download' or scene == 'copy' or scene == 'downloads' then
                local checked = {}
                for i, file in ipairs(files) do checked[file.url] = i == 1 end
                H.action = { kind = scene, files = files, sizes = {}, checked = checked, selected = 1, page = 0 }
                H.action_draw()
            end
            H.nav_draw()
        end

        -- Each case identifies a real generated region and an observable effect.
        -- Search's legacy controls have inline geometry rather than H.hits entries.
        local cases = {}
        local function add(scene, name, action, check, kind, region)
            cases[#cases + 1] = { scene = scene, name = name, action = action,
                check = type(check) == 'string' and effect_is(check) or check, kind = kind or 'act', region = region }
        end
        local function play_one() return effect == 'play:' .. files[1].url, 'wrong title dispatched' end
        local function download_one() return enqueued and enqueued.url == files[1].url and effect == 'download-start', 'wrong direct download URL dispatched' end
        local function row_id(id) return function() return equal(H.rows[H.row] and H.rows[H.row].id, id) end end
        add('home', 'nav.home', 'home', 'home')
        add('home', 'nav.movies', 'movies', row_id('recent_movies'))
        add('home', 'nav.tv-series', 'tv', row_id('tv'))
        add('home', 'nav.my-list', 'bookmarks', 'my-list')
        add('home', 'nav.search', 'search', 'search')
        add('home', 'nav.downloads', 'downloads', 'open:downloads')
        add('home', 'hero.play', 'play', play_one)
        add('home', 'hero.info', 'details', function() return equal(H.popup and H.popup.key, '0:1') end)
        add('home', 'hero.my-list', 'bookmark', 'my-list-toggle')
        add('home', 'hero.download', 'download', download_one)
        add('home', 'hero.copy-link', 'copy', 'open:copy')
        add('home', 'hero.previous', 'feat_prev', function() return equal(H.feat_idx, 5) end)
        add('home', 'hero.next', 'feat_next', function() return equal(H.feat_idx, 2) end)
        add('row', 'card.play', 'play', play_one, 'icon')
        add('row', 'card.my-list', 'bookmark', 'my-list-toggle', 'icon')
        add('row', 'card.download', 'download', download_one, 'icon')
        add('row', 'card.copy-link', 'copy', 'open:copy', 'icon')
        add('row-hover', 'card.hover-to-copy', 'copy', 'open:copy', 'icon')
        add('row', 'card.open', 'card', function() return equal(H.popup and H.popup.key, '1:1') end, 'card')
        add('row-left', 'row.previous', 'left', function() return equal(H.hscroll[1], 0) end)
        add('row', 'row.next', 'right', function() return equal(H.hscroll[1], H.L.ncols) end)
        add('detail', 'detail.play', 'pplay', play_one)
        add('detail', 'detail.my-list', 'pbook', 'my-list-toggle')
        add('detail', 'detail.download', 'pdownload', download_one)
        add('detail', 'detail.copy-link', 'pcopy', 'open:copy')
        add('detail', 'detail.quality', 'pq', function() return equal(H.qpick['test-1'], '720p') end)
        cases[#cases].handler_only = { act = 'pq', q = '720p' }
        add('detail', 'detail.close', 'pclose', function() return equal(H.popup, nil) end)
        add('detail-overlap', 'detail.close-over-card-action', 'pclose', function() return equal(H.popup, nil) end)

        local edge = w - 36
        local function header(name, action, left, right, check)
            add('search', 'search.' .. name, 'browse-' .. action, check, 'browse', { edge - left, 51, edge - right, 81 })
        end
        header('home', 'home', 90, 0, 'home')
        header('my-list', 'my-list', 244, 98, 'my-list')
        header('bookmark', 'bookmark', 388, 252, 'bookmark')
        header('view', 'view', 480, 396, function() return equal(grid_mode, false) end)
        header('refresh', 'refresh', 578, 488, 'refresh')
        header('settings', 'settings', 630, 586, 'settings')
        add('search', 'search.field', 'browse-search-field', function() return equal(search_focused, true) end,
            'browse', { 36, 88, edge, 136 })
        add('search', 'search.back', 'search-back', function() return equal(H.nav_page, 'home') end)
        local grid = get_grid_layout(w, h)
        local gx, gy = grid.grid_x0, grid.start_y
        local gx2, iy = gx + grid.card_w, gy + 43 + grid.poster_h
        add('search', 'search.result-play', 'browse-card', play_one, 'result',
            { gx, gy + 30, gx2, iy - 2 })
        add('search', 'search.result-bookmark', 'browse-card-bookmark', 'bookmark', 'result',
            { gx2 - 30, gy, gx2, gy + 26 })
        add('search', 'search.result-download', 'browse-card-download', download_one, 'result',
            { gx2 - 50, iy, gx2 - 27, iy + 22 })
        add('search', 'search.result-copy', 'browse-card-copy', 'open:copy', 'result',
            { gx2 - 27, iy, gx2, iy + 22 })
        add('my-list', 'my-list.back', 'my-list-back', 'back', 'browse', { 46, 96, 140, 128 })
        add('playback', 'playback.back', 'playback-back', 'playback-back', 'playback', TB_BACK)

        local function closed() return equal(H.action, nil) end
        local function dialog(scene, name, command, check, occurrence)
            add(scene, scene .. '.' .. name, command, check, 'dialog')
            cases[#cases].occurrence = occurrence
        end
        for _, scene in ipairs({ 'download', 'copy', 'downloads' }) do
            dialog(scene, 'close', 'close', closed)
            dialog(scene, 'previous', 'prev', function() return equal(H.action.page, 0) end)
            dialog(scene, 'next', 'next', function() return equal(H.action.page, 1) end)
        end
        dialog('download', 'choose-file', 'select:2', function() return equal(H.action.selected, 2) end)
        dialog('download', 'change-folder', 'folder', 'folder-picker')
        dialog('download', 'cancel', 'close', closed, 2)
        dialog('download', 'confirm', 'confirm', function()
            return equal(enqueued and enqueued.url == files[1].url and effect, 'open:downloads')
        end)
        dialog('copy', 'choose-file', 'select:2', function() return equal(H.action.selected, 2) end)
        dialog('copy', 'copy-one', 'confirm', 'copy-one')
        dialog('copy', 'copy-all', 'all', 'copy-all')
        dialog('downloads', 'pause', 'pause:1', 'pause')
        dialog('downloads', 'resume', 'resume:2', 'resume')
        dialog('downloads', 'cancel', 'cancel:1', 'cancel')
        dialog('downloads', 'open-folder', 'open:3', 'open-folder')
        dialog('downloads', 'play', 'play:3', 'play-local')

        local function region_for(case)
            if case.region then return case.region end
            if case.kind == 'card' then return H.phits[1] end
            local count = 0
            local hits = case.kind == 'dialog' and H.action_hits or (case.name:match('^nav%.') and H.nav_hits or H.hits)
            if case.action == 'search-back' then
                for _, hit in ipairs(H.nav_hits) do if hit.act == 'search-back' then return hit end end
            end
            for _, hit in ipairs(hits) do
                local matches = hit.command == case.action or (hit.act == case.action
                    and not not hit.icon == (case.kind == 'icon')
                    and (case.action ~= 'pq' or hit.q == '720p'))
                if matches and case.scene == 'row-hover' then matches = H.target(hit.card).url == files[2].url end
                if matches then
                    count = count + 1
                    if count == (case.occurrence or 1) then return hit end
                end
            end
        end
        local function run(case, kind)
            prepare(case.scene)
            if case.kind == 'dialog' and case.action == 'prev' then
                H.action.page = 1
                H.action_draw()
            end
            effect, dispatched, enqueued = nil, nil, nil
            local region = region_for(case) or (kind == 'handlers' and case.handler_only)
            if not region then return false, 'region not registered' end
            if kind == 'handlers' then
                if case.kind == 'dialog' then H.action_command(region.command)
                elseif case.kind == 'card' then H.click_card(region)
                elseif case.kind == 'browse' then H.browse_control(case.action)
                elseif case.kind == 'result' then H.browse_grid_action(case.action, 1)
                elseif case.kind == 'playback' then return_to_browse_from_playback()
                else H.act(region) end
            elseif kind == 'clicks' then
                local x = math.floor((region[1] + region[3]) / 2)
                local y = math.floor((region[2] + region[4]) / 2)
                if x < 0 or x >= w or y < 0 or y >= h then return false, 'center outside viewport' end
                if view_mode == 'home' then H.click(x, y) else handle_mouse_click(x, y) end
                local expected = case.kind == 'dialog' and 'dialog-' .. case.action:match('^[^:]+') or case.action
                if dispatched ~= expected then return false, string.format('center %.0f,%.0f hit=%s expected=%s', x, y, dispatched or 'none', expected) end
            elseif case.kind == 'playback' then
                return_to_browse_from_playback() -- Playback binds this directly to Backspace.
            else
                local nearest, distance
                for i, r in ipairs(H.control_regions()) do
                    local x, y = (r[1] + r[3]) / 2, (r[2] + r[4]) / 2
                    if H.in_rect(x, y, region) then
                        local score = 0
                        for j = 1, 4 do score = score + math.abs(r[j] - region[j]) end
                        if not distance or score < distance then nearest, distance = i, score end
                    end
                end
                if not nearest then return false, 'not keyboard focusable' end
                H.control_focus = nearest
                H.control_key('enter')
                local expected = case.kind == 'dialog' and 'dialog-' .. case.action:match('^[^:]+') or case.action
                if dispatched ~= expected then
                    return false, 'focus dispatched ' .. tostring(dispatched) .. ' instead of ' .. expected
                end
            end
            return case.check()
        end
        mp.msg.info(string.format('rmm-selftest mode=%s viewport=%dx%d', mode, w, h))
        local modes = mode == 'all' and { 'handlers', 'clicks', 'keyboard' } or (mode == 'navigation' and {} or { mode })
        for _, kind in ipairs(modes) do
            for _, case in ipairs(cases) do
                local ran, pass, reason = pcall(run, case, kind)
                if ran and pass then
                    passed = passed + 1
                    mp.msg.info('PASS ' .. case.name .. ' [' .. kind .. ']')
                else
                    failed = failed + 1
                    mp.msg.info('FAIL ' .. case.name .. ' [' .. kind .. '] ' .. tostring(ran and reason or pass))
                end
            end
        end
        if mode == 'navigation' or mode == 'all' then
            H.start_search, H.go_home, H.action_open, H.open_settings =
                saved.start_search, saved.go_home, saved.action_open, saved.open_settings
            fetch_url = function() return '<a href="fixture.mp4">Fixture</a>' end
            local function nav_test(name, test)
                local ok_test, reason = pcall(test)
                if ok_test then
                    passed = passed + 1
                    mp.msg.info('PASS ' .. name .. ' [navigation]')
                else
                    failed = failed + 1
                    mp.msg.info('FAIL ' .. name .. ' [navigation] ' .. tostring(reason))
                end
            end
            nav_test('navigation.search-restores-folder', function()
                prepare('home')
                H.nav_section('movies')
                local english = 'http://172.16.50.7/English%20Movies/'
                local year = english .. '(2026)/'
                assert(load_folder(english) and load_folder(year))
                items, selected, scroll_offset, grid_mode = files, 21, 15, false
                assert(H.nav_crumbs() == 'Home > (2026)', H.nav_crumbs())
                H.start_search('')
                assert(H.nav_crumbs() == 'Home > Search')
                do_search('')
                assert(H.nav_page == 'search', 'clearing Search popped a page')
                H.back_input()
                assert(H.nav_page == 'folder' and current_url == year and items == files)
                assert(selected == 21 and scroll_offset == 15 and not grid_mode, 'folder position was lost')
                assert(H.nav_back() and current_url == english)
                assert(H.nav_back() and H.nav_page == 'movies')
                assert(H.nav_back() and H.nav_page == 'home' and #H.nav_stack == 0)
            end)
            nav_test('navigation.search-restores-home-row', function()
                prepare('row-left')
                local row, vscroll, col, hscroll = H.row, H.vscroll, H.cols[1], H.hscroll[1]
                H.start_search('')
                H.cols[1], H.hscroll[1] = 1, 0
                H.back_input()
                assert(H.nav_page == 'home' and H.row == row and H.vscroll == vscroll)
                assert(H.cols[1] == col and H.hscroll[1] == hscroll, 'row position was lost')
            end)
            nav_test('navigation.detail-downloads-settings', function()
                prepare('detail')
                local detail = H.popup
                H.action_open('downloads')
                local downloads = H.action
                downloads.page = 2
                H.open_settings()
                assert(H.nav_page == 'settings' and H.nav_crumbs() == 'Home > Settings')
                H.back_input()
                assert(H.nav_page == 'downloads' and H.action == downloads and H.action.page == 2)
                H.action_close()
                assert(H.nav_page == 'detail' and H.popup == detail and H.action == nil)
                H.close_popup(true)
                assert(H.nav_page == 'home' and H.popup == nil and #H.nav_stack == 0)
            end)
            -- Exercise the new browser through its real drawing/dispatch path; only HTTP is a fixture.
            H.browser_disabled = false
            H.browse_request = function(endpoint, payload, callback)
                if endpoint == '/browse/categories' or not payload.url then callback({ groups = saved.categories.groups, items = {
                    { title = 'English Movies', url = 'http://172.16.50.7/English%20Movies/', group = 'Movies', isDir = true, count = 2 },
                    { title = 'Software', url = 'http://172.16.50.14/Software/', group = 'Software', isDir = true, plain = true },
                } })
                else
                    local plain = payload.plain
                    local entries = {}
                    for i = 1, payload.limit do
                        entries[i] = { title = plain and 'Setup.exe' or ('Film ' .. i), url = payload.url .. i .. (plain and '.exe' or '.mp4'),
                            isMedia = not plain, isFile = plain, plain = plain, presentation = 'file' }
                    end
                    callback({ entries = entries, page = payload.page, pages = 3, total = payload.limit * 3, plain = plain })
                end
            end
            nav_test('browse.categories-tile-click', function()
                prepare('row') H.browser_disabled = false H.render_home()
                local hit
                for _, target in ipairs(H.hits) do if target.act == 'browse-group' and target.group == 'Movies' then hit = target break end end
                assert(hit, 'missing Movies tile')
                H.click((hit[1] + hit[3]) / 2, (hit[2] + hit[4]) / 2)
                assert(H.browser_active() and H.browser.group == 'Movies' and #items == 1)
            end)
            nav_test('browse.every-page-entry-visible', function()
                H.browser_open('http://172.16.50.7/Movies/') H.browser_draw()
                local count = 0
                for _, hit in ipairs(H.hits) do
                    if hit.act == 'browse-play' then count = count + 1 end
                    assert(hit[1] >= 0 and hit[2] >= 0 and hit[3] <= w and hit[4] <= h, 'hit outside viewport: ' .. hit.act)
                end
                assert(count == #items, 'pagination hid entries: ' .. count .. '/' .. #items)
            end)
            nav_test('browse.card-actions-center-clicks', function()
                local download, copy = H.download, H.copy_link
                H.download, H.copy_link = stub('download'), stub('copy')
                for _, action in ipairs({ 'browse-play', 'browse-info', 'bookmark', 'download', 'copy' }) do
                    H.browser_open('http://172.16.50.7/Movies/') H.browser_draw()
                    local hit
                    for _, target in ipairs(H.hits) do if target.act == action then hit = target break end end
                    assert(hit, 'missing browser card action: ' .. action)
                    dispatched = nil
                    handle_mouse_click((hit[1] + hit[3]) / 2, (hit[2] + hit[4]) / 2)
                    assert(dispatched == action, 'center hit ' .. tostring(dispatched) .. ' instead of ' .. action)
                    if action == 'browse-info' then assert(H.popup_rect(H.layout()), 'details popup has no valid anchor') end
                end
                H.download, H.copy_link = download, copy
            end)
            nav_test('browse.sort-page-filter-back', function()
                local parent = H.browser
                H.act({ act = 'browse-sort', sort = 'year' })
                H.act({ act = 'browse-page', page = 2 })
                H.browser.filter = 'Film' H.browser_fetch()
                assert(H.browser.sort == 'year' and H.browser.page == 2)
                H.browser_open('http://172.16.50.7/Movies/(2026)/')
                H.nav_back()
                assert(H.browser == parent and H.browser.page == 2 and H.browser.filter == 'Film')
                H.start_search('') H.nav_back()
                assert(H.browser == parent and H.browser_active())
            end)
            nav_test('browse.software-only-download-copy', function()
                H.browser_open('http://172.16.50.14/Software/', nil, true) H.browser_draw()
                local download, copy = 0, 0
                for _, hit in ipairs(H.hits) do
                    assert(hit.act ~= 'browse-play' and hit.act ~= 'browse-info' and hit.act ~= 'bookmark', 'media action on Software')
                    if hit.act == 'download' then download = download + 1 assert(H.video_target(hit.card).isFile) end
                    if hit.act == 'copy' then copy = copy + 1 end
                end
                assert(download == #items and copy == #items)
            end)
            nav_test('download.checkbox-batch', function()
                H.browser_disabled = true
                local commands = {}
                H.send_download_command = function(command, callback)
                    commands[#commands + 1] = command
                    if callback then callback({ ok = true }) end
                    return true
                end
                H.action_open = stub('open:downloads')
                H.action = { kind = 'download', files = { files[1], files[2], files[3] }, sizes = {}, checked = {}, selected = 1 }
                H.action_command('select:2')
                assert(H.action.checked[files[2].url] == false)
                H.action_command('confirm')
                assert(#commands == 2 and commands[1].url == files[1].url and commands[2].url == files[3].url)
            end)
            nav_test('download.empty-selection-does-not-start', function()
                local count = 0
                H.send_download_command = function() count = count + 1 end
                H.action = { kind = 'download', files = { files[1] }, sizes = {}, checked = { [files[1].url] = false }, selected = 1 }
                H.action_command('confirm')
                assert(count == 0 and not H.action.submitting)
            end)
            nav_test('copy.long-preview-preserves-every-byte', function()
                local url = 'http://172.16.50.7/' .. string.rep('A%20B%27', 200) .. '.mp4'
                assert(table.concat(H.link_lines(url, 60)) == url)
                H.action = { kind = 'copy', files = { { url = url, title = 'Long title.mp4' } }, selected = 1, sizes = {} }
                H.action_draw()
                assert(H.action.link_pages > 1)
                H.action_command('url-next') assert(H.action.link_page == 2)
                H.action_command('url-prev') assert(H.action.link_page == 1)
            end)
            nav_test('copy.success-failure-and-timer-identity', function()
                local callback, timers = nil, {}
                mp.add_timeout = function(delay, fn)
                    assert(delay == 2)
                    timers[#timers + 1] = fn
                    return { kill = function() end }
                end
                H.copy_to_clipboard = saved.copy_to_clipboard
                H.browse_request = function(endpoint, payload, cb) assert(endpoint == '/clipboard') callback = cb end
                local modal = { kind = 'copy', files = { files[1] }, selected = 1, sizes = {} }
                H.action = modal
                H.copy_to_clipboard(files[1].url)
                assert(modal.copying and not modal.copied)
                callback({ ok = true, text = files[1].url })
                assert(modal.copied and not modal.copying and #timers == 2)
                local other = { kind = 'downloads' }
                H.action = other timers[2]() assert(H.action == other, 'old timer closed a newer dialog')
                local failed = { kind = 'copy', files = { files[1] }, selected = 1, sizes = {} }
                H.action = failed H.copy_to_clipboard(files[1].url)
                callback({ error = 'Clipboard unavailable' })
                assert(failed.copy_error and not failed.copied and not failed.copying and #timers == 2)
                mp.add_timeout = saved_timeout
            end)
            nav_test('copy.direct-file-copies-immediately', function()
                local value
                H.action_open, H.copy_link = saved.action_open, saved.copy_link
                H.copy_to_clipboard = function(text) value = text end
                H.action, H.nav_page, H.nav_stack = nil, 'home', {}
                H.copy_link({ kind = 'file', item = files[1] })
                assert(value == files[1].url and H.action.kind == 'copy' and not H.action.loading)
            end)
            nav_test('copy.folder-chooser-and-all-links', function()
                local value
                H.copy_to_clipboard = function(text) value = text end
                H.download_request = function(endpoint, payload, callback)
                    assert(endpoint == 'files') callback({ files = { files[1], files[2] } })
                end
                H.action, H.nav_page, H.nav_stack = nil, 'home', {}
                H.copy_link({ kind = 'file', item = { isDir = true, url = 'http://172.16.50.7/selftest/' } })
                assert(value == nil and #H.action.files == 2)
                H.action_command('all')
                assert(value == files[1].url .. '\r\n' .. files[2].url)
            end)
        end
    end)
    for k in pairs(H) do if saved[k] == nil then H[k] = nil end end
    for k, v in pairs(saved) do H[k] = v end
    get_osd_size, render = saved_size, saved_render
    active, view_mode, grid_mode = saved_active, saved_view, saved_grid
    items, selected, scroll_offset = saved_items, saved_selected, saved_scroll
    bookmarks, bookmark_map = saved_bookmarks, saved_bookmark_map
    search_focused, select_all, caret_pos, status_msg, search_query =
        saved_focus, saved_all, saved_caret, saved_status, saved_query
    confirm_clear_all = saved_clear
    request_visible_posters, clear_poster_overlays = saved_refresh, saved_clear_art
    toggle_bookmarks_view, toggle_bookmark_selected, close_bookmarks = saved_toggle, saved_bookmark, saved_back
    activate_item, return_to_browse_from_playback, input.get = saved_activate, saved_playback_back, saved_input
    mp.commandv, mp.command_native_async, mp.add_timeout = saved_command, saved_async, saved_timeout
    update_keybindings, current_url, fetch_url = saved_bindings, saved_url, saved_fetch
    search_timer, searching, avail_check_gen = saved_timer, saved_searching, saved_generation
    if not ok then mp.msg.error('rmm-selftest aborted: ' .. tostring(err)) end
    mp.msg.info(string.format('rmm-selftest summary pass=%d fail=%d', passed, failed))
end

mp.register_script_message('rmm-selftest', function(mode, width, height)
    H.run_selftest(mode or 'all', width, height)
end)

function update_keybindings()
    H.clear_control_focus()
    if active then
        hovering_back_btn = false
        mp.remove_key_binding('df-play-mouse-back')
    end
    if not (active and view_mode == "home") then
        H.lib_active = false
        mp.remove_key_binding("df-lsort")
        mp.remove_key_binding("df-lclassic")
    end
    if active and view_mode == "home" then H.bind() return end
    if active then
        mp.remove_key_binding("df-play-back")
        mp.remove_key_binding("df-play-esc")
        mp.remove_key_binding("df-play-enter")
        for _, n in ipairs({ "df-play-left", "df-play-right", "df-play-sleft", "df-play-sright", "df-play-up", "df-play-down", "df-play-downloads", "df-play-next", "df-play-prev", "df-play-home" }) do
            mp.remove_key_binding(n)
        end

        H.bind_mouse(handle_mouse_click)
        local function smooth_scroll(delta)
            local osd_w, osd_h = get_osd_size()
            local max_scroll
            if grid_mode then
                local layout = get_grid_layout(osd_w, osd_h)
                max_scroll = math.max(0, (math.ceil(#items / layout.cols) - layout.rows) * layout.cols)
            else
                max_scroll = math.max(0, #items - get_max_rows(osd_h))
            end
            scroll_target = math.max(0, math.min(max_scroll, scroll_target + delta))
            if mp.get_property_bool('options/smooth-scrolling', true) == false then
                scroll_offset = scroll_target
                scroll_target = scroll_offset
                render()
                return
            end
            if scroll_anim then return end
            local previous = mp.get_time()
            scroll_anim = mp.add_periodic_timer(1 / math.max(30, mp.get_property_number('display-fps', 60)), function()
                local now = mp.get_time()
                local dt = math.max(0.001, math.min(0.05, now - previous))
                previous = now
                local remaining = scroll_target - scroll_offset
                if math.abs(remaining) < 0.5 then
                    scroll_offset = scroll_target
                    scroll_anim:kill(); scroll_anim = nil
                    render()
                    return
                end
                scroll_offset = scroll_offset + remaining * (1 - math.exp(-12 * dt))
                render()
            end)
        end
        H.bind_ui(mp.add_forced_key_binding, "WHEEL_UP", "df-wheel-up", function()
            if H.action then return end
            if #items == 0 then return end
            if grid_mode then
                local osd_w, osd_h = get_osd_size()
                local layout = get_grid_layout(osd_w, osd_h)
                smooth_scroll(-layout.cols)
            else
                smooth_scroll(-2)
            end
        end)
        H.bind_ui(mp.add_forced_key_binding, "WHEEL_DOWN", "df-wheel-down", function()
            if H.action then return end
            if #items == 0 then return end
            local osd_w, osd_h = get_osd_size()
            if grid_mode then
                local layout = get_grid_layout(osd_w, osd_h)
                local max_scroll = math.max(0, (math.ceil(#items / layout.cols) - layout.rows) * layout.cols)
                smooth_scroll(layout.cols)
            else
                local max_rows = get_max_rows(osd_h)
                local max_scroll = math.max(0, #items - max_rows)
                smooth_scroll(2)
            end
        end)

        H.bind_ui(mp.add_forced_key_binding, "UP", "df-up", function()
            if H.control_key('up') then return end
            if #items == 0 then return end
            if grid_mode then
                local osd_w, osd_h = get_osd_size()
                local layout = get_grid_layout(osd_w, osd_h)
                selected = math.max(1, selected - layout.cols)
                ensure_grid_scroll(layout)
            else
                selected = math.max(1, selected - 1)
                if selected <= scroll_offset then scroll_offset = selected - 1 end
            end
            render()
        end, { repeatable = true })
        H.bind_ui(mp.add_forced_key_binding, "DOWN", "df-down", function()
            if H.control_key('down') then return end
            if #items == 0 then return end
            local osd_w, osd_h = get_osd_size()
            if grid_mode then
                local layout = get_grid_layout(osd_w, osd_h)
                if search_focused and #search_query > 0 and #items <= layout.cols then
                    search_focused = false
                else
                    selected = math.min(#items, selected + layout.cols)
                end
                ensure_grid_scroll(layout)
            else
                local max_rows = get_max_rows(osd_h)
                selected = math.min(#items, selected + 1)
                if selected > scroll_offset + max_rows then scroll_offset = selected - max_rows end
            end
            render()
        end, { repeatable = true })
        H.bind_ui(mp.add_forced_key_binding, "LEFT", "df-left", function()
            if H.control_key('left') then return end
            if view_mode == "browse" and search_focused and #search_query > 0 then
                if caret_pos > 0 then
                    select_all = false
                    caret_pos = caret_pos - 1
                    render()
                end
            elseif grid_mode and #items > 0 then
                local osd_w, osd_h = get_osd_size()
                local layout = get_grid_layout(osd_w, osd_h)
                selected = math.max(1, selected - 1)
                ensure_grid_scroll(layout)
                render()
            end
        end, { repeatable = true })
        H.bind_ui(mp.add_forced_key_binding, "RIGHT", "df-right", function()
            if H.control_key('right') then return end
            if view_mode == "browse" and search_focused and #search_query > 0 then
                if caret_pos < #search_query then
                    select_all = false
                    caret_pos = caret_pos + 1
                    render()
                end
            elseif grid_mode and #items > 0 then
                local osd_w, osd_h = get_osd_size()
                local layout = get_grid_layout(osd_w, osd_h)
                selected = math.min(#items, selected + 1)
                ensure_grid_scroll(layout)
                render()
            end
        end, { repeatable = true })
        H.bind_ui(mp.add_forced_key_binding, "CTRL+h", "df-home", function()
            -- Ctrl+H = Home (the library/homepage), from gateway browsing, search and bookmarks alike
            H.kill_popup()
            H.go_home()
        end)
        H.bind_ui(mp.add_forced_key_binding, "CTRL+b", "df-bookmark-ctrl", toggle_bookmark_selected)
        H.bind_ui(mp.add_forced_key_binding, "CTRL+m", "df-bookmarks-view", toggle_bookmarks_view)
        H.bind_ui(mp.add_forced_key_binding, "CTRL+g", "df-grid-toggle", function()
            grid_mode = not grid_mode
            if not grid_mode then clear_poster_overlays() end
            render()
        end)
        H.bind_ui(mp.add_forced_key_binding, "CTRL+r", "df-refresh-posters", function()
            if grid_mode then
                status_msg = "Refreshing posters..."
                render()
                request_visible_posters(true)
            end
        end)
        H.bind_ui(mp.add_forced_key_binding, "F2", "df-allrel", H.toggle_all)
        H.bind_ui(mp.add_forced_key_binding, "TAB", "df-tab", function() H.control_key('tab') end)
        H.bind_ui(mp.add_forced_key_binding, "Shift+TAB", "df-prev-tab", function() H.control_key('shift-tab') end)
        H.bind_ui(mp.add_forced_key_binding, "DEL", "df-del", function()
            if view_mode == "bookmarks" and items[selected] then
                remove_bookmark_at(selected)
            end
        end)
        H.bind_ui(mp.add_forced_key_binding, "KP_DEL", "df-kp-del", function()
            if view_mode == "bookmarks" and items[selected] then
                remove_bookmark_at(selected)
            end
        end)
        H.bind_ui(mp.add_forced_key_binding, "CTRL+a", "df-ctrla", function()
            if H.nav_page == 'search' and search_focused and #search_query > 0 then
                select_all = true
                caret_pos = #search_query
                render()
            end
        end)
        H.bind_ui(mp.add_forced_key_binding, "CTRL+v", "df-ctrlv", function()
            if H.nav_page == 'search' and search_focused then
                local clip = mp.get_property("clipboard/text") or ""
                clip = clip:gsub("[\r\n]+", " ")
                if clip ~= "" then
                    if select_all then
                        search_query = ""
                        caret_pos = 0
                        select_all = false
                    end
                    local next_q = search_query:sub(1, caret_pos) .. clip .. search_query:sub(caret_pos + 1)
                    caret_pos = caret_pos + #clip
                    do_search(next_q)
                end
            end
        end)
        H.bind_ui(mp.add_forced_key_binding, "ENTER", "df-enter", function()
            if H.control_key('enter') then return end
            if view_mode == "browse" and H.popup then H.activate(H.popup.card) return end
            if view_mode == "bookmarks" and confirm_clear_all then
                clear_all_bookmarks()
                return
            end
            activate_item(items[selected])
        end)
        H.bind_back_keys()
        H.bind_ui(mp.add_forced_key_binding, "Shift+BS", "df-search-delete", function()
            if H.nav_page ~= 'search' or not search_focused or search_query == "" then return end
            if select_all then
                select_all, caret_pos = false, 0
                schedule_search("")
            elseif caret_pos > 0 then
                local from = caret_pos
                while from > 1 and search_query:byte(from) >= 128 and search_query:byte(from) <= 191 do from = from - 1 end
                local next_q = search_query:sub(1, from - 1) .. search_query:sub(caret_pos + 1)
                caret_pos = from - 1
                schedule_search(next_q)
            end
        end, { repeatable = true })
        H.bind_ui(mp.add_forced_key_binding, "/", "df-search", function() H.start_search('') end)
        H.bind_ui(mp.add_forced_key_binding, "ANY_UNICODE", "df-type", function(table_arg)
        if not table_arg or (table_arg.event ~= "down" and table_arg.event ~= "repeat" and table_arg.event ~= "press") then return end
            if H.action then return end
            local ch = table_arg and table_arg.key_text or ""
            if ch == "" or ch:byte(1) < 32 then return end
            if H.browser_active() then
                if H.browser.filtering then H.browser_type(ch)
                elseif ch:lower() == 'j' then H.action_open('downloads') end
                return
            end
            if view_mode == "bookmarks" then
                if confirm_clear_all then
                    if ch == "y" or ch == "Y" then clear_all_bookmarks()
                    elseif ch == "n" or ch == "N" then confirm_clear_all = false; render() end
                elseif ch == "b" or ch == "B" then
                    if items[selected] then remove_bookmark_at(selected) end
                end
                return
            end
            if not search_focused then
                if ch == "/" then
                    H.start_search('')
                elseif (ch == "i" or ch == "I") and view_mode == "browse" then
                    H.btoggle_info()
                elseif (ch == "q" or ch == "Q") and view_mode == "browse" then
                    H.browse_cycle_q(H.popup and H.popup.bi or selected)
                elseif ch == "b" or ch == "B" then
                    toggle_bookmark_selected()
                elseif ch == "d" or ch == "D" then
                    local item = items[selected]
                    if item then H.download({ kind = 'file', item = item }) end
                elseif ch == "c" or ch == "C" then
                    local item = items[selected]
                    if item then H.copy_link({ kind = 'file', item = item }) end
                elseif ch == "j" or ch == "J" then H.action_open('downloads')
                elseif ch == "v" or ch == "V" then
                    grid_mode = not grid_mode
                    if not grid_mode then clear_poster_overlays() end
                    render()
                elseif ch == "r" or ch == "R" then
                    if grid_mode then
                        status_msg = "Refreshing posters..."
                        render()
                        request_visible_posters(true)
                    end
                end
                return
            end
            if ch == "/" and search_query == "" then return end
            if select_all then
                search_query = ""
                caret_pos = 0
                select_all = false
            end
            local next_q = search_query:sub(1, caret_pos) .. ch .. search_query:sub(caret_pos + 1)
            caret_pos = caret_pos + #ch
            schedule_search(next_q)
        end, { repeatable = true, complex = true })
    else
        for _, name in ipairs({
            "df-up", "df-down", "df-left", "df-right", "df-ctrla", "df-ctrlv",
            "df-home", "df-enter", "df-back", "df-esc", "df-search", "df-type",
            "df-wheel-up", "df-wheel-down", "df-mouse-left",
            "df-bookmark-ctrl", "df-bookmarks-view", "df-grid-toggle", "df-refresh-posters",
            "df-tab", "df-prev-tab", "df-del", "df-kp-del", "df-alt-back", "df-mouse-back", "df-search-delete"
        }) do
            mp.remove_key_binding(name)
        end
        H.bind_ui(mp.add_forced_key_binding, "BS", "df-play-back", return_to_browse_from_playback)
        -- Enter toggles fullscreen during playback (the global enter-fullscreen.lua binds the
        -- invalid key name "RETURN", which mpv rejects; it is left untouched)
        H.bind_ui(mp.add_key_binding, "ENTER", "df-play-enter", function()
            mp.set_property_bool("fullscreen", not mp.get_property_bool("fullscreen"))
        end)
        H.bind_ui(mp.add_key_binding, "ESC", "df-play-esc", function()
            if mp.get_property_bool("fullscreen") then
                mp.set_property_bool("fullscreen", false)
            else
                return_to_browse_from_playback()
            end
        end)
        -- Player-owned playback keys (do not depend on a user's personal input.conf):
        -- Left/Right 5 s, Shift+Left/Right 30 s, Up/Down volume 5
        local function PB(k, n, f) H.bind_ui(mp.add_forced_key_binding, k, n, f, { repeatable = true }) end
        local function seek_by(s)
            -- exact: keyframe snapping turns a 5 s step into ~10 s on many encodes
            mp.commandv("seek", tostring(s), "relative+exact")
            mp.commandv("script-message-to", "uosc", "flash-elements", "timeline")
        end
        local function vol_by(v)
            mp.commandv("add", "volume", tostring(v))
            mp.commandv("script-message-to", "uosc", "flash-elements", "volume")
        end
        PB("LEFT", "df-play-left", function() seek_by(-10) end)
        PB("RIGHT", "df-play-right", function() seek_by(10) end)
        PB("Shift+LEFT", "df-play-sleft", function() seek_by(-30) end)
        PB("Shift+RIGHT", "df-play-sright", function() seek_by(30) end)
        PB("UP", "df-play-up", function() vol_by(5) end)
        PB("DOWN", "df-play-down", function() vol_by(-5) end)
        PB('Ctrl+j', 'df-play-downloads', function()
            active = true sync_uosc() update_keybindings() H.action_open('downloads') render()
        end)
        -- series: next / previous queued episode of the same season; Home starts the video over
        H.bind_ui(mp.add_forced_key_binding, "N", "df-play-next", function() H.series_step(1) end)
        H.bind_ui(mp.add_forced_key_binding, "P", "df-play-prev", function() H.series_step(-1) end)
        H.bind_ui(mp.add_forced_key_binding, "HOME", "df-play-home", function() mp.commandv("seek", "0", "absolute+exact") end)
    end
    if H.player_bind then H.player_bind() end
end

mp.observe_property("mouse-pos", "native", function(_, pos)
    if pos then pos = H.pixel_mouse(pos) end
    if active and pos and view_mode == "home" then H.mouse(pos) return end
    if active and pos and view_mode == "browse" and grid_mode then H.mouse(pos) return end
    if active or not pos then return end
    -- Reveal on any actual movement, not just at the top edge. Never reserve video space.
    if pos.hover ~= false and pos.x and pos.y and (pos.x ~= last_mouse_x or pos.y ~= last_mouse_y) then
        tb_kill_timer()
        tb.shown = true
        render_playback_bar()
        tb_hide_later(3)
        if H.player_reveal then H.player_reveal() end
    end
    local over_back = tb_visible() and pos.x ~= nil and pos.y ~= nil and H.in_rect(pos.x, pos.y, TB_BACK)
    if over_back ~= hovering_back_btn then
        hovering_back_btn = over_back
        if over_back then
            H.bind_mouse(handle_mouse_click, 'df-play-mouse-back')
        else
            mp.remove_key_binding("df-play-mouse-back")
        end
        render_playback_bar()
    end
    if pos.hover and pos.x and pos.y then
        if last_mouse_x < 0 then
            last_mouse_x = pos.x
            last_mouse_y = pos.y
        elseif math.abs(pos.x - last_mouse_x) > 2 or math.abs(pos.y - last_mouse_y) > 2 then
            last_mouse_x = pos.x
            last_mouse_y = pos.y
            local now = mp.get_time()
            if now - last_flash_time >= 0.35 then
                last_flash_time = now
                mp.commandv("script-message-to", "uosc", "flash-elements", "timeline,controls,top_bar")
            end
        end
    end
end)

H.bind_ui(mp.add_key_binding, "g", "df-toggle", function()
    active = not active
    sync_uosc()
    update_keybindings()
    render()
end)

mp.register_event("file-loaded", function()
    if not active then
        last_flash_time = mp.get_time()
        mp.commandv("script-message-to", "uosc", "flash-elements", "timeline,controls,top_bar")
    end
end)

mp.register_event("idle", function()
    active = true
    pcall(H.series_reset)
    tb.title, tb.url, tb.shown = "", nil, false
    mp.set_property("force-media-title", "")
    tb_kill_timer()
    sync_uosc()
    update_keybindings()
    render()
end)

mp.register_event("end-file", function(ev)
    -- a file that could not be played (not a bookmark: that case is reported below) gets a visible reason
    local failed = ev and ev.reason == "error" and not playing_bookmark_url and H.cur or nil
    if ev and ev.reason ~= "redirect" and H.cur then
        if ev.reason == "eof" and (H.last_dur or 0) > 0 then H.last_pos = H.last_dur end
        pcall(H.record_progress)
        H.cur = nil
    end
    if failed then
        local ok, name = pcall(media_display_title, failed)
        name = (ok and type(name) == "string" and name ~= "") and name or H.url_name(failed.url)
        local why = (type(ev.file_error) == "string" and ev.file_error ~= "") and (" (" .. ev.file_error .. ")") or ""
        status_msg = "Could not play: " .. truncate(name, 40) .. why
        -- back in the library the header shows status_msg; an OSD line only when playback continues (series queue)
        local msg = status_msg
        mp.add_timeout(0.4, function() if not active then mp.osd_message(msg, 4) end end)
    end
    if ev and ev.reason == "error" and playing_bookmark_url then
        local bidx = bookmark_map[playing_bookmark_url]
        if bidx and bookmarks[bidx] then
            bookmarks[bidx].availability = "Unavailable"
            status_msg = "Unavailable: " .. truncate(bookmarks[bidx].title, 36)
        end
        playing_bookmark_url = nil
        active = true
        sync_uosc()
        update_keybindings()
        render()
    elseif ev and ev.reason ~= "redirect" then
        playing_bookmark_url = nil
    end
end)

function H.pixel_resize()
    H.clear_control_focus()
    clear_poster_overlays()
    for _,state in ipairs(H.pixel_overlays) do if state.live then state.overlay:update() end end
    if active then render() else render_playback_bar() end
end
mp.observe_property("osd-dimensions", "native", H.pixel_resize)
mp.observe_property("display-hidpi-scale", "number", H.pixel_resize)

tb.mode_changed = function()
    tb.shown = false
    tb_kill_timer()
    render_playback_bar()
end
mp.observe_property("window-maximized", "bool", tb.mode_changed)
mp.observe_property("fullscreen", "bool", tb.mode_changed)

mp.add_periodic_timer(0.5, function()
    if active and view_mode == "browse" and search_focused then
        caret_visible = not caret_visible
        render()
    end
end)

-- Follow the indexer's commits (initial-build snapshots and refreshes) while browsing. load_index re-reads the
-- index only when it changed on disk, and never while a video is loaded.
mp.add_periodic_timer(2.5, function()
    if not active then return end
    local was_sig, was_status = loaded_index_sig, index_meta.status
    load_index()
    if loaded_index_sig ~= was_sig or was_status == "Updating" or index_meta.status ~= was_status then render() end
end)

-- ===================== Series playback, track preferences, one resume source =====================
-- Series: playing an episode queues the other episodes of the same show and season from its folder into mpv's
-- playlist (one file per episode; the same resolution and dual-audio status are preferred), so uosc's prev/next
-- buttons, < > and N / P work and mpv continues with the next episode at the end. A prompt is shown in the last
-- 15 s; C cancels the automatic continue for that episode. Movies and single files keep a one-file playlist.
H.dir_cache = {}
function H.cache_dir(url, list)
    if url and type(list) == 'table' then H.dir_cache[url] = { at = os.time(), list = list } end
end
function H.url_name(u)
    local n = tostring(u or ''):match('([^/]+)/?$') or ''
    return (n:gsub('%%(%x%x)', function(h) return string.char(tonumber(h, 16)) end))
end
function H.ep_parts(name)
    local k = H.ep_key(name)
    if not k then return nil end
    local pre, id, res = k:match('^(.-)|(.-)|(.*)$')
    if not id then return nil end
    local s, e = id:match('^(%d+)x([%d%.]+)$')
    if s then return { pre = pre, season = tonumber(s), ep = tonumber(e), res = res } end
    e = id:match('^e([%d%.]+)$')
    if e then return { pre = pre, season = -1, ep = tonumber(e), res = res } end
    return nil
end
function H.is_extra(name)
    local l = tostring(name or ''):lower()
    for _, w in ipairs({ 'sample', 'trailer', 'teaser', 'preview' }) do
        if l:find('%f[%a]' .. w .. '%f[%A]') then return true end
    end
    return false
end
-- ordered episode list (and the position of `it`) from its folder listing; nil when it is not part of a series
function H.series_list(it, list)
    local name = H.url_name(it.url)
    local me = H.ep_parts(name)
    if not me or H.is_extra(name) then return nil end
    local mydual = H.item_dual(it)
    local by = {}
    for _, m in ipairs(list or {}) do
        if m.isMedia and m.url then
            local n = H.url_name(m.url)
            local p = H.ep_parts(n)
            if p and p.ep and p.pre == me.pre and p.season == me.season and not H.is_extra(n) then
                local score = (m.url == it.url and 100 or 0) + (p.res == me.res and 10 or 0) + ((H.item_dual(m) == mydual) and 5 or 0)
                local cur = by[p.ep]
                if not cur or score > cur.score then by[p.ep] = { score = score, item = m, ep = p.ep } end
            end
        end
    end
    local eps = {}
    for _, v in pairs(by) do eps[#eps + 1] = v end
    if #eps < 2 then return nil end
    table.sort(eps, function(a, b) return a.ep < b.ep end)
    local out, idx = {}, nil
    for i, v in ipairs(eps) do
        out[i] = v.item
        if v.item.url == it.url then idx = i end
    end
    if not idx then return nil end
    return out, idx
end
function H.fetch_async(url, cb)
    mp.command_native_async({ name = 'subprocess', playback_only = false, capture_stdout = true,
        args = { 'curl.exe', '-s', '-L', '--proto', '=http,https', '--proto-redir', '=http,https', '--max-time', '6', url } }, function(ok, res)
        if ok and res and res.status == 0 and res.stdout and res.stdout ~= '' then cb(res.stdout) else cb(nil) end
    end)
end
function H.auto_subtitles(cur)
    if not cur or USER_CONFIG.subLang == 'off' or (H.trk_saved and H.trk_saved.s) then return end
    local folder = cur.url:match('^(.*/)[^/]+$')
    if not folder then return end
    H.fetch_async(folder, function(html)
        if not html or not H.cur or H.cur.url ~= cur.url then return end
        local list = parse_folder(folder, html) or {}
        local subs = {}
        for _, item in ipairs(list) do if item.isSub then subs[#subs + 1] = item end end
        if #subs == 0 then return end
        local stem = (cur.url:match('/([^/]+)$') or ''):gsub('%%[%da-fA-F][%da-fA-F]', ''):gsub('%.[^.]+$', ''):lower()
        local best, best_score = nil, -1
        for _, item in ipairs(subs) do
            local name = (item.title or ''):lower()
            local score = 0
            if name:find('english', 1, true) or name:find('.en.', 1, true) or name:find('.eng.', 1, true) then score = score + 5 end
            if stem ~= '' and name:find(stem, 1, true) then score = score + 3 end
            if score > best_score then best, best_score = item, score end
        end
        if best and H.cur and H.cur.url == cur.url then mp.commandv('sub-add', best.url, 'select') end
    end)
end
H.prompt_ov = mp.create_osd_overlay('ass-events')
function H.prompt_hide()
    if H.prompt_on then
        H.prompt_on = false
        H.prompt_ov:remove()
        mp.remove_key_binding('df-next-cancel')
    end
end
function H.series_reset()
    H.pl, H.pl_token, H.next_cancel = nil, nil, false
    mp.set_property('keep-open', 'yes')
    H.prompt_hide()
end
function H.series_start(it)
    H.series_reset()
    local folder = it.url:match('^(.*/)[^/]+$')
    if not folder or not H.ep_parts(H.url_name(it.url)) then return end
    local token = {}
    H.pl_token = token
    local function apply(list)
        if H.pl_token ~= token or not H.cur or H.cur.url ~= it.url then return end
        local eps, idx = H.series_list(it, list)
        if not eps then return end
        local map = {}
        for _, m in ipairs(eps) do map[m.url] = m end
        -- earlier episodes go before the playing one, later ones after it; the playing file is not reloaded
        for j = 1, idx - 1 do mp.commandv('loadfile', eps[j].url, 'insert-at', string.format('%d', j - 1)) end
        for j = idx + 1, #eps do mp.commandv('loadfile', eps[j].url, 'append') end
        H.pl = { map = map, n = #eps }
        mp.msg.info(string.format('series: %d episodes queued (%d before, %d after)', #eps, idx - 1, #eps - idx))
    end
    local c = H.dir_cache[folder]
    if c and os.time() - c.at < 600 then apply(c.list) return end
    H.fetch_async(folder, function(html)
        if not html then mp.msg.info('series: folder listing not available') return end
        local list = parse_folder(folder, html) or {}
        H.cache_dir(folder, list)
        apply(list)
    end)
end
function H.series_step(d)
    local pos, n = mp.get_property_number('playlist-pos', -1), mp.get_property_number('playlist-count', 0)
    if d > 0 and pos >= 0 and pos + 1 < n then mp.commandv('playlist-next') return end
    if d < 0 and pos > 0 then mp.commandv('playlist-prev') return end
    mp.osd_message(d > 0 and 'No next episode in this folder' or 'No previous episode in this folder', 2)
end
function H.next_title()
    local pos, n = mp.get_property_number('playlist-pos', -1), mp.get_property_number('playlist-count', 0)
    if not H.pl or pos < 0 or pos + 1 >= n then return nil end
    local m = H.pl.map[mp.get_property(string.format('playlist/%d/filename', pos + 1)) or '']
    return m and media_display_title(m) or nil
end
mp.add_periodic_timer(0.5, function()
    if active or not H.pl or H.next_cancel or not H.cur then H.prompt_hide() return end
    local rem, dur = mp.get_property_number('time-remaining'), mp.get_property_number('duration', 0)
    local nt = (rem and rem >= 0 and rem <= 5 and dur >= 300) and H.next_title() or nil
    if not nt then H.prompt_hide() return end
    local w, h = get_osd_size()
    if not w or w <= 0 or not h or h <= 0 then return end
    local bw = math.min(560, w - 48)
    local x2, y2 = w - 24, h - 120
    local x1, y1 = x2 - bw, y2 - 78
    H.prompt_ov.res_x, H.prompt_ov.res_y = w, h
    H.prompt_ov.data = table.concat({
        ass_rect(x1, y1, x2, y2, '&H221618&', '&H18&'),
        ass_rect(x1, y1, x1 + 5, y2, '&H1414E5&', '&H00&'),
        string.format('{\\an7\\pos(%d,%d)\\fs15\\bord0\\shad0\\c&HB8B0C0&}NEXT EPISODE IN %d s', x1 + 22, y1 + 12, math.ceil(rem)),
        string.format('{\\an9\\pos(%d,%d)\\fs15\\bord0\\shad0\\c&HB8B0C0&}[N] Play now    [C] Cancel', x2 - 18, y1 + 12),
        string.format('{\\an7\\pos(%d,%d)\\fs21\\b1\\bord0\\shad0\\c&HFFFFFF&}%s', x1 + 22, y1 + 38, (ass_escape(truncate(nt, 52)))),
    }, '\n')
    H.prompt_ov:update()
    if not H.prompt_on then
        H.prompt_on = true
        H.bind_ui(mp.add_forced_key_binding, 'c', 'df-next-cancel', function()
            H.next_cancel = true
            mp.set_property('keep-open', 'always')
            H.prompt_hide()
            mp.osd_message('Autoplay cancelled for this episode', 2)
        end)
    end
end)

-- Audio / subtitle preferences: config.json audioLang / subLang ("auto", "off" for subtitles, or language codes in
-- order of preference, written by Settings). A track chosen by hand is remembered per series (the show's episodes in
-- that folder) or per file when rememberTracks is not false, and wins over the preference next time.
H.LANG_ALIASES = {
    eng = { 'en', 'eng', 'english' }, ben = { 'bn', 'ben', 'bengali', 'bangla' }, hin = { 'hi', 'hin', 'hindi' },
    urd = { 'ur', 'urd', 'urdu' }, tam = { 'ta', 'tam', 'tamil' }, tel = { 'te', 'tel', 'telugu' },
    mal = { 'ml', 'mal', 'malayalam' }, kan = { 'kn', 'kan', 'kannada' }, jpn = { 'ja', 'jpn', 'japanese' },
    kor = { 'ko', 'kor', 'korean' }, chi = { 'zh', 'chi', 'zho', 'chinese', 'mandarin' }, ara = { 'ar', 'ara', 'arabic' },
    spa = { 'es', 'spa', 'spanish' }, fre = { 'fr', 'fre', 'fra', 'french' }, ger = { 'de', 'ger', 'deu', 'german' },
    ita = { 'it', 'ita', 'italian' }, por = { 'pt', 'por', 'portuguese' }, rus = { 'ru', 'rus', 'russian' },
    tur = { 'tr', 'tur', 'turkish' }, ind = { 'id', 'ind', 'indonesian' },
}
function H.lang_code(tag)
    tag = tostring(tag or ''):lower()
    if H.LANG_ALIASES[tag] then return tag end
    for code, al in pairs(H.LANG_ALIASES) do
        for _, a in ipairs(al) do if a == tag then return code end end
    end
    return tag
end
-- language of a track: its tag, else a language name in its title ("Bangla", "Hindi 5.1")
function H.lang_of(t)
    if type(t.lang) == 'string' and t.lang ~= '' and t.lang:lower() ~= 'und' then return H.lang_code(t.lang) end
    for w in tostring(t.title or ''):lower():gmatch('%a+') do
        if #w > 3 then
            local c = H.lang_code(w)
            if c ~= w then return c end
        end
    end
    return nil
end
function H.pref_list(v)
    v = type(v) == 'string' and v:lower() or ''
    if v == '' or v == 'auto' then return nil end
    if v == 'off' or v == 'no' then return 'off' end
    local out = {}
    for code in v:gmatch('%a+') do out[#out + 1] = H.lang_code(code) end
    return #out > 0 and out or nil
end
H.PREF_AUDIO = H.pref_list(USER_CONFIG.audioLang)
if H.PREF_AUDIO == 'off' then H.PREF_AUDIO = nil end
H.PREF_SUB = H.pref_list(USER_CONFIG.subLang)
H.REMEMBER_TRACKS = USER_CONFIG.rememberTracks ~= false
function H.mpv_langs(codes)
    local t, seen = {}, {}
    for _, c in ipairs(codes) do
        for _, a in ipairs(H.LANG_ALIASES[c] or { c }) do
            if #a <= 3 and not seen[a] then seen[a] = true t[#t + 1] = a end
        end
    end
    return table.concat(t, ',')
end
H.TRACKS_FILE = BOOKMARK_DIR .. '/track_prefs.json'
function H.trk_load()
    if not H.trk then
        local j = H.read_json(H.TRACKS_FILE)
        H.trk = (type(j) == 'table' and type(j.items) == 'table') and j.items or {}
    end
    return H.trk
end
function H.trk_save()
    local db, arr = H.trk_load(), {}
    for k, v in pairs(db) do arr[#arr + 1] = { k = k, at = type(v) == 'table' and tonumber(v.at) or 0 } end
    if #arr > 400 then
        table.sort(arr, function(a, b) return a.at > b.at end)
        for i = 401, #arr do db[arr[i].k] = nil end
    end
    H.write_json(H.TRACKS_FILE, { version = 1, items = db })
end
function H.trk_key(url)
    local p = H.ep_parts(H.url_name(url))
    if p then return 'series:' .. (url:match('^(.*/)[^/]+$') or url) .. '|' .. p.pre end
    return 'file:' .. url
end
function H.apply_track_prefs(path)
    H.trk_ready, H.trk_tok = false, nil
    local saved = H.REMEMBER_TRACKS and H.trk_load()[H.trk_key(path)] or nil
    if type(saved) ~= 'table' then saved = nil end
    H.trk_saved = saved
    -- a track picked by hand in an earlier file never carries over: every file starts from automatic selection
    mp.set_property('file-local-options/aid', 'auto')
    local a = (saved and saved.a and { saved.a }) or H.PREF_AUDIO
    if a then mp.set_property('file-local-options/alang', H.mpv_langs(a)) end
    local s = saved and saved.s or nil
    if s == 'no' or (not s and H.PREF_SUB == 'off') then
        mp.set_property('file-local-options/sid', 'no')
    else
        mp.set_property('file-local-options/sid', 'auto')
        local sl = (s and { s }) or (type(H.PREF_SUB) == 'table' and H.PREF_SUB or nil)
        if sl then mp.set_property('file-local-options/slang', H.mpv_langs(sl)) end
    end
end
-- after loading: tracks that carry the language only in their title are selected here
function H.fix_tracks()
    local tl = mp.get_property_native('track-list') or {}
    local function pick(kind, codes, prop)
        if type(codes) ~= 'table' then return end
        local cur
        for _, t in ipairs(tl) do if t.type == kind and t.selected then cur = t end end
        for _, c in ipairs(codes) do
            if cur and H.lang_of(cur) == c then return end
            for _, t in ipairs(tl) do
                if t.type == kind and H.lang_of(t) == c then mp.set_property_number(prop, t.id) return end
            end
        end
    end
    local saved = H.trk_saved
    pick('audio', (saved and saved.a and { saved.a }) or H.PREF_AUDIO, 'aid')
    local s = saved and saved.s or nil
    if s ~= 'no' and not (not s and H.PREF_SUB == 'off') then
        pick('sub', (s and { s }) or (type(H.PREF_SUB) == 'table' and H.PREF_SUB or nil), 'sid')
    end
end
function H.track_changed(kind)
    if not (H.trk_ready and H.cur and H.REMEMBER_TRACKS) then return end
    if mp.get_property('path') ~= H.cur.url then return end
    local tl = mp.get_property_native('track-list') or {}
    local sel, loaded = nil, false
    for _, t in ipairs(tl) do
        if t.type == kind and t.selected then sel = t end
        if t.type == 'video' or t.type == 'audio' then loaded = true end
    end
    if not loaded then return end -- the file is being closed
    local db = H.trk_load()
    local key = H.trk_key(H.cur.url)
    local e = type(db[key]) == 'table' and db[key] or {}
    local l = sel and H.lang_of(sel)
    if kind == 'audio' then
        if not l then return end -- an untagged track gives nothing reliable to remember
        e.a = l
    else
        if sel and not l then return end
        e.s = l or 'no'
    end
    e.at = os.time()
    db[key] = e
    H.trk_saved = e
    H.trk_save()
end
mp.observe_property('aid', 'string', function() pcall(H.track_changed, 'audio') end)
mp.observe_property('sid', 'string', function() pcall(H.track_changed, 'sub') end)

-- Resume: Continue Watching (history.json) is the only resume source; mpv's watch-later is off (mpv.conf). A file
-- with a saved position (at least 10 s in, under 95 %) starts 3 s before it unless a start was given explicitly.
function H.apply_resume(path)
    local st = mp.get_property('file-local-options/start')
    if st and st ~= '' and st ~= 'none' then return end
    local w = H.watch_map[path]
    local pos, dur = w and tonumber(w.pos), w and tonumber(w.dur)
    if not pos or pos < 10 then return end
    if dur and dur > 0 and pos / dur >= 0.95 then return end
    mp.set_property('file-local-options/start', string.format('%d', math.max(0, math.floor(pos) - 3)))
end
mp.add_hook('on_load', 50, function()
    local path = mp.get_property('path')
    if not path then return end
    -- next / previous episode from the queued playlist
    local m = H.pl and H.pl.map[path]
    if m and not (H.cur and H.cur.url == path) then
        H.cur = { url = m.url, title = m.title, folder = m.folder, server = m.server }
        H.last_pos, H.last_dur = 0, 0
        playing_bookmark_url = nil
        tb.title, tb.url, tb.shown = media_display_title(m), m.url, false
        mp.set_property('force-media-title', tb.title)
        pcall(render_playback_bar)
    end
    if H.pl then
        H.next_cancel = false
        mp.set_property('keep-open', 'yes')
    end
    H.prompt_hide()
    H.first_restart = true
    if H.cur and H.cur.url == path then
        pcall(H.apply_resume, path)
        pcall(H.apply_track_prefs, path)
    end
end)
mp.register_event('file-loaded', function()
    if not H.cur then return end
    pcall(H.fix_tracks)
    pcall(H.auto_subtitles, H.cur)
    local tok = {}
    H.trk_tok = tok
    mp.add_timeout(1.5, function() if H.trk_tok == tok then H.trk_ready = true end end)
end)
mp.register_event('end-file', function() H.trk_ready, H.trk_tok = false, nil end)
mp.register_event('playback-restart', function()
    if not H.first_restart then return end
    H.first_restart = false
    local tp = mp.get_property_number('time-pos', 0)
    if H.cur and tp and tp > 8 then mp.osd_message('Resumed at ' .. H.hms(tp) .. '    [Home] Start over', 3) end
end)
-- progress is also saved when playback pauses (and every 15 s while playing, below)
mp.observe_property('pause', 'bool', function(_, p)
    if p and H.cur then pcall(H.record_progress) end
end)

load_bookmarks()
load_index()
H.load_watch()
pcall(H.pc_load)
H.reload(true)
mp.register_event('shutdown', function() if H.pc_timer then pcall(H.pc_save) end end)
-- Playback heartbeat for indexer_tsv.mjs (cache\playback_state.json): it pauses its server requests while a video is
-- loaded and exits once the player has closed. Written every 5 s, at once when playback starts or stops, and with
-- closed=true at shutdown. "at" is in ms. Written to a temporary file first, so a reader never sees half a file.
H.PB_STATE = CACHE_DIR .. '/playback_state.json'
function H.hb_write(closed)
    local playing = not closed and not mp.get_property_bool('idle-active', false)
    local tmp = H.PB_STATE .. '.tmp'
    local f = io.open(tmp, 'w')
    if not f then return end
    f:write(utils.format_json({ at = os.time() * 1000, playing = playing, closed = closed == true, pid = utils.getpid() }))
    f:close()
    if not os.rename(tmp, H.PB_STATE) then
        -- Windows: rename does not replace an existing file
        os.remove(H.PB_STATE)
        if not os.rename(tmp, H.PB_STATE) then os.remove(tmp) end
    end
end
mp.observe_property('idle-active', 'bool', function() pcall(H.hb_write, false) end)
mp.add_periodic_timer(5, function() pcall(H.hb_write, false) end)
mp.register_event('shutdown', function() pcall(H.hb_write, true) end)
mp.set_property("title", "${?media-title:${media-title} - }" .. APP_NAME)
-- Async, paged original-folder browser. State is owned by the common navigation stack.
H.browser_disabled = false
H.categories = { groups = { 'Movies', 'TV Series', 'Games', 'Software', 'Other FTP' }, items = {} }
function H.browser_active()
    if H.browser_disabled or not H.browser or view_mode ~= 'browse' then return false end
    if H.nav_page == 'folder' then return true end
    local parent = H.nav_stack[#H.nav_stack]
    return (H.popup ~= nil or H.action ~= nil) and parent and parent.page == 'folder' and parent.browser == H.browser
end
function H.browser_card(entry)
    if not entry then return nil end
    if entry.presentation ~= 'poster' then return H.bcard(entry) end
    local target = H.nav_copy(entry)
    target.url, target.isDir, target.isMedia = entry.playUrl, false, true
    local card = H.bcard(target)
    card.poster = entry
    return card
end
function H.browse_request(endpoint, payload, callback)
    local args = { 'curl.exe', '-fsS', '--max-time', '45', WORKER_URL:gsub('/resolve$', '') .. endpoint }
    if payload then
        args[#args + 1] = '-H' args[#args + 1] = 'Content-Type: application/json'
        args[#args + 1] = '--data-binary' args[#args + 1] = utils.format_json(payload)
    end
    mp.command_native_async({ name = 'subprocess', playback_only = false, capture_stdout = true, args = args }, function(ok, result)
        local data = ok and result and result.status == 0 and utils.parse_json(result.stdout or '')
        callback(type(data) == 'table' and data or { error = 'Folder worker unavailable. Retry Browse.' })
    end)
end
function H.category_bar(o, width)
    local gap, pad = 10, 36
    local n = #H.categories.groups + 1
    local cw = math.floor((width - pad * 2 - gap * (n - 1)) / n)
    for i = 1, n do
        local group = H.categories.groups[i]
        local x = pad + (i - 1) * (cw + gap)
        o[#o + 1] = H.rrect(x, 91, x + cw, 149, 8, '&H34282D&', '00')
        o[#o + 1] = H.txt(x + 12, 108, width < 850 and 13 or 18, '&HFFFFFF&', ass_escape(group or 'Browse all'), true)
        H.hits[#H.hits + 1] = { x, 91, x + cw, 149, act = 'browse-group', group = group }
    end
end
function H.browser_open(url, group, plain, saved)
    if url == GATEWAY_URL then url = nil end
    H.nav_push('folder')
    H.nav_clear_layers()
    current_url, view_mode = url or GATEWAY_URL, 'browse'
    items, selected, scroll_offset = {}, 1, 0
    search_query, search_focused = '', false
    H.browser = { url = url, group = group, plain = plain == true, sort = 'az', filter = '', page = 1 }
    if saved then
        H.browser.sort, H.browser.filter, H.browser.page = saved.sort or 'newest', saved.filter or '', saved.number or 1
        H.browser.restore = saved
    end
    update_keybindings()
    H.browser_fetch()
    return true
end
function H.browser_fetch()
    local b = H.browser
    if not b then return end
    local w, h = get_osd_size()
    b.limit = math.max(1, math.min(24, math.max(1, math.floor((h - 270) / 136)) * (w >= 900 and 2 or 1)))
    if b.group and not b.url then
        b.limit = math.max(1, math.min(48, math.floor((h - 278) / 62) * (w >= 900 and 2 or 1)))
    end
    b.loading, b.error = true, nil
    b.serial = (b.serial or 0) + 1
    local serial = b.serial
    local function accept(data)
        if b.serial ~= serial then return end
        b.loading, b.error = false, data.error
        if not data.error then
            if b.url and b.append and b.data then
                local entries = H.nav_copy(b.data.entries or {})
                for _, entry in ipairs(data.entries or {}) do entries[#entries + 1] = entry end
                b.data = data
                b.data.entries = entries
                b.append = false
            elseif b.url or data.entries then b.data = data
            else
                H.categories = data
                local entries = {}
                for _, entry in ipairs(data.items or {}) do
                    if (not b.group or entry.group == b.group) and
                        (b.filter == '' or entry.title:lower():find(b.filter:lower(), 1, true)) then entries[#entries + 1] = entry end
                end
                table.sort(entries, function(a, c) return a.title:lower() < c.title:lower() end)
                local total = #entries
                local pages = math.max(1, math.ceil(total / b.limit))
                b.page = math.min(b.page, pages)
                local shown = {}
                for i = (b.page - 1) * b.limit + 1, math.min(total, b.page * b.limit) do shown[#shown + 1] = entries[i] end
                b.data = { entries = shown, total = total, pages = pages, page = b.page, warning = data.warning }
            end
            b.page = b.data.page
        end
        if H.browser == b and H.browser_active() then
            items = b.data and b.data.entries or {}
            if not b.url then selected, scroll_offset = 1, 0 end
            if b.restore and b.data then
                selected, scroll_offset = H.saved_selection(b.restore, items)
                b.restore = nil
            end
            mp.msg.info(string.format('browse page=%d entries=%d total=%d error=%s', b.page, #items, b.data and b.data.total or 0, tostring(b.error)))
            render()
        end
    end
    render()
    H.browse_request('/browse/list', { url = b.url, group = b.group, sort = b.sort, filter = b.filter, page = b.page, limit = b.limit, plain = b.plain }, accept)
end
function H.browser_type(ch)
    local b = H.browser
    if #b.filter < 200 then b.filter = b.filter .. ch end
    b.page = 1
    if H.filter_timer then H.filter_timer:kill() end
    H.filter_timer = mp.add_timeout(0.25, function() if H.browser == b and H.browser_active() then H.browser_fetch() end end)
    render()
end
function H.browser_scroll(delta)
    local b=H.browser
    if not b or not b.url or not b.data then return false end
    local _,height=get_osd_size()
    local rows=math.max(1,math.floor((height-278)/136))
    local max_row=math.max(0,math.ceil(#(b.data.entries or {})/2)-rows)
    b.scroll=math.max(0,math.min(max_row,b.scroll or 0)+delta)
    local loaded=#(b.data.entries or {})
    if (b.scroll+rows+2)*2 >= loaded and b.page < (b.data.pages or 1) and not b.loading then
        b.page=b.page+1 b.append=true H.browser_fetch()
    end
    render()
    return true
end
function H.browser_draw()
    local b = H.browser
    local w, h = get_osd_size()
    H.L = H.layout()
    H.hits, H.phits, H.vis = {}, {}, {}
    local o = { ass_rect(0, 0, w, h, '&H161115&', '00') }
    local used, want = {}, {}
    local pr = H.popup and H.popup_rect(H.L) or nil
    local cover = H.action and { 0, 0, w, h } or pr
    H.category_bar(o, w)
    local function button(x, y, width, label, action)
        local fill = action.act == 'browse-play' and '&H1818A9&' or '&H484848&'
        o[#o + 1] = H.rrect(x, y, x + width, y + 30, 5, fill, '00')
        o[#o + 1] = H.txt(x + 9, y + 5, 15, '&HFFFFFF&', ass_escape(label), true)
        action[1], action[2], action[3], action[4] = x, y, x + width, y + 30
        H.hits[#H.hits + 1] = action
    end
    button(36, 162, 92, 'Newest', { act = 'browse-sort', sort = 'newest' })
    button(138, 162, 65, 'A-Z', { act = 'browse-sort', sort = 'az' })
    button(213, 162, 65, 'Year', { act = 'browse-sort', sort = 'year' })
    button(290, 162, math.max(100, w - 440), (b.filtering and 'Typing: ' or 'Filter: ') .. (b.filter ~= '' and b.filter or 'click to type'), { act = 'browse-filter' })
    button(w - 138, 162, 102, 'Clear', { act = 'browse-filter-clear' })
    local data = b.data or { entries = {}, total = 0, pages = 1 }
    items = data.entries
    selected = math.max(1, math.min(#items, selected))
    local note = b.error or (b.loading and 'Loading folders...') or data.warning or
        string.format('%s  |  %d items  |  Sort: %s%s', b.group or 'Browse', data.total, b.sort, b.filtering and '  |  Esc stops typing; Clear resets filter' or '')
    o[#o + 1] = H.txt(36, 201, 15, '&HDDD3DC&', ass_escape(truncate(note, math.floor((w - 72) / 8))), false)
    local cols, gap = w >= 900 and 2 or 1, 16
    local cw = math.floor((w - 72 - gap * (cols - 1)) / cols)
    local ov = 0
    if b.group and not b.url then
        if not b.loading and not b.error and #data.entries==0 then
            o[#o+1]=H.txt(36,240,17,'&HB3B3B3&',b.filter~='' and 'No matching folders' or 'No folders listed by the gateway',false)
        end
        for i, entry in ipairs(data.entries) do
            local x = 36 + (i-1)%cols * (cw+gap)
            local y = 230 + math.floor((i-1)/cols)*62
            o[#o+1]=H.rrect(x,y,x+cw,y+54,6,'&H353535&','00')
            o[#o+1]=H.txt(x+16,y+15,18,'&HFFFFFF&',ass_escape(truncate(entry.title,math.floor((cw-60)/11))),true)
            o[#o+1]=H.txt(x+cw-28,y+15,18,'&HB3B3B3&','>',true)
            H.hits[#H.hits+1]={x,y,x+cw,y+54,act='browse-open',url=entry.url,plain=entry.plain,index=i}
        end
    else
        for i, entry in ipairs(data.entries) do
            local x, y = 36 + (i - 1) % cols * (cw + gap), 230 + (math.floor((i - 1) / cols) - (b.scroll or 0)) * 136
            if y + 124 < 230 then
                -- Virtualized entries above the viewport stay in the model, not in this frame.
            elseif y + 124 > h - 48 then break
            else
            H.hits[#H.hits+1]={x,y,x+cw,y+124,act='browse-hover',hover_card=true,index=i}
            local hovered=H.browser_hover==i or H.pixel_test or (H.debug_opts and H.debug_opts.debug)
            o[#o + 1] = H.rrect(x, y, x + cw, y + 124, 8, '&H2D232A&', '00')
            if entry.isDir then H.hits[#H.hits + 1] = { x, y, x + cw, y + 124, act = 'browse-open', url = entry.url, plain = entry.plain, index=i } end
            local poster = entry.presentation == 'poster' and not entry.plain
            local textx = x + (poster and 84 or 14)
            if poster then ov = H.poster(o, used, ov, entry, x + 8, y + 8, 64, 96, cover, entry.title) end
            local tag = entry.season and ('SEASON / ' .. tostring(entry.count or '?') .. ' items') or
                (entry.isDir and ('FOLDER / ' .. tostring(entry.count or '?') .. ' items') or (entry.plain and 'FILE' or 'VIDEO'))
            o[#o + 1] = H.txt(textx, y + 9, 13, '&HACBDBD&', tag, true)
            o[#o + 1] = H.txt(textx, y + 32, 18, '&HFFFFFF&', ass_escape(truncate(entry.title, math.floor((cw - (textx - x) - 24) / 10))), true)
            if entry.isDir then
                button(textx, y + 58, 72, 'Open', { act = 'browse-open', url = entry.url, plain = entry.plain, index=i })
                if not poster and entry.episodes and #entry.episodes > 0 then
                    local titles = {}
                    for j = 1, math.min(2, #entry.episodes) do titles[#titles + 1] = entry.episodes[j].title end
                    o[#o + 1] = H.txt(textx, y + 97, 14, '&HD5CCD2&', ass_escape(truncate(table.concat(titles, ' / '), math.floor((cw - 28) / 8))), false)
                end
            end
            local ax = textx
            if hovered and not entry.plain and (poster or entry.isMedia) then
                local secondary = textx + (poster and 80 or 0)
                button(secondary, y + 58, 60, 'Info', { act = 'browse-info', index = i })
                button(secondary + 68, y + 58, 86, 'My List', { act = 'bookmark', card = H.browser_card(entry) })
            end
            if hovered and (not entry.isDir or poster) then
                local target = poster and { title = entry.title, url = entry.playUrl, isMedia = true, folder = entry.url, server = entry.server } or entry
                if entry.plain then target.isFile = true end
                local card = { kind = 'file', item = target }
                if not entry.plain and target.isMedia then
                    button(ax, y + 92, 74, 'Play', { act = 'browse-play', item = target, index=i })
                    ax = ax + 82
                end
                button(ax, y + 92, 106, 'Download', { act = 'download', card = card })
                button(ax + 114, y + 92, 98, 'Copy link', { act = 'copy', card = card })
            end
            end
        end
    end
    if b.url then
        local label = b.loading and 'Loading next entries…' or (b.page < (data.pages or 1) and 'Next A–Z entries ↓' or 'End of folder')
        o[#o+1]=H.txt(36,h-34,14,'&HB3B3B3&',label,false)
        if not b.loading and b.page < (data.pages or 1) then
            button(w-154,h-43,118,'Next', {act='browse-more'})
        end
    end
    H.prect = pr
    if H.popup and pr then H.draw_popup(H.L, pr, o, used, want) end
    H.finish(o, used, want)
    if H.debug_opts.debug then
        pcall(mp.set_property_native, 'user-data/rmm/browser', { url = current_url, page = b.page, pages = data.pages,
            count = #data.entries, total = data.total, group = b.group or '', plain = b.plain, loading = b.loading,
            sort = b.sort, error = b.error or '', filtering = b.filtering == true })
    end
end
mp.add_timeout(0.5, function()
    H.browse_request('/browse/categories', nil, function(data)
        if not data.error and data.groups then H.categories = data if active then render() end end
    end)
end)
H.external_player = (H.read_json(BOOKMARK_DIR..'/playback-engine.json') or {}).player or 'auto'
function H.external_player_name()
    local names={auto='Auto (VLC / PotPlayer)',vlc='VLC',potplayer='PotPlayer',mpv='mpv'}
    return names[H.external_player] or names.auto
end
function H.vlc_enabled() return H.external_player~='mpv' and not H.pixel_test end
function H.vlc_play(it, start, title)
    if not H.vlc_enabled() then return false end
    H.nav_push('open_with')
    H.action={kind='open_with',card=H.bcard(it)}
    H.action_draw()
    return true
end
dofile(script_dir .. '/player_ui.lua')(H, mp, {
    library=function() return active end,
    back=function() return_to_browse_from_playback() end,
}, BOOKMARK_DIR)
-- Save navigation, not the catalog. Folder contents are fetched afresh; a URL
-- identifies the selected item even when entries have been added or removed.
function H.saved_selection(frame, list)
    local index = math.min(math.max(1, frame.selected or 1), math.max(1, #list))
    for i, item in ipairs(list) do if frame.anchor and item.url == frame.anchor then index = i break end end
    return index, math.max(0, math.min(frame.scroll or 0, #list))
end
function H.route_record(s)
    local chosen = s.items and s.items[s.selected or 1]
    local r = {page=s.page, selected=s.selected, scroll=s.scroll, anchor=chosen and chosen.url,control_focus=s.control_focus}
    if s.page == 'folder' and s.browser then
        local b = s.browser
        r.url,r.group,r.plain,r.sort,r.filter,r.number=b.url,b.group,b.plain,b.sort,b.filter,b.page
    elseif s.page == 'home' or s.page == 'library' then
        r.row,r.vscroll,r.featured=s.row,s.vscroll,s.featured
        r.cols,r.hscroll={},{}
        for k,v in pairs(s.cols or {}) do r.cols[tostring(k)]=v end
        for k,v in pairs(s.hscroll or {}) do r.hscroll[tostring(k)]=v end
        r.lrow,r.lsel,r.lview,r.lfocus,r.lsort,r.lflt=s.lrow,s.lsel,s.lview,s.lfocus,s.lsort,s.lflt
    elseif s.page == 'search' then
        r.query,r.caret,r.focused=s.query,s.caret,s.focused
    elseif s.page == 'detail' then
        local target=s.popup and H.target(s.popup.card)
        if not target then return nil end
        r.anchor=target.url
    elseif s.page == 'downloads' then r.number=s.action and s.action.page
    elseif s.page ~= 'bookmarks' and s.page ~= 'settings' then return nil end -- never replay a transient action
    return r
end
function H.save_routes()
    local frames={}
    for _,frame in ipairs(H.nav_stack) do
        local r=H.route_record(frame)
        if r then frames[#frames+1]=r end
    end
    local r=H.route_record(H.nav_snapshot())
    if r then frames[#frames+1]=r end
    local file=BOOKMARK_DIR..'/browse-session.json'
    if #frames==0 or not H.write_json(file..'.new',{version=1,frames=frames}) then return end
    os.remove(file..'.bak')
    os.rename(file,file..'.bak')
    os.rename(file..'.new',file)
end
function H.restore_detail(url)
    local page, browser, query=H.nav_page,H.browser,search_query
    local deadline=mp.get_time()+5
    local function find_card()
        if H.nav_page~=page or H.browser~=browser or search_query~=query then return end
        local hits=H.browser_active() and H.hits or H.phits
        for _,h in ipairs(hits or {}) do
            local row,index=h.r,h.i
            if h.act=='browse-info' then row,index=-1,h.index end
            if row and index then
                local target=H.target(H.card_at(row,index))
                if target and target.url==url then
                    H.open_popup({h[1],h[2],h[3],h[4],r=row,i=index},true)
                    return
                end
            end
        end
        if mp.get_time()<deadline then mp.add_timeout(0.15,find_card) end
    end
    find_card()
end
function H.restore_routes()
    local file=BOOKMARK_DIR..'/browse-session.json'
    local session=H.read_json(file) or H.read_json(file..'.bak')
    if type(session)~='table' or session.version~=1 or type(session.frames)~='table' then return end
    for i,r in ipairs(session.frames) do
        if r.page=='folder' and (not r.url or is_server_host(r.url:match('^http://([^/:]+)/'))) then
            H.browser_open(r.url,r.group,r.plain,r)
        elseif r.page=='home' or r.page=='library' then
            if r.page=='library' then H.nav_section('library') end
            H.row,H.vscroll,H.feat_idx=r.row or 0,r.vscroll or 0,r.featured or 1
            -- JSON object keys are strings; layout indexes rows by number.
            H.cols,H.hscroll={},{}
            for k,v in pairs(r.cols or {}) do if tonumber(k) then H.cols[tonumber(k)]=v end end
            for k,v in pairs(r.hscroll or {}) do if tonumber(k) then H.hscroll[tonumber(k)]=v end end
            H.lrow0,H.lsel,H.lview,H.lfocus,H.lsort,H.lflt=r.lrow or 0,r.lsel or 1,r.lview or 'home',r.lfocus or 'grid',r.lsort or 'recent',r.lflt or {}
        elseif r.page=='bookmarks' then
            open_bookmarks()
            selected,scroll_offset=H.saved_selection(r,items)
        elseif r.page=='search' then
            H.start_search(r.query or '')
            caret_pos=math.min(r.caret or #search_query,#search_query)
            search_focused=r.focused
            H.restore_search=r
        elseif r.page=='detail' and i==#session.frames then H.restore_detail(r.anchor)
        elseif r.page=='downloads' then H.action_open('downloads') H.action.page=r.number
        elseif r.page=='settings' then H.open_settings() end
        H.control_focus = r.control_focus
    end
    render()
end
H.go_home()
-- Browsing state is intentionally session-only; startup always opens Home.
mp.add_timeout(0.15, sync_uosc)

-- Playback progress for Continue Watching (own history.json)
mp.observe_property("time-pos", "number", function(_, v) if v and H.cur then H.last_pos = v end end)
mp.observe_property("duration", "number", function(_, v) if v and H.cur then H.last_dur = v end end)
mp.add_periodic_timer(15, function()
    if H.cur and not mp.get_property_bool("pause", false) then pcall(H.record_progress) end
end)
-- Pick up new home.json written by home_builder.mjs (mtime check only)
mp.add_periodic_timer(20, function()
    if H.reload(false) and active and view_mode == "home" then render() end
end)
-- Settings saved meanwhile (gear or Start menu) restart the player; the unreachable panel follows the indexer
mp.add_periodic_timer(2, function()
    pcall(H.check_config)
    if active and view_mode == "home" and (not H.data or H.net_panel) then
        local was = H.index_failed()
        load_index()
        if H.index_failed() ~= was then render() end
    end
end)
