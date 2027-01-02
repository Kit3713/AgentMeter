import {defaults, options, palettes, providers, topics} from './options.mjs'

const byId = id => document.getElementById(id)
const status = byId('status')
const form = byId('controls')
const submit = form.querySelector('button')
let socket, context, action
const append = (id, key, label) => byId(id).add(new Option(label,key))
for (const [id,topic] of Object.entries(topics)) append('preset',id,topic.name)
providers.forEach((label,i) => append('provider',i,label))
palettes.forEach((label,i) => append('palette',i,label))
function fields(reset) {
  if (reset) {
    byId('metric').replaceChildren(new Option('Automatic','auto'))
    const topic = topics[byId('preset').value]
    for (const [id,label] of Object.entries(topic.metrics)) append('metric',id,label)
  }
  byId('hostRow').hidden = byId('scope').value !== 'machine'
  byId('quota').hidden = byId('preset').value !== 'quota' || byId('metric').value === 'quota.reset'
  byId('percentRow').hidden = byId('metric').value === 'forecast'
}
function apply(raw) {
  const current = options(raw)
  const selected = current ?? defaults
  byId('preset').value = selected.preset
  fields(true)
  for (const [key,value] of Object.entries(selected)) {
    if (key === 'percent') byId(key).checked = value
    else byId(key).value = value
  }
  fields(false)
  if (!current) status.textContent = 'Unsupported settings. Review the computer and apply to resume.'
}
function send(event,payload) {
  if (socket?.readyState !== WebSocket.OPEN) return
  socket.send(JSON.stringify({event,context,action,payload}))
}
window.connectElgatoStreamDeckSocket = (port,uuid,register,_info,actionInfo) => {
  if (!/^\d{1,5}$/.test(port) || +port < 1 || +port > 65535 || register !== 'registerPropertyInspector') return
  const initial = JSON.parse(actionInfo)
  context = initial.context || uuid
  action = initial.action
  apply(initial.payload?.settings ?? {})
  socket = new WebSocket('ws://127.0.0.1:'+port)
  socket.onopen = () => {
    socket.send(JSON.stringify({event:register,uuid}))
    send('getSettings')
    send('sendToPlugin',{kind:'ready'})
    submit.disabled = false
  }
  socket.onmessage = ({data}) => {
    const msg = JSON.parse(data)
    if (msg.context && msg.context !== context && msg.context !== uuid) return
    if (msg.event === 'didReceiveSettings') apply(msg.payload.settings)
    if (msg.event === 'sendToPropertyInspector' && typeof msg.payload.status === 'string')
      status.textContent = msg.payload.status.slice(0,320)
  }
  socket.onclose = () => {
    submit.disabled = true
    status.textContent = 'Disconnected. Select the key again.'
  }
}
form.addEventListener('change', event => fields(event.target.id === 'preset'))
form.addEventListener('submit', event => {
  event.preventDefault()
  const raw = Object.fromEntries(Object.keys(defaults).map(key =>
    [key,key === 'percent' ? byId(key).checked : byId(key).value.trim()]))
  const saved = options(raw)
  if (!saved) {
    status.textContent = 'Enter a saved Fleet nickname of 1–32 letters, numbers, underscores or hyphens. Start with a letter or number.'
    byId('machine').focus()
    return
  }
  status.textContent = 'Checking saved readings…'
  send('setSettings',saved)
})
apply(defaults)
