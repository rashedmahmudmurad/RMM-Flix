import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import http from 'node:http';
import assert from 'node:assert/strict';
import {spawn,spawnSync} from 'node:child_process';

const root=process.cwd();
const tmp=fs.mkdtempSync(path.join(os.tmpdir(),'rmm-vlc-return-'));
const source=path.join(tmp,"Episode & É.mp4");
const encode=spawnSync('ffmpeg',['-loglevel','error','-f','lavfi','-i','testsrc2=s=320x180:r=12','-t','3','-pix_fmt','yuv420p',source],{encoding:'utf8'});
assert.equal(encode.status,0,encode.stderr);
const host=path.join(root,'packaging/out/testbuild/work/RMMFlix/app/rmm-flix/RmmPlayback.exe');
assert.ok(fs.existsSync(host),'Build the portable test package first');
const mpv=path.join(root,'packaging/out/bootstrap-check/mpv-20261210-afd386480c/mpv.com');
const folder='http://172.16.50.7/example/';
const api=http.createServer((req,res)=>{
  res.setHeader('Content-Type','application/json');
  const result=req.url==='/download/list'?{jobs:[{id:'test',name:path.basename(source),destination:source,status:'completed',size:120,bytes:120}]}:
    req.url==='/browse/list'?{entries:[{title:'Example',url:folder+'example.mp4',isMedia:true}],page:2,pages:3,total:18}:
    req.url==='/browse/categories'?{groups:['Movies'],items:[]}:{results:{},pending:0};
  res.end(JSON.stringify(result));
});
await new Promise(resolve=>api.listen(0,'127.0.0.1',resolve));
const env={...process.env,RMM_VLC_HOST:host,DFX_DATA_DIR:tmp,DFX_HOME_DIR:tmp,DFX_CACHE_DIR:tmp,DFX_PORT:String(api.address().port)};
const session=path.join(tmp,'browse-session.json');
fs.writeFileSync(session,JSON.stringify({version:1,frames:[{page:'home',row:1,cols:{1:3}},{page:'folder',url:folder,group:'Movies',number:2,filter:'ex',sort:'year'},{page:'downloads'}]}));
async function launch(label,body){
 const script=path.join(tmp,label+'.lua'),log=path.join(tmp,label+'.log');
 fs.writeFileSync(script,body);
 const cmd=spawn(mpv,['--no-config','--idle=yes','--force-window=yes','--geometry=1360x800','--load-scripts=no','--osc=no','--script-opts=rmm-debug=yes','--script='+path.join(root,'rmm-flix/scripts/dhakaflix.lua'),'--script='+script,'--log-file='+log],{env,stdio:'ignore'});
 const timeout=setTimeout(()=>cmd.kill(),22000);
 try {const code=await new Promise((resolve,reject)=>{cmd.once('exit',resolve);cmd.once('error',reject)});assert.equal(code,0,log);}
 finally {clearTimeout(timeout);}
 const lines=fs.readFileSync(log,'utf8');assert.doesNotMatch(lines,/stack traceback|Lua error/);return lines;
}
try{
 const first=await launch('play',`
 local seen=false
 mp.observe_property('user-data/rmm/vlc-playing','bool',function(_,v)
   if v then seen=true elseif seen and v==false then mp.add_timeout(0.3,function()
     local s=mp.get_property_native('user-data/rmm/downloads') or {}
     mp.commandv('quit',s.kind=='downloads' and '0' or '2') end) end end)
 mp.add_timeout(2.5,function()mp.commandv('mouse','920','298','0')end)
 `);
 assert.match(first,/LibVLC returned at .*3.00 seconds/);
 assert.deepEqual(JSON.parse(fs.readFileSync(session)).frames.map(f=>f.page),['home','folder','downloads']);
 await launch('restart',`mp.add_timeout(1.5,function()mp.commandv('keypress','ESC')end)
 mp.add_timeout(3,function()local s=mp.get_property_native('user-data/rmm/browser') or {}
 mp.commandv('quit',(s.url=='${folder}' and s.page==2 and s.sort=='year' and s.count==1) and '0' or '3')end)`);
 const route=JSON.parse(fs.readFileSync(session)).frames.at(-1);assert.equal(route.filter,'ex');
 assert.equal(JSON.parse(fs.readFileSync(path.join(tmp,'vlc-memory.json'))).Recent[0].Time,0,'finished video must restart from the beginning');
 await launch('info',`mp.add_timeout(1.2,function()mp.commandv('mouse','70','337','0')end)
 mp.add_timeout(2,function()mp.commandv('quit')end)`);
 assert.equal(JSON.parse(fs.readFileSync(session)).frames.at(-1).page,'detail');
 await launch('restoreInfo',`mp.add_timeout(1.8,function()mp.commandv('quit')end)`);
 assert.equal(JSON.parse(fs.readFileSync(session)).frames.at(-1).page,'detail','pinned detail must survive reopening');
 console.log('PASS actual Downloads → LibVLC → same Downloads; restart → Back → original folder, page 2, year sort and filter');
}finally{api.closeAllConnections();api.close();}
