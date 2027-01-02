import {build} from 'esbuild'
import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {mkdir,mkdtemp,rm,writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import path from 'node:path'
import test from 'node:test'

// Exercise the actual SDK and plugin dispatch with an in-memory socket. No
// Stream Deck client, listening port, installed CLI or real profile is used.
test('SDK registers, paints a key, reports accessible details and cycles without losing the machine',async()=>{
  const dir=await mkdtemp(path.join(tmpdir(),'agentmeter-deck-fixture-'))
  const uuid='io.github.kit3713.agentmeter'
  const bin=path.join(dir,'bin')
  try {
    await mkdir(bin)
    await writeFile(path.join(bin,'windows.json'),'{}')
    await writeFile(path.join(bin,'marks.bin'),'')
    await writeFile(path.join(dir,'manifest.json'),JSON.stringify({UUID:uuid,Name:'Fixture',Version:'0.9.7.0',
      Software:{MinimumVersion:'7.1'},Actions:[{UUID:uuid+'.reading',Name:'Fixture reading'}]}))
    const overrides={
      socket:String(function socket(){
        return class FixtureSocket {
          constructor(){
            globalThis.socket=this
            globalThis.commands=[]
            queueMicrotask(()=>this.onopen())
          }
          send(raw){globalThis.commands.push(JSON.parse(raw))}
        }
      }),
      reader:String(function installedReader(){
        return async function read(settings,signal,send){
          globalThis.starts=(globalThis.starts??0)+1
          const now=Math.floor(Date.now()/1000)
          const local=settings.preset==='local'
          send({state:'fresh',at:now,until:now+30,title:'reading',metrics:[{
            id:local?'local.runtimes':'ai.memory',label:local?'Runtimes':'AI memory',text:local?'3':'2 GB'
          }],quotas:[]})
          await new Promise(done=>signal.addEventListener('abort',done,{once:true}))
        }
      })
    }
    await build({entryPoints:['src/plugin.mjs'],outfile:path.join(bin,'plugin.js'),platform:'node',format:'cjs',
      bundle:true,target:'node22',plugins:[{name:'fixtures',setup(b){
        b.onResolve({filter:/^ws$/},()=>({namespace:'fixture',path:'socket'}))
        b.onResolve({filter:/^\.\/reader\.mjs$/},()=>({namespace:'fixture',path:'reader'}))
        b.onLoad({filter:/.*/,namespace:'fixture'},args=>({contents:args.path==='socket'
          ? 'export default ('+overrides.socket+')()' : 'export '+overrides.reader}))
      }}]})
    const script=String(async function harness(){
      const assert=require('node:assert/strict')
      const pause=()=>new Promise(resolve=>setImmediate(resolve))
      require('./bin/plugin.js')
      await pause()
      const {socket,commands}=globalThis
      const uuid='io.github.kit3713.agentmeter'
      assert.deepEqual(commands[0],{event:'registerPlugin',uuid})
      const settings={scope:'machine',machine:'Builder-1',preset:'build',press:'cycle'}
      const send=async(event,payload={})=>{
        socket.onmessage({data:JSON.stringify({
          action:uuid+'.reading',event,context:'panel',device:'test-device',
          payload:{controller:'Keypad',coordinates:{row:0,column:0},settings,...payload}
        })})
        await pause()
      }
      const last=event=>commands.findLast(c=>c.event===event)?.payload
      await send('willAppear')
      assert.equal(last('setTitle')?.title,'2 GB')
      assert.match(last('setImage').image,/^data:image\/png;base64,iVBOR/)
      await send('propertyInspectorDidAppear')
      await send('sendToPlugin',{kind:'ready'})
      assert.match(last('sendToPropertyInspector')?.status,/Builder-1.*cached.*AI memory.*2 GB/)
      await send('keyDown')
      assert.equal(last('setSettings')?.preset,'local')
      assert.equal(last('setSettings')?.machine,'Builder-1')
      assert.equal(last('setTitle')?.title,'3')
      await send('didReceiveSettings',{settings:{...settings,machine:'--invalid'}})
      assert.equal(last('setTitle')?.title,'Settings')
      assert.equal(globalThis.starts,2)
      await send('willDisappear')
      console.log('fixture verified')
    })
    await writeFile(path.join(dir,'host.cjs'),'('+script+')().catch(err=>{console.error(err);process.exit(1)})')
    const info={application:{version:'7.1.0.0',platform:'mac',language:'en'},plugin:{uuid,version:'0.9.7.0'},
      devices:[{id:'test-device',type:0,name:'Fixture',size:{columns:5,rows:3}}]}
    const result=spawnSync(process.execPath,['host.cjs','-port','1234','-pluginUUID',uuid,
      '-registerEvent','registerPlugin','-info',JSON.stringify(info)],
      {cwd:dir,encoding:'utf8',timeout:8000,env:{HOME:dir,USERPROFILE:dir,TMP:dir,TEMP:dir,SystemRoot:process.env.SystemRoot}})
    assert.equal(result.status,0,result.stderr?.slice(0,1000))
    assert.match(result.stdout,/fixture verified/)
  } finally { await rm(dir,{recursive:true,force:true}) }
})
