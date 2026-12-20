// Capture real mpv output, not a UI mockup. Use the same fixture for before/after.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import http from 'node:http';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import assert from 'node:assert/strict';
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const label = process.argv[2] || 'before';
const playerScript=process.argv[3] || path.join(root,'rmm-flix/scripts/dhakaflix.lua');
if (!/^(before|after)$/.test(label)) throw new Error('Use before or after');
const output = path.join(root, 'docs/images/step7'); fs.mkdirSync(output, { recursive: true });
const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'rmm-render-capture-'));
const image = (w,h) => {
  w = Math.round(w); h = Math.round(h);
  const file = path.join(temp, `${w}x${h}.bgra`);
  if (!fs.existsSync(file)) {
    const b = Buffer.alloc(w*h*4);
    for(let y=0;y<h;y++)for(let x=0;x<w;x++){const p=(y*w+x)*4; b[p]=Math.round(40+80*y/h);b[p+1]=Math.round(20+60*x/w);b[p+2]=Math.round(35+70*x/w);b[p+3]=255;}
    fs.writeFileSync(file,b);
  }
  return { status:'ready', source:'gateway', bgraPath:file,w,h,title:'A Clearer Picture',overview:'A controlled catalog for comparing text at native pixel resolution.' };
};
const server = http.createServer((req,res)=>{
  let body='';req.on('data',c=>body+=c);req.on('end',()=>{
    const p=JSON.parse(body||'{}');const results={};
    if(req.url==='/resolve') for(const item of p.items||[]){const m=image(item.width||p.width,item.height||p.height);m.rasters={};for(const size of item.rasters||[])m.rasters[`${size.w}x${size.h}`]=image(size.w,size.h).bgraPath;results[item.url]=m;}
    res.setHeader('Content-Type','application/json');
    res.end(JSON.stringify(req.url==='/resolve'?{pending:0,results}:req.url==='/details'?{pending:0,results}:req.url==='/download/list'?{jobs:[]}:{groups:['Movies','TV Series','Games','Software','Other FTP'],items:[]}));
  });
});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const env={...process.env,DFX_DATA_DIR:path.join(temp,'data'),DFX_CACHE_DIR:path.join(temp,'cache'),DFX_HOME_DIR:path.join(temp,'home'),DFX_PORT:String(server.address().port),DFX_TEST_GUARD:'1',DFX_TMDB_API_KEY:'',DFX_TMDB_READ_TOKEN:''};
for(const dir of [env.DFX_DATA_DIR,env.DFX_CACHE_DIR,env.DFX_HOME_DIR])fs.mkdirSync(dir,{recursive:true});
const movies=Array.from({length:24},(_,i)=>({type:'movie',key:'capture-'+i,title:i===0?'A Clearer Picture':'Picture Perfect '+(i+1),year:2026,versions:{'1080p':{url:`http://172.16.50.7/capture/${i}.mp4`,title:'A Clearer Picture.mp4',isMedia:true}}}));
fs.writeFileSync(path.join(env.DFX_HOME_DIR,'home.json'),JSON.stringify({gatewayUrl:'http://172.16.50.4/',rows:[{id:'uploaded',title:'Trending',items:movies},{id:'recent_movies',title:'Recently Added Movies',items:movies}]}));
const screenshot=path.join(output,label+'.png').replaceAll('\\','/');
const metadata=path.join(output,label+'.json').replaceAll('\\','/');
const probe=path.join(temp,'capture.lua');
fs.writeFileSync(probe,`mp.add_timeout(4,function()
  local d=mp.get_property_native('osd-dimensions') or {}
  local f=io.open([[${metadata}]],'w');f:write(require('mp.utils').format_json({osd=d,dpi=mp.get_property_number('display-hidpi-scale'),pixels=mp.get_property_native('user-data/rmm/pixels')}));f:close()
  mp.commandv('screenshot-to-file',[[${screenshot}]],'window')
end)
mp.add_timeout(6,function() mp.commandv('quit') end)
${label==='after'?`mp.add_timeout(2,function() local _,h=mp.get_osd_size() local u=math.max(1,h/1080) mp.commandv('mouse',tostring(math.floor(465*u)),tostring(math.floor(23*u)),'0') end)
mp.add_timeout(2.5,function() local s=mp.get_property('user-data/orbit/ui','') if not s:find('browse',1,true) then mp.msg.error('FAIL scaled Search hit') else mp.msg.info('PASS scaled Search hit') end mp.commandv('keypress','ESC') end)
mp.add_timeout(3,function() if not mp.get_property('user-data/orbit/ui',''):find('home',1,true) then mp.msg.error('FAIL scaled Back') else mp.msg.info('PASS scaled Back') end end)
mp.add_timeout(4.2,function() mp.set_property_bool('fullscreen',false) end)
mp.add_timeout(4.9,function()
 local d=mp.get_property_native('osd-dimensions') or {} local p=mp.get_property_native('user-data/rmm/pixels') or {}
 if d.w==1360 and d.h==800 and p.aligned and p.unit==1 then mp.msg.info('PASS native resize 1360x800') else mp.msg.error('FAIL scaled resize') end
 mp.set_property_bool('fullscreen',true)
end)
mp.add_timeout(5.6,function()
 local d=mp.get_property_native('osd-dimensions') or {} local p=mp.get_property_native('user-data/rmm/pixels') or {}
 if d.w==2560 and d.h==1440 and p.aligned then mp.msg.info('PASS native restore 2560x1440') else mp.msg.error('FAIL scaled restore') end
end)` : ''}
`);
const mpv=path.join(root,'packaging/out/bootstrap-check/mpv-20261210-afd386480c/mpv.com');
try {
  const player=spawn(mpv,['--no-config','--load-scripts=no','--osc=no','--osd-bar=no','--osd-font=Segoe UI','--force-window=yes','--auto-window-resize=no','--keepaspect-window=no','--geometry=1360x800','--fullscreen=yes','--image-display-duration=inf','--pause=yes','--ao=null','--script-opts=rmm-debug=yes',`--script=${playerScript}`,`--script=${probe}`,`--log-file=${path.join(temp,'capture.log')}`,'--msg-level=all=warn',path.join(root,'shared/about/tmdb_logo_blue_short.png')],{cwd:root,env,stdio:'ignore'});
  const code=await new Promise((resolve,reject)=>{player.once('error',reject);player.once('exit',resolve)});
  assert.equal(code,0);assert.ok(fs.existsSync(screenshot),'mpv did not produce a screenshot; inspect '+temp);
  const log=fs.readFileSync(path.join(temp,'capture.log'),'utf8');
  assert.deepEqual(log.split(/\r?\n/).filter(line=>/Lua error|stack traceback|FAIL scaled/.test(line)),[],'Capture failed: '+temp);
  if(label==='after'){assert.match(log,/PASS scaled Search hit/);assert.match(log,/PASS scaled Back/);assert.match(log,/PASS native resize/);assert.match(log,/PASS native restore/);assert.equal(JSON.parse(fs.readFileSync(metadata,'utf8')).pixels.aligned,true);}
  console.log(JSON.stringify({screenshot,metadata:JSON.parse(fs.readFileSync(metadata,'utf8')),log:path.join(temp,'capture.log')},null,2));
}finally{server.closeAllConnections();server.close();}
