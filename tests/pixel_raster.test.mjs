import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { areaBgra, exactRasters } from '../rmm-flix/pixel_raster.mjs';

test('area reduction averages source pixels, never stretches a small bitmap',()=>{
  const pixels=Buffer.from([0,0,0,255,255,255,255,255,255,255,255,255,0,0,0,255]);
  assert.deepEqual([...areaBgra(pixels,2,2,1,1)],[128,128,128,255]);
  assert.throws(()=>areaBgra(pixels,2,2,3,3),/dimensions/);
});
test('on-screen raster variants are cached at their exact integer dimensions',()=>{
  const temp=fs.mkdtempSync(path.join(os.tmpdir(),'rmm-raster-test-'));
  try {
    const file=path.join(temp,'large.bgra');fs.writeFileSync(file,Buffer.alloc(216*324*4,255));
    const variants=exactRasters({bgraPath:file,w:216,h:324},[{w:200,h:300},{w:216,h:324}]);
    assert.equal(fs.statSync(variants['200x300']).size,200*300*4);
    assert.equal(variants['216x324'],file);
    assert.deepEqual(exactRasters({bgraPath:file,w:216,h:324},[{w:400,h:600}]),{});
  }finally{fs.rmSync(temp,{recursive:true,force:true});}
});
test('primary and secondary text exceed WCAG 4.5:1 on the specified background',()=>{
  const luminance=hex=>hex.match(/../g).map(x=>parseInt(x,16)/255).map(v=>v<=0.04045?v/12.92:((v+0.055)/1.055)**2.4)
    .reduce((sum,v,i)=>sum+v*[0.2126,0.7152,0.0722][i],0);
  const ratio=hex=>(luminance(hex)+0.05)/(luminance('141414')+0.05);
  assert.ok(ratio('FFFFFF')>=4.5);assert.ok(ratio('B3B3B3')>=4.5);
  console.log('Contrast: white='+ratio('FFFFFF').toFixed(2)+':1; secondary='+ratio('B3B3B3').toFixed(2)+':1');
});
