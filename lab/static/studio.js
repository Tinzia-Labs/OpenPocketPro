// Loaded only on the Studio route. Audio time drives replay, never job status.
export function mount(root, id, {el, button, api, audioClock, expired}) {
  const url = '/api/recordings/'+id
  root.innerHTML = `
    <div class="row"><button id="studio-back">‹ Recording</button><button id="studio-jobs">Processing</button></div>
    <h1>Processing Studio</h1>
    <p id="studio-name"></p>
    <section class="console">
      <div class="row"><strong id="studio-mode">Connecting…</strong><output id="studio-time"></output></div>
      <canvas width="960" height="130" aria-label="Audio waveform during playback"></canvas>
      <input id="studio-position" type="range" min="0" max="0" step="0.1" value="0" aria-label="Audio position">
      <div class="row">
        <button id="studio-play">Play</button>
        <select id="studio-rate" aria-label="Playback speed">
          <option value="1">1×</option><option value="1.5">1.5×</option>
          <option value="2">2×</option><option value="4">4×</option>
        </select>
        <button hidden id="studio-replay">Replay</button>
      </div>
      <p id="studio-caption">The waveform follows audio playback.</p>
    </section>
    <div id="studio-state" role="status"></div>
    <div id="studio-stages"></div>
    <p id="studio-error" role="alert"></p>
    <div class="row"><h2>Transcript</h2>
      <select hidden id="studio-language" aria-label="Optional local translation"></select>
    </div>
    <p id="studio-hint" class="muted"></p>
    <div id="studio-lines" tabindex="0" aria-label="Transcript segments"></div>
    <section id="studio-insights"></section>`
  const get = name => root.querySelector('#studio-'+name)
  const player = new Audio()
  player.preload = 'metadata'
  player.src = url+'/audio'
  const canvas = root.querySelector('canvas')
  const ctx = canvas.getContext('2d')
  const reduced = matchMedia('(prefers-reduced-motion: reduce)')
  const track = get('position'), rate = get('rate'), lines = get('lines')
  const language = get('language'), insights = get('insights')
  let data, stream, context, analyser, samples, frame, closed = false
  let replay = false, rows = [], reveals = [], highlight, lastIndex = -1
  const terminal = () => ['ready','failed'].includes(data?.stage)
  const message = text => { get('error').textContent = text }
  get('back').onclick = () => { location.hash = id }
  get('jobs').onclick = () => { location.hash = 'jobs' }

  function draw() {
    ctx.clearRect(0,0,960,130)
    if (analyser && !player.paused && !reduced.matches) {
      analyser.getFloatTimeDomainData(samples)
      ctx.strokeStyle = '#9af0cb'
      ctx.lineWidth = 2.5
      ctx.beginPath()
      samples.forEach((sample,i) => ctx.lineTo(i*960/samples.length,65+sample*63))
      ctx.stroke()
    } else {
      ctx.fillStyle = '#b9e1d7'
      ctx.textAlign = 'center'
      ctx.font = '28px system-ui'
      ctx.fillText(player.paused ? 'Play to hear the original recording' : 'Playing original audio',480,76)
    }
  }
  let lastFrame = 0
  function animate(now) {
    if (closed || document.hidden || player.paused || reduced.matches || !analyser) return
    if (now-lastFrame>40) { draw(); lastFrame=now }
    frame=requestAnimationFrame(animate)
  }
  function restartDrawing() {
    cancelAnimationFrame(frame)
    draw()
    frame=requestAnimationFrame(animate)
  }
  function play(at) {
    if (at != null) player.currentTime=at
    if (!context && window.AudioContext && !reduced.matches) {
      try {
        context = new AudioContext()
        analyser = context.createAnalyser()
        analyser.fftSize = 2048
        samples = new Float32Array(analyser.fftSize)
        context.createMediaElementSource(player).connect(analyser).connect(context.destination)
      } catch { analyser = null }
    }
    context?.resume().catch(()=>message('Waveform unavailable on this device.'))
    try { player.playbackRate=Number(rate.value) } catch { rate.value=String(player.playbackRate) }
    player.play().catch(()=>{ if (!closed) message('Playback unavailable. Try another speed or open the recording.') })
  }
  get('play').onclick = () => player.paused ? play() : player.pause()
  player.onplay = () => { get('play').textContent='Pause'; restartDrawing() }
  player.onpause = () => { get('play').textContent='Play'; restartDrawing() }
  player.onratechange = () => { rate.value=String(player.playbackRate) }
  rate.onchange = () => {
    try { player.playbackRate=Number(rate.value) }
    catch { rate.value=String(player.playbackRate); message('Speed unavailable on this device.') }
  }
  track.oninput = () => { player.currentTime=Number(track.value); sync() }
  player.ontimeupdate = player.onended = player.onloadedmetadata = player.onseeked = sync
  player.onerror = () => { if (!closed) message('Original audio could not be loaded.') }
  reduced.addEventListener('change', restartDrawing)
  draw()

  function sync() {
    if (closed) return
    const t=player.currentTime
    const duration=Number.isFinite(player.duration) ? player.duration : 0
    track.max=duration
    track.value=t
    track.setAttribute('aria-valuetext',audioClock(t))
    get('time').textContent=audioClock(t)+' / '+(duration ? audioClock(duration) : '–')
    // Uncited outputs are only presented at the end of a timestamp replay.
    const until = replay && !player.ended ? t : Infinity
    for (const {node,at} of reveals) node.hidden=at>until
    let index=-1
    for (let i=0; i<rows.length; i++) {
      const row=rows[i]
      if (row.node.hidden !== (row.start>until)) row.node.hidden=row.start>until
      if (row.start<=t && t<row.end) index=i
    }
    if (index===lastIndex) return
    lastIndex=index
    highlight?.classList.remove('current')
    highlight=rows[index]?.node
    if (highlight) {
      highlight.classList.add('current')
      if (highlight.offsetTop<lines.scrollTop || highlight.offsetTop+highlight.offsetHeight>lines.scrollTop+lines.clientHeight)
        lines.scrollTop=highlight.offsetTop-12
    }
  }

  function renderTranscript() {
    lastIndex=-1
    lines.replaceChildren()
    rows=[]
    if (!data.segments.length) {
      lines.textContent=data.transcript || (terminal()?'No transcript available.':'Waiting for transcript output.')
      return
    }
    for (const s of data.segments) {
      const node=el('div',null,'studio-line')
      const names=s.speakers.map(speaker=>data.labels[speaker] ||
        (/^speaker_\d+$/i.test(speaker) ? 'Speaker '+(Number(speaker.split('_')[1])+1) : speaker))
      const text=el('div')
      text.append(el('strong',(names.join(' + ')||'Unidentified')+(s.uncertain?' · Uncertain':'')),el('div',s.text))
      if (language.value) {
        const target=language.value
        const translate=button('Translate to '+target,async()=>{
          translate.disabled=true
          try {
            const params=new URLSearchParams({source:data.source,ordinal:s.ordinal,language:target})
            const result=await api(url+'/studio/translate?'+params,'')
            translate.replaceWith(el('p',target+' · '+result.model+' — '+result.translation,'translation'))
          } catch(e) {
            translate.disabled=false
            message(e.message)
          }
        },'translate')
        text.append(translate)
      }
      node.append(button(audioClock(s.start),()=>play(s.start),'cue'),text)
      lines.append(node)
      rows.push({node,start:s.start,end:s.end})
    }
  }
  language.onchange=()=>{ renderTranscript(); sync() }

  function renderInsights() {
    insights.replaceChildren()
    reveals=[]
    const summary=data.summary
    for (const [field,label,prop] of [['important_facts','Extracted facts','fact'],['action_items','Action items','action'],
      ['commitments','Commitments','commitment'],['decisions','Decisions','decision']]) {
      const items=Array.isArray(summary?.[field]) ? summary[field] : []
      if (!items.length && ['commitments','decisions'].includes(field)) continue
      const group=el('section',null,'studio-result')
      group.append(el('h3',label))
      let first=Infinity
      for (const item of items) {
        if (!item?.[prop]) continue
        const node=el('p',[item[prop],item.kind,item.owner,item.due].filter(Boolean).join(' · '))
        const refs=Array.isArray(item.segment_ids) ? item.segment_ids : []
        const cues=refs.map(ref=>data.segments[Number(/^S(\d+)$/.exec(ref)?.[1])-1])
        const at=cues.length && cues.every(Boolean) ? Math.max(...cues.map(s=>s.end)) : Infinity
        for (const s of cues.filter(Boolean))
          node.append(' ',button(audioClock(s.start),()=>play(s.start),'evidence-link'))
        first=Math.min(first,at)
        reveals.push({node,at})
        group.append(node)
      }
      if (group.childElementCount===1) group.append(el('p',summary?'None returned.':terminal()?'No summary available.':'Waiting for the summary model.'))
      insights.append(group)
      reveals.push({node:group,at:first})
    }
    const result=el('section',null,'studio-result overview')
    result.append(el('h3','Recording summary'),el('p',summary?.summary || (terminal()?'No summary available.':'Waiting for the summary model.')))
    insights.append(result)
    reveals.push({node:result,at:Infinity})
  }

  function mode() {
    get('mode').textContent = replay ? 'Timestamp replay' : terminal() ? 'Saved results' : 'Live processing'
    get('caption').textContent = replay ?
      'Stored results appear at their audio cues. The summary appears at the end. No models are running for replay.' :
      'The waveform follows playback. Model results appear when each stage returns.'
    get('replay').hidden=!terminal() || !data.segments.length
    get('replay').textContent=replay?'All results':'Replay'
    get('hint').textContent=replay ? 'Seek to review earlier or later segments.' :
      'Tap a timestamp to listen. Speaker numbers are local to this recording.'
    sync()
  }
  get('replay').onclick=()=>{
    replay=!replay
    if (replay) {
      if (Number(rate.value)===1) rate.value='2'
      play(0)
    }
    mode()
  }

  function render(snapshot) {
    data=snapshot
    get('name').textContent=data.name
    get('state').textContent='Recording · '+data.stage
    const hasText=data.segments.length || data.transcript
    const stages=[
      ['Transcript',hasText?'Available':data.stage==='transcribing'?'Running':data.stage==='queued'?'Queued':'Unavailable'],
      ['Speakers',data.speakers?.status||'No result'],
      ['Summary',data.summary?'Available':data.stage==='summarizing'?'Running':data.job==='transcript'?'Skipped':'No result']
    ]
    get('stages').replaceChildren(...stages.map(([label,status])=>{
      const item=el('div',null,'stage')
      item.append(el('strong',label),el('span',status))
      return item
    }))
    message([data.diagnostic||data.error,data.speakers?.error && 'Speaker analysis · '+data.speakers.error].filter(Boolean).join(' · '))
    language.hidden=!terminal() || !data.languages.length || !data.segments.length
    const chosen=language.value
    language.replaceChildren(new Option('Translation off',''),...data.languages.map(v=>new Option(v,v)))
    if (!language.hidden && chosen) language.value=chosen
    renderTranscript()
    renderInsights()
    mode()
  }
  function connect() {
    if (closed || document.hidden || terminal()) return
    stream?.close()
    stream=new EventSource(url+'/studio')
    stream.onmessage=event=>{
      render(JSON.parse(event.data))
      if (terminal()) stream.close()
    }
    stream.addEventListener('unavailable',event=>{
      stream.close()
      if (event.data==='401') expired()
      else message('Recording unavailable.')
    })
    stream.onerror=()=>{
      if (terminal() || closed) return
      get('mode').textContent='Reconnecting…'
      if (stream.readyState===EventSource.CLOSED) {
        get('mode').textContent='Stream unavailable'
        api(url+'/runs').catch(e=>message(e.message))
      }
    }
  }
  function visibility() {
    if (document.hidden) {
      stream?.close()
      cancelAnimationFrame(frame)
    } else {
      connect()
      restartDrawing()
    }
  }
  document.addEventListener('visibilitychange',visibility)
  connect()
  return ()=>{
    closed=true
    document.removeEventListener('visibilitychange',visibility)
    reduced.removeEventListener('change',restartDrawing)
    stream?.close()
    cancelAnimationFrame(frame)
    player.onpause=null
    player.pause()
    player.removeAttribute('src')
    player.load()
    context?.close()
    root.replaceChildren()
  }
}
