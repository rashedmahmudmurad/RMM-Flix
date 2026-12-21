"""Playback confirmation rules and option isolation using the production Lua module."""
from pathlib import Path
import tempfile
from lupa import luajit21

root = Path(__file__).resolve().parents[1]
lua = luajit21.LuaRuntime()
lua.globals().MODULE = (root / 'rmm-flix/scripts/player_ui.lua').as_posix()
lua.globals().DATA = tempfile.mkdtemp(prefix='rmm-policy-').replace('\\', '/')
lua.execute(r'''
props={['options/script-opts']={['other-script-setting']='keep'},['display-hidpi-scale']=1.25}
commands={} keys={} jobs={} saves=0 backs=0 library=false option_writes=0
package.preload['mp.utils']=function() return {parse_json=function() return {} end,format_json=function(t)return t end} end
mp={msg={info=function()end,error=error},
 get_time=function()return 0 end,
 commandv=function(...) commands[#commands+1]={...} end,
 get_property_native=function(k)return props[k]end,
 get_property=function(k,d)return props[k] or d end,
 get_property_number=function(k,d)return props[k] or d end,
 get_property_bool=function(k,d)if props[k]==nil then return d end return props[k]end,
 set_property_native=function(k,v)props[k]=v if k=='options/script-opts' then option_writes=option_writes+1 end end,set_property=function(k,v)props[k]=v end,
 set_property_bool=function(k,v)props[k]=v end,set_property_number=function(k,v)props[k]=v end,
 add_timeout=function(s,fn)return {kill=function()end}end,
 observe_property=function()end,register_event=function()end,register_script_message=function()end,
 remove_key_binding=function(n)keys[n]=nil end,add_forced_key_binding=function(k,n,fn)keys[n]=fn end,
 osd_message=function()end}
H={physical_size=function()return 2560,1440 end,download_jobs=function()return jobs end,
 record_progress=function()saves=saves+1 end,bind_ui=function(f,...)f(...)end,series_step=function()end}
dofile(MODULE)(H,mp,{library=function()return library end,back=function()backs=backs+1 end},DATA)
H.player_scale()
assert(props['options/script-opts']['other-script-setting']=='keep')
assert(math.abs(tonumber(props['options/script-opts']['uosc-scale'])-1440/1080/1.25)<0.00001)
H.player_scale() assert(option_writes==1,'margin-only notifications must not rebuild controls')
H.physical_size=function()return 3840,2160 end H.player_scale()
assert(math.abs(tonumber(props['options/script-opts']['uosc-scale'])*1.25-2)<0.00001,'4K scaling')
H.player_back() assert(backs==1,'clean playback must not prompt')
H.cur={url='episode'} H.last_dur=3600 H.last_pos=100
H.player_back() assert(backs==1,'dirty resume must prompt')
assert(commands[#commands][3]=='open-menu')
assert(commands[#commands][4].type=='rmm-back')
H.player_action('cancel-back') assert(backs==1)
H.player_back() H.player_action('confirm-back') assert(backs==2 and saves==1)
H.player_saved_url='episode' H.player_saved_pos=100
H.player_back() assert(backs==3,'saved position must not prompt')
jobs={{status='downloading'}} H.player_back() assert(backs==3,'active download must prompt')
H.player_action('cancel-back')
jobs={{status='checking'}} H.player_back() assert(backs==3,'download preflight must prompt')
H.player_action('cancel-back') jobs={}
H.player_saved_url='different-episode' H.player_back() assert(backs==3,'other title position cannot count as saved')
H.player_action('cancel-back') H.cur=nil
H.player_bind() assert(keys['rmm-player-j'] and keys['rmm-player-BS'])
library=true H.player_bind() assert(next(keys)==nil,'playback bindings must not leak into library')
''')
print('PASS playback: clean/dirty/confirmed/cancelled back, downloads, per-title resume, DPI, option isolation, binding cleanup')
