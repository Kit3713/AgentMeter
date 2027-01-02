(() => {
  const lab=document.querySelector('#quota-lab')
  if(!lab) return
  const find=s=>lab.querySelector(s)
  const provider=find('#wg-provider'), level=find('#wg-level'), palette=find('#wg-palette')
  const percent=find('#wg-percent'), scene=find('.wg-scene')
  const rows=[...lab.querySelectorAll('.wg-panel [data-brand]')]
  const sample=()=>Object.fromEntries(rows.map(row=>[row.dataset.brand,{left:Number(row.dataset.left),state:'fresh'}]))
  let readings=sample()
  const speed=find('#wg-speed')
  function duration(total){
    const minutes=Math.ceil(total)
    const h=Math.floor(minutes/60), m=minutes%60
    return [(h?h+'h':''),(m?m+'m':'')].filter(Boolean).join(' ')
  }
  // A transparent, fixed-rate example. No account data or prediction
  // history enters this demo. The real app uses observed timestamps.
  function forecast(row,reading,selected){
    const {left,state}=reading
    const rate=Number(row.dataset.rate)*Number(speed.value)
    const reset=Number(row.dataset.reset)
    const eta=60*left/rate
    const text=state!=='fresh'?'':left===0?'Limit reached':eta>=reset?'Reset first':'≈'+duration(eta)+' left'
    row.querySelector('.wg-projection').textContent=text
    if(selected){
      speed.disabled=state!=='fresh'
      const result=find('#wg-eta')
      result.replaceChildren()
      const title=document.createElement('strong')
      title.textContent=text||'No forecast'
      result.append(title,state!=='fresh'?' · A current balance is needed.':
        ' · '+rate+' percentage points per hour. This window resets in '+duration(reset)+'.')
    }
    return text
  }

  function paint(){
    const id=provider.value, {left,state}=readings[id]
    const current=state==='fresh'
    level.disabled=!current
    level.value=left
    level.setAttribute('aria-valuetext',current?left+'% remaining':state)
    find('#wg-value').textContent=current?left+'%':state==='unknown'?'Unknown':'Stale'
    find('[name=wg-state][value="'+state+'"]').checked=true
    lab.dataset.palette=palette.value
    lab.classList.toggle('wg-no-numbers',!percent.checked)
    for(const el of lab.querySelectorAll('[data-brand]')){
      const key=el.dataset.brand, reading=readings[key]
      if(el.parentElement.classList.contains('wg-lens')) el.hidden=key!==id
      el.dataset.reading=reading.state
      if(el.hasAttribute('data-left')) el.dataset.low=reading.state==='fresh' && reading.left<=15
      el.style.setProperty('--left',reading.state==='fresh'?reading.left:0)
      const text=el.querySelector('.wg-pct,.wg-balance')
      if(!text) continue
      text.textContent=reading.state==='fresh'?reading.left+'%':
        reading.state==='unknown'?'?':text.classList.contains('wg-pct')?'':'Stale'
    }
    const description=rows.map(row=>{
      const reading=readings[row.dataset.brand]
      const value=reading.state==='fresh'?reading.left+'%'+(reading.left<=15?' low':''):reading.state
      const eta=forecast(row,reading,row.dataset.brand===id)
      return row.querySelector('b').textContent+' '+row.querySelector('small').textContent+' '+value+' '+eta
    })
    scene.setAttribute('aria-label','Illustrated desktop. Sample plan balances remaining on builder. '+description.join(', ')+'. Four agents busy, one waiting.')
    let note='The drained slice grows clockwise from 12 o’clock. Color shows how much is left.'
    if(!current) note=state==='unknown'?'A question mark means the allowance is unknown. An empty plan reads 0%.':
      'A slash means the last reading is too old to show a current balance.'
    else if(left===0) note='The entire icon is depleted. The empty bar and 0% confirm that nothing remains.'
    else if(left===100) note='The full icon and bar show the entire allowance is available.'
    else if(id==='split') note='Antigravity on the left and Claude on the right represent a single shared balance.'
    else if(id==='ag') note='AG Gemini uses the Antigravity icon. Its remaining allowance is independent of AG Claude/GPT.'
    if(find('#wg-explain').textContent!==note) find('#wg-explain').textContent=note
  }

  provider.addEventListener('change',paint)
  level.addEventListener('input',()=>{readings[provider.value].left=level.valueAsNumber;paint()})
  find('.wg-states').addEventListener('change',event=>{readings[provider.value].state=event.target.value;paint()})
  percent.addEventListener('change',paint)
  speed.addEventListener('change',paint)
  palette.addEventListener('change',paint)
  find('#wg-reset').addEventListener('click',()=>{
    readings=sample()
    provider.value='codex'
    palette.selectedIndex=0
    percent.checked=false
    speed.value='1'
    paint()
  })
  paint()
  find('.wg-controls').hidden=false

  const stylePicker=document.querySelector('#wg-mac-style')
  const picture=document.querySelector('#widgetkit .wg-pinned')
  if(stylePicker && picture){
    const screen=picture.querySelector('img')
    const initial=screen.getAttribute('src')
    const base=initial.slice(0,initial.lastIndexOf('/')+1)
    stylePicker.addEventListener('change',()=>{
      const theme=stylePicker.value
      const src=['light','dark','ocean','plum','peach','mint'].includes(theme)?base+'mac-'+theme+'.png':initial
      screen.alt='Mac widget example in '+theme+' style. Three agents busy and one waiting. Estimated 26 minutes left on the Codex plan.'
      screen.src=src
      picture.href=src
    })
    stylePicker.hidden=false
  }

  // Only fixed demonstration choices are accepted. No subprocess, device
  // discovery, arbitrary machine name or report ever enters the site.
  const builder=document.querySelector('#wg-builder')
  const scope=builder.querySelector('#wg-scope'), preset=builder.querySelector('#wg-preset')
  const format=builder.querySelector('#wg-format'), watch=builder.querySelector('#wg-watch')
  const captions={
    local:['This computer','Local sample'],
    builder:['Selected machine','Saved sample'],
    lab:['Selected machine','No current reading'],
    fleet:['Sample Fleet','2 of 3 reporting']
  }
  function updateCommand(){
    const args=['agentmeter','glance']
    if(scope.value==='fleet') args.push('--fleet')
    else if(scope.value==='builder'||scope.value==='lab') args.push('--machine',scope.value)
    if(['quota','build','local','fleet'].includes(preset.value)) args.push('--preset',preset.value)
    if(format.value==='json') args.push('--json')
    else if(['waybar','i3bar','polybar','genmon'].includes(format.value))args.push('--format',format.value)
    if(watch.checked) args.push('--watch')
    builder.querySelector('#wg-command').textContent=args.join(' ')
    builder.parentElement.querySelectorAll('[data-host]').forEach(row=>{
      row.hidden=scope.value!=='fleet' && scope.value!==row.dataset.host
    })
    const labels=captions[scope.value]||captions.local
    builder.parentElement.querySelectorAll('.wg-footer span').forEach((el,i)=>el.textContent=labels[i])
  }
  builder.addEventListener('change',updateCommand)
  updateCommand()
  builder.hidden=false
  document.querySelector('#wg-static').hidden=true
})()
