"""Pixel-space rendering contracts, including resize and DPI invariance."""
from pathlib import Path
import json
from lupa import luajit21

module = (Path(__file__).resolve().parents[1] / 'rmm-flix/scripts/ui_pixels.lua').as_posix()
lua = luajit21.LuaRuntime()
lua.execute('MODULE = ' + json.dumps(module))
lua.execute(r'''
local dimensions={w=1920,h=1080}
local function overlay()
    return {data='',update=function(self) assert(self.res_x==dimensions.w and self.res_y==dimensions.h) end,remove=function() end}
end
local mp={get_property_native=function() return dimensions end,get_property_number=function() return 1.25 end,
    create_osd_overlay=overlay,get_mouse_pos=function() return 800,600 end}
local H={}
local a,b=dofile(MODULE)(H,mp,overlay(),overlay())
local source=[=[{\pos(10.4,20.6)\fs17\c&HAAAAAA&\blur1\be1}Title 2026{\p1}m 1 2 l 3 4{\p0}]=]
for _,size in ipairs({{1920,1080,17,26,56},{2560,1440,23,35,75},{3840,2160,34,52,112}}) do
    dimensions.w,dimensions.h=size[1],size[2]
    assert(H.pixel(17)==size[3] and H.pixel(26)==size[4] and H.pixel(56)==size[5])
    a.data=source a:update()
    assert(a.data:find('Title 2026',1,true))
    assert(not a.data:find([=[\blur]=],1,true) and not a.data:find([=[\be]=],1,true))
    assert(a.data:find([=[\c&HB3B3B3&]=],1,true))
    local rendered=a.data a:update() assert(a.data==rendered,'repeated redraw scaled twice')
    local x,y=mp.get_mouse_pos() assert(math.abs(x*H.pixel_scale()-800)<0.001 and math.abs(y*H.pixel_scale()-600)<0.001)
    local w,h=H.logical_size() assert(w==1920 and h==1080)
end
assert(a.data:find([=[\pos(21,41)]=],1,true) and a.data:find('m 2 4 l 6 8',1,true))
-- DPI is not multiplied again: osd-dimensions already contains physical pixels.
for _,dpi in ipairs({1,1.25,1.5,2}) do mp.get_property_number=function() return dpi end assert(H.pixel_scale()==2) end
a:remove() assert(not H.pixel_overlays[1].live)
assert(H.font_size(10)==14 and H.font_size(15)==17)
''')
print('ASS pixels: 1080p/1440p/4K sizes, native resolution, resize, no double scaling, mouse alignment, DPI invariance: PASS')
