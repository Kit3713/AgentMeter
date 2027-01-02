// Optional local artwork export after building the root-hosted site. This
// composes synthetic app renders with the gallery’s illustrative desktop.
import {chromium} from 'playwright-core'
import {mkdirSync} from 'node:fs'
import {fileURLToPath} from 'node:url'
import {origin} from './server.mjs'
import {once} from 'node:events'
import assert from 'node:assert/strict'
process.chdir(fileURLToPath(new URL('.', import.meta.url)))
mkdirSync('previews/widgets',{recursive:true})
const server=origin().listen(0,'127.0.0.1')
await once(server,'listening')
const url='http://127.0.0.1:'+server.address().port
let browser
const errors=[]
try{
 browser=await chromium.launch({channel:'chrome'})
 for(const scale of [1,2]) {
   const page=await browser.newPage({viewport:{width:1200,height:630},deviceScaleFactor:scale,reducedMotion:'reduce'})
   await page.route('**/*',route=>new URL(route.request().url()).origin===url?route.continue():route.abort())
   page.on('pageerror',x=>errors.push(x.message))
   page.setDefaultTimeout(6000)
   await page.goto(url+'/widgets/')
   await page.locator('#wg-provider').waitFor()
   await page.evaluate(async()=>{
    const get=s=>document.querySelector(s)
    const scene=get('.wg-scene'),brand=get('.brand').cloneNode(true),body=document.body
    const menu=document.createElement('img'),panel=document.createElement('img')
    menu.src='/widgets/menu-dark.png'
    panel.src='/widgets/pinned-dark.png'
    const strip=get('.wg-strip')
    strip.querySelector('div').replaceWith(menu)
    Object.assign(strip.style,{background:'#000'})
    Object.assign(menu.style,{marginLeft:'auto',width:'50cqw'})
    Object.assign(panel.style,{position:'absolute',right:'3.7cqw',top:'10.15cqw',width:'41.2cqw',height:'auto',filter:'drop-shadow(0 1cqw 1.9cqw #0307135c)'})
    get('.wg-panel').replaceWith(panel)
    await Promise.all([menu.decode(),panel.decode()])
    const poster=document.createElement('main')
    const left=document.createElement('div')
    const title=document.createElement('h1')
    const sub=document.createElement('p')
    const highlight=document.createElement('em')
    const small=document.createElement('p')
    title.append('AI usage',document.createElement('br'),highlight)
    highlight.textContent='at a glance.'
    sub.append('Menu bar, tray, floating panels',document.createElement('br'),'and the terminal.')
    small.textContent='0.9.7 Mac panel  ·  Sample data'
    Object.assign(poster.style,{display:'grid',gridTemplateColumns:'425px 704px',alignItems:'center',height:'630px',padding:'0 0 0 42px',background:'radial-gradient(ellipse at 40% 0%,#1e5150a1,transparent 65%),linear-gradient(145deg,#0c2227,#080e15 62%)'})
    Object.assign(left.style,{display:'flex',alignItems:'flex-start',flexDirection:'column',height:'502px'})
    Object.assign(brand.style,{fontSize:'30px',gap:'10px',letterSpacing:'-.05em'})
    Object.assign(brand.querySelector('img').style,{width:'56px'})
    Object.assign(title.style,{fontSize:'72px',letterSpacing:'-.063em',fontWeight:'700',lineHeight:'1.04',marginTop:'64px'})
    Object.assign(sub.style,{fontSize:'25px',color:'#c6d5df',letterSpacing:'-.025em',lineHeight:'1.48',marginTop:'23px'})
    Object.assign(small.style,{fontSize:'19px',fontWeight:'600',color:'#9fb2c6',marginTop:'auto'})
    scene.setAttribute('data-palette','original')
    scene.classList.add('wg-lab','wg')
    Object.assign(scene.style,{display:'block'})
    left.append(brand,title,sub,small)
    poster.append(left,scene)
    body.replaceChildren(poster)
    await document.fonts.ready
   })
   await page.waitForLoadState('networkidle')
   assert.deepEqual(errors,[])
   if(scale===1)await page.screenshot({path:'previews/widgets/share.png'})
   else await page.locator('.wg-scene').screenshot({path:'previews/widgets/preview.png'})
   await page.close()
 }
}finally{server.close();await browser?.close()}
