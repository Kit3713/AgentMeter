// Maintainer task only. Publish these pixels with the MIT notice from
// Logos/LICENSE. No profile, platform SDK, browser or network is involved.
import {execFileSync} from 'node:child_process'
import {mkdtempSync,rmSync,writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {fileURLToPath} from 'node:url'
import {deflateSync,crc32} from 'node:zlib'

const root=fileURLToPath(new URL('../',import.meta.url))
const scratch=mkdtempSync(join(tmpdir(),'agentmeter-marks-'))
// Four supported quota columns. Six full/empty palette pairs followed by unknown
// and stale. Small transparent gutters prevent sampling the adjacent tile.
const size=96,gutter=4,stride=size+gutter*2,columns=4,rows=14
const width=columns*stride,height=rows*stride
const pixels=Buffer.alloc((width*4+1)*height)
try{
  const driver=join(scratch,'driver.c'),output=join(scratch,'marks')
  writeFileSync(driver,`#include "QuotaMark.h"
#include <stdio.h>
int main(void){
  uint8_t tile[${size}*${size}*4];
  for(int row=0;row<${rows};row++) for(int id=0;id<${columns};id++){
    if(!am_quota_mark(tile,${size},id,row<12 ? (row%2 ? 0:100):11-row,row<12 ? row/2:0,1)) return 1;
    if(fwrite(tile,1,sizeof tile,stdout)!=sizeof tile) return 2;
  }
  return 0;
}`)
  execFileSync('cc',['-std=c11','-ISharedCore/include','SharedCore/QuotaMark.c',driver,'-lm','-o',output],{cwd:root})
  const raw=execFileSync(output,{maxBuffer:pixels.length})
  if(raw.length!==size*size*4*columns*rows)throw Error('Incomplete quota artwork')
  for(let i=0;i<rows*columns;i++) for(let line=0;line<size;line++){
    const src=(i*size+line)*size*4
    const y=Math.floor(i/columns)*stride+gutter+line,x=(i%columns)*stride+gutter
    raw.copy(pixels,y*(width*4+1)+1+x*4,src,src+size*4)
  }
}finally{rmSync(scratch,{recursive:true,force:true})}

const word=n=>{const b=Buffer.alloc(4);b.writeUInt32BE(n);return b}
function chunk(tag,data=Buffer.alloc(0)){
  const content=Buffer.concat([Buffer.from(tag),data])
  return Buffer.concat([word(data.length),content,word(crc32(content))])
}
const image=Buffer.concat([
  Buffer.from([137,80,78,71,13,10,26,10]),
  chunk('IHDR',Buffer.concat([word(width),word(height),Buffer.from([8,6,0,0,0])])),
  chunk('tEXt',Buffer.from('Copyright\0Copyright (c) 2023 LobeHub, MIT. See Logos/LICENSE.')),
  chunk('IDAT',deflateSync(pixels,{level:9})),chunk('IEND')
])
writeFileSync(join(root,'website/static/widgets/marks.png'),image)
console.log('Rendered '+(columns*rows)+' quota tiles from SharedCore/QuotaMark.c')
