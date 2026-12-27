// CI runs this optional check against the built image using a temporary browser profile.
import {chromium} from 'playwright-core'
import assert from 'node:assert/strict'
import {mkdirSync} from 'node:fs'

const url='http://127.0.0.1:8787'
const errors=[]
mkdirSync('previews',{recursive:true})
const browser=await chromium.launch({channel:'chrome'})
try {
  const page=await browser.newPage({reducedMotion:'reduce'})
  page.on('pageerror', e=>errors.push(e.message))
  page.on('console', msg=>{if(msg.type()==='error') errors.push(msg.text())})
  page.on('response', r=>{if(!r.ok() && r.status()>=400) errors.push(r.url())})
  page.setDefaultTimeout(5000)
  for (const width of [1440,390,320,768,1024,1280]) {
    await page.setViewportSize({width,height:width>1000?950:844})
    await page.goto(url)
    await page.waitForSelector('#graph svg')
    await page.evaluate(()=>document.fonts.ready)
    if ([1440,390].includes(width)) {
      await page.screenshot({path:'previews/home-'+width+'.png'})
      await page.screenshot({path:'previews/full-'+width+'.png',fullPage:true})
    }
    assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'page overflow at '+width)
    if(width<=730){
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
    await page.click('.cmds button:nth-child(3)')
    assert.match(await page.textContent('#command'),/agentmeter\.exe/)
    await page.click('#preview a[href="/support/#engine-preview"]')
    await page.waitForURL(url+'/support/#engine-preview')
    await page.evaluate(()=>document.fonts.ready)
    assert.ok(await page.locator('#engine-title').isVisible())
    assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'guide overflow at '+width)
    assert.ok(await page.locator('.preview-query').evaluate(el=>el.scrollWidth<=el.clientWidth),'command overflow at '+width)
    await page.click('#engine-preview a[href="/#download"]')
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
