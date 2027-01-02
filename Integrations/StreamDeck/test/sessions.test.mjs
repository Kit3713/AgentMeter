import test from 'node:test'
import assert from 'node:assert/strict'
import {setTimeout as pause} from 'node:timers/promises'
import {Sessions} from '../src/sessions.mjs'

const now=1_800_000_000
function session() {
  const starts=[], ends=[], handlers=[]
  let active=0, peak=0
  const keys=new Sessions(async (options,signal,send)=>{
    starts.push(options)
    handlers.push(send)
    peak=Math.max(++active,peak)
    await new Promise(done=>signal.addEventListener('abort',done,{once:true}))
    ends.push(options)
    --active
  },()=>now*1000)
  return {keys,starts,ends,handlers,peak:()=>peak}
}
const frame={state:'fresh',at:now-1,until:now+60,title:'1 busy',metrics:[{id:'agents.busy',text:'1',label:'Busy'}],quotas:[]}
test('two keys share one stream and a hidden key stops receiving updates',async()=>{
  const {keys,starts,ends,handlers,peak}=session()
  let a,b
  keys.bind('a',{},v=>a=v)
  keys.bind('b',{palette:'3'},v=>b=v)
  await pause(0)
  assert.equal(starts.length,1)
  handlers[0](frame)
  assert.equal(a.title,'1')
  assert.equal(b.title,'1')
  keys.hide('a')
  handlers[0]({state:'denied'})
  assert.equal(a.title,'1')
  assert.equal(b.title,'Denied')
  assert.equal(ends.length,0)
  keys.press('b')
  keys.press('b')
  await pause(0)
  assert.equal(starts.length,2)
  assert.equal(peak(),1)
  keys.hide('b')
  await pause(0)
  assert.equal(ends.length,2)
  assert.equal(keys.groups.size,0)
})
test('cycle preserves machine scope and ignores a late frame after switching',async()=>{
  const {keys,handlers,starts}=session()
  let view
  const apply = opts=>keys.bind('a',opts,v=>view=v)
  apply({scope:'machine',machine:'mnas',press:'cycle'})
  await pause(0)
  handlers[0](frame)
  const next=keys.press('a')
  assert.equal(next.preset,'quota')
  assert.equal(next.machine,'mnas')
  apply(next)
  await pause(0)
  handlers[0](frame)
  assert.equal(view.state,'loading')
  handlers[1](frame)
  assert.equal(view.title,'No plan')
  apply({scope:'machine',machine:'bad nickname'})
  assert.equal(view.state,'invalid')
  assert.equal(keys.press('a'),undefined)
  await pause(0)
  assert.equal(starts.length,2)
  keys.hide('a')
})
test('a delayed reader cannot leave an eligible view past its exclusive deadline',async()=>{
  let clock=now*1000-1
  const keys=new Sessions(async (settings,signal,send)=>{
    send({...frame,until:now})
    await new Promise(done=>signal.addEventListener('abort',done,{once:true}))
  },()=>clock)
  let view
  keys.bind('a',{press:'none'},v=>view=v)
  await Promise.resolve()
  assert.equal(view.title,'1')
  clock++
  await pause(15)
  assert.equal(view.title,'Expired')
  assert.equal(keys.press('a'),undefined)
  keys.hide('a')
})
