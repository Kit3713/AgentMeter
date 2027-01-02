import {build} from 'esbuild'
import assert from 'node:assert/strict'
import {readFile} from 'node:fs/promises'
import test from 'node:test'
import {runInNewContext} from 'node:vm'

test('the property inspector saves safe selections to its own key and ignores unrelated status',async()=>{
  const html=await readFile('ui/index.html','utf8')
  const controls=new Map(), commands=[], window={}
  let socket
  const button={disabled:true}
  class Control {
    value=''
    add(){}
    querySelector(){return button}
    addEventListener(name,listener){this[name]=listener}
    replaceChildren(option){this.value=option.value}
    focus(){this.focused=true}
  }
  for (const [,id] of html.matchAll(/ id="([a-zA-Z]+)"/g)) controls.set(id,new Control())
  const get=id=>controls.get(id)
  const panel = await build({entryPoints:['ui/panel.mjs'],bundle:true,format:'iife',platform:'browser',write:false})
  class WebSocket {
    static OPEN=1
    readyState=WebSocket.OPEN
    constructor(url){
      assert.equal(url,'ws://127.0.0.1:1234')
      socket=this
    }
    send(packet){commands.push(JSON.parse(packet))}
  }
  class Option {constructor(label,value){this.value=value}}
  runInNewContext(panel.outputFiles[0].text,{window,document:{getElementById:get},WebSocket,Option})
  const initial={action:'io.github.kit3713.agentmeter.reading',context:'key-1',payload:{settings:{}}}
  const connect=port=>window.connectElgatoStreamDeckSocket(port,'ui-1','registerPropertyInspector','{}',JSON.stringify(initial))
  connect('1234@elsewhere')
  assert.equal(socket,undefined)
  connect('1234')
  socket.onopen()
  assert.deepEqual(commands[0],{event:'registerPropertyInspector',uuid:'ui-1'})
  assert.equal(commands[1].context,'key-1')
  assert.equal(button.disabled,false)
  get('scope').value='machine'
  get('machine').value='--fleet'
  const apply=()=>get('controls').submit({preventDefault(){}})
  apply()
  assert.ok(get('machine').focused)
  assert.equal(commands.length,3)
  get('machine').value='builder'
  get('preset').value='quota'
  get('controls').change({target:get('preset')})
  assert.equal(get('quota').hidden,false)
  get('metric').value='forecast'
  get('controls').change({target:get('metric')})
  assert.equal(get('percentRow').hidden,true)
  apply()
  assert.equal(commands[3].event,'setSettings')
  assert.equal(commands[3].context,'key-1')
  assert.equal(commands[3].payload.machine,'builder')
  assert.equal(commands[3].payload.metric,'forecast')
  const status=(context,text)=>socket.onmessage({
    data:JSON.stringify({event:'sendToPropertyInspector',context,payload:{status:text}})})
  status('key-1','Builder · cached')
  status('other','Other')
  assert.equal(get('status').textContent,'Builder · cached')
  socket.onclose()
  assert.equal(button.disabled,true)
})
