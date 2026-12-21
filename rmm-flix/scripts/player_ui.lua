-- Playback-only policy. Keep library layout/track selection in dhakaflix.lua.
return function(H, mp, cb, data_dir)
    local utils = require('mp.utils')
    local file = data_dir .. '/player-settings.json'
    local f = io.open(file, 'rb')
    local prefs = f and utils.parse_json(f:read('*a')) or {}
    if f then f:close() end
    if type(prefs) ~= 'table' then prefs = {} end
    prefs.size = math.max(20, math.min(90, tonumber(prefs.size) or 46))
    prefs.position = math.max(0, math.min(100, tonumber(prefs.position) or 100))
    prefs.delay = math.max(-60, math.min(60, tonumber(prefs.delay) or 0))
    local bindings, timer, pending = {}, nil, false
    local function uosc(name, ...) mp.commandv('script-message-to', 'uosc', name, ...) end
    local function save()
        local tmp = file .. '.tmp'
        local out, err = io.open(tmp, 'wb')
        if not out then mp.msg.error('player settings: '..tostring(err)) return end
        out:write(utils.format_json(prefs)) out:close()
        -- Windows rename does not replace an existing destination.
        os.remove(file)
        local ok, why = os.rename(tmp, file)
        if not ok then mp.msg.error('player settings rename: '..tostring(why)) end
    end
    function H.player_apply()
        -- mpv subtitle/OSD font units use a 720-line reference, not physical pixels.
        mp.set_property('sub-font', 'Segoe UI Semibold')
        mp.set_property_number('sub-font-size', prefs.size)
        mp.set_property_number('sub-scale', 2/3)
        mp.set_property('sub-color', '#FFFFFFFF')
        mp.set_property('sub-border-color', '#FF000000')
        mp.set_property_number('sub-border-size', 2)
        mp.set_property_number('sub-shadow-offset', 1)
        mp.set_property_number('sub-margin-y', 40)
        mp.set_property_number('sub-pos', prefs.position)
        mp.set_property_number('sub-delay', prefs.delay)
        mp.set_property('osd-font', 'Segoe UI Semibold')
        mp.set_property_number('osd-font-size', 31)
        mp.set_property_number('osd-border-size', 1.5)
        mp.set_property_number('osd-duration', 1000)
        mp.set_property_number('volume-max', 130)
        mp.set_property('video-unscaled', 'no')
        mp.set_property_bool('keepaspect', true)
        mp.set_property_number('panscan', 0)
        mp.set_property_number('cursor-autohide', 2000)
    end
    function H.player_scale()
        local _, height = H.physical_size()
        local unit = math.max(1, height / 1080)
        local dpi = mp.get_property_number('display-hidpi-scale', 1) or 1
        local opts = mp.get_property_native('options/script-opts') or {}
        -- uosc also multiplies by OS DPI. Cancel it exactly once, in both modes.
        local values = {scale=unit/dpi, scale_fullscreen=unit/dpi, font_scale=1.15,
            text_border=1.5, timeline_size=40, controls_size=40, volume_step=5, opacity='controls=0.85',
            flash_duration=1400, destination_time='total', autohide='yes',
            controls='play-pause,command:skip_previous:script-message-to dhakaflix rmm-player prev?Previous episode,command:skip_next:script-message-to dhakaflix rmm-player next?Next episode,gap,subtitles,command:format_size:script-message-to dhakaflix rmm-player subtitles?Subtitle appearance,audio,space,speed,gap,fullscreen',
            color='foreground=e51414,foreground_text=ffffff,background=141414,background_text=ffffff,curtain=141414,match=e51414'}
        local changed=false
        for k,v in pairs(values) do
            local key,value='uosc-'..k,tostring(v)
            if opts[key]~=value then opts[key]=value changed=true end
        end
        -- osd-dimensions also changes when margins animate. Do not rebuild uosc
        -- controls for those events when the physical size/DPI is unchanged.
        if changed then mp.set_property_native('options/script-opts', opts) end
        mp.set_property_native('user-data/rmm/player', {height=height, unit=unit, dpi=dpi,
            scale=values.scale, control_text_px=math.floor(20*values.font_scale*unit), subtitle_px=prefs.size*unit, preferences=prefs})
    end
    local function command(action) return {'script-message-to','dhakaflix','rmm-player',action} end
    local function menu(title, items, kind)
        uosc('open-menu', utils.format_json({type=kind or 'rmm-player',title=title,items=items,
            on_close=kind=='rmm-back' and command('cancel-back') or nil}))
    end
    function H.player_back()
        if pending then pending=false uosc('close-menu','rmm-back') return end
        local dirty = H.cur and (H.last_dur or 0)>=60 and (H.last_pos or 0)>=2 and
            math.abs((H.last_pos or 0)-(H.player_saved_url==H.cur.url and H.player_saved_pos or 0))>=1
        local downloading=false
        for _,job in ipairs(H.download_jobs()) do
            if job.status=='downloading' or job.status=='checking' or job.status=='queued' or job.status=='paused' then downloading=true break end
        end
        if dirty or downloading then
            pending=true
            menu('Back to library? Progress is saved; downloads continue.',{
                {title='Save and return to library',value=command('confirm-back')},
                {title='Keep watching',value=command('cancel-back')}},'rmm-back')
        else cb.back() end
    end
    function H.player_reveal()
        if cb.library() then return end
        mp.set_property_number('user-data/rmm/player-last-reveal',mp.get_time())
        if timer then timer:kill() end
        uosc('set-min-visibility','1','timeline,controls')
        timer=mp.add_timeout(3,function() timer=nil uosc('set-min-visibility','0','timeline,controls') end)
    end
    function H.player_action(action)
        if cb.library() then return end
        if action=='back' then H.player_back()
        elseif action=='confirm-back' then pending=false pcall(H.record_progress) uosc('close-menu','rmm-back') cb.back()
        elseif action=='cancel-back' then pending=false uosc('close-menu','rmm-back')
        elseif action=='next' then H.series_step(1)
        elseif action=='prev' then H.series_step(-1)
        elseif action=='subtitles' then
            local tracks=mp.get_property_native('track-list') or {}
            local items={{title='Size + 2',value=command('size-up')},{title='Size - 2',value=command('size-down')},
                {title='Position: bottom',value=command('pos-bottom')},{title='Position: raised',value=command('pos-raised')},
                {title='Position: top',value=command('pos-top')},{title='Toggle subtitles (V)',value={'cycle','sub-visibility'}}}
            for _,t in ipairs(tracks) do if t.type=='sub' then items[#items+1]={title=t.title or t.lang or ('Track '..t.id),value={'set','sid',tostring(t.id)}} end end
            menu('Subtitles — '..prefs.size..' px at 1080p',items)
        elseif action=='help' then
            local items={}
            for _,s in ipairs({'Space — Pause','Left / Right — Seek 10 seconds','Up / Down / Wheel — Volume 5%',
                'F / double-click — Fullscreen','M — Mute','N / P — Next / previous episode','S — Screenshot',
                '[ / ] — Playback speed','J / V — Subtitle menu / visibility','L / C — Cycle audio',
                'Z / X — Subtitle delay - / + 0.1 seconds','I — Playback information','Esc / Backspace — Back to library',
                'Ctrl+J — Downloads','? / F1 — This help'}) do items[#items+1]={title=s,selectable=false} end
            menu('RMM Flix — Player shortcuts',items)
        else
            if action=='size-up' then prefs.size=math.min(90,prefs.size+2)
            elseif action=='size-down' then prefs.size=math.max(20,prefs.size-2)
            elseif action=='pos-top' then prefs.position=0
            elseif action=='pos-raised' then prefs.position=85
            elseif action=='pos-bottom' then prefs.position=100
            elseif action=='delay-minus' then prefs.delay=math.max(-60,prefs.delay-0.1)
            elseif action=='delay-plus' then prefs.delay=math.min(60,prefs.delay+0.1)
            else return end
            save() H.player_apply() H.player_scale()
            mp.osd_message(string.format('Subtitles: %d px, position %d%%, delay %.1f s',prefs.size,prefs.position,prefs.delay),1)
        end
        mp.msg.info('action=player-'..action..' ok')
    end
    function H.player_bind()
        for _,n in ipairs(bindings) do mp.remove_key_binding(n) end
        bindings={}
        if cb.library() then
            if timer then timer:kill() timer=nil end
            uosc('set-min-visibility','0','timeline,controls')
            uosc('close-menu','rmm-player') uosc('close-menu','rmm-back') pending=false
            return
        end
        local function bind(k, fn, repeatable)
            local n='rmm-player-'..k bindings[#bindings+1]=n
            H.bind_ui(mp.add_forced_key_binding,k,n,fn,{repeatable=repeatable or false})
        end
        local function notice(text)
            mp.osd_message(mp.get_property('osd-ass-cc/0','')..'{\\fad(80,180)}'..text..mp.get_property('osd-ass-cc/1',''),1)
        end
        local function volume(v)
            mp.set_property_number('volume',math.max(0,math.min(130,mp.get_property_number('volume',100)+v)))
            uosc('flash-elements','volume')
            notice(string.format('Volume %d%%',mp.get_property_number('volume',100)))
        end
        bind('ESC',H.player_back) bind('BS',H.player_back)
        for _,k in ipairs({'UP','WHEEL_UP'}) do bind(k,function() volume(5) end,true) end
        for _,k in ipairs({'DOWN','WHEEL_DOWN'}) do bind(k,function() volume(-5) end,true) end
        local function seek(seconds)
            mp.commandv('seek',tostring(seconds),'relative+exact')
            mp.add_timeout(0.05,function() notice(mp.get_property_osd('time-pos','0:00')..' / '..mp.get_property_osd('duration','0:00')) end)
        end
        bind('LEFT',function() seek(-10) end,true)
        bind('RIGHT',function() seek(10) end,true)
        for key,factor in pairs({['[']=1/1.1,[']']=1.1}) do
            local rate=factor
            bind(key,function()
                mp.set_property_number('speed',math.max(0.1,math.min(4,mp.get_property_number('speed',1)*rate)))
                notice(string.format('Speed %.2fx',mp.get_property_number('speed',1)))
            end,true)
        end
        for _,k in ipairs({'?','F1'}) do bind(k,function() H.player_action('help') end) end
        bind('j',function() H.player_action('subtitles') end)
        for _,k in ipairs({'l','c'}) do bind(k,function() mp.commandv('osd-msg','cycle','aid') end) end
        bind('z',function() H.player_action('delay-minus') end,true)
        bind('x',function() H.player_action('delay-plus') end,true)
        bind('MBTN_LEFT_DBL',function() mp.commandv('cycle','fullscreen') end)
        H.player_reveal()
    end
    mp.register_script_message('rmm-player',function(action)
        local ok,err=xpcall(function() H.player_action(action) end,debug.traceback)
        if not ok then mp.msg.error('action=player-'..tostring(action)..' err '..tostring(err)) end
    end)
    mp.observe_property('osd-dimensions','native',function() H.player_scale() end)
    mp.observe_property('display-hidpi-scale','native',function() H.player_scale() end)
    mp.register_event('file-loaded',function() H.player_apply() H.player_scale() end)
    H.player_apply()
end
