// Real mpv/uosc playback captures and assertions; authored media, never copyrighted downloads.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {spawnSync} from 'node:child_process';
import assert from 'node:assert/strict';
const root=process.cwd(), label=process.argv[2]||'before';
assert.ok(['before','after'].includes(label));
const tmp=fs.mkdtempSync(path.join(os.tmpdir(),'rmm-player-'));
const env={...process.env,DFX_DATA_DIR:path.join(tmp,'data'),DFX_CACHE_DIR:path.join(tmp,'cache'),DFX_HOME_DIR:path.join(tmp,'home')};
for(const p of [env.DFX_DATA_DIR,env.DFX_CACHE_DIR,env.DFX_HOME_DIR])fs.mkdirSync(p,{recursive:true});
const out=path.join(root,'docs/images/step7b');fs.mkdirSync(out,{recursive:true});
const ff=spawnSync('powershell.exe',['-NoProfile','-Command','(Get-Command ffmpeg).Source'],{encoding:'utf8'}).stdout.trim();
fs.writeFileSync(path.join(tmp,'episode.srt'),'1\n00:00:00,000 --> 00:00:15,000\nRMM Flix — readable subtitles\n');
function run(exe,args){const p=spawnSync(exe,args,{stdio:'ignore',timeout:60000,env});assert.equal(p.status,0,String(p.error||exe));}
run(ff,['-v','error','-f','lavfi','-i','testsrc2=size=1280x720:rate=24','-t','16','-c:v','libx264','-preset','ultrafast','-crf','28','-pix_fmt','yuv420p',path.join(tmp,'plain.mp4')]);
run(ff,['-v','error','-i',path.join(tmp,'plain.mp4'),'-i',path.join(tmp,'episode.srt'),'-map','0:v','-map','1:0','-c','copy',path.join(tmp,'embedded.mkv')]);
fs.copyFileSync(path.join(tmp,'plain.mp4'),path.join(tmp,'episode.mp4'));
const config=path.join(tmp,'config');fs.mkdirSync(config,{recursive:true});
fs.cpSync('packaging/out/work/RMMFlix/app/config/scripts',path.join(config,'scripts'),{recursive:true});
fs.cpSync('packaging/out/work/RMMFlix/app/config/script-opts',path.join(config,'script-opts'),{recursive:true});
fs.cpSync('packaging/out/work/RMMFlix/app/config/fonts',path.join(config,'fonts'),{recursive:true});
fs.copyFileSync('packaging/config/mpv.conf',path.join(config,'mpv.conf'));
fs.copyFileSync('packaging/config/input.conf',path.join(config,'input.conf'));
if(label==='after')fs.copyFileSync('packaging/config/thumbfast.conf',path.join(config,'script-opts/thumbfast.conf'));
if(label==='after') run('powershell.exe',['-NoProfile','-ExecutionPolicy','Bypass','-File','packaging/patch-uosc.ps1','-MainLua',path.join(config,'scripts/uosc/main.lua')]);
// Test-only instrumentation runs INSIDE uosc, exposing its actual computed metrics.
fs.appendFileSync(path.join(config,'scripts/uosc/main.lua'),`\nmp.add_periodic_timer(0.1,function()
mp.set_property_native('user-data/rmm/uosc-probe',{scale=state.scale,font=Elements.timeline and Elements.timeline.font_size or 0,
controls=Elements.controls and Elements.controls.min_visibility or 0,volume=Elements.volume and Elements.volume:get_visibility() or 0,thumbnail=thumbnail.disabled==false}) end)\n`);
let script=path.join(root,'rmm-flix/scripts/dhakaflix.lua');
if(label==='before'){
 const baseline=path.join(tmp,'baseline');fs.mkdirSync(baseline);
 for(const name of ['dhakaflix.lua','ui_pixels.lua']){
  const p=spawnSync('C:/Program Files/Git/cmd/git.exe',['show',`b59d89d:rmm-flix/scripts/${name}`]);assert.equal(p.status,0);fs.writeFileSync(path.join(baseline,name),p.stdout);
 }
 for(const name of ['mpv.conf','input.conf']){const p=spawnSync('C:/Program Files/Git/cmd/git.exe',['show',`b59d89d:packaging/config/${name}`]);assert.equal(p.status,0);fs.writeFileSync(path.join(config,name),p.stdout);}
 script=path.join(baseline,'dhakaflix.lua');
}
for(const height of [1080,1440]){
 const width=height===1080?1920:2560;
 const target=path.join(out,`${label}-${width}x${height}` ).replaceAll('\\','/');
 const probe=path.join(tmp,`probe-${height}.lua`);
 fs.writeFileSync(probe,`local u=require('mp.utils')
local results={}
local thumbfile
mp.register_script_message('thumbfast-info',function(json) local t=u.parse_json(json) or {} thumbfile=t.thumbnail end)
local function tracks() local n=0 for _,t in ipairs(mp.get_property_native('track-list') or {}) do if t.type=='sub' then n=n+1 end end return n end
local function output() local f=assert(io.open([[${target}.json]],'w'));f:write(u.format_json({osd=mp.get_property_native('osd-dimensions'),tracks=mp.get_property_native('track-list'),settings=mp.get_property_native('user-data/rmm/player'),checks=results}));f:close() end
local function check(n,ok) results[#results+1]={name=n,pass=not not ok}; mp.msg.info((ok and 'PASS ' or 'FAIL ')..n) end
mp.add_timeout(1,function() mp.commandv('keypress','g');mp.commandv('mouse','500','300') end)
mp.add_timeout(2,function() mp.commandv('script-message-to','uosc','flash-elements','timeline,controls,volume');mp.commandv('mouse','600','350') end)
${label==='after'?`mp.add_timeout(2.6,function() mp.commandv('mouse','${Math.floor(width/2)}','${height-20}') end)`:''}
mp.add_timeout(2.5,function()
 local d=mp.get_property_native('osd-dimensions') or {}; check('native ${width}x${height}',d.w==${width} and d.h==${height})
 mp.commandv('screenshot-to-file',[[${target}.png]],'window')
 ${label==='after'?`check('no extra top margin',mp.get_property_number('video-margin-ratio-top')==0)
 check('volume limit',mp.get_property_number('volume-max')==130)
 check('subtitle font',mp.get_property('sub-font')=='Segoe UI Semibold')
 check('subtitle size',mp.get_property_number('sub-font-size')==46)
 check('embedded MKV subtitle selected',tracks()==1 and mp.get_property('sid')=='1')
 local metrics=mp.get_property_native('user-data/rmm/uosc-probe') or {}
 check('uosc scale',math.abs((metrics.scale or 0)-${height/1080})<0.01)
 check('uosc minimum text', (metrics.font or 0)>=16*${height/1080})
 mp.commandv('keypress','UP')
 mp.commandv('keypress','v');mp.commandv('keypress','v')
 `:''}
 output()
end)
${label==='after'?`mp.add_timeout(3.7,function()
 local f=thumbfile and io.open(thumbfile..'.bgra','rb');check('seek hover produces thumbnail',f~=nil);if f then f:close() end
 mp.commandv('screenshot-to-file',[[${target}-thumbnail.png]],'window');mp.commandv('mouse','600','350');mp.commandv('keypress','?')
end)`:''}
mp.add_timeout(3.95,function() ${label==='after'?`check('volume step',mp.get_property_number('volume')==105);mp.commandv('screenshot-to-file',[[${target}-help.png]],'window')`:''} end)
mp.add_timeout(4.2,function() ${label==='after'?`mp.commandv('keypress','ESC')`:''} end)
${label==='after'?`
mp.add_timeout(4.4,function()
 check('Esc closes help without stopping',mp.get_property('path')~=nil)
 mp.commandv('loadfile',[[${path.join(tmp,'plain.mp4').replaceAll('\\','/')}]] )
end)
mp.add_timeout(5.3,function()
 check('MP4 without subtitles',tracks()==0 and mp.get_property_native('video-params')~=nil)
 mp.commandv('screenshot-to-file',[[${target}-mp4.png]],'window')
 mp.commandv('loadfile',[[${path.join(tmp,'episode.mp4').replaceAll('\\','/')}]] )
end)
mp.add_timeout(6.2,function()
 check('external same-folder SRT',tracks()==1 and mp.get_property_native('video-params')~=nil)
 mp.commandv('screenshot-to-file',[[${target}-srt.png]],'window')
 mp.commandv('script-message-to','dhakaflix','rmm-player','size-up')
end)
mp.add_timeout(6.8,function()
 check('subtitle setting applied',mp.get_property_number('sub-font-size')==48)
 mp.commandv('script-message-to','dhakaflix','rmm-player','size-down')
 mp.commandv('mouse','800','400')
end)
mp.add_timeout(7.2,function()
 mp.commandv('loadfile',[[${path.join(tmp,'embedded.mkv').replaceAll('\\','/')}]] )
end)
mp.add_timeout(8,function()
 check('subtitle setting next video',mp.get_property_number('sub-font-size')==46)
 local f=io.open([[${env.DFX_DATA_DIR.replaceAll('\\','/')}]]..'/player-settings.json','rb');check('subtitle settings saved',f~=nil);if f then f:close() end
 mp.commandv('keypress','UP')
end)
mp.add_timeout(9.7,function()
 local p=mp.get_property_native('user-data/rmm/uosc-probe') or {};check('volume fades within 1.5 seconds',p.volume==0)
 mp.set_property_bool('fullscreen',false);mp.set_property('geometry','1360x800')
end)
mp.add_timeout(10.5,function()
 local p=mp.get_property_native('user-data/rmm/uosc-probe') or {};local d=mp.get_property_native('osd-dimensions') or {}
 check('live resize 1360x800',d.w==1360 and d.h==800 and math.abs((p.scale or 0)-1)<0.01 and p.font>=16)
 mp.set_property('geometry','${width}x${height}');mp.set_property_bool('fullscreen',${height===1440?'true':'false'})
end)
mp.add_timeout(11.4,function()
 local p=mp.get_property_native('user-data/rmm/uosc-probe') or {};local d=mp.get_property_native('osd-dimensions') or {}
 check('live resize restored',d.w==${width} and d.h==${height} and math.abs((p.scale or 0)-${height/1080})<0.01)
 mp.commandv('mouse','800','400')
end)
local function finish_idle_test()
 local elapsed=mp.get_time()-mp.get_property_number('user-data/rmm/player-last-reveal',0)
 if elapsed<3.15 then mp.add_timeout(3.2-elapsed,finish_idle_test) return end
 check('title hides after three seconds',not mp.get_property_bool('user-data/rmm/player-title-visible'))
 local p=mp.get_property_native('user-data/rmm/uosc-probe') or {};check('controls release after three seconds',p.controls==0)
 mp.commandv('keypress','BS')
 mp.add_timeout(0.5,function() check('Backspace stops and returns',mp.get_property('path')==nil);output();mp.commandv('quit') end)
end
mp.add_timeout(15,finish_idle_test)
mp.add_timeout(25,function()mp.msg.error('FAIL timed out waiting for stable pointer after resize');mp.commandv('quit','2')end)
`:`mp.add_timeout(5,function() output();mp.commandv('quit') end)`}
`);
 const log=path.join(tmp,`player-${height}.log`);
 const mpv=path.join(root,'packaging/out/bootstrap-check/mpv-20261210-afd386480c/mpv.com');
 run(mpv,[`--config-dir=${config}`,'--load-scripts=no',`--script=${config}/scripts/uosc`,`--script=${config}/scripts/thumbfast.lua`,`--script=${script}`,`--script=${probe}`,`--geometry=${width}x${height}`,...(height===1440?['--fullscreen=yes']:['--border=no']),'--pause=yes','--sid=1','--ao=null','--force-media-title=RMM Flix Playback Sample',`--log-file=${log}`,'--msg-level=all=warn',path.join(tmp,'embedded.mkv')]);
 const text=fs.readFileSync(log,'utf8');assert.deepEqual(text.split(/\r?\n/).filter(x=>/Lua error|stack traceback|FAIL /.test(x)),[],log);
 const data=JSON.parse(fs.readFileSync(target+'.json','utf8'));assert.ok(data.checks.every(x=>x.pass));
 console.log(JSON.stringify({label,width,height,checks:data.checks,subtitleTracks:data.tracks.filter(t=>t.type==='sub').length,log}));
}
console.log('Fixtures and logs: '+tmp);
