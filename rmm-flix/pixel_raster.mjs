import fs from 'node:fs';
// Exact-area reduction of a larger cached BGRA raster. Never upsample a small cache.
export function areaBgra(input, sw, sh, dw, dh) {
  if (![sw,sh,dw,dh].every(n=>Number.isInteger(n)&&n>0) || dw>sw || dh>sh || input.length!==sw*sh*4)
    throw new Error('Invalid area raster dimensions');
  const out=Buffer.alloc(dw*dh*4), sx=sw/dw, sy=sh/dh;
  for(let y=0;y<dh;y++)for(let x=0;x<dw;x++){
    const sum=[0,0,0,0]; const left=x*sx,right=(x+1)*sx,top=y*sy,bottom=(y+1)*sy;
    for(let iy=Math.floor(top);iy<Math.ceil(bottom)&&iy<sh;iy++)for(let ix=Math.floor(left);ix<Math.ceil(right)&&ix<sw;ix++){
      const weight=(Math.min(right,ix+1)-Math.max(left,ix))*(Math.min(bottom,iy+1)-Math.max(top,iy));
      const p=(iy*sw+ix)*4;for(let c=0;c<4;c++)sum[c]+=input[p+c]*weight;
    }
    for(let c=0;c<4;c++)out[(y*dw+x)*4+c]=Math.round(sum[c]/(sx*sy));
  }
  return out;
}
export function exactRasters(meta, sizes) {
  const result={};let input;
  if(!meta.bgraPath)return result;
  for(const size of sizes.slice(0,8)){
    const w=Math.round(Number(size.w)),h=Math.round(Number(size.h));
    if(!w||!h||w<1||h<1||w>meta.w||h>meta.h)continue;
    if(w===meta.w&&h===meta.h){result[`${w}x${h}`]=meta.bgraPath;continue;}
    const file=meta.bgraPath.replace(/\.bgra$/,`_area_${w}x${h}.bgra`);
    if(!fs.existsSync(file)||fs.statSync(file).size!==w*h*4){
      input ||= fs.readFileSync(meta.bgraPath);
      fs.writeFileSync(file,areaBgra(input,meta.w,meta.h,w,h));
    }
    result[`${w}x${h}`]=file;
  }
  return result;
}
