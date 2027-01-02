import {build} from 'esbuild'
import {PNG} from 'pngjs'
import {execFileSync, spawn} from 'node:child_process'
import {createHash} from 'node:crypto'
import {createReadStream} from 'node:fs'
import {copyFile,lstat,mkdir,mkdtemp,readFile,readdir,rm,writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import path from 'node:path'
import {fileURLToPath} from 'node:url'
import {parseArgs} from 'node:util'
import {deflateRawSync} from 'node:zlib'
import {markBytes,markCount,logo} from './src/key-image.mjs'
import {checkWindows} from './src/reader.mjs'

const dir = fileURLToPath(new URL('.',import.meta.url))
const root = path.resolve(dir,'../..')
const {values} = parseArgs({options:{output:{type:'string'},'windows-stage':{type:'string'}}})
const output = path.resolve(values.output ?? path.join(dir,'dist'))
const stage = values['windows-stage'] && path.resolve(values['windows-stage'])
const uuid = 'io.github.kit3713.agentmeter'
const artifact = uuid+'.streamDeckPlugin'
const product = JSON.parse(await readFile(path.join(dir,'package.json'),'utf8'))
const windows = process.platform === 'win32'

async function fingerprints() {
  const hashes = {}
  if (!stage) return hashes
  if (path.basename(stage) !== 'AgentMeter-CLI' || !(await lstat(stage)).isDirectory())
    throw Error('Expected the official AgentMeter-CLI release staging directory.')
  for (const file of (await readdir(stage)).sort()) {
    if (!/\.(dll|exe)$/i.test(file)) continue
    const name = path.join(stage,file)
    if (!(await lstat(name)).isFile()) throw Error('Invalid CLI staging file')
    const hash = createHash('sha256')
    for await (const data of createReadStream(name)) hash.update(data)
    hashes[file] = hash.digest('hex')
  }
  await checkWindows(stage,hashes)
  // Setup and Scoop ship the same CLI alongside GUI libraries. Seal those
  // sibling DLLs too, since Windows searches the executable's directory.
  const desktop = path.join(path.dirname(stage),'qt-stage')
  if (!(await lstat(desktop)).isDirectory()) throw Error('Missing Windows desktop stage')
  for (const file of (await readdir(desktop)).sort()) {
    if (!/^(?:.*\.dll|qt\.conf)$/i.test(file) || Object.hasOwn(hashes,file)) continue
    const name = path.join(desktop,file)
    if (!(await lstat(name)).isFile()) throw Error('Invalid desktop staging file')
    const hash = createHash('sha256')
    for await (const data of createReadStream(name)) hash.update(data)
    hashes[file] = hash.digest('hex')
  }
  await checkWindows(desktop,hashes)
  return hashes
}

async function artwork(scratch) {
  const renderer = path.join(scratch,windows ? 'render.exe':'render')
  execFileSync('clang',['-std=c11','-O2','-Wall','-Wextra','-Werror','-I'+path.join(root,'SharedCore/include'),
    path.join(dir,'Render.c'),path.join(root,'SharedCore/QuotaMark.c'),'-o',renderer,...(windows ? [] : ['-lm'])],
    {stdio:'inherit',cwd:scratch})
  const child = spawn(renderer,[],{stdio:['ignore','pipe','inherit'],windowsHide:true,cwd:scratch})
  const done = new Promise((resolve,reject) => {
    child.once('error',reject)
    child.once('close',code => code===0 ? resolve() : reject(Error('Renderer failed')))
  })
  const header = Buffer.alloc((markCount+1)*4)
  const block = Buffer.alloc(markBytes)
  const blocks = [header]
  let offset = header.length, index = 0, fill = 0
  for await (const chunk of child.stdout) {
    let pos = 0
    while (pos < chunk.length) {
      const bytes = chunk.copy(block,fill,pos,pos+Math.min(markBytes-fill,chunk.length-pos))
      fill += bytes
      pos += bytes
      if (fill !== markBytes) continue
      const compressed = deflateRawSync(block)
      header.writeUInt32LE(offset,index++*4)
      offset += compressed.length
      blocks.push(compressed)
      fill = 0
    }
  }
  await done
  if (fill !== 0 || index !== markCount) throw Error('Unexpected renderer output')
  header.writeUInt32LE(offset,index*4)
  const atlas=Buffer.concat(blocks)
  for (let provider=0;provider<5;provider++) for (let palette=0;palette<6;palette++) {
    const full=logo(atlas,provider,palette,100)
    if (full.equals(logo(atlas,provider,palette,0)) || full.equals(logo(atlas,provider,palette,-2)))
      throw Error('Missing depleted or stale glyph')
  }
  return atlas
}

const icon = (size,background,color) => '<svg xmlns="http://www.w3.org/2000/svg" width="'+size+'" height="'+size+'" viewBox="0 0 72 72">'+
  (background ? '<rect width="72" height="72" rx="17" fill="#101820"/>' : '')+
  '<g fill="none" stroke="'+color+'" stroke-width="5" stroke-linecap="round" stroke-linejoin="round">'+
  '<path d="M12 49a27 27 0 1 1 48 0"/><path d="M16 36h10l6-13 9 27 6-14h9"/></g></svg>'
const scratch = await mkdtemp(path.join(tmpdir(),'AgentMeter-Deck-'))
const plugin = path.join(scratch,uuid+'.sdPlugin')
const target = name => path.join(plugin,name)
const json = (name,data) => writeFile(target(name),JSON.stringify(data,null,2)+'\n')
try {
  await mkdir(output,{recursive:true})
  if ((await readdir(output)).some(name=>[artifact,artifact+'.sha256'].includes(name)))
    throw Error('Choose a new output directory to preserve existing releases.')
  for (const sub of ['bin','ui','icons','licenses']) await mkdir(target(sub),{recursive:true})
  await json('bin/windows.json',await fingerprints())
  await writeFile(target('bin/marks.bin'),await artwork(scratch))
  const configs=[
    ['src/plugin.mjs','bin/plugin.js','node','cjs','node24'],
    ['ui/panel.mjs','ui/panel.js','browser','iife','es2022']
  ]
  for (const [source,dest,platform,format,js] of configs) {
    await build({entryPoints:[path.join(dir,source)],outfile:target(dest),platform,format,bundle:true,target:js,
      legalComments:'inline',minify:false,logLevel:'warning',
      define:{'process.env.WS_NO_BUFFER_UTIL':'true','process.env.WS_NO_UTF_8_VALIDATE':'true'}})
  }
  for (const name of ['index.html','panel.css']) await copyFile(path.join(dir,'ui',name),target('ui/'+name))
  for (const dep of ['@elgato/streamdeck','@elgato/utils','@streamdeck/core','ws']) {
    const name = dep.replace('@','').replace('/','-')
    await copyFile(path.join(dir,'node_modules',dep,'LICENSE'),target('licenses/'+name+'.txt'))
  }
  await copyFile(path.join(root,'LICENSE'),target('licenses/AgentMeter.txt'))
  await copyFile(path.join(root,'Logos/LICENSE'),target('licenses/LobeHub-icons.txt'))
  const artwork256 = await readFile(path.join(root,'Packaging/AgentMeter.png'))
  const small = PNG.sync.read(artwork256)
  if (small.width !== 256 || small.height !== 256) throw Error('Expected a 256px app icon')
  const retina = new PNG({width:512,height:512})
  for (let y=0; y<512; ++y) for (let x=0; x<512; ++x) {
    const p=((y>>1)*256+(x>>1))*4
    small.data.copy(retina.data,(y*512+x)*4,p,p+4)
  }
  await writeFile(target('icons/plugin.png'),artwork256)
  await writeFile(target('icons/plugin@2x.png'),PNG.sync.write(retina))
  await writeFile(target('icons/action.svg'),icon(20,false,'#ffffff'))
  await writeFile(target('icons/key.svg'),icon(144,true,'#5be0ce'))
  const OS = [{Platform:'mac',MinimumVersion:'14'}]
  if (stage) OS.push({Platform:'windows',MinimumVersion:'10'})
  await json('manifest.json',{
    $schema:'https://schemas.elgato.com/streamdeck/plugins/manifest.json',
    UUID:uuid, Name:'AgentMeter', Description:'Keep cached AI agent activity, quotas and machine readings on your keys.',
    Version:product.version+'.0', Author:'AgentMeter contributors',
    Category:'AgentMeter', CategoryIcon:'icons/action', Icon:'icons/plugin', CodePath:'bin/plugin.js',
    Nodejs:{Version:'24'}, SDKVersion:2, Software:{MinimumVersion:'7.1'}, OS,
    Actions:[{
      UUID:uuid+'.reading', Name:'AgentMeter reading', Controllers:['Keypad'], Icon:'icons/action',
      Tooltip:'Show a saved reading. Press to refresh or cycle presets, as configured.',
      PropertyInspectorPath:'ui/index.html', SupportedInMultiActions:false, UserTitleEnabled:false,
      States:[{Image:'icons/key',TitleAlignment:'bottom',FontSize:11,FontStyle:'Bold',TitleColor:'#FFFFFF'}]
    }]
  })
  const tool = path.join(dir,'node_modules/@elgato/cli/bin/streamdeck.mjs')
  for (const args of [['validate',plugin],['pack',plugin,'--output',output,'--no-file-list']])
    execFileSync(process.execPath,[tool,...args,'--no-update-check'],{stdio:'inherit',windowsHide:true,cwd:scratch})
  const bytes = await readFile(path.join(output,artifact))
  const digest = createHash('sha256').update(bytes).digest('hex')
  await writeFile(path.join(output,artifact+'.sha256'),digest+'  '+artifact+'\n')
  console.log('Verified artwork, manifest and package · '+OS.map(os=>os.Platform).join(', ')+' · '+digest)
} finally {
  await rm(scratch,{recursive:true,force:true})
}
