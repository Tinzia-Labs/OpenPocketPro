const $ = id => document.getElementById(id)
const base = '/api/recordings'
const audio = document.querySelector('audio')
let key = '', offset = 0, generation = 0, speakerGroups = new Map(), pendingAudioSeek = null
let transcriptSegmentNodes = [], closeStudio = null
const openStudio = id => { location.hash = "studio-"+id }
const error = e => { $('message').textContent = e.message }
function view(page) {
  if (page !== 'library') for (const player of document.querySelectorAll('#list audio')) player.pause()
  if (page!=='studio' && closeStudio) { closeStudio(); closeStudio=null }
  for (const name of ['setup','login','library','detail','settings','people','jobs','studio','today','tasks','memory','preferences','devices-page']) $(name).hidden = name !== page
  if (page !== 'settings') for (const id of ['new-key','new-assistant-key']) { $(id).hidden = true; $(id).textContent = '' }
  $('tabs').hidden = $('lock').hidden = ['setup','login'].includes(page)
  workspaceView(page)
  if (page !== 'detail') playlist = []
  if (page !== 'detail' && audio.hasAttribute('src')) {
    audio.removeAttribute('src')
    audio.load()
  }
  if (page === 'login') {
    generation++
    key = ''
    pendingAudioSeek = null
    speakerGroups.clear()
    transcriptSegmentNodes = []
    $('search').value = ''
    $('journal-date').value = ''
    for (const field of ['list','words','notes','speakers','people-list','queue','devices','chapter-actions','gateway-status','name','status']) $(field).replaceChildren()
  }
}
async function api(url, body, headers = {}) {
  const isJson = body && typeof body === 'object' && !(body instanceof Blob)
  const res = await fetch(url, {method: body === undefined ? 'GET' : 'POST',
    body: isJson ? JSON.stringify(body) : body,
    headers: {'X-Pocket':'1', ...(isJson ? {'Content-Type':'application/json'} : {}), ...headers}})
  if (res.status === 401) {
    if (url !== '/api/session' && url !== '/api/setup') view('login')
    throw Error(url === '/api/session' ? 'Check your username and password.' :
      url === '/api/setup' ? 'Check the setup key.' : 'Your session expired. Sign in again.')
  }
  if (!res.ok) {
    // Rejected values arrive as a list, often because this page is older than the server.
    const {detail} = await res.json().catch(()=>({}))
    throw Error(typeof detail === 'string' ? detail : 'That did not work. Reload this page and try again.')
  }
  return res.json()
}
function recorded(r) {
  return r.captured ? r.captured.replace('T',' ') + ' (device clock)' :
    'Imported ' + new Date(r.created*1000).toLocaleString()
}
function recordingStatus(r) {
  return r.status + (r.diagnostic ? ' · '+r.diagnostic : r.error ? ' · '+r.error : '')
}
function audioClock(seconds) {
  seconds = Math.max(0, Math.floor(seconds || 0))
  const hours = Math.floor(seconds / 3600)
  const minutes = Math.floor(seconds % 3600 / 60)
  return hours ? `${hours}:${String(minutes).padStart(2,'0')}:${String(seconds % 60).padStart(2,'0')}` :
    `${minutes}:${String(seconds % 60).padStart(2,'0')}`
}
function renderSummary(value) {
  let data
  try { data = JSON.parse(value) } catch { data = null }
  const notes = $('notes')
  notes.replaceChildren()
  if (!data || typeof data !== 'object' || Array.isArray(data)) {
    notes.textContent = value || 'No summary yet.'
    return
  }
  if (data.conversation_title && data.conversation_title !== $('name').textContent) {
    const title = document.createElement('h3')
    title.textContent = data.conversation_title
    notes.append(title)
  }
  if (data.conversation_type) {
    const type = document.createElement('small')
    type.className = 'summary-type'
    type.textContent = data.conversation_type
    notes.append(type)
  }
  if (data.summary) {
    const summary = document.createElement('p')
    summary.className = 'lead'
    summary.textContent = data.summary
    notes.append(summary)
  }
  const fields = [
    ['participants','Participants','name'], ['important_facts','Important facts','fact'],
    ['decisions','Decisions','decision'], ['commitments','Commitments','commitment'],
    ['action_items','Suggested actions','action'], ['dates_and_deadlines','Dates and deadlines','date_or_deadline'],
    ['open_questions','Open questions','question']
  ]
  for (const [field,label,main] of fields) {
    const items = Array.isArray(data[field]) ? data[field] : []
    if (!items.length) continue
    const heading = document.createElement('h3')
    heading.textContent = label
    const list = document.createElement('ul')
    for (const item of items) {
      const li = document.createElement('li')
      const extras = [item.owner && 'Owner: ' + item.owner,
        item.due && 'Due: ' + item.due, item.context, item.kind === 'suggestion' && 'Suggested']
        .filter(Boolean)
      li.append(document.createTextNode(item[main] ?? ''))
      const cited = el('span', extras.join(' · '), 'meta')
      for (const ref of (item.segment_ids || [])) {
        const number = Number(String(ref).match(/\d+/)?.[0])
        const segment = transcriptSegmentNodes[number - 1]
        if (!segment) continue
        const link = document.createElement('button')
        link.className = 'evidence-link'
        link.textContent = audioClock(segment.start)
        link.setAttribute('aria-label', 'Play supporting transcript line ' + number + ' at ' + link.textContent)
        link.onclick = () => segment.play ? segment.play() : seek(segment.start)
        cited.append(' ', link)
      }
      if (cited.childNodes.length) li.append(cited)
      list.append(li)
    }
    notes.append(heading, list)
  }
}
function renderSpeakers(recording) {
  speakerGroups = new Map((recording.speaker_groups || []).map(group => [group.speaker_id, group]))
  const root = $('speakers')
  root.replaceChildren()
  const run = recording.diarization
  const groups = recording.speaker_groups || []
  $('speaker-heading').hidden = !groups.length
  if (!groups.length) return
  const status = document.createElement('p')
  status.className = 'muted'
  status.textContent = `${run?.model_id || 'Speaker model'} · ${groups.length} speaker groups · ` +
    'automatically diarized; review names and suggestions below.'
  root.append(status)
  for (const group of groups) {
    const row = document.createElement('div')
    row.className = 'speaker-row'
    const title = document.createElement('strong')
    title.textContent = group.person?.name || `Unidentified · ${group.speaker_id}`
    row.append(title)
    if (group.suggestion) {
      const suggestion = document.createElement('span')
      suggestion.textContent = `Possible match: ${group.suggestion.name} (${group.suggestion.similarity})`
      const confirm = document.createElement('button')
      confirm.textContent = 'Confirm'
      confirm.onclick = () => changeSpeaker(group, {person_id:group.suggestion.id})
      const reject = document.createElement('button')
      reject.textContent = 'Dismiss'
      reject.onclick = () => api('/api/people/reject', {diarization_run_id:run.id,
        speaker_id:group.speaker_id, person_id:group.suggestion.id}).then(route).catch(error)
      row.append(suggestion, confirm, reject)
    }
    const assign = document.createElement('button')
    assign.textContent = group.person ? 'Change person' : 'Assign name'
    assign.onclick = async () => {
      const name = await ask('Who is this?', group.person?.name, (await api('/api/people')).map(p => p.name))
      if (name?.trim()) await changeSpeaker(group, {name:name.trim()})
    }
    row.append(assign)
    if (group.person) {
      const clear = document.createElement('button')
      clear.textContent = 'Split / mark unidentified'
      clear.onclick = () => changeSpeaker(group, null)
      row.append(clear)
    }
    root.append(row)
  }
  const turns = recording.speaker_turns || []
  if (turns.length) {
    const activity = document.createElement('details')
    activity.className = 'speaker-activity'
    const summary = document.createElement('summary')
    summary.textContent = `Review ${turns.length} diarized turns`
    activity.append(summary)
    for (const turn of turns) {
      const line = document.createElement('div')
      line.className = 'speaker-turn'
      const seek = document.createElement('button')
      seek.className = 'segment-time'
      seek.textContent = `${audioClock(turn.start)}–${audioClock(turn.end)}`
      seek.onclick = () => { audio.currentTime = turn.start; audio.play() }
      const group = speakerGroups.get(turn.speaker_id)
      const label = document.createElement('span')
      label.textContent = group?.person?.name || `Speaker ${Number(turn.speaker_id.match(/(\d+)$/)?.[1] || 0) + 1}`
      line.append(seek, label)
      if (turn.overlap) {
        const overlap = document.createElement('small')
        overlap.textContent = 'Overlap'
        line.append(overlap)
      }
      activity.append(line)
    }
    root.append(activity)
  }
}
async function changeSpeaker(group, person) {
  const run = $('speakers').dataset.run
  try {
    if (person) await api('/api/people/assign', {diarization_run_id:run,
      speaker_id:group.speaker_id, ...person})
    else await api('/api/people/unassign', {diarization_run_id:run,speaker_id:group.speaker_id})
    await route()
  } catch(e) { error(e) }
}
async function refresh() {
  const seq = ++generation
  if (/^#studio-[a-f0-9]{64}$/.test(location.hash)) {
    const id=location.hash.slice(8)
    const {mount}=await import('/studio.js')
    if (seq!==generation) return
    if (closeStudio) closeStudio()
    view('studio')
    closeStudio=mount($('studio'),id,{el,button,api,audioClock,expired:()=>view('login')})
    return
  }
  const hash=location.hash.slice(1)
  if(hash==="providers")return providersPage(seq)
  if (!hash || hash==='today') return today(seq)
  if (hash==='tasks' || hash==='memory') return organizerPage(seq,hash==='tasks'?'task':'memory')
  if (hash==='jobs'||hash==='models') return dashboard(seq)
  if (['settings','health','devices','studio','privacy','appearance','sync','connect'].includes(hash)) return settingsPage(seq,hash)
  if (location.hash==='#people') return openPeople(seq)
  if (location.hash==='#account') return openSettings(seq)
  if (/^#c-[a-f0-9]{32}$/.test(location.hash)) return chapter(location.hash.slice(3),seq)
  if (key) {
    const r = await api(base + '/' + key)
    if (seq !== generation) return
    playlist = []
    $('chapter-actions').replaceChildren(iconButton('wave','Processing Studio',()=>openStudio(key)),
      menu('More',[removalControls(r.id,r.name,!!r.transcript)]))
    $('words').classList.remove('editing')
    $('name').textContent = r.name
    $('status').textContent = recorded(r) + ' · ' + recordingStatus(r)
    $('summary-mode').value = r.summary_mode || 'automatic'
    $('words').replaceChildren()
    transcriptSegmentNodes = []
    renderSpeakers(r)
    voices.clear()
    $('speakers').dataset.run = r.diarization?.id || ''
    if (r.segments && r.segments.length) {
      for (const segment of r.segments) {
        const line = document.createElement('div')
        line.className = 'transcript-segment' + (segment.uncertain ? ' uncertain' : '')
        const jump = document.createElement('button')
        jump.className = 'segment-time'
        jump.textContent = audioClock(segment.start)
        jump.setAttribute('aria-label', 'Play from ' + jump.textContent)
        jump.onclick = () => { audio.currentTime = segment.start; audio.play() }
        const text = document.createElement('span')
        text.textContent = segment.text
        line.append(jump)
        const labels = document.createElement('small')
        labels.className = 'speaker-labels'
        for (const speakerId of segment.speaker_ids || []) {
          const group = speakerGroups.get(speakerId)
          const label = group?.person?.name || `Speaker ${Number(speakerId.match(/(\d+)$/)?.[1] || 0) + 1}`
          labels.append(document.createTextNode(label), document.createTextNode(' · '))
        }
        if (labels.childNodes.length) { labels.lastChild.remove(); line.append(labels) }
        if (!labels.childNodes.length && r.diarization) line.append(el('small','Unidentified','speaker-labels'))
        paintVoice(line, labels.textContent)
        line.append(text)
        if (segment.uncertain) {
          const flag = document.createElement('small')
          flag.textContent = 'Uncertain'
          line.append(flag)
        }
        $('words').append(line)
        transcriptSegmentNodes.push({node:line, start:segment.start, end:segment.end})
      }
    } else $('words').textContent = r.transcript || 'No transcript yet.'
    renderSummary(r.summary || '')
    $('actions').hidden = !['ready','failed'].includes(r.status)
    $('summary').hidden = !r.transcript
    $('diarize').hidden = !r.segments?.length
    $('diarize').disabled = r.diarization?.status === 'running'
    const d = r.diarization
    if (!d) $('diarization-status').textContent = r.segments?.length ?
      'Speaker analysis has not been run.' : ''
    else if (d.status === 'ready') {
      const m = d.metrics || {}
      $('diarization-status').textContent = `Experimental ${d.model_id || 'local speaker model'} · ` +
        `${m.speakers ?? '?'} voice groups · ${(m.processing_seconds || 0).toFixed(2)}s on ${m.gpu_name || 'local device'}. ` +
        'Labels are unverified; short segments can remain unidentified.'
    } else $('diarization-status').textContent = `Speaker analysis ${d.status}` + (d.error ? ` · ${d.error}` : '')
    const url = base + '/' + key + '/audio'
    if (audio.getAttribute('src') !== url) audio.src = url
    if (pendingAudioSeek?.id === key && audio.readyState) {
      seek(pendingAudioSeek.start)
      pendingAudioSeek = null
    }
    waiting = !['ready','failed'].includes(r.status)
    view('detail')
    return
  }
  await timeline(seq)
}
audio.addEventListener('loadedmetadata', () => {
  if (pendingAudioSeek && pendingAudioSeek.id === key) {
    if(pendingAudioSeek.play)seek(pendingAudioSeek.start)
    else audio.currentTime = pendingAudioSeek.start
    pendingAudioSeek = null
  }
})
function route() {
  waiting = false
  $('find').value = ''
  key = /^#[a-f0-9]{64}$/.test(location.hash) ? location.hash.slice(1) : ''
  $('message').textContent = ''
  clearTimeout(loadingTimer)
  loadingTimer=setTimeout(()=>{$('loading').hidden=false},280)
  return refresh().catch(error).finally(()=>{clearTimeout(loadingTimer);$('loading').hidden=true})
}
window.onhashchange = () => { window.scrollTo(0,0); route() }
$('login').onsubmit = async e => {
  e.preventDefault()
  try {
    await api('/api/session', {username:$('username').value.trim(), password:$('password').value,
      remember:$('remember').checked})
    $('password').value = ''
    route()
  } catch(e) { error(e) }
}
$('setup').onsubmit = async e => {
  e.preventDefault()
  try {
    await api('/api/setup', {setup_key:$('setup-key').value, username:$('setup-user').value.trim(),
      password:$('setup-password').value})
    $('setup-key').value = $('setup-password').value = ''
    route()
  } catch(e) { error(e) }
}
$('lock').onclick = async () => {
  try {
    await api('/api/logout', '')
    history.replaceState(null, '', '/')
    offset = 0
    view('login')
  } catch(e) { error(e) }
}
$('settings-link').onclick = () => { location.hash='settings' }

async function openPeople(seq=++generation) {
  const [people,d,journal] = await Promise.all([api('/api/people'),api('/api/organizer'),api('/api/timeline')])
  if (seq!==generation) return
  $('people-list').replaceChildren()
  if (!people.length) $('people-list').textContent = 'No identified people yet. Assign a name to a speaker in a recording.'
  for (const person of people) {
    const card = document.createElement('section')
    card.className = 'person-card'
    card.id = 'person-'+person.id
    const heading = document.createElement('h2')
    heading.textContent = person.name
    heading.append(el('span', person.sample_count + (person.sample_count === 1 ? ' voice sample' : ' voice samples'), 'meta'))
    const avatar=el('span',person.name.split(' ').map(w=>w[0]).slice(0,2).join('').toUpperCase(),'avatar')
    heading.prepend(avatar)
    card.append(heading,button(d.relationships[person.id]||'Add relationship',async()=>{
      const label=await ask('Relationship to '+person.name,d.relationships[person.id]||'')
      if(label!=null){await api('/api/people/'+person.id+'/relationship',{label});await openPeople()}
    },'plain'))
    for(const fact of d.items.filter(i=>i.kind==='memory' && i.state==='accepted' && i.person===person.id))
      card.append(entryRow(fact,people))
    const history=journal.days.flatMap(day=>[...day.items].reverse()).filter(i=>i.people.includes(person.name))
    if(history.length)card.append(...history.slice(0,3).map(i=>conversationCard(i,true)))
    card.append(button('All conversations',()=>{$('search').value=person.name;$('journal-date').value='';journalMode='Conversations';offset=0;go('journal')},'plain'))
    const controls = document.createElement('div')
    controls.className = 'row'
    const rename = document.createElement('button')
    rename.textContent = 'Rename'
    rename.onclick = async () => {
      const name = await ask('Rename person', person.name)
      if (name?.trim()) { await api(`/api/people/${person.id}/rename`, {name:name.trim()}); await openPeople() }
    }
    const merge = document.createElement('button')
    merge.textContent = 'Merge into…'
    merge.onclick = async () => {
      const target = await ask('Merge '+person.name+' into', '', people.filter(x => x !== person).map(x => x.name))
      const other = people.find(x => x.name.toLowerCase() === target?.trim().toLowerCase())
      if (other) { await api(`/api/people/${person.id}/merge`, {target_person_id:other.id}); await openPeople() }
      else if (target) error(Error('Choose an existing person from this list.'))
    }
    const remove = document.createElement('button')
    remove.textContent = 'Remove person'
    remove.onclick = async () => {
      if (!confirm(`Remove ${person.name} and its voice profile? Recordings and diarization remain.`)) return
      await api(`/api/people/${person.id}/delete`, ''); await openPeople()
    }
    controls.append(rename, merge, remove)
    card.append(controls)
    for (const sample of person.samples) {
      const sampleRow = document.createElement('div')
      sampleRow.className = 'person-sample'
      const meta = document.createElement('span')
      meta.textContent = `${sample.recording_name} · ${sample.start == null ? 'sample time unavailable' : audioClock(sample.start)}`
      sampleRow.append(meta)
      if (sample.start != null) {
        const listen = document.createElement('button')
        listen.textContent = 'Open sample'
        listen.onclick = () => {
          pendingAudioSeek = {id:sample.recording_id,start:sample.start}
          location.hash = sample.recording_id
          if (key === sample.recording_id) route()
        }
        sampleRow.append(listen)
      }
      const split = document.createElement('button')
      split.textContent = 'Split this speaker out'
      split.onclick = async () => {
        if (!confirm('Remove this voice sample and mark that speaker unidentified?')) return
        await api(`/api/people/samples/${sample.id}/split`, '')
        await openPeople()
      }
      sampleRow.append(split)
      card.append(sampleRow)
    }
    $('people-list').append(card)
  }
  view('people')
  if (focusPerson) { $('person-'+focusPerson)?.scrollIntoView();focusPerson='' }
}
$('person-form').onsubmit = async e => {
  e.preventDefault()
  try { await api('/api/people', {name:$('person-name').value.trim()}); $('person-name').value = ''; await openPeople() }
  catch(e) { error(e) }
}
function assistantRow(a) {
  const [title, path] = {claude:['Claude','/mcp'], chatgpt:['ChatGPT','/mcp/chatgpt']}[a.name]
  const url = '/api/account/assistants/' + a.name, on = !!a.created, signsIn = a.name === 'chatgpt'
  const row = document.createElement('div')
  row.className = 'key-row'
  const label = document.createElement('span')
  label.textContent = title + (!on ? ' · Off' : ' · On · ' +
    (a.used ? `Last used ${new Date(a.used*1000).toLocaleString()} · Lookups: ${a.lookups}` : 'Not used yet'))
  const create = document.createElement('button')
  create.textContent = signsIn ? 'How to connect' : on ? 'Replace key' : 'Create key'
  create.setAttribute('aria-label', create.textContent + ' for ' + title)
  create.onclick = signsIn ? () => {
    $('new-assistant-key').hidden = false
    $('new-assistant-key').textContent = `In ${title}, add a custom MCP server with this address and choose OAuth:\n${location.origin}${path}\n${title} then brings you here to sign in and approve. There is no key to copy.`
  } : async () => {
    if (on && !confirm(`Replace the ${title} key? The current one stops working right away.`)) return
    try {
      const result = await api(url + '/key', '')
      $('new-assistant-key').hidden = false
      $('new-assistant-key').textContent = `${title} address: ${location.origin}${path}\nKey, also called a bearer token (copy now; it will not be shown again): ${result.key}`
      await openSettings()
    } catch(e) { error(e) }
  }
  row.append(label)
  if (!signsIn || !on) row.append(create)
  if (on) {
    const revoke = document.createElement('button')
    revoke.textContent = 'Turn off'
    revoke.setAttribute('aria-label', 'Turn off access for ' + title)
    revoke.onclick = async () => {
      if (!confirm(`Turn off access for ${title}? It stops reading your library right away.`)) return
      try {
        await api(url + '/revoke', '')
        $('new-assistant-key').hidden = true
        $('new-assistant-key').textContent = ''
        await openSettings()
      } catch(e) { error(e) }
    }
    row.append(revoke)
  }
  return row
}
async function openSettings(seq=++generation) {
  const data = await api('/api/account')
  if (seq!==generation) return
  $('account-name').textContent = 'Signed in as ' + data.username
  $('assistants').replaceChildren(...data.assistants.map(assistantRow))
  $('upload-keys').replaceChildren()
  $('gateway-status').replaceChildren()
  const reports = new Map((data.gateway_reports || []).map(report => [report.upload_key_id, report]))
  for (const k of data.upload_keys) {
    const row = document.createElement('div')
    row.className = 'key-row'
    const label = document.createElement('span')
    label.textContent = `${k.name} · ${k.prefix}… · ${new Date(k.created*1000).toLocaleDateString()}` + (k.revoked ? ' · Revoked' : '')
    row.append(label)
    if (!k.revoked) {
      const regenerate = document.createElement('button')
      regenerate.textContent = 'Regenerate'
      regenerate.onclick = async () => {
        if (!confirm('Create a replacement key and revoke this one? The device using it must be updated.')) return
        try {
          const replacement = await api('/api/account/upload-keys', {name:k.name})
          await api('/api/account/upload-keys/' + k.id + '/revoke', '')
          $('new-key').hidden = false
          $('new-key').textContent = 'Replacement key (copy now; it will not be shown again): ' + replacement.key
          await openSettings()
        } catch(e) { error(e) }
      }
      const revoke = document.createElement('button')
      revoke.textContent = 'Revoke'
      revoke.onclick = async () => {
        if (!confirm('Revoke this upload key? Devices using it will stop syncing.')) return
        try { await api('/api/account/upload-keys/' + k.id + '/revoke', ''); await openSettings() } catch(e) { error(e) }
      }
      row.append(regenerate, revoke)
    }
    $('upload-keys').append(row)
    const report = reports.get(k.id)
    const heartbeat = document.createElement('p')
    if (!report) heartbeat.textContent = k.name + ' · waiting for the gateway to report in'
    else {
      const age = Date.now()/1000 - report.updated
      const state = age > 120 ? 'Offline · last seen ' + new Date(report.updated*1000).toLocaleString() : 'Online'
      const lastSync = report.last_sync ? new Date(report.last_sync*1000).toLocaleString() : 'No completed upload yet'
      heartbeat.textContent = `${k.name} · ${state} · Last sync: ${lastSync} · Failures: ${report.failures}` +
        (report.last_error ? ' · Last error: ' + report.last_error : '')
    }
    $('gateway-status').append(heartbeat)
  }
  view('settings')
}
$('password-form').onsubmit = async e => {
  e.preventDefault()
  try {
    await api('/api/account/password', {current_password:$('current-password').value,
      new_password:$('new-password').value})
    $('current-password').value = $('new-password').value = ''
    $('message').textContent = 'Password updated. Other sessions were signed out.'
  } catch(e) { error(e) }
}
$('key-form').onsubmit = async e => {
  e.preventDefault()
  try {
    const result = await api('/api/account/upload-keys', {name:$('key-name').value.trim() || 'Pocket gateway'})
    $('key-name').value = ''
    $('new-key').hidden = false
    $('new-key').textContent = 'Copy this key now; it will not be shown again: ' + result.key
    await openSettings()
  } catch(e) { error(e) }
}
$('back').onclick = () => { location.hash = '' }
$('add').onclick = () => $('file').click()
$('file').onchange = async () => {
  const file = $('file').files[0]
  if (!file) return
  $('add').disabled = true
  $('message').textContent = 'Uploading… Keep this page open.'
  try {
    const r = await api(base, file, {'X-Filename':encodeURIComponent(file.name)})
    location.hash = r.id
  } catch(e) { error(e) }
  finally { $('file').value = ''; $('add').disabled = false }
}
$('search').oninput = () => { offset = 0; route() }
$('prev').onclick = () => { offset = Math.max(0, offset-50); route() }
$('next').onclick = () => { offset += 50; route() }
function retry(full) {
  if (!confirm('Replace the current ' + (full ? 'transcript and summary' : 'summary') + '? The audio stays intact.')) return
  const mode = encodeURIComponent($('summary-mode').value || 'automatic')
  api(base + '/' + key + '/retry?full=' + full + '&mode=' + mode, '').then(route).catch(error)
}
$('summary').onclick = () => retry(false)
$('full').onclick = () => retry(true)
$('diarize').onclick = async () => {
  $('diarize').disabled = true
  $('diarization-status').textContent = 'Running local speaker analysis…'
  try { await api(base + '/' + key + '/diarize', ''); await route() }
  catch(e) { error(e); $('diarize').disabled = false }
}
setInterval(() => {
  if (document.hidden || !$('login').hidden || !$('setup').hidden) return
  if (!$('jobs').hidden && location.hash==='#jobs' && !$('queue').querySelector('.job .info,.menu[open]') && !$('queue').contains(document.activeElement)) dashboard(++generation,true).catch(error)
  else if ((waiting || !$('library').hidden) && !$('finder').open) refresh().catch(error)
}, 6000)
if ('serviceWorker' in navigator) navigator.serviceWorker.register('/sw.js').catch(console.warn) // only enables installing; the app works without it
fetch('/api/setup/status').then(r=>r.json()).then(s=>{
  if (s.required) view('setup')
  else { view('login'); route() }
}).catch(error)

let waiting = false, playlist = [], clip = 0, lastTimeline = ''
function el(tag, text, cls) {
  const node = document.createElement(tag)
  if (text != null) node.textContent = text
  if (cls) node.className = cls
  return node
}
function button(label, handler, cls) {
  const node = el('button',label,cls)
  node.onclick = async () => { try { await handler() } catch(e) { error(e) } }
  return node
}
function home() {
  if (!location.hash) route()
  else location.hash = ''
}
$('home-link').onclick = $('settings-back').onclick = $('people-back').onclick = home

const openChapter = id => { location.hash = 'c-'+id }
const clock = iso => new Date(iso.slice(0,19)).toLocaleTimeString([], {hour:'numeric',minute:'2-digit'})
const conversationAPI = '/api/conversations/'
async function edit(id, options) {
  const url = conversationAPI+id+'/edit?'+new URLSearchParams(options)
  await api(url,'')
  if (options.action==='summary') await route()
  else go('journal')
}
function removalControls(id,name,hasText=true) {
  const menu=el('details',null,'removal'),face=el('summary')
  face.append(icon('trash'),el('span','Delete…'),el('span',name,'meta'))
  menu.append(face)
  for(const mode of hasText ? ['transcript','recording'] : ['recording']) {
    const textOnly=mode==='transcript'
    const title=textOnly?'Delete transcript only':'Delete recording and transcript'
    menu.append(button(title,async()=>{
      const scope=textOnly?'Audio stays playable.':'Audio moves to Recently Deleted too.'
      if(!confirm(title+' for '+name+'?\n\nThis removes text and summaries across all conversations using this file. '+scope+' Pocket originals are unchanged. Restore from Journal → Recently Deleted.')) return
      await api(base+'/'+id+'/trash?mode='+mode,{})
      audio.pause()
      offset=0
      lastTimeline=null
      go('journal')
    }))
  }
  return menu
}

function recentlyDeleted() {
  const panel=el('details',null,'digest')
  const list=el('div')
  panel.append(el('summary','Recently Deleted'),list)
  panel.ontoggle=async()=>{
    if(!panel.open){list.replaceChildren();return}
    list.replaceChildren(el('p','Loading…'))
    try {
      const rows=await api('/api/trash')
      if(!panel.isConnected||!panel.open)return
      list.replaceChildren(el('p',rows.length?'Stored until restored. Pocket originals are unchanged.':'Nothing deleted.'))
      for(const row of rows){
        const item=el('section',null,'job')
        item.append(el('strong',row.name),el('p',(row.mode==='transcript'?'Transcript only':'Recording and transcript')+' · '+new Date(row.deleted*1000).toLocaleString()))
        if(row.mode==='transcript'){
          const player=el('audio')
          player.controls=true
          player.preload='none'
          player.src=base+'/'+row.id+'/audio'
          item.append(player)
        }
        item.append(button('Restore',async()=>{
          await api(base+'/'+row.id+'/restore',{})
          lastTimeline=null
          await route()
        }))
        list.append(item)
      }
    } catch(e){ list.replaceChildren(el('p',e.message)) }
  }
  return panel
}

async function timeline(seq) {
  const result = await api('/api/timeline?'+new URLSearchParams({q:$('search').value,offset,date:$('journal-date').value,marked:journalMode==='Bookmarks'}))
  if (seq!==generation) return
  const signature = JSON.stringify([result,$('search').value,offset,journalMode])
  if (!$('library').hidden && signature===lastTimeline) return
  lastTimeline = signature
  view('library')
  pills($('journal-modes'),['Conversations','Daily memories','Bookmarks'],journalMode,v=>{journalMode=v;offset=0;route()})
  const list = $('list')
  const opened = new Set([...list.querySelectorAll('details[open]')].map(n=>n.dataset.date))
  list.replaceChildren()
  libraryZone=result.timezone
  $('timezone').textContent = 'Times shown in '+result.timezone.replaceAll('_',' ')
  const first=result.days[0]
  if(first) {
    const overview=el('p',first.overview||'Daily briefing pending.','side-note')
    const kinds={decisions:'Decision',commitments:'Commitment',action_items:'Suggested action'}
    contextPanel(dayName(first.date,true)+' at a glance',overview,
      ...first.actions.slice(0,4).map(a=>tile(a.text,[kinds[a.kind],a.owner].filter(Boolean).join(' · '),a.kind==='decisions'?'check':'tasks',()=>openChapter(a.id))))
  }

  for (const day of result.days) {
    const name=dayName(day.date,true),full=noon(day.date).toLocaleDateString([],{weekday:'long',month:'long',day:'numeric'})
    const title=el('h2',name,'day-heading')
    if(/^(Today|Yesterday)$/.test(name))title.append(el('span',full,'meta'))
    list.append(title)
    const digest = el('details',null,'digest')
    digest.dataset.date = day.date
    digest.open = opened.has(day.date)
    digest.append(el('summary','Daily digest · '+day.digest.length+' summarized'))
    if (day.overview) digest.append(el('p',day.overview))
    if (day.pending) digest.append(el('p',day.pending+' awaiting summaries'))
    for (const entry of day.digest) {
      const jump = button(entry.title,()=>openChapter(entry.id))
      jump.append(el('span',entry.text))
      digest.append(jump)
    }
    for (const field of ['decisions','commitments','action_items']) {
      const seen = new Set()
      for (const action of day.actions.filter(a=>a.kind===field)) {
        const label = [action.text,action.owner,action.due].filter(Boolean).join(' · ')
        if (seen.has(label)) continue
        if (!seen.size) digest.append(el('h3',({decisions:'Decisions',commitments:'Commitments',action_items:'Action items'})[field]))
        seen.add(label)
        digest.append(button(label,()=>openChapter(action.id)))
      }
    }
    if(journalMode==='Daily memories'){digest.open=true;list.append(digest);continue}
    for (const item of day.items) {
      const card = el('div',null,'conversation-card')
      card.append(conversationCard(item))
      const save=button('',async()=>{
        await api(conversationAPI+item.id+'/metadata',{marked:!item.marked});await route()
      },'save'+(item.marked?' saved':''))
      save.append(icon('bookmark'))
      save.setAttribute('aria-label',item.marked?'Remove bookmark':'Bookmark')
      card.append(save)
      list.append(card)
    }
  }
  if (!result.days.length) list.append(empty(journalMode==='Bookmarks' ? 'No bookmarks here. Save a conversation to find it quickly.' :
    $('search').value || $('journal-date').value ? 'No matching conversations.' : 'Conversations appear here after transcription.'))
  if(result.trash_revision!=null) list.append(recentlyDeleted())
  $('prev').hidden = !offset
  $('next').hidden = !result.more
}
$('prev').onclick = () => { offset=Math.max(0,offset-7); route() }
$('next').onclick = () => { offset+=7; route() }
function seek(at) {
  audio.currentTime=at
  audio.play().catch(error)
}
function playClip(index,at,autoplay=true) {
  clip=index
  const item=playlist[index]
  const src=base+'/'+item.id+'/audio'
  if (audio.getAttribute('src')!==src) audio.src=src
  audio.currentTime = at ?? item.start
  if (autoplay) audio.play().catch(error)
}
function advance() {
  if (clip+1<playlist.length) playClip(clip+1)
  else { audio.pause(); playClip(0,undefined,false) }
}
audio.addEventListener('ended',()=>{ if (playlist.length) advance() })
audio.addEventListener('timeupdate',()=>{
  const item=playlist[clip]
  if (item && !audio.paused && item.end!=null && audio.currentTime>=item.end) return advance()
  for (const s of transcriptSegmentNodes)
    s.node.classList.toggle('playing',(!item || s.clip===clip) && audio.currentTime>=s.start && (s.end==null || audio.currentTime<s.end))
})
$('find').oninput=()=>{
  const q=$('find').value.trim().toLocaleLowerCase()
  for (const s of transcriptSegmentNodes) s.node.hidden=!s.node.textContent.toLocaleLowerCase().includes(q)
}
// Speaker colors only help tell voices apart. The name is always shown.
const voices=new Map()
function paintVoice(line,name) {
  if(!voices.has(name))voices.set(name,voices.size%4)
  line.classList.add('voice-'+voices.get(name))
}
async function chapter(id,seq) {
  const c = await api(conversationAPI+id)
  if (seq!==generation) return
  const continuing = $('detail').dataset.cid===id && !$('detail').hidden && playlist.length
  waiting = ['running','queued'].includes(c.status)
  $('detail').dataset.cid=id
  $('name').textContent=c.title
  const heard=[...new Set(c.parts.flatMap(p=>p.speakers))].filter(Boolean)
  $('status').textContent=[dayName(c.day,true),clock(c.start),heard.join(', '),
    c.status!=='ready' && 'Summary '+c.status,c.error].filter(Boolean).join(' · ')
  voices.clear()
  $('actions').hidden=$('speaker-heading').hidden=true
  $('speakers').replaceChildren()
  $('diarization-status').textContent=''
  $('words').replaceChildren()
  transcriptSegmentNodes=[]
  playlist=[]
  const controls=$('chapter-actions')
  controls.replaceChildren()
  controls.append(iconButton('bookmark',c.marked?'Bookmarked':'Bookmark',async()=>{
    await api(conversationAPI+id+'/metadata',{marked:!c.marked});await route()
  },c.marked?'saved':''),iconButton('edit','Rename',async()=>{
    const title=await ask('Conversation title',c.title)
    if(title!=null){await api(conversationAPI+id+'/metadata',{title});await route()}
  }),iconButton('star','Analyze with AI',()=>reviewAnalysis(id)))
  controls.firstChild.setAttribute('aria-pressed',String(!!c.marked))
  const files=new Map(c.parts.map(p=>[p.recording,p]))
  const several=files.size>1
  const split=button('Split conversation',()=>{
    $('words').classList.toggle('editing')
    split.textContent=$('words').classList.contains('editing')?'Cancel split':'Split conversation'
    $('words').scrollIntoView({block:'start'})
  })
  $('words').classList.remove('editing')
  const sources=[...files.values()].flatMap((p,i)=>[button('Audio & speakers'+(several?' · '+(i+1):''),()=>{
    pendingAudioSeek={id:p.recording,start:c.parts.find(x=>x.recording===p.recording).start}
    location.hash=p.recording
  }),button('Processing Studio'+(several?' · '+(i+1):''),()=>openStudio(p.recording))])
  controls.append(menu('More',[!waiting && button('Redo summary',()=>edit(id,{action:'summary'})),
    c.parts.length>1 && split,c.previous && button('Merge with previous',async()=>{
      if(confirm('Join the previous conversation on this day and regenerate the summary?'))
        await edit(c.id,{action:'merge',previous:c.previous})
    }),...sources,...[...files.values()].map(p=>removalControls(p.recording,p.file))]))
  const languages=[...new Set(c.parts.flatMap(p=>Object.keys(p.translations||{})))]
  if(languages.length){
    const select=el('select')
    select.setAttribute('aria-label','Transcript language')
    select.add(new Option('Original',''))
    languages.forEach(l=>select.add(new Option(l,l)))
    select.onchange=()=>c.parts.forEach((p,i)=>{
      transcriptSegmentNodes[i].node.querySelector('.said').textContent=p.translations?.[select.value]||p.text
    })
    controls.append(select)
  }
  c.parts.forEach((p,index)=>{
    let part=playlist.at(-1)
    if (part?.id!==p.recording) {
      part={id:p.recording,start:p.start,end:p.end}
      playlist.push(part)
    }
    part.end=p.end
    const track=playlist.length-1
    const play=()=>playClip(track,p.start)
    const line=el('div',null,'transcript-segment'+(p.uncertain?' uncertain':''))
    const who=p.speakers.join(' · ') || 'Unidentified'
    line.append(button(audioClock(p.start),play,'segment-time'),
      button(who,()=>{ pendingAudioSeek={id:p.recording,start:p.start}; location.hash=p.recording },'speaker-jump'),el('span',p.text,'said'))
    paintVoice(line,who)
    if(p.uncertain) line.append(el('small','Uncertain'))
    if(index) line.append(button('Split before this line',async()=>{
      if(confirm('Start a new conversation at this line?')) await edit(id,{action:'split',index})
    },'split'))
    $('words').append(line)
    transcriptSegmentNodes.push({node:line,start:p.start,end:p.end,clip:track,play})
  })
  $('find').oninput()
  renderSummary(c.summary.summary ? JSON.stringify(c.summary) : 'Summary '+c.status)
  view('detail')
  if (!continuing) playClip(0,undefined,false)
}


async function dashboard(seq,poll=false) {
  const data=await api('/api/processing')
  if (seq!==generation) return
  view('jobs')
  showStatus(data)
  const models=location.hash==='#models'
  $('jobs').querySelector('h1').textContent=models?'AI models':'Processing'
  $('jobs').querySelector('h2').hidden=true
  $('models').hidden=!models
  $('queue').hidden=models
  if (!poll) for (const kind of ['stt','llm']) {
    $(kind).replaceChildren(...data.models[kind+'_choices'].map(v=>new Option(v,v)))
    $(kind).value=data.models[kind]
  }
  const devices=$('devices')
  devices.replaceChildren(el('h2','Gateways'))
  if (!data.gateways.length) devices.append(el('p','Create an upload key in Account to connect a gateway.'))
  for (const g of data.gateways) {
    const state=!g.updated ? 'Awaiting connection' : Date.now()/1000-g.updated>120 ? 'Offline' : g.status==='error'?'Error':'Online'
    const card=el('section',null,'job')
    card.append(el('strong',g.name+' · '+state))
    if(g.updated) {
      const stamp=t=>new Date(t*1000).toLocaleString()
      card.append(el('p',[
        g.device_seen && 'Pocket last seen '+stamp(g.device_seen),
        g.battery!=null && 'Battery '+g.battery+'%',
        g.transport,
        g.pending!=null && g.pending+' pending',
        g.last_sync ? 'Last upload '+stamp(g.last_sync) : 'No successful upload yet',
        g.failures>0 && g.failures+' failures',
        g.last_error && 'Last error '+g.last_error
      ].filter(Boolean).join(' · ')))
    }
    devices.append(card)
  }
  const queue=$('queue')
  const active=data.recordings.filter(r=>!['ready','failed'].includes(r.status)).length
  const digests=data.digests || [],calm=!active && !data.conversations.length && !digests.length
  queue.replaceChildren(el('h2','Queue'),calm ? empty('All caught up.') :
    infoRow('Recordings',active),...calm?[]:[infoRow('Summaries',data.conversations.length),infoRow('Daily digests',digests.length)])
  for (const d of digests.filter(d=>d.error)) queue.append(el('p',dayName(d.day)+' digest · '+d.error+' · retry scheduled'))
  for(const c of data.conversations) {
    const card=el('div',null,'job')
    card.append(button(c.title,()=>openChapter(c.id)),el('p',[c.model,c.status,c.error].filter(Boolean).join(' · ')))
    if(c.status==='failed') card.append(el('p',c.attempts+' attempts · Transcript retained.'),
      button('Retry summary',async()=>{
        await api(conversationAPI+c.id+'/edit?action=summary','')
        if(!$('jobs').hidden) await dashboard(++generation,true)
      },'primary'))
    queue.append(card)
  }
  queue.append(el('h2','Original recordings'))
  for (const r of data.recordings) {
    const card=el('section',null,'job')
    const metrics=JSON.parse(r.stt_metrics || '{}') || {}
    card.append(button(r.name,()=>{location.hash=r.id},'file-link'),
      el('p',[r.status!=='ready' && recordingStatus(r),r.audio_duration && audioClock(r.audio_duration),
        r.speech_duration && audioClock(r.speech_duration)+' speech',r.stt_model,
        metrics.processing_seconds && metrics.processing_seconds.toFixed(1)+'s transcription',
        r.llm_model,r.diarizer,r.speakers && r.speakers!=='ready' && 'Speakers '+r.speakers,r.speaker_error,r.embedding_error].filter(Boolean).join(' · ')))
    if(r.status==='queued' && r.error) card.append(el('p','Next attempt · '+stamp(r.retry_at)))
    if(r.status==='failed') {
      card.append(el('p',r.attempts+' attempts · '+r.error),
        button(r.retry_target==='summary'?'Retry summary only':'Retry from original audio',async()=>{
          await api(base+'/'+r.id+'/retry?'+new URLSearchParams({mode:r.summary_mode,full:r.retry_target==='full'}),'')
          if (!$('jobs').hidden) await dashboard(++generation,true)
        },'primary'))
    }
    const history=el('div')
    const tools=el('div',null,'row')
    tools.append(button('Processing Studio',()=>openStudio(r.id),'studio-link'),button('History',async()=>{
      if(history.childElementCount){history.replaceChildren();return}
      const runs=await api(base+'/'+r.id+'/runs')
      for(const run of runs.reverse())history.append(infoRow(stamp(run.created),[run.status,run.stt_model,run.llm_model,run.error].filter(Boolean).join(' · ')))
      if(!runs.length)history.append(empty('No previous runs.'))
    }))
    card.append(tools,history)
    if(['ready','failed'].includes(r.status) && r.speakers!=='running') {
      const group=[]
      for(const [label,action] of [['Transcript','transcript'],['Speakers','diarize'],['Summary','summary'],['Everything','full']]) {
        if(!r.has_transcript && ['diarize','summary'].includes(action))continue
        group.push(button('Rerun '+label.toLowerCase(),async()=>{
          if(!confirm('Rerun '+label.toLowerCase()+' for '+r.name+'?')) return
          const path=action==='diarize'?'/diarize':'/retry?'+new URLSearchParams({
            mode:r.summary_mode,full:action==='full',transcript_only:action==='transcript'})
          const result=await api(base+'/'+r.id+path,'')
          if(result.error) throw Error(result.error)
          if (!$('jobs').hidden) await dashboard(++generation,true)
        }))
      }
      tools.append(menu('More',[...group,removalControls(r.id,r.name,r.has_transcript)]))
    }
    queue.append(card)
  }
}
$('models').onsubmit=async e=>{
  e.preventDefault()
  try {
    await api('/api/processing/models?'+new URLSearchParams({stt:$('stt').value,llm:$('llm').value}),'')
    $('message').textContent='Saved for new recordings and reruns.'
  } catch(e) { error(e) }
}

initWorkspace()
