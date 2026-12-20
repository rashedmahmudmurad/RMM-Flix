-- Design units for layout; integer physical pixels for ASS glyphs and bitmap rasters.
return function(H, mp, main, playback)
    function H.physical_size()
        local d = mp.get_property_native('osd-dimensions') or {}
        local w,h=d.w or mp.get_property_number('osd-width') or 0,d.h or mp.get_property_number('osd-height') or 0
        return math.floor((w>100 and w or 1280)+0.5),math.floor((h>100 and h or 720)+0.5)
    end
    function H.pixel_scale()
        if H.pixel_test then return 1 end
        local _,h = H.physical_size() return math.max(1,h/1080)
    end
    function H.pixel(v) return math.floor(v*H.pixel_scale()+0.5) end
    function H.logical_size()
        local w,h = H.physical_size() local u = H.pixel_scale()
        return math.floor(w/u+0.5),math.floor(h/u+0.5)
    end
    function H.font_size(fs)
        if fs>=14 and fs<=16 then return 17 end
        return math.max(14,fs)
    end
    function H.ink(col)
        local b,g,r = col:match('&H(%x%x)(%x%x)(%x%x)&')
        if not b then return col end
        b,g,r = tonumber(b,16),tonumber(g,16),tonumber(r,16)
        if math.max(b,g,r)-math.min(b,g,r)<50 and math.min(b,g,r)>=100 and math.max(b,g,r)<244 then return '&HB3B3B3&' end
        return col
    end
    function H.pixel_ass(data)
        local drawing = false
        local function numbers(s) return (s:gsub('%-?%d+%.?%d*',function(n) return tostring(H.pixel(tonumber(n))) end)) end
        data = data:gsub('\\blur[%d%.]+',''):gsub('\\be%d+','')
        data = data:gsub('({[^}]*})([^{}]*)',function(tags,body)
            local p = tags:match('\\p(%d+)') if p then drawing = tonumber(p)>0 end
            tags = tags:gsub('\\pos%(([^)]+)%)',function(c) return '\\pos('..numbers(c)..')' end)
            tags = tags:gsub('\\fs(%d+%.?%d*)',function(n) return '\\fs'..H.pixel(math.max(14,tonumber(n))) end)
            for _,name in ipairs({'bord','shad','fsp'}) do
                tags = tags:gsub('\\'..name..'(%-?%d+%.?%d*)',function(n) return '\\'..name..H.pixel(tonumber(n)) end)
            end
            if not drawing then tags = tags:gsub('(\\[1]?c)(&H%x+&)',function(prefix,col) return prefix..H.ink(col) end) end
            return tags..(drawing and numbers(body) or body)
        end)
        return '{\\fnSegoe UI\\bord0\\shad0}'..data:gsub('\n','\n{\\fnSegoe UI\\bord0\\shad0}')
    end
    H.pixel_overlays = {}
    function H.pixel_overlay(ov)
        local state={}
        local function update()
            if ov.data~=state.rendered then state.source=ov.data end
            ov.res_x,ov.res_y=H.physical_size()
            ov.data=H.pixel_ass(state.source or '')
            state.rendered,state.live=ov.data,true
            local result=ov:update()
            if H.debug_opts and H.debug_opts.debug then
                local w,h=H.physical_size() local aligned=true local count=0
                for _,view in ipairs(H.pixel_overlays) do
                    if view.live then count=count+1 aligned=aligned and view.overlay.res_x==w and view.overlay.res_y==h end
                end
                mp.set_property_native('user-data/rmm/pixels',{width=w,height=h,unit=H.pixel_scale(),aligned=aligned,overlays=count,
                    body=H.pixel(17),card=H.pixel(17),row=H.pixel(26),hero=H.pixel(56),minimum=H.pixel(14)})
            end
            return result
        end
        local function remove() state.live=false return ov:remove() end
        local proxy=setmetatable({}, {__index=function(_,key)
            if key=='update' then return update elseif key=='remove' then return remove else return ov[key] end
        end,__newindex=function(_,key,value) ov[key]=value end})
        state.overlay=proxy H.pixel_overlays[#H.pixel_overlays+1]=state return proxy
    end
    main,playback=H.pixel_overlay(main),H.pixel_overlay(playback)
    local create=mp.create_osd_overlay
    mp.create_osd_overlay=function(...) return H.pixel_overlay(create(...)) end
    local mouse=mp.get_mouse_pos
    mp.get_mouse_pos=function() local x,y=mouse() if x==nil or y==nil then return x,y end local u=H.pixel_scale() return x/u,y/u end
    function H.pixel_mouse(pos)
        local out={} for k,v in pairs(pos) do out[k]=v end
        if out.x then out.x=out.x/H.pixel_scale() end if out.y then out.y=out.y/H.pixel_scale() end return out
    end
    function H.raster_need(it,w,h)
        H.raster_sizes=H.raster_sizes or {}
        local entry=H.raster_sizes[it.url] or {w=0,h=0,sizes={}}
        local pw,ph=H.pixel(w),H.pixel(h)
        entry.w,entry.h=math.max(entry.w,pw),math.max(entry.h,ph)
        entry.sizes[pw..'x'..ph]={w=pw,h=ph}
        H.raster_sizes[it.url]=entry
    end
    return main,playback
end
