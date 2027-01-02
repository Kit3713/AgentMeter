import {crc32, deflateSync, inflateRawSync} from 'node:zlib'

// Draw at the 2x key size. The native Stream Deck title sits below y=108.
const size = 144
export const markBytes = 72*72*4
export const markCount = 6*5*103
const brand = [
  [0x407cf6,0x80bfff,0xd5eeff,0x91baff,0x6d78fb],
  [0xd97757,0xffad8b,0xd97757],
  [0x3186ff,0x00b95c,0xfbbc04,0xfc413d],
  [0x3186ff,0x00b95c,0xfbbc04,0xfc413d],
  [0xaab3ff,0xffffff]
]
const tint = [0x57ded3,0x57ded3,0x47e8c0,0x5fb9ff,0xffb652,0xffd821]
const font = {
  A:'0e11111f111111',B:'1e11111e11111e',C:'0f10101010100f',D:'1e11111111111e',
  E:'1f10101e10101f',F:'1f10101e101010',G:'0f10101311110f',H:'1111111f111111',
  I:'0e04040404040e',J:'0702020202120c',K:'11121418141211',L:'1010101010101f',
  M:'111b1515111111',N:'11191915131311',O:'0e11111111110e',P:'1e11111e101010',
  Q:'0e11111115120d',R:'1e11111e141211',S:'0f10100e01011e',T:'1f040404040404',
  U:'1111111111110e',V:'111111110a0a04',W:'11111115151b11',X:'11110a040a1111',
  Y:'11110a04040404',Z:'1f01020408101f',
  0:'0e11131519110e',1:'040c040404040e',2:'0e11010204081f',3:'1e01010e01011e',
  4:'02060a121f0202',5:'1f10101e01011e',6:'0e10101e11110e',7:'1f010204080808',
  8:'0e11110e11110e',9:'0e11110f01010e',
  '-':'0000001f000000','_':'0000000000001f','!':'04040404040004','.':'00000000000004','+':'0004041f040400'
}

function png(pixels) {
  function chunk(kind,data) {
    const packet = Buffer.alloc(12+data.length)
    packet.writeUInt32BE(data.length)
    packet.write(kind,4)
    data.copy(packet,8)
    packet.writeUInt32BE(crc32(packet.subarray(4,-4)),packet.length-4)
    return packet
  }
  const header = Buffer.alloc(13)
  header.writeUInt32BE(size)
  header.writeUInt32BE(size,4)
  header[8] = 8
  header[9] = 2 // RGB
  return Buffer.concat([Buffer.from('89504e470d0a1a0a','hex'),chunk('IHDR',header),
    chunk('IDAT',deflateSync(pixels)),chunk('IEND',Buffer.alloc(0))])
}

export function markIndex(provider,palette,left) {
  if (!Number.isInteger(provider) || provider < 0 || provider > 4 ||
      !Number.isInteger(palette) || palette < 0 || palette > 5 ||
      !Number.isFinite(left) || left > 100 || (left < 0 && left !== -1 && left !== -2)) throw Error('Invalid mark')
  // Reserve the endpoints for exactly empty/full balances.
  const index = left > 0 && left < 100 ? Math.max(1,Math.min(99,Math.round(left))) : left
  return (palette*5+provider)*103 + index+2
}

export function logo(atlas,provider,palette,left) {
  const pos = markIndex(provider,palette,left)*4
  const start = atlas.readUInt32LE(pos), end = atlas.readUInt32LE(pos+4)
  if (start < (markCount+1)*4 || start >= end || end > atlas.length) throw Error('Invalid artwork')
  const data = inflateRawSync(atlas.subarray(start,end), {maxOutputLength:markBytes})
  if (data.length !== markBytes) throw Error('Incomplete artwork')
  return data
}

function gradient(stops,t) {
  const u = t*(stops.length-1)
  const i = Math.min(stops.length-2, Math.floor(u))
  const a = stops[i], b = stops[i+1], f = u-i
  return [16,8,0].reduce((result,shift) =>
    result | (Math.round(((a>>shift)&255)*(1-f)+((b>>shift)&255)*f)<<shift),0)
}

export function image(view,atlas) {
  const pixels = Buffer.alloc(size*(size*3+1))
  const dark = 0x101820
  function pixel(x,y,rgb,alpha=255) {
    const p=y*(size*3+1)+x*3+1
    for (let c=0;c<3;c++) {
      const channel = (rgb >> ((2-c)*8)) & 255
      pixels[p+c] = Math.round((alpha*channel+(255-alpha)*pixels[p+c])/255)
    }
  }
  function rect(x,y,w,h,color) {
    for (let i=0;i<w;i++) for (let j=0;j<h;j++) pixel(x+i,y+j,color)
  }
  function text(label,y,color,start=0,span=size) {
    const scale=2
    const letters = label.toUpperCase().slice(0,Math.floor(span/(6*scale)))
    let x=start+Math.floor((span-(letters.length*6-1)*scale)/2)
    for (const char of letters) {
      const rows=font[char]
      if (rows) for (let j=0;j<7;j++) {
        const row=parseInt(rows.slice(j*2,j*2+2),16)
        for (let i=0;i<5;i++) if (row & (16>>i)) rect(x+i*scale,y+j*scale,scale,scale,color)
      }
      x+=6*scale
    }
  }
  const live = view.state === 'fresh' || view.state === 'partial'
  const base = live ? tint[view.palette] : 0xb5bfd1
  const accent = view.low || view.state === 'partial' ? 0xffba5c : base
  rect(0,0,size,size, dark)
  rect(0,0,size,22,0x202c3b)
  const age = view.age === null ? '' : view.age > 5999 ? '99M+' :
              view.age < 60 ? view.age+'S' : Math.floor(view.age/60)+'M'
  const room = age ? 9-age.length : 10
  const owner = view.owner.length <= room ? view.owner : view.owner.slice(0,room-1)+'.'
  rect(2,2,16,18,accent)
  text(view.state === 'partial' ? 'P':'C',4,dark,2,16)
  text(age ? owner+' '+age : owner,4,accent,20,124)
  if (view.provider != null) {
    const mark=logo(atlas,view.provider,view.palette,view.left)
    for (let y=0,i=0;y<72;y++) for (let x=0;x<72;x++,i+=4) {
      pixel(x+36,y+25,(mark[i]<<16)|(mark[i+1]<<8)|mark[i+2],mark[i+3])
    }
    if (live && view.left >= 0) {
      rect(12,100,120,4,0x344355)
      const width=Math.round(120*view.left/100)
      for (let i=0;i<width;i++) rect(12+i,100,1,4,
        view.palette>=2 ? base : gradient(brand[view.provider],i/Math.max(1,width-1)))
    }
    if (view.low) text('!',53,accent,6,20)
  } else {
    // A pulse is decorative. It does not encode an invented trend.
    const points=[[31,53],[49,53],[58,34],[71,69],[84,43],[90,53],[113,53]]
    for (let i=1;i<points.length;i++) {
      const [x,y]=points[i-1], [u,v]=points[i]
      for (let step=0;step<=48;step++) rect(Math.round(x+(u-x)*step/48)-2,Math.round(y+(v-y)*step/48)-2,5,5,base)
    }
    text(view.label,82,0xffffff)
  }
  return png(pixels)
}
