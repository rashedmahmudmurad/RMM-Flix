import assert from 'node:assert/strict';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { GatewayBrowser } from '../rmm-flix/browse.mjs';

// Optional live LAN acceptance test: verify the actual portal, offline fallback,
// running worker and mpv category buttons agree. No installed user data is used.
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'rmm-live-menus-'));
const browser = new GatewayBrowser({cacheDir:path.join(tmp,'live')});
const offline = new GatewayBrowser({cacheDir:path.join(tmp,'offline')});
offline.html = async () => {throw new Error('Offline fixture');};
const live = await browser.categories();
assert.equal(live.source, 'portal-menu');
assert.deepEqual((await offline.categories()).items, live.items, 'Update fallback if the live portal changes');
const root=process.cwd(), config=path.join(root,'packaging/out/work/RMMFlix/app/config');
const reservation=http.createServer();
await new Promise(resolve=>reservation.listen(0,'127.0.0.1',resolve));
const port=reservation.address().port;
await new Promise(resolve=>reservation.close(resolve));
const env={...process.env,DFX_DATA_DIR:tmp,DFX_CACHE_DIR:tmp,DFX_HOME_DIR:tmp,DFX_PORT:String(port),DFX_TMDB_API_KEY:'',DFX_TMDB_READ_TOKEN:''};
fs.writeFileSync(path.join(tmp,'config.json'),'{"tmdbEnabled":false}');
const worker=spawn(process.execPath,['rmm-flix/tmdb_worker.mjs'],{env,stdio:'ignore'});
try {
  for(let i=0;i<60;i++){try{if((await fetch('http://127.0.0.1:'+port+'/health')).ok) break;}catch{} await new Promise(r=>setTimeout(r,100));}
  const counts=[];
  for(const group of live.groups){
    const response=await fetch('http://127.0.0.1:'+port+'/browse/list',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({group,limit:16})});
    const page=await response.json(), expected=live.items.filter(item=>item.group===group);
    assert.deepEqual(page.entries.map(e=>[e.title,e.url]),expected.map(e=>[e.title,e.url]));
    counts.push(page.total);
  }
  const probe=path.join(tmp,'menu_probe.lua');
  const commands=live.groups.map((group,i)=>`
mp.add_timeout(${1+i},function()mp.commandv('mouse','${i===0?236:i===1?318:Math.floor(36+(i+0.5)*216)}','${i<2?23:120}','0')end)
mp.add_timeout(${1.7+i},function()
  local s=mp.get_property_native('user-data/rmm/browser') or {}
  if s.group~='${group}' or s.count~=${counts[i]} or s.loading then mp.msg.error('FAIL ${group}');mp.commandv('quit','2');return end
  mp.msg.info('PASS ${group} '..s.count)
  mp.commandv('screenshot-to-file',[[${path.join(tmp,'menu-'+i+'.png').replaceAll('\\','/')}]],'window')
end)`).join('\n');
  fs.writeFileSync(probe,commands+"\nmp.add_timeout(6.5,function()mp.commandv('quit')end)");
  const player=spawn(path.join(root,'packaging/out/bootstrap-check/mpv-20261210-afd386480c/mpv.com'),[
    '--config-dir='+config,'--load-scripts=no','--script='+path.join(root,'rmm-flix/scripts/dhakaflix.lua'),'--script='+probe,
    '--script-opts=rmm-debug=yes','--geometry=1360x800','--image-display-duration=inf','--log-file='+path.join(tmp,'menus.log'),
    'shared/about/tmdb_logo_blue_short.png'],{env,stdio:'ignore'});
  const timeout=setTimeout(()=>player.kill(),20000);
  try{assert.equal(await new Promise((resolve,reject)=>{player.once('exit',resolve);player.once('error',reject);}),0,tmp);}finally{clearTimeout(timeout);}
  const log=fs.readFileSync(path.join(tmp,'menus.log'),'utf8');
  assert.doesNotMatch(log,/Lua error|stack traceback|FAIL /);
  for(const [i,group] of live.groups.entries()){assert.ok(log.includes('PASS '+group+' '+counts[i]));assert.ok(fs.existsSync(path.join(tmp,'menu-'+i+'.png')));}
  console.log('PASS real portal → worker → five mpv submenus; counts:',counts,'screenshots:',tmp);
} finally {worker.kill();}
