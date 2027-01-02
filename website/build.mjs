import {readFileSync, writeFileSync, mkdirSync, rmSync, copyFileSync, existsSync} from 'node:fs'
import {fileURLToPath} from 'node:url'
import {createHash} from 'node:crypto'
import {version, repo, release, docs, download, mobile, betaLinks, testFlight, testFlightApproved, playTest} from './release.mjs'
import {headers} from './headers.mjs'
import {pages, searchHead, breadcrumbs, sitemap, robots, textIndex, pluginCatalog} from './search.mjs'
import {guideList, related} from './guides.mjs'
import {powerTrace} from './trace.mjs'
import {widgetLab,widgetShowcase} from './widgets.mjs'

process.chdir(fileURLToPath(new URL('.', import.meta.url)))
const base = process.env.SITE_BASE || ''
if (base && !/^\/[A-Za-z0-9_-][A-Za-z0-9_.-]*$/.test(base)) throw Error('Expected SITE_BASE=/repository')
const read = f => readFileSync(f, 'utf8')
function screenshot(name) {
  const image=readFileSync('dist/'+name+'.png')
  if (image.toString('ascii',1,4)!=='PNG' || image.toString('ascii',12,16)!=='IHDR')
    throw Error('Expected a PNG for '+name)
  return 'width="'+image.readUInt32BE(16)+'" height="'+image.readUInt32BE(20)+'"'
}
rmSync('dist', {force:true, recursive:true})
for(const dir of ['fonts','examples','guides','widgets']) mkdirSync('dist/'+dir, {recursive:true})
for (const file of ['site.js','waves.svg','share.png','security-preview.png','fonts/Inter-LICENSE.txt',
  'widgets.js','aurora.svg','widgets/compact.png','widgets/windows.png','widgets/linux.png','widgets/marks.png',
  'widgets/share.png','widgets/preview.webp','widgets/widgetkit-fleet.webp',
  ...['dark','light','ocean','mint','plum','peach'].map(tone=>'widgets/mac-'+tone+'.png'),
  ...['qt-plans','qt-waiting','qt-stale','qt-history','linux-view','linux-pair'].map(name=>'widgets/'+name+'.png'),
  ...['menu-dark','pinned-dark','pinned-light','menu-four','panel-four','widgetkit'].map(name=>'widgets/'+name+'.png'),
  ...['outlook','watchdog','days','power','ai-privacy'].map(name=>'examples/'+name+'.webp'),
  ...[400,500,600,700].map(weight=>'fonts/inter-latin-'+weight+'-normal.woff2')
]) copyFileSync('static/'+file,'dist/'+file)
for (const [file, name] of [
  ['Packaging/AgentMeter.png','icon.png'],['docs/images/dashboard.png','agents.png'],
  ['docs/images/compiler-writes.png','compiler-writes.png'],
  ...['storage','storage-chain','storage-fleet'].map(name=>['Desktop/screenshots/windows-'+name+'.png',name+'.png']),
  ['Phone/docs/iphone-fleet.png','fleet.png'],['Phone/docs/iphone-models.png','models.png'],
  ['Logos/LICENSE','logos-license.txt'],['LICENSE','license.txt'],
  ...['claude','codex','antigravity','gemini','grok'].map(n => ['Logos/'+n+'.svg',n+'.svg'])
]) copyFileSync('../'+file,'dist/'+name)
copyFileSync('icons.svg','dist/icons.svg')
// Pages caches assets across deployments. A returning browser must fetch
// the CSS and behavior that belong to the new HTML, even within one release.
writeFileSync('dist/style.css',read('static/style.css').replace(/url\(\/(?!\/)/g,'url('+base+'/'))
writeFileSync('dist/widgets.css',read('static/widgets.css').replace(/url\(\/(?!\/)/g,'url('+base+'/'))
function asset(file) {
  const hash=createHash('sha256').update(readFileSync('dist/'+file)).digest('hex').slice(0,16)
  return '/'+file+'?v='+hash
}
for(const name of ['share','widgets/share']) {
  if (screenshot(name)!=='width="1200" height="630"') throw Error('Expected 1200 × 630 sharing card for '+name)
}
// The site version changes only after public downloads are verified. Keep
// installation URLs on that version throughout preview and release builds.
const widgetPreview = version.localeCompare('0.9.7','en',{numeric:true})<0
const widgetSource = widgetPreview ? repo+'/blob/main' : docs
// Only advertise companion guides present in this checkout.
const widgetGuide = (slug,text) => existsSync('../docs/'+slug+'.md') ?
  '<a class="text-link" href="'+widgetSource+'/docs/'+slug+'.md">'+text+
  ' <svg aria-hidden="true" class="ico"><use href="/icons.svg#external"/></svg></a>' : ''
const params = {
  styleURL:asset('style.css'),scriptURL:asset('site.js'),powerTrace:powerTrace(),
  agentsSize:screenshot('agents'), storageSize:screenshot('storage'),
  chainSize:screenshot('storage-chain'), fleetSize:screenshot('storage-fleet'),
  compactSize:screenshot('widgets/compact'),winPanelSize:screenshot('widgets/windows'),
  linuxPanelSize:screenshot('widgets/linux'),
  widgetVersion:widgetPreview?'0.9.7 preview':'v'+version,
  widgetAvailability:widgetPreview?'Downloads are v'+version+'. The 0.9.7 examples show work in progress.':
    'Start with the desktop app and CLI. Add other widgets separately.',
  integrationRoot:widgetSource+'/Integrations',
  widgetGuide:widgetGuide('widgets','Widget setup'),linuxGuide:widgetGuide('linux-widgets','Linux setup'),
  terminalGuide:widgetGuide('terminal-widgets','Terminal guide'),
  deckGuide:widgetGuide('stream-deck','Stream Deck'),
  planGuide:widgetGuide('plan-forecasts','Reading a forecast'),
  accessGuide:widgetGuide('agent-access','Access settings and limits'),
  powerGuide:widgetGuide('powertoys','PowerToys setup'),
  appleGuide:widgetGuide('apple-widgets','Mac widget setup'),winGuide:widgetGuide('windows-widgets','Windows widget setup'),
  v:version, repo, release, docs, ...mobile, ...betaLinks(testFlight,playTest,testFlightApproved)
}
function guideFigure(g){
  const chain=g.image==='storage-chain'
  const src=chain?'/storage-chain.png':'/examples/'+g.image+'.webp'
  const size=chain?params.chainSize:'width="'+g.width+'" height="'+g.height+'"'
  return '<figure class="guide-shot '+g.image+'"><a href="'+src+'"><img loading="lazy" src="'+src+'" '+size+
    ' alt="'+g.alt+'"></a><figcaption>'+g.caption+'</figcaption></figure>'
}
for (const page of pages) {
  let body=page.missing?'<section class="wrap prose"><p class="kicker">404</p><h1>Page not found</h1><p><a href="/">Back to AgentMeter</a> or <a href="/guides/">explore the guides</a>.</p></section>':read(page.file+'.html')
  // The WinGet privacy link opens /security/. Keep one source of policy text.
  // Scope the embedded headings so Fleet and Private alerts keep their own anchors.
  body=body.replace('{{productPrivacy}}', () => read('privacy.html')
    .replace('class="wrap prose"', 'class="prose embedded-policy"')
    .replace(/(<\/?h)([123])\b/g, (_,tag,level) => tag+(Number(level)+1))
    .replace(/( id="| href="#)([a-z0-9-]+)"/g, '$1policy-$2"'))
    .replace('{{playSignup}}', () => playTest ? '' : read('play-signup.html'))
    .replace('{{guideList}}',()=>guideList())
    .replace('{{widgetLab}}',widgetLab)
    .replace('{{widgetShowcase}}',widgetShowcase)
  if(page.guide) {
    const marker=page.guide.slug==='watchdogs' ? '</article>' : '<h2 '
    body=body.replace(marker,()=>guideFigure(page.guide)+'\n'+marker)
  }
  const frame=read('layout.html').replace('{{body}}',()=>body)
    .replace('{{after}}',()=>page.guide?related(page.guide):'')
    .replace('{{breadcrumbs}}',()=>breadcrumbs(page))
  const fields={...params, title:page.title, description:page.description,
    widgetAssets:page.file==='widgets' ? '<link rel="stylesheet" href="'+asset('widgets.css')+'">\n<script src="'+asset('widgets.js')+'" defer></script>' : '',
    searchHead:searchHead(page), pageClass:page.file==='home'?'home':page.file==='widgets'?'document widgets':'document'}
  const html=frame.replace(/{{([^}]+)}}/g,(_,key)=>{
    if(key.startsWith('icon:')) return '<svg aria-hidden="true" class="ico"><use href="/icons.svg#'+key.slice(5)+'"/></svg>'
    if(key.startsWith('file:')) return download(key.slice(5))
    if(!Object.hasOwn(fields,key)) throw Error('Unknown placeholder '+key)
    return fields[key]
  }).replace(/(href|src)="\/(?!\/)/g,'$1="'+base+'/')
  const path = page.missing?'404.html':page.route.slice(1)+'index.html'
  mkdirSync('dist/'+path.split('/').slice(0,-1).join('/'), {recursive:true})
  const current=['measurements','widgets'].includes(page.file) ?
    html.replace('href="'+base+page.route+'">','href="'+base+page.route+'" aria-current="page">') : html
  writeFileSync('dist/'+path,current)
}
writeFileSync('dist/sitemap.xml',sitemap())
writeFileSync('dist/llms.txt',textIndex())
const mcp = JSON.parse(read('../server.json'))
writeFileSync('dist/ai-catalog.json',pluginCatalog(mcp))
copyFileSync('../server.json','dist/server.json')
if (!base) {
  writeFileSync('dist/robots.txt',robots)
  writeFileSync('dist/_headers','/*\n'+Object.entries(headers).map(([k,v])=>'  '+k+': '+v).join('\n')+'\n')
}
console.log('Built AgentMeter site in website/dist for v'+version)
