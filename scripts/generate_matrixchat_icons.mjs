// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// Deterministic RGB PNG and ICO generation from the approved raster master.
import {mkdirSync,readFileSync,writeFileSync} from 'node:fs';
import {join} from 'node:path';
import {deflateSync,inflateSync} from 'node:zlib';
const master=readFileSync(new URL('../assets/branding/matrixchat-512.png',import.meta.url));
const side=512, stride=side*3+1;
const idat=[];
for(let i=8;i<master.length;){const n=master.readUInt32BE(i);if(master.toString('ascii',i+4,i+8)==='IDAT')idat.push(master.subarray(i+8,i+8+n));i+=12+n;}
const input=inflateSync(Buffer.concat(idat));
if(input.length!==side*stride || master.readUInt32BE(16)!==side || master.readUInt32BE(20)!==side || master[24]!==8 || master[25]!==2)throw Error('Invalid RGB master');
for(let y=0;y<side;y++)if(input[y*stride]!==0)throw Error('Master must use PNG filter 0');
const pixel=(x,y,c)=>input[y*stride+1+x*3+c];
function crc(buf){let v=0xffffffff;for(const b of buf){v^=b;for(let i=0;i<8;i++)v=(v>>>1)^((v&1)?0xedb88320:0);}return (v^0xffffffff)>>>0;}
function chunk(name,data){const body=Buffer.concat([Buffer.from(name),data]),out=Buffer.alloc(data.length+12);out.writeUInt32BE(data.length);body.copy(out,4);out.writeUInt32BE(crc(body),out.length-4);return out;}
function png(n,mask=false){
 if(n===side&&!mask)return master;
 const raw=Buffer.alloc(n*(n*3+1)),safe=mask?Math.round(n*.70):n,offset=Math.floor((n-safe)/2);
 const samples=Math.max(1,Math.ceil(side/safe));
 for(let y=0;y<n;y++)for(let x=0;x<n;x++)for(let c=0;c<3;c++){
  let val=0;
  if(x<offset||y<offset||x>=offset+safe||y>=offset+safe)val=[8,22,44][c];
  else for(let j=0;j<samples;j++)for(let i=0;i<samples;i++){
    const sx=Math.max(0,Math.min(side-1,(x-offset+(i+.5)/samples)*side/safe-.5));
    const sy=Math.max(0,Math.min(side-1,(y-offset+(j+.5)/samples)*side/safe-.5));
    const a=Math.floor(sx),b=Math.floor(sy),u=sx-a,v=sy-b,aa=Math.min(a+1,side-1),bb=Math.min(b+1,side-1);
    val+=(pixel(a,b,c)*(1-u)*(1-v)+pixel(aa,b,c)*u*(1-v)+pixel(a,bb,c)*(1-u)*v+pixel(aa,bb,c)*u*v)/(samples*samples);
  }
  raw[y*(n*3+1)+1+x*3+c]=Math.round(val);
 }
 // Sub filter improves compression while retaining every RGB pixel.
 for(let y=0;y<n;y++){const p=y*(n*3+1);for(let i=n*3;i>3;i--)raw[p+i]=(raw[p+i]-raw[p+i-3]+256)%256;raw[p]=1;}
 const h=Buffer.alloc(13);h.writeUInt32BE(n);h.writeUInt32BE(n,4);h[8]=8;h[9]=2;
 return Buffer.concat([master.subarray(0,8),chunk('IHDR',h),chunk('IDAT',deflateSync(raw,{level:9})),chunk('IEND',Buffer.alloc(0))]);
}
function ico(images){const h=Buffer.alloc(6+16*images.length);h.writeUInt16LE(1,2);h.writeUInt16LE(images.length,4);let off=h.length;images.forEach(([n,p],i)=>{const j=6+16*i;h[j]=h[j+1]=n===256?0:n;h.writeUInt16LE(1,j+4);h.writeUInt16LE(32,j+6);h.writeUInt32LE(p.length,j+8);h.writeUInt32LE(off,j+12);off+=p.length;});return Buffer.concat([h,...images.map(x=>x[1])]);}
const dir=process.argv[2]||'generated-branding';mkdirSync(dir,{recursive:true});
const sizes=[16,20,29,32,40,48,50,57,58,60,64,72,76,80,87,100,114,120,128,144,152,167,180,192,256,512,1024];
for(const n of sizes)writeFileSync(join(dir,'matrixchat-'+n+'.png'),png(n));
for(const n of [192,512])writeFileSync(join(dir,'matrixchat-maskable-'+n+'.png'),png(n,true));
writeFileSync(join(dir,'matrixchat.ico'),ico([16,32,48,64,128,256].map(n=>[n,png(n)])));
