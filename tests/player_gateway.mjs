// Optional live LAN check. Streams only a short bounded sample; no movie is downloaded/published.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {spawnSync} from 'node:child_process';
import assert from 'node:assert/strict';
const root=process.cwd(),tmp=fs.mkdtempSync(path.join(os.tmpdir(),'rmm-live-player-'));
const folder='http://172.16.50.7/DHAKA-FLIX-7/English%20Movies/%282026%29/18th%20Rose%20%282026%29%20720p%20NF%20%5BDual%20Audio%5D/';
const response=await fetch(folder,{signal:AbortSignal.timeout(6000)});assert.ok(response.ok);
const html=await response.text(),href=[...html.matchAll(/href="([^"]+\.mkv)"/gi)][0]?.[1];assert.ok(href,'No MKV in the known test folder');
const url=new URL(href,folder);assert.equal(url.hostname,'172.16.50.7');
const env={...process.env,DFX_DATA_DIR:path.join(tmp,'data'),DFX_CACHE_DIR:path.join(tmp,'cache'),DFX_HOME_DIR:path.join(tmp,'home')};
for(const p of [env.DFX_DATA_DIR,env.DFX_CACHE_DIR,env.DFX_HOME_DIR])fs.mkdirSync(p);
const config=path.join(tmp,'config');fs.mkdirSync(config);
for(const dir of ['scripts','fonts','script-opts'])fs.cpSync(path.join(root,'packaging/out/work/RMMFlix/app/config',dir),path.join(config,dir),{recursive:true});
for(const name of ['mpv.conf','input.conf'])fs.copyFileSync(path.join(root,'packaging/config',name),path.join(config,name));
fs.copyFileSync(path.join(root,'packaging/config/thumbfast.conf'),path.join(config,'script-opts/thumbfast.conf'));
const patch=spawnSync('powershell.exe',['-NoProfile','-ExecutionPolicy','Bypass','-File','packaging/patch-uosc.ps1','-MainLua',path.join(config,'scripts/uosc/main.lua')],{stdio:'ignore'});assert.equal(patch.status,0);
const result=path.join(tmp,'result.json'),screen=path.join(tmp,'live.png'),probe=path.join(tmp,'probe.lua');
fs.writeFileSync(probe,`local u=require('mp.utils')
local thumbnail
mp.register_script_message('thumbfast-info',function(json)thumbnail=u.parse_json(json)end)
mp.add_timeout(1,function() mp.commandv('keypress','g') end)
mp.add_timeout(2,function()mp.commandv('mouse','650','780')end)
mp.add_timeout(5,function()
 local t=thumbnail and io.open(thumbnail.thumbnail..'.bgra','rb');local ready=t~=nil;if t then t:close()end
 local f=assert(io.open([[${result.replaceAll('\\','/')}]],'w'));f:write(u.format_json({thumbnail=ready,video=mp.get_property_native('video-params'),position=mp.get_property_number('time-pos',0),tracks=mp.get_property_native('track-list')}));f:close()
 mp.commandv('screenshot-to-file',[[${screen.replaceAll('\\','/')}]],'window')
end)
mp.add_timeout(5.5,function()mp.commandv('quit')end)`);
const log=path.join(tmp,'player.log');
const run=spawnSync(path.join(root,'packaging/out/bootstrap-check/mpv-20261210-afd386480c/mpv.com'),[`--config-dir=${config}`,'--load-scripts=no',`--script=${config}/scripts/uosc`,`--script=${config}/scripts/thumbfast.lua`,`--script=${root}/rmm-flix/scripts/dhakaflix.lua`,`--script=${probe}`,'--geometry=1360x800','--ao=null','--cache-secs=1','--demuxer-max-bytes=4MiB',`--log-file=${log}`,url.href],{env,stdio:'ignore',timeout:15000});
assert.equal(run.status,0,String(run.error));
const data=JSON.parse(fs.readFileSync(result,'utf8'));assert.ok(data.video && data.position>0.1);
assert.ok(data.tracks.some(t=>t.type==='sub'&&!t.external),'MKV must have embedded subtitles');
assert.ok(data.thumbnail,'Network seek hover did not produce a thumbnail');
console.log(JSON.stringify({pass:true,url:url.href,video:data.video,position:data.position,thumbnail:data.thumbnail,embeddedSubtitles:data.tracks.filter(t=>t.type==='sub'&&!t.external).length,screenshot:screen,log},null,2));
