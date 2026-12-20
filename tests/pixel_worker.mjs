// Opt-in Windows integration: actual mpv Lanczos conversion + exact worker raster variants.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import http from 'node:http';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { fileURLToPath } from 'node:url';
import assert from 'node:assert/strict';
const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..');
const dir=fs.mkdtempSync(path.join(os.tmpdir(),'rmm-pixel-worker-'));
const picture=fs.readFileSync(path.join(root,'shared/about/tmdb_logo_blue_short.png'));
const server=http.createServer((req,res)=>{
  if(req.url.endsWith('.png')){res.setHeader('Content-Type','image/png');return res.end(picture);}
  res.end('<a href="unexpected-art.png">unexpected-art.png</a><a href="Example.mp4">Example.mp4</a>');
});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const origin=`http://127.0.0.1:${server.address().port}`;
const port=47550+Math.floor(Math.random()*100);
fs.mkdirSync(path.join(dir,'data'));fs.writeFileSync(path.join(dir,'data/config.json'),'{"tmdbEnabled":false}');
const worker=spawn(process.execPath,[path.join(root,'rmm-flix/tmdb_worker.mjs')],{env:{...process.env,DFX_TEST_GUARD:'1',DFX_PORT:String(port),
 DFX_DATA_DIR:path.join(dir,'data'),DFX_CACHE_DIR:path.join(dir,'cache'),RMM_FIXTURE_GATEWAY_URL:origin+'/',
 DFX_MPV_COM:path.join(root,'packaging/out/bootstrap-check/mpv-20261210-afd386480c/mpv.com')},stdio:'ignore',windowsHide:true});
const sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
try{
 let ready=false;for(let n=0;n<50;n++){try{ready=(await fetch(`http://127.0.0.1:${port}/health`)).ok;}catch{}if(ready)break;await sleep(100);}
 assert.ok(ready);
 const url=origin+'/media/Example.mp4';let meta;
 for(let n=0;n<100;n++){
  const response=await fetch(`http://127.0.0.1:${port}/resolve`,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({width:120,height:180,tmdb:'cache',items:[{url,title:'Example (2026).mp4',isMedia:true,width:800,height:1200,rasters:[{w:740,h:1110},{w:800,h:1200}]}]})});
  meta=(await response.json()).results[url];if(meta?.status==='ready'&&meta?.rasters?.['740x1110'])break;await sleep(100);
 }
 assert.equal(meta.w,800);assert.equal(meta.h,1200);assert.ok(meta.bgraPath,JSON.stringify(meta));
 assert.equal(fs.statSync(meta.bgraPath).size,800*1200*4);
 assert.equal(fs.statSync(meta.rasters['740x1110']).size,740*1110*4);
 assert.equal(meta.rasters['800x1200'],meta.bgraPath);
 console.log('Real worker + bundled mpv Lanczos: 800x1200 hover/master and 740x1110 exact-area normal raster: PASS');
}finally{worker.kill();await once(worker,'exit');server.closeAllConnections();await new Promise(resolve=>server.close(resolve));}
