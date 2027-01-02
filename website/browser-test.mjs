// CI runs this optional check against the built image using a temporary browser profile.
import {chromium} from 'playwright-core'
import assert from 'node:assert/strict'
import {mkdirSync} from 'node:fs'
import {download} from './release.mjs'
import {pages} from './search.mjs'

const port=Number(process.env.SITE_TEST_PORT || 8787)
assert.ok(Number.isInteger(port) && port>0 && port<=65535)
const url='http://127.0.0.1:'+port
const errors=[]
mkdirSync('previews',{recursive:true})
const browser=await chromium.launch({channel:'chrome'})
try {
  const page=await browser.newPage({reducedMotion:'reduce'})
  await page.route('**/*',route=>{
    if(new URL(route.request().url()).origin===url) return route.continue()
    errors.push('External request in static preview')
    return route.abort()
  })
  page.on('pageerror', e=>errors.push(e.message))
  page.on('console', msg=>{if(msg.type()==='error') errors.push(msg.text())})
  page.on('response', r=>{if(!r.ok() && r.status()>=400) errors.push(r.url())})
  page.setDefaultTimeout(5000)
  for (const width of [1440,390,320,768,821,1024,1280]) {
    await page.setViewportSize({width,height:width>1000?950:844})
    await page.goto(url)
    await page.waitForSelector('#graph svg')
    await page.evaluate(()=>document.fonts.ready)
    if ([1440,390].includes(width)) {
      await page.screenshot({path:'previews/home-'+width+'.png'})
      await page.screenshot({path:'previews/full-'+width+'.png',fullPage:true})
    }
    assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'page overflow at '+width)
    if(width<=820){
      await page.click('#menu')
      await page.click('nav a[href="/#cli"]')
      assert.equal(await page.isVisible('nav'),false)
    }
    const activeComputer=page.locator('.sample-hosts button')
    const totals=page.locator('.stats b').first()
    const sampleValues=['24.8M','22.8M','9.1M']
    for(const host of [1,2,0]){
      await activeComputer.nth(host).press('Enter')
      assert.equal(await totals.textContent(),sampleValues[host])
      assert.equal(await page.locator('.sample-hosts [aria-pressed=true]').count(),1)
      const sum=await page.locator('.agent span:nth-child(2)').evaluateAll(cells=>cells.reduce((n,cell)=>n+parseFloat(cell.textContent),0))
      assert.equal(sum.toFixed(1)+'M',sampleValues[host])
    }
    await page.click('.stats button:nth-child(2)')
    await page.click('.range button:last-child')
    await page.click('.agent:nth-child(2)')
    assert.equal(await page.textContent('#chart-title'),'Codex · CPU usage')
    await page.press('#plot','ArrowLeft')
    assert.match(await page.textContent('output'),/Codex.*%/)
    await page.press('#plot','Escape')
    assert.equal(await page.locator('#plot output').isVisible(),false)
    const choices=page.locator('.durations button')
    for(const [i,expected] of ['20 minutes','5 minutes','40 minutes short'].entries()){
      await choices.nth(i).press('Space')
      assert.ok((await page.textContent('#plan-result')).includes(expected))
      assert.equal(await choices.nth(i).getAttribute('aria-pressed'),'true')
    }
    await page.locator('#preview .scenario summary').press('Enter')
    assert.ok(await page.locator('#preview .scenario details p').isVisible())
    const hosts=page.locator('.node-list button')
    for(const [i,word] of ['Studio Mac','Build PC','Model server'].entries()){
      await hosts.nth(i).press('Enter')
      assert.ok((await page.locator('.host-data p').textContent()).startsWith(word))
      assert.equal(await page.locator('.host-data strong').first().textContent(),['19%','68%','42%'][i])
      assert.equal(await page.locator('.node-list [aria-pressed=true]').count(),1)
    }
    assert.equal(await page.locator('#plugins .button').getAttribute('href'),download('plugins'))
    const buttons=page.locator('.cmds button')
    const sample=page.locator('#privacy-review details')
    assert.equal(await sample.count(),3)
    for(const index of [0,2,1]){
      await sample.nth(index).locator('summary').press('Enter')
      assert.equal(await page.locator('#privacy-review details[open]').count(),1)
      assert.ok(await sample.nth(index).locator('p').isVisible())
    }
    if([390,1440].includes(width))await page.locator('#privacy-review').screenshot({path:'previews/privacy-'+width+'.png'})
    const expected=15
    assert.equal(await buttons.count(),expected)
    for(let i=0;i<expected;i++){
      const button=buttons.nth(i)
      if(i%2) await button.press('Enter')
      else await button.click()
      assert.equal(await button.getAttribute('aria-pressed'),'true')
      assert.equal(await page.locator('.cmds [aria-pressed=true]').count(),1)
      assert.equal(await page.textContent('#command'),await button.getAttribute('data-command'))
      assert.equal(await page.textContent('#example'),await button.getAttribute('data-summary'))
      assert.ok(await page.locator('.screen').evaluate(el=>el.scrollWidth<=el.clientWidth),'terminal overflow at '+width)
    }
    if(width<=820) await page.click('#menu')
    await page.click('nav a[href="/#storage"]')
    await page.waitForURL(url+'/#storage')
    const storage=page.locator('#storage')
    const gallery=storage.locator('.storage-views')
    const height=await gallery.evaluate(el=>el.clientHeight)
    const show=async (id,image)=>{
      const chosen=gallery.getByRole('radio',{checked:true})
      assert.equal(await chosen.getAttribute('aria-controls'),id+'-example')
      assert.equal(await gallery.locator('figure:visible').count(),1)
      const shot=gallery.locator('#'+id+'-example')
      assert.ok(await shot.isVisible())
      assert.equal(await shot.locator('a').getAttribute('href'),'/'+image+'.png')
      const img=shot.locator('img')
      await img.evaluate(el=>el.decode())
      assert.ok(await img.evaluate(el=>el.naturalWidth===Number(el.getAttribute('width')) &&
        el.naturalHeight===Number(el.getAttribute('height'))))
      assert.ok(await gallery.evaluate((el,h)=>el.clientHeight===h && el.scrollWidth<=el.clientWidth,height))
      if ([1440,390].includes(width)) await storage.screenshot({path:'previews/'+image+'-'+width+'.png'})
    }
    await gallery.locator('label[for=overview-shot]').click()
    await show('overview','storage')
    await gallery.getByRole('radio',{name:'Overview'}).press('ArrowRight')
    await show('build','storage-chain')
    await gallery.locator('label[for=fleet-shot]').click()
    await show('fleet','storage-fleet')
    await gallery.getByRole('radio',{name:'Fleet'}).press('ArrowRight')
    await show('overview','storage')
    await page.click('#storage a[href="/support/#storage"]')
    await page.waitForURL(url+'/support/#storage')
    assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'storage guide overflow at '+width)
    for(const detail of await page.locator('#storage details').all()){
      await detail.locator('summary').press('Enter')
      assert.ok(await detail.locator('p').first().isVisible())
    }
    await page.click('#workspace a[href="/#cli"]')
    await page.waitForURL(url+'/#cli')
    await page.click('#preview a[href="/support/#workspace"]')
    await page.waitForURL(url+'/support/#workspace')
    await page.evaluate(()=>document.fonts.ready)
    assert.ok(await page.locator('#engine-preview').isVisible())
    assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'guide overflow at '+width)
    assert.ok(await page.locator('.guide-query').evaluateAll(items=>items.every(el=>el.scrollWidth<=el.clientWidth)),'command overflow at '+width)
    await page.click('.guide-links a[href="#management"]')
    await page.waitForURL(url+'/support/#management')
    await page.locator('#subscription-check summary').press('Enter')
    const example=page.locator('#subscription-check .guide-query')
    assert.ok(await example.isVisible())
    assert.ok(await example.evaluate(el=>el.scrollWidth<=el.clientWidth),'quota example at '+width)
    assert.ok((await example.innerText()).includes('quotas --account CC --latest'))
    await page.locator('a[href="/guides/power/#fleet-totals"]').press('Enter')
    await page.waitForURL(url+'/guides/power/#fleet-totals')
    assert.ok(await page.locator('#fleet-totals').isVisible())
    assert.ok(await page.locator('#fleet-totals + pre').evaluate(el=>el.scrollWidth<=el.clientWidth),'fleet command at '+width)
    await page.locator('a[href="/support/#power-gaps"]').press('Enter')
    await page.waitForURL(url+'/support/#power-gaps')
    assert.ok(await page.locator('#power-gaps').isVisible())
    assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'power help at '+width)
    await page.click('#workspace a[href="/#download"]')
    await page.waitForURL(url+'/#download')
    await page.click('.more a[href="/support/"]')
    await page.waitForURL(url+'/support/')
    await page.click('footer a[href="/privacy/"]')
    await page.waitForURL(url+'/privacy/')
    assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth))
    await page.click('footer a[href="/guides/"]')
    assert.equal(await page.locator('.library .guide-list a').count(),6)
    await page.locator('.library a[href="/guides/ai-privacy/"]').press('Enter')
    await page.waitForURL(url+'/guides/ai-privacy/')
    assert.ok(await page.locator('#local-ai').isVisible())
    await page.locator('details summary').last().press('Enter')
    await page.locator('a[href="/privacy/#ai-review"]').press('Enter')
    await page.waitForURL(url+'/privacy/#ai-review')
    assert.ok(await page.locator('#ai-review').isVisible())
    // Chrome can still move focus to the URL fragment after load, stealing
    // Enter or Space from the next control at narrow sizes.
    const settleFragment = async () => page.evaluate(async()=>{
      await document.fonts.ready
      await new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(()=>done())))
    })
    await settleFragment()
    const replayLink=page.locator('a[href="/security/#replay"]')
    await replayLink.scrollIntoViewIfNeeded()
    await replayLink.focus()
    await page.waitForFunction(()=>document.activeElement?.getAttribute('href')==='/security/#replay')
    await Promise.all([
      page.waitForURL(url+'/security/#replay',{waitUntil:'domcontentloaded'}),
      page.keyboard.press('Enter')
    ])
    await page.waitForLoadState('load')
    await settleFragment()
    const gap=page.locator('#replay-gap')
    const outcome=page.locator('#replay-result')
    assert.ok((await outcome.innerText()).includes('High priority'))
    assert.equal(await page.locator('#replay-events li:visible').count(),3)
    await gap.press('Space')
    await page.locator('#replay-gap:checked').waitFor({state:'attached'})
    assert.ok((await outcome.innerText()).includes('Insufficient evidence'))
    assert.equal(await page.locator('#replay-events li:visible').count(),4)
    assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'security overflow at '+width)
    if([390,1440].includes(width))await page.locator('.security-replay').screenshot({path:'previews/replay-'+width+'.png'})
    await page.locator('label[for="replay-gap"]').click()
    assert.ok((await outcome.innerText()).includes('High priority'))
    assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'security replay at '+width)
    const privateExample=page.locator('#private-alerts details')
    await privateExample.locator('summary').press('Enter')
    assert.ok(await privateExample.locator('dl').isVisible())
    assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'private review at '+width)
    if([390,1440].includes(width))await page.locator('#private-alerts').screenshot({path:'previews/private-review-'+width+'.png'})
    await privateExample.locator('summary').press('Space')
    assert.ok(!await privateExample.locator('dl').isVisible())
    if(width===320)await page.locator('.platform-tests').screenshot({path:'previews/security-platforms-320.png'})
    if([390,1440].includes(width)){
      await page.evaluate(()=>window.scrollTo(0,0))
      await page.screenshot({path:'previews/security-'+width+'.png'})
    }
    const policy=page.locator('#privacy-policy details')
    await policy.locator('summary').press('Enter')
    assert.ok(await policy.locator('#policy-controls').isVisible())
    assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'policy overflow at '+width)
    await policy.locator('summary').press('Space')
    assert.ok(!await policy.locator('#policy-controls').isVisible())
    await page.goto(url+'/guides/')
    await page.locator('.library a[href="/guides/plan-limits/"]').click()
    await page.waitForURL(url+'/guides/plan-limits/')
    const schedules=page.locator('.schedules button')
    for(const [i,expected] of [[1,'24 h'],[2,'Unavailable'],[0,'43.6 h']]){
      await schedules.nth(i).press('Enter')
      assert.equal(await page.textContent('#week-eta'),expected)
      assert.equal(await page.locator('#week-meter').isVisible(),i!==2)
    }
    if([390,1440].includes(width)){
      await page.screenshot({path:'previews/plan-'+width+'.png',fullPage:true})
      for(const p of pages.filter(p=>p.guide)){
        await page.goto(url+p.route)
        await page.evaluate(()=>document.fonts.ready)
        await page.locator('.guide-shot img').evaluate(async el=>{el.loading='eager';await el.decode()})
        assert.ok(await page.locator('.guide-shot img').evaluate(el=>el.naturalWidth===Number(el.getAttribute('width')) &&
          el.naturalHeight===Number(el.getAttribute('height'))),p.route)
        assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),p.route)
        assert.ok(await page.locator('.guide-query').evaluateAll(items=>items.every(el=>el.scrollWidth<=el.clientWidth)),p.route)
      }
    }
    await page.goto(url+'/measurements/')
    await page.evaluate(()=>document.fonts.ready)
    assert.ok(await page.locator('#measure-title').isVisible())
    assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'measurement overflow at '+width)
    if([390,1440].includes(width))await page.screenshot({path:'previews/methods-top-'+width+'.png'})
    await page.locator('#lab-minutes').press('Home')
    assert.equal(await page.textContent('#lab-system'),'Unknown')
    assert.equal(await page.textContent('#lab-ai'),'Unknown')
    await page.locator('#lab-minutes').press('End')
    assert.equal(await page.textContent('#lab-system'),'75 Wh')
    assert.equal(await page.textContent('#lab-ai'),'18 Wh')
    for(let i=0;i<4;i++)await page.locator('#lab-minutes').press('ArrowLeft')
    assert.equal(await page.textContent('#lab-system'),'50 Wh')
    assert.equal(await page.textContent('#lab-ai'),'12 Wh')
    assert.equal(await page.getAttribute('#lab-stop','d'),'M304 10V119')
    if([390,1440].includes(width)){
      await page.screenshot({path:'previews/measurement-'+width+'.png'})
      await page.locator('.energy-lab').screenshot({path:'previews/lab-'+width+'.png'})
    }
    const trace=page.locator('#trace-minute')
    assert.equal(await page.textContent('#trace-time'),'10:21')
    assert.equal(await page.textContent('#trace-share'),'24%')
    await page.locator('.trace-gap').click()
    assert.equal(await page.textContent('#trace-time'),'10:13')
    assert.equal(await page.textContent('#trace-system'),'—')
    assert.equal(await page.textContent('#trace-ai'),'—')
    assert.equal(await page.getAttribute('#trace-ai-dot','visibility'),'hidden')
    await page.locator('.trace-gap').click()
    assert.equal(await page.textContent('#trace-ai'),'18 W')
    await trace.press('Home')
    for (let i=0;i<=30;i++) {
      assert.equal(await trace.inputValue(),String(i))
      const values=await page.evaluate(()=>{
        const field=document.querySelector('.trace-field').getBoundingClientRect()
        const cursor=document.querySelector('#trace-cursor').getBoundingClientRect()
        const system=document.querySelector('#trace-system-dot').getBoundingClientRect()
        const ai=document.querySelector('#trace-ai-dot').getBoundingClientRect()
        return [(cursor.left-field.left)/field.width,system.left+system.width/2-cursor.left,
          ai.left+ai.width/2-cursor.left,100*(field.bottom-system.top-system.height/2)/field.height,
          100*(field.bottom-ai.top-ai.height/2)/field.height]
      })
      const [cursor,host,ai,watts,part]=values
      assert.ok(Math.abs(cursor-i/30)<0.001,'selected minute at '+width)
      if (i>=12 && i<=14) {
        assert.equal(await page.getAttribute('#trace-system-dot','visibility'),'hidden')
        assert.equal(await page.textContent('#trace-share'),'—')
      } else {
        assert.ok(Math.max(Math.abs(host),Math.abs(ai))<0.1,'aligned markers at '+width)
        assert.equal(await page.textContent('#trace-system'),Math.round(watts)+' W')
        assert.equal(await page.textContent('#trace-ai'),Math.round(part)+' W')
        assert.equal(await page.textContent('#trace-share'),Math.round(1000*Math.round(part)/Math.round(watts))/10+'%')
      }
      if(i<30) await trace.press('ArrowRight')
    }
    const box=await trace.boundingBox()
    await page.mouse.click(box.x+box.width*0.7,box.y+box.height/2)
    assert.equal(await trace.inputValue(),'21')
    assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'chart overflow at '+width)
    if([390,1440].includes(width)) await page.locator('.power-trace').screenshot({path:'previews/trace-'+width+'.png'})
    await page.goto(url+'/#packages')
    for (const selector of ['#mac-homebrew','#linux-homebrew','#scoop-install']) {
      assert.ok(await page.locator(selector).isVisible(),selector+' visible at '+width)
      const button=page.locator('[data-copy-code="'+selector.slice(1)+'"]')
      assert.equal((await page.textContent(selector)).trim().split('\n').length,1)
      assert.ok(await button.isVisible())
    }
    assert.ok(!(await page.locator('#linux-cli').isVisible()))
    await page.locator('#packages details:nth-child(2) summary').press('Enter')
    assert.ok(await page.locator('#linux-cli').isVisible())
    await page.locator('#packages details:last-child summary').press('Enter')
    assert.ok(await page.locator('#codex-plugin').isVisible())
    assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'package overflow at '+width)
    if([390,1440].includes(width))await page.locator('#packages').screenshot({path:'previews/pkgs-'+width+'.png'})
    console.log('Passed browser checks at '+width+'px')
  }
  // Coverage and both synthetic outcomes are plain HTML, also on a narrow
  // browser with scripting disabled.
  const offline=await browser.newPage({javaScriptEnabled:false,reducedMotion:'reduce',viewport:{width:320,height:800}})
  offline.setDefaultTimeout(5000)
  await offline.route('**/*',route=>{
    if(new URL(route.request().url()).origin===url) return route.continue()
    errors.push('External request in offline replay')
    return route.abort()
  })
  await offline.goto(url+'/security/')
  assert.equal(await offline.locator('.sample-coverage dt').count(),6)
  await offline.locator('#replay-gap').press('Space')
  assert.ok((await offline.locator('#replay-result').innerText()).includes('Insufficient evidence'))
  assert.ok(await offline.evaluate(()=>document.documentElement.scrollWidth<=innerWidth))
  await offline.close()
  console.log('Passed security replay with JavaScript disabled')
  assert.deepEqual(errors,[])
} finally { await browser.close() }
