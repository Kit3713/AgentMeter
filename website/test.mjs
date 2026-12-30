import {test, before, after} from 'node:test'
import {once} from 'node:events'
import {readFileSync} from 'node:fs'
import assert from 'node:assert/strict'
import {origin} from './server.mjs'
import {headers} from './headers.mjs'
import {download, files, release, repo, docs, version} from './release.mjs'

const classic=version.startsWith('0.7.')
let server, url
const get = (path, options) => fetch(url+path, options)
before(async()=>{
  server=origin().listen(0,'127.0.0.1')
  await once(server,'listening')
  url='http://127.0.0.1:'+server.address().port
})
after(()=>server.close())

test('Pages and local hosting use the same content and headers',async()=>{
  const rules=readFileSync(new URL('dist/_headers',import.meta.url),'utf8')
  for (const page of ['/','/privacy/','/support/','/404.html']) {
    const response=await get(page)
    assert.equal(response.status,200)
    const body=await response.text()
    assert.doesNotMatch(body,/{{/)
    assert.equal(body,readFileSync(new URL('dist'+page+(page.endsWith('/')?'index.html':''),import.meta.url),'utf8'))
    for (const [key,value] of Object.entries(headers)) {
      assert.equal(response.headers.get(key),value)
      assert.ok(rules.includes('  '+key+': '+value+'\n'))
    }
  }
})
test('page links, fragments, icon symbols, fonts and images resolve', async()=>{
  const refs = new Set()
  for (const page of ['/','/privacy/','/support/','/404.html','/style.css']) {
    const body=await (await get(page)).text()
    for (const [,link] of body.matchAll(/(?:href="|src="|url\()([^")]+)/g)) {
      if (!link.startsWith('https://')) refs.add(new URL(link,url+page).href)
    }
  }
  for (const ref of refs) {
    const {pathname,hash,origin}=new URL(ref)
    assert.equal(origin,url)
    const response=await get(pathname)
    assert.equal(response.status,200,ref)
    if(hash) assert.ok((await response.text()).includes('id="'+hash.slice(1)+'"'),ref)
    else assert.ok((await response.arrayBuffer()).byteLength>0,ref)
  }
})
test('downloads point to one explicit stable release',async()=>{
  const page=await (await get('/')).text()
  for(const link of [release,...Object.keys(files).map(download),download('SHA256SUMS')])
    assert.ok(page.includes('href="'+link+'"'),link)
  const stable=page.match(/<section [^>]*id="download"[^>]*>([\s\S]*?)<\/section>/)?.[1]
  assert.ok(stable?.includes('Stable release · v'+version))
  assert.doesNotMatch(stable,/swift-parity|preview/i)
  const links=[...stable.matchAll(/href="([^"]*\/releases\/download\/[^"]+)"/g)].map(match=>match[1])
  assert.deepEqual(links.sort(),[...Object.keys(files).map(download),download('SHA256SUMS')].sort())
  assert.match(version,/^\d+\.\d+\.\d+$/)
  assert.equal(release,repo+'/releases/tag/v'+version)
  assert.deepEqual(files,{
    mac:'macOS-arm64.pkg',zip:'macOS-arm64.zip',win:'Windows-x64-Setup.exe',
    linux:'Linux-x86_64.AppImage',winCLI:'Windows-x64-CLI.zip',linuxCLI:'Linux-x86_64-CLI.tar.gz'
  })
  for(const [key,suffix] of Object.entries(files))
    assert.equal(download(key),repo+'/releases/download/v'+version+'/AgentMeter-'+version+'-'+suffix)
  assert.equal(download('SHA256SUMS'),repo+'/releases/download/v'+version+'/SHA256SUMS')
  assert.match(stable,/Apple silicon · macOS 14\+<br>Signed app and installer/)
  assert.match(stable,/Windows 10 or 11 · x64<br>Unsigned installer/)
  assert.match(stable,/x86-64 · X11 or XWayland/)
  assert.throws(()=>download('typo'))
})
test('stable dashboard guides keep old bookmarks and link to versioned documentation',async()=>{
  const home=await (await get('/')).text()
  const support=await (await get('/support/')).text()
  assert.equal(docs,repo+'/blob/v'+version)
  assert.doesNotMatch(home+support,/feature\/swift-parity|Development preview|Shared engine preview|v0\.6\.1/)
  assert.ok(home.includes('id="preview"') && support.includes('id="engine-preview"'))
  assert.ok(home.includes('New in v'+version))
  assert.ok(home.includes('href="/support/#workspace"') && support.includes('id="workspace"'))
  assert.ok(home.includes('href="/support/#management"') && support.includes('id="management"'))
  assert.ok(support.includes((classic?'Workspace':'Usage')+' → Analytics') && support.includes('Views → Show CLI query'))
  assert.ok(support.includes('private filter values'))
  assert.ok(support.includes((classic?'Workspace':'Fleet')+' → Management') && support.includes('expiring permission'))
  assert.ok(support.includes('Install stable v'+version) && support.includes(download('SHA256SUMS')))
  for(const file of ['ROADMAP.md','METRICS.md','FLEET.md','Desktop/README.md','docs/history.md',
    'docs/analytics.md','docs/execution.md','docs/diagnostics.md','docs/laboratory.md','docs/finance.md',
    'docs/fleet-management.md',...(classic ? [] : ['docs/storage.md','docs/storage-folders.md',
    'docs/storage-health.md','docs/storage-audit.md','docs/fleet-tools-ui.md','docs/fleet-tools.md',
    'docs/fleet-coverage.md','docs/quotas.md','docs/storage-linux.md'])]) {
    assert.ok((home+support).includes('href="'+docs+'/'+file),file)
    assert.ok(readFileSync(new URL('../'+file,import.meta.url),'utf8').length>0)
  }
})
test('the storage guide and permissions match the published desktop generation',async()=>{
  const [home,support,privacy]=await Promise.all(['/','/support/','/privacy/'].map(async path=>(await get(path)).text()))
  if (classic) {
    assert.doesNotMatch(home+support+privacy,/storage\.png|\/docs\/storage|agentmeter storage|opaque IDs|#storage"/)
    for(const image of ['storage','storage-chain','storage-fleet'])
      assert.equal((await get('/'+image+'.png')).status,404)
    return
  }
  assert.doesNotMatch(home+support,/Workspace/)
  for(const term of ['Largest increase','agentmeter fleet watch --history','agentmeter claude --json',
                      'agentmeter quotas --account CC --latest --json','No 5h cap'])
    assert.ok(support.includes(term),term)
  for(const section of ['Activity','Usage','Performance','Storage','Local AI','Fleet','Diagnostics'])
    assert.ok(support.includes(section),section)
  assert.ok(home.includes('href="/#storage"') && home.includes('href="/support/#storage"'))
  assert.match(home, /src="\/storage.png" width="\d+" height="\d+"/)
  for(const id of ['overview','build','fleet']){
    assert.ok(home.includes('aria-controls="'+id+'-example"'))
    assert.ok(home.includes('<figure id="'+id+'-example">'))
  }
  for(const image of ['storage','storage-chain','storage-fleet']){
    const response=await get('/'+image+'.png')
    assert.equal(response.status,200)
    assert.match(response.headers.get('content-type'),/^image\/png/)
    await response.arrayBuffer()
  }
  assert.ok(home.includes('Windows process transfers can include network traffic'))
  assert.ok(home.includes('completed disk requests'))
  assert.ok(home.includes('Keep your place.') && home.includes('Switch computers and keep Storage open.'))
  assert.ok(support.includes('Explore writers') && support.includes('Continue scan'))
  assert.ok(support.includes('Set up viewing') && support.includes('lifetime estimate'))
  assert.ok(support.includes('Connections → Remote setup') && support.includes('Connections and details → More → Remote setup'))
  for (const guide of ['fleet-dashboard','fleet-transport-research']) {
    assert.ok(support.includes('href="'+docs+'/docs/'+guide+'.md"'))
    assert.ok(readFileSync(new URL('../docs/'+guide+'.md',import.meta.url),'utf8').length>500)
  }
  assert.ok(support.includes('Storage → Overview') && support.includes('Live I/O'))
  assert.ok(support.includes('Show runs') && support.includes('agentmeter storage writers --since 7d --by chain --labels --json'))
  assert.ok(support.includes('Measure AI data') && support.includes('Check now'))
  assert.ok(support.includes('Check disk writes') && support.includes('machine-wide sample'))
  assert.ok(support.includes('Windows process transfers can include network traffic'))
  assert.ok(support.includes('Usage → Analytics → Fleet usage') && support.includes('opaque IDs'))
  assert.ok(support.includes('manage inspect studio storage writers') && support.includes('Read cache'))
  assert.ok(privacy.includes('audit receipt') && privacy.includes('private paths'))
  assert.ok(privacy.includes('Storage measurements') && privacy.includes('opaque IDs'))
})
test('terminal examples are read-only commands from the matching guide',async()=>{
  const home=await (await get('/')).text()
  const support=await (await get('/support/')).text()
  const examples=[...home.matchAll(/data-command="([^"]+)" data-summary="([^"]+)">([^<]+)<\/button>/g)]
  const sections=['Analytics','Execution tree','Incidents','Model lab','Costs','Management']
  const guides=['analytics','execution','diagnostics','laboratory','finance','fleet-management']
  if (!classic) {
    sections.push('Performance','Storage','Drive health')
    guides.push('diagnostics','storage','storage-health')
    assert.ok(support.includes('<code>agentmeter storage --since 7d --json</code>'))
    assert.equal(examples[6][1],'agentmeter impact --since 1h --json')
    assert.equal(examples[7][1],'agentmeter storage --since 7d --json')
    assert.equal(examples[8][1],'agentmeter storage health --json')
  }
  assert.deepEqual(examples.map(match=>match[3]),sections)
  for(const [i,[,command,summary]] of examples.entries()) {
    assert.match(command,/^agentmeter (analytics|tree|incidents|lab|finance|manage list|impact|storage) [A-Za-z0-9 -]*--json$/)
    assert.doesNotMatch(command,/--apply|--labels|--scan|--refresh|--sync/)
    assert.ok(summary.length>20)
    const guide=readFileSync(new URL('../docs/'+guides[i]+'.md',import.meta.url),'utf8')
    assert.ok(guide.includes(command),command)
  }
  assert.ok(support.includes('<code>'+examples[0][1]+'</code>'))
})
test('static origin handles missing content, redirects, methods and revalidation',async()=>{
  for(const path of ['/missing','/_headers','/server.mjs','/README.md']) {
    const response=await get(path)
    assert.equal(response.status,404)
    assert.match(await response.text(),/Page not found/)
  }
  assert.equal((await get('/support',{redirect:'manual'})).headers.get('location'),'/support/')
  assert.equal((await get('/',{method:'POST'})).status,405)
  const head=await get('/site.js?cache=1',{method:'HEAD'})
  assert.equal(await head.text(),'')
  assert.match(head.headers.get('content-type'),/^text\/javascript/)
  assert.equal((await get('/site.js',{headers:{'If-None-Match':head.headers.get('etag')}})).status,304)
})

test('mobile links separate signed downloads from public beta invitations', async()=>{
  const {mobile,betaLinks,testFlight,playTest,closedTest,testerGroup}=await import('./release.mjs')
  const page=await (await get('/')).text()
  for(const link of [mobile.apk,mobile.apkChecksums,mobile.phoneSource,...[testFlight,playTest].filter(Boolean)])
    assert.ok(page.includes('href="'+link+'"'),link)
  assert.doesNotMatch(page,/appstoreconnect\.apple\.com|play\.google\.com\/console|\.aab"|\.ipa"/)
  assert.match(betaLinks('','').iosAction,/TestFlight invitation unavailable/)
  assert.doesNotMatch(page,/awaits Google approval|after Apple review|iPadOS 26\+ · Build \d+/)
  const invitation='https://testflight.apple.com/join/ABcd1234'
  const pending=betaLinks(invitation,'',false,'')
  const optIn='https://play.google.com/apps/testing/io.github.kit3713.agentmeter.mobile'
  assert.match(pending.playEnrollment,/Check back for the Play opt-in link/)
  assert.doesNotMatch(pending.playEnrollment,/href=/)
  const enrolled=betaLinks(invitation,'',false,optIn)
  assert.ok(enrolled.playEnrollment.includes('href="'+optIn+'"'))
  assert.match(enrolled.playEnrollment,/Opt in on Google Play/)
  assert.doesNotMatch(enrolled.playEnrollment,/Check back for/)
  assert.throws(()=>betaLinks(invitation,'',false,'https://play.google.com/apps/testing/another.app'))
  assert.equal(page.includes('href="'+optIn+'"'),Boolean(playTest || closedTest))
  assert.equal(page.includes('id="play-test"'),!playTest)
  if (!playTest) {
    assert.equal(testerGroup,'https://groups.google.com/g/agentmeter-android-testers/about')
    assert.ok(page.includes('href="'+testerGroup+'"'))
    assert.match(page,/12 Android testers/)
    assert.match(page,/14 consecutive days/)
    assert.match(page,/Join group/)
    assert.equal(page.includes('Check back for the Play opt-in link'),!closedTest)
    assert.equal(page.includes('2. Opt in on Google Play'),Boolean(closedTest))
  }
  assert.match(pending.iosAction,/View TestFlight invite/)
  assert.match(pending.iosStatus,/Check availability in TestFlight/)
  assert.ok(pending.playAction.includes(mobile.apk))
  const open=betaLinks(invitation,optIn,true)
  assert.match(open.iosAction,/Join TestFlight/)
  assert.match(open.playAction,/Join Google Play beta/)
  assert.ok(open.androidExtra.includes(mobile.apk))
  assert.match(page,/AgentMeter open beta/)
  assert.throws(()=>betaLinks('https://appstoreconnect.apple.com/apps',''))
  assert.throws(()=>betaLinks('','https://play.google.com/console'))
})
