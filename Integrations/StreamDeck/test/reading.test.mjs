import {test} from 'node:test'
import assert from 'node:assert/strict'
import {createHash} from 'node:crypto'
import {mkdtemp,rm,writeFile,realpath} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import path from 'node:path'
import {deflateRawSync} from 'node:zlib'
import {PNG} from 'pngjs'
import {cycle, options, topics} from '../ui/options.mjs'
import {argsFor, display, reading, streamKey} from '../src/reading.mjs'
import {checkWindows, isScoopTarget, locations, lines} from '../src/reader.mjs'
import {image, logo, markBytes, markCount, markIndex} from '../src/key-image.mjs'

const now = 1_800_000_000
const sample = (s,patch={}) => JSON.stringify({
  schema:1, scope:s.scope, host:s.machine || '@'+s.scope, source:'cached', state:'fresh',
  observedAt:now-15, validUntil:now+65, title:'2 busy', preset:s.preset, waitingComplete:false,
  metrics:[
    {id:'agents.busy',text:'2',label:'Busy'},
    {id:'ai.transfers',text:'9 MB/s',label:'Windows process transfers'},
    {id:'agents.waiting',text:'1',label:'Waiting'}
  ],
  quotas:[{provider:3,label:'AG Claude/GPT',minutes:10080,leftPct:0,reset:now+49},
          {provider:0,label:'Codex',minutes:300,leftPct:49.4,reset:now+300}],
  ...patch
})

test('five presets on local, headless and Fleet keep the selected scope', () => {
  for (const scope of ['local','machine','fleet']) for (const preset of Object.keys(topics)) {
    const s=options({scope,preset,machine:'Builder-2'})
    assert.ok(s)
    const target=scope==='local' ? [] : scope==='machine' ? ['--machine','Builder-2'] : ['--fleet']
    assert.deepEqual(argsFor(s),['glance','--preset',preset,...target,'--json','--watch','--interval','15'])
    const frame=reading(sample(s,{state:'partial'}),s,now)
    assert.equal(frame.until,now+49)
    assert.match(display(frame,s,now).accessible,/cached · partial · 15s/)
    assert.equal(display(frame,s,now+49).state,'stale')
    let next=s
    for(let n=0;n<5;n++) {
      next=cycle(next)
      assert.equal(next.scope,scope)
      assert.equal(next.machine,s.machine)
      assert.equal(next.metric,'auto')
    }
    assert.deepEqual(next,s)
  }
  const local=options()
  assert.equal(streamKey(local),streamKey(options({palette:'5',metric:'agents.waiting'})))
})

test('only fixed arguments, bounded selectors and known action modes can reach the reader', () => {
  for (const machine of ['','--fleet','a/../b','a;cmd','a\0','a 1','m'.repeat(33),'m\n','a/b','@local']) {
    assert.throws(()=>argsFor({scope:'machine',machine}))
  }
  for (const raw of [{scope:'other'},{preset:'__proto__'},{metric:'toString'},{provider:'50'},
                      {press:'timer'},{metric:'plan'},{palette:'9'},{percent:'false'}]) {
    assert.equal(options(raw),null)
    assert.throws(()=>argsFor(raw))
  }
  assert.deepEqual(argsFor({command:'unexpected'}),argsFor({}))
})

test('do not present denied, stale, mismatched or malformed readings', () => {
  const s=options({scope:'machine',machine:'lab',preset:'quota',provider:'0'})
  for(const state of ['denied','stale','unavailable']) {
    const frame=reading(sample(s,{state,title:'private'}),s,now)
    assert.equal(frame.quotas,undefined)
    const view=display(frame,s,now)
    assert.ok(!view.accessible.includes('private'))
    assert.equal(view.left,state==='stale' ? -2 : -1)
  }
  for(const patch of [{validUntil:now},{validUntil:null},{quotas:[{provider:2,label:'AG',minutes:300,leftPct:10,reset:now}]}]) {
    assert.equal(reading(sample(s,patch),s,now).state,'stale')
  }
  for(const patch of [{schema:2},{scope:'fleet'},{host:'@local'},{source:'live'},{state:'new'},
    {title:'ab\ncd'},{observedAt:now+30},{metrics:new Array(9).fill({})},{quotas:new Array(33).fill({})},
    {quotas:[{provider:9,label:'test',minutes:300,leftPct:10,reset:now+300}]}]) {
    assert.throws(()=>reading(sample(s,patch),s,now))
  }
})

test('plan selectors retain the paired provider and distinguish zero from unknown', () => {
  const s=options({preset:'quota'})
  const frame=reading(sample(s),s,now)
  assert.equal(display(frame,s,now).provider,3)
  assert.equal(display(frame,s,now).title,'! 0% 7d')
  assert.equal(display(frame,{...s,minutes:'300'},now).title,'49.4% 5h')
  assert.equal(display(frame,{...s,minutes:'300',percent:false},now).title,'5h')
  assert.equal(display(frame,{...s,provider:'1'},now).title,'No plan')
  const build=options({preset:'build',metric:'io'})
  assert.match(display(reading(sample(build),build,now),build,now).accessible,/Windows process transfers/)
  const wait=options({metric:'agents.waiting'})
  assert.match(display(reading(sample(wait),wait,now),wait,now).accessible,/Verified waits only/)
})

test('the matching forecast expires independently and never becomes a guessed percentage',()=>{
  const s=options({preset:'quota',metric:'forecast'})
  const plan={provider:0,label:'Codex',minutes:300,leftPct:41,reset:now+300,forecast:'≈17m left'}
  const frame=end=>reading(sample(s,{quotas:[{...plan,forecastUntil:end}]}),s,now)
  assert.equal(display(frame(),s,now).title,'No ETA')
  assert.equal(display(frame(now),s,now).title,'No ETA')
  assert.equal(display(frame(now+2),s,now).title,'≈17m')
  assert.equal(display(frame(now+2),s,now+2).state,'stale')
  assert.match(display(frame(now+2),s,now).accessible,/41% remaining.*≈17m left/)
})

test('automatic attention follows the headline even when numbers share a prefix',()=>{
  const s=options()
  const metrics=[{id:'agents.waiting',label:'Waiting',text:'1'},{id:'timers.expired',label:'Expired timers',text:'10'}]
  const frame=reading(sample(s,{title:'10 expired',metrics}),s,now)
  assert.equal(display(frame,s,now).title,'10')
  assert.equal(display(frame,s,now).label,'Expired')
})

test('stream framing handles split UTF-8, CRLF, unknown size and broken pipes',async()=>{
  async function collect(list) {
    const got=[]
    for await (const line of lines(list)) got.push(line)
    return got
  }
  const bytes=Buffer.from('2 · 3\r\n4\n')
  assert.deepEqual(await collect([bytes.subarray(0,3),bytes.subarray(3)]),['2 · 3','4'])
  assert.deepEqual(await collect([Buffer.from('x'.repeat(16384)+'\r\n')]),['x'.repeat(16384)])
  for(const bad of [Buffer.from('\n'),Buffer.from('open'),Buffer.from([0xff,10]),Buffer.alloc(16386)]) {
    await assert.rejects(collect([bad]))
  }
})

test('installed locations and Scoop junction targets stay profile-bound',()=>{
  const home='C:\\Users\\Fixture'
  const choices=locations('win32',home)
  assert.equal(choices.length,3)
  assert.equal(choices[0],home+'\\AppData\\Local\\Programs\\AgentMeter')
  assert.ok(isScoopTarget(choices[1],home+'\\scoop\\apps\\agentmeter\\0.9.7'))
  assert.ok(!isScoopTarget(choices[1],'C:\\Other\\0.9.7'))
  assert.ok(!isScoopTarget(choices[1],home+'\\scoop\\apps\\other\\0.9.7'))
  assert.ok(!isScoopTarget(choices[1],home+'\\scoop\\apps\\agentmeter\\arbitrary'))
  assert.deepEqual(locations('linux','/home/test'),[])
  assert.deepEqual(locations('darwin','/Users/Fixture'),['/Users/Fixture/Applications/AgentMeter.app','/Applications/AgentMeter.app'])
})

test('Windows verification rejects changed or unlisted payloads without running them',async()=>{
  const dir=await realpath(await mkdtemp(path.join(tmpdir(),'agentmeter-verify-')))
  try {
    const manifest={}
    for(const name of ['agentmeter.exe','AgentMeterEngine.dll','Qt6Core.dll','Qt6Network.dll','swiftCore.dll']) {
      await writeFile(path.join(dir,name),'inert')
      manifest[name]=createHash('sha256').update('inert').digest('hex')
    }
    assert.equal(await checkWindows(dir,manifest),path.join(dir,'agentmeter.exe'))
    await assert.rejects(checkWindows(dir,{}))
    await assert.rejects(checkWindows(dir,{...manifest,'../external.dll':manifest['agentmeter.exe']}))
    await writeFile(path.join(dir,'Additional.dll'),'inert')
    await assert.rejects(checkWindows(dir,manifest))
    await rm(path.join(dir,'Additional.dll'))
    await writeFile(path.join(dir,'Qt6Core.dll'),'changed')
    await assert.rejects(checkWindows(dir,manifest))
  } finally { await rm(dir,{recursive:true,force:true}) }
})

test('native key image includes a filled-length gradient and distinct unavailable artwork',()=>{
  const compressed=deflateRawSync(Buffer.alloc(markBytes))
  const header=Buffer.alloc((markCount+1)*4)
  for(let i=0;i<=markCount;i++)header.writeUInt32LE(header.length+i*compressed.length,i*4)
  const atlas=Buffer.concat([header,...new Array(markCount).fill(compressed)])
  assert.equal(logo(atlas,3,5,-1).length,markBytes)
  assert.equal(markIndex(0,0,0.1),markIndex(0,0,1))
  assert.equal(markIndex(0,0,99.9),markIndex(0,0,99))
  assert.throws(()=>markIndex(2,3,101))
  const key=left=>PNG.sync.read(image({state:'fresh',owner:'Local',palette:0,age:17,label:'Codex',provider:0,left},atlas))
  const at=(png,x)=>png.data.readUInt32BE((100*144+x)*4)
  const half=key(50)
  assert.equal(half.width,144)
  assert.equal(at(half,12),0x407cf6ff)
  assert.equal(at(half,71),0x6d78fbff)
  assert.equal(at(half,72),0x344355ff)
  assert.equal(at(key(0),12),0x344355ff)
})
