// Build-time artwork from the same synthetic balances as the pinned Mac view.
// All palettes and both missing states come from the app's native renderer.
const providers = [
  ['split','AG Claude/GPT',3,'5 h',6,50],
  ['codex','Codex',60,'5 h',24,180],
  ['claude','Claude Code',70,'5 h',20,140],
  ['ag','AG Gemini',82,'7 d',2,4800]
]

const mark = '<span class="qm" aria-hidden="true"></span>'

function panelRow([id,name,left,window,rate,reset]){
  return '<li data-brand="'+id+'" data-left="'+left+'" data-low="'+(left<=15)+'" data-rate="'+rate+'" data-reset="'+reset+'">'+mark+
    '<div><span class="wg-plan"><span><b>'+name+'</b> <small>'+window+'</small></span><span class="wg-projection"></span></span><span class="wg-track"><i></i></span></div>'+
    '<span class="wg-balance">'+left+'%</span></li>'
}

export function widgetLab(){
  const icons = providers.map(([id,,left]) =>
    '<span data-brand="'+id+'">'+mark+'<b class="wg-pct">'+left+'%</b></span>').join('')
  return `<div class="wg-lab wg-no-numbers" id="quota-lab" data-palette="original">
    <figure class="wg-illustration">
      <div class="wg-scene" role="img" aria-label="AgentMeter alongside an editor. Sample five-hour balances show AG Claude/GPT at 3%, Codex at 60% and Claude Code at 70%. The weekly AG Gemini balance is 82%.">
        <div class="wg-sky" aria-hidden="true">
          <div class="wg-strip">
            <span>{{icon:mac}} <b>Editor</b> <span>File</span> <span>Edit</span> <span>View</span></span>
            <div>${icons}</div>
            <span class="wg-time">10:42</span>
          </div>
          <div class="wg-editor">
            <div><i></i><i></i><i></i><span>Build.swift</span></div>
            <pre><b>import</b> Foundation

<b>enum</b> <em>Phase</em> {
  <b>case</b> build
  <b>case</b> verify
}

<b>let</b> queue = [<em>Phase</em>.build]
<b>let</b> jobs = queue.count</pre>
            <div class="wg-console"><b>›</b> swift test<br><i></i> Running tests…</div>
          </div>
          <div class="wg-panel">
            <div class="wg-top"><img src="/icon.png" alt="" width="32" height="32"><strong>AgentMeter</strong><span>builder</span></div>
            <div class="wg-sub"><span>Plan limits</span> <span>Remaining</span></div>
            <ul>${providers.map(panelRow).join('')}</ul>
            <div class="wg-status"><span>4 busy</span><span>1 waiting</span><small>Saved 10s ago</small></div>
          </div>
          <div class="wg-note"><img src="/icon.png" alt="" width="40" height="40">
            <div><b>AgentMeter</b><small>1 agent waiting</small></div><span>now</span>
          </div>
        </div>
      </div>
      <figcaption>Illustration with sample readings. The example uses a constant rate. AgentMeter can learn from your own history.</figcaption>
    </figure>
    <div class="wg-controls" hidden>
      <div class="wg-control-top">
        <div class="wg-lens" aria-hidden="true">${providers.map(([id])=>'<span data-brand="'+id+'"'+(id==='codex'?'':' hidden')+'>'+mark+'</span>').join('')}</div>
        <div>
          <label for="wg-provider">Try a quota icon</label>
          <select id="wg-provider">${providers.map(([id,name])=>'<option value="'+id+'"'+(id==='codex'?' selected':'')+'>'+name+'</option>').join('')}</select>
        </div>
      </div>
      <label class="wg-level" for="wg-level">Remaining <strong id="wg-value">60%</strong></label>
      <div class="wg-range">
        <input type="range" min="0" max="100" step="1" id="wg-level" value="60" aria-describedby="wg-explain">
        <div class="wg-scale" aria-hidden="true"><span>Empty</span><span>Full</span></div>
      </div>
      <fieldset class="wg-states"><legend>Reading</legend>
        <label><input type="radio" name="wg-state" value="fresh" checked><span>Current</span></label>
        <label><input type="radio" name="wg-state" value="unknown"><span>Unknown</span></label>
        <label><input type="radio" name="wg-state" value="stale"><span>Stale</span></label>
      </fieldset>
      <div class="wg-options">
        <label>Palette<select id="wg-palette">
          <option value="original">Color to B&amp;W</option>
          <option value="gray">Color to gray</option>
          <option value="mint">Mint</option>
          <option value="sky">Sky</option>
          <option value="amber">Amber</option>
          <option value="contrast">High contrast</option>
        </select></label>
        <label class="wg-check"><input type="checkbox" id="wg-percent">Menu percentages</label>
      </div>
      <div class="wg-pace">
        <label for="wg-speed">Example pace <select id="wg-speed">
          <option value=".5">Half speed</option><option value="1" selected>Typical</option><option value="2">Double speed</option>
        </select></label>
        <p id="wg-eta" role="status"></p>
      </div>
      <p id="wg-explain" role="status">The drained slice grows clockwise from 12 o’clock. Color shows how much is left.</p>
      <button type="button" id="wg-reset">Reset example</button>
    </div>
    <noscript><p>Color shows the remaining allowance. The depleted slice starts at 12 o’clock and grows clockwise. Enable JavaScript to move the slider and compare palettes.</p></noscript>
  </div>`
}

// Native radio controls keep the quick tour keyboard-accessible, even with
// scripting disabled. Each panel links to the corresponding larger view.
export function widgetShowcase(){
  const scenes=[
    ['desk','Mac','preview.webp','Mac panel &amp; menu art','/widgets/#quota-lab',
      'Mac menu and panel on an illustrated desktop. The sample builder has one waiting agent and four busy agents.'],
    ['plans','Limits','qt-plans.png','Qt panel','/widgets/qt-plans.png',
      'Four sample balances on test-builder. Codex has 68% left and Claude has 18%.'],
    ['waiting','Busy','qt-waiting.png','Qt panel','/widgets/qt-waiting.png',
      'One waiting agent, three busy agents, 23.1% AI CPU and 26 MB/s of AI writes on test-builder.'],
    ['expired','Stale','qt-stale.png','Qt panel','/widgets/qt-stale.png',
      'A stale reading with no active numbers. The panel waits for a current report.'],
    ['plasma','KDE','linux-view.png','QML component','/widgets/linux-view.png',
      'A Linux panel component shows remaining plan limits, estimated AI power and two waiting agents.']
  ]
  return '<div id="widgets" class="front-scenes" role="group" aria-label="Choose a widget preview">'+
    scenes.map(([id,title,file,kind,url,alt],i)=>
      '<input type="radio" name="front-scenes" id="choose-'+id+'" aria-controls="scene-'+id+'"'+(i===0?' checked':'')+'>'+
      '<label for="choose-'+id+'">'+title+'</label>'+
      '<figure id="scene-'+id+'"><a href="'+url+'"><img src="/widgets/'+file+'" alt="'+alt+'" '+
      (i===0?'fetchpriority="high" width="1408" height="1008"':'loading="lazy"')+'></a>'+
      '<figcaption>{{widgetVersion}} · '+kind+' · Sample data</figcaption></figure>'
    ).join('')+'</div>'
}
