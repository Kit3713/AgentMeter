import {readFileSync, writeFileSync, mkdirSync, rmSync, copyFileSync} from 'node:fs'
import {fileURLToPath} from 'node:url'
import {version, repo, release, docs, download, mobile, betaLinks, testFlight, testFlightApproved, playTest} from './release.mjs'
import {headers} from './headers.mjs'

process.chdir(fileURLToPath(new URL('.', import.meta.url)))
// Use an empty prefix for standalone hosting. GitHub project sites live below /repo/.
const base = process.env.SITE_BASE || ''
if (base && !/^\/[A-Za-z0-9_-][A-Za-z0-9_.-]*$/.test(base)) throw Error('Expected SITE_BASE=/repository')
const read = f => readFileSync(f, 'utf8')
// Keep the guide, demo and screenshots aligned with the published installers.
// A branch build can contain the new app before its release is public.
const classic = version.startsWith('0.7.')
function desktopCopy(html) {
  return html.replace(/{{#(classic|unified)}}([\s\S]*?){{\/\1}}/g,
    (_,variant,copy) => (variant==='classic')===classic ? copy : '')
}
function screenshot(name) {
  const image=readFileSync('dist/'+name+'.png')
  if (image.toString('ascii',1,4)!=='PNG' || image.toString('ascii',12,16)!=='IHDR')
    throw Error('Expected a PNG for '+name)
  return 'width="'+image.readUInt32BE(16)+'" height="'+image.readUInt32BE(20)+'"'
}
rmSync('dist', {force:true, recursive:true})
mkdirSync('dist/fonts', {recursive:true})
for (const file of ['site.js','waves.svg','style.css','fonts/Inter-LICENSE.txt',
  ...[400,500,600,700].map(weight=>'fonts/inter-latin-'+weight+'-normal.woff2')
]) copyFileSync('static/'+file,'dist/'+file)
for (const [file, name] of [
  ['Packaging/AgentMeter.png','icon.png'],['Desktop/screenshots/windows-agents.png','agents.png'],
  ...(classic ? [] : ['storage','storage-chain','storage-fleet'].map(name =>
    ['Desktop/screenshots/windows-'+name+'.png',name+'.png'])),
  ['Phone/docs/iphone-fleet.png','fleet.png'],['Phone/docs/iphone-models.png','models.png'],
  ['Logos/LICENSE','logos-license.txt'],['LICENSE','license.txt'],
  ...['claude','codex','antigravity','gemini','grok'].map(n => ['Logos/'+n+'.svg',n+'.svg'])
]) copyFileSync('../'+file,'dist/'+name)
copyFileSync('icons.svg','dist/icons.svg')
const desktop = {
  agentsSize:screenshot('agents'),
  storageSize:classic ? '' : screenshot('storage'),
  chainSize:classic ? '' : screenshot('storage-chain'),
  fleetSize:classic ? '' : screenshot('storage-fleet'),
  guide:classic ? 'Workspace' : 'Dashboard',
  usageArea:classic ? 'Workspace' : 'Usage',
  managementArea:classic ? 'Workspace' : 'Fleet'
}
const pages = [
  ['home','AgentMeter — Task Manager for AI',classic
    ? 'Trace token spikes, estimate costs and compare local model performance. Free desktop apps and CLI for macOS, Windows and Linux.'
    : 'Track AI usage, estimated costs, disk writes and storage growth. Free desktop apps and CLI for macOS, Windows and Linux.'],
  ['support','Support · AgentMeter','Install AgentMeter, explore the dashboard, check local history and troubleshoot missing readings.'],
  ['privacy','Privacy · AgentMeter','How AgentMeter handles local usage history, shared reports and mobile data.'],
  ['404','Page not found · AgentMeter','This page is unavailable.']
]
for (const [page,title,description] of pages) {
  const body = page === '404' ? '<section class="wrap prose"><div class="kicker">404</div><h1>Page not found</h1><a href="/">Back to AgentMeter</a></section>' : read(page+'.html')
  const params = {title, description, v:version, repo, release, docs, ...desktop, ...mobile, ...betaLinks(testFlight,playTest,testFlightApproved)}
  const content = body.replace('{{playSignup}}', () => playTest ? '' : read('play-signup.html'))
  const html = desktopCopy(read('layout.html').replace('{{body}}',content)).replace(/{{([^}]+)}}/g,(_,key)=>{
    if (key.startsWith('icon:')) return '<svg aria-hidden="true" class="ico"><use href="/icons.svg#'+key.slice(5)+'"/></svg>'
    if (key.startsWith('file:')) return download(key.slice(5))
    if (!Object.hasOwn(params,key)) throw Error('Unknown placeholder '+key)
    return params[key]
  })
  .replace(/(href|src)="\/(?!\/)/g, '$1="'+base+'/')
  const path = page==='home' ? 'index' : page==='404' ? '404' : page+'/index'
  mkdirSync('dist/'+path.split('/').slice(0,-1).join('/'), {recursive:true})
  writeFileSync('dist/'+path+'.html',html)
}
if (base) {
  writeFileSync('dist/style.css',read('static/style.css').replace(/url\(\/(?!\/)/g,'url('+base+'/'))
} else writeFileSync('dist/_headers','/*\n'+Object.entries(headers).map(([k,v])=>'  '+k+': '+v).join('\n')+'\n')
console.log('Built AgentMeter site in website/dist for v'+version)
