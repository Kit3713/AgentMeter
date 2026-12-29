// CI runs this optional check against the built image using a temporary browser profile.
import {chromium} from 'playwright-core'
import assert from 'node:assert/strict'
import {mkdirSync} from 'node:fs'
import {version} from './release.mjs'

const classic=version.startsWith('0.7.')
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
    await page.click('.stats button:nth-child(2)')
    await page.click('.range button:last-child')
    await page.click('.agent:nth-child(2)')
    assert.equal(await page.textContent('#chart-title'),'Codex · CPU usage')
    await page.press('#plot','ArrowLeft')
    assert.match(await page.textContent('output'),/Codex.*%/)
    const buttons=page.locator('.cmds button')
    const expected=classic?6:9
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
    if(!classic){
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
    }
    await page.click('#preview a[href="/support/#workspace"]')
    await page.waitForURL(url+'/support/#workspace')
    await page.evaluate(()=>document.fonts.ready)
    assert.ok(await page.locator('#engine-preview').isVisible())
    assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'guide overflow at '+width)
    assert.ok(await page.locator('.guide-query').evaluateAll(items=>items.every(el=>el.scrollWidth<=el.clientWidth)),'command overflow at '+width)
    await page.click('.guide-links a[href="#management"]')
    await page.waitForURL(url+'/support/#management')
    if(!classic) {
      await page.locator('#subscription-check summary').press('Enter')
      const example=page.locator('#subscription-check .guide-query')
      assert.ok(await example.isVisible())
      assert.ok(await example.evaluate(el=>el.scrollWidth<=el.clientWidth),'quota example at '+width)
      assert.ok((await example.innerText()).includes('quotas --account CC --latest'))
    }
    await page.click('#workspace a[href="/#download"]')
    await page.waitForURL(url+'/#download')
    await page.click('.more a[href="/support/"]')
    await page.waitForURL(url+'/support/')
    await page.click('footer a[href="/privacy/"]')
    await page.waitForURL(url+'/privacy/')
    assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth))
    console.log('Passed browser checks at '+width+'px')
  }
  assert.deepEqual(errors,[])
} finally { await browser.close() }
