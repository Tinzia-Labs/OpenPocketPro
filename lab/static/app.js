const $ = id => document.getElementById(id)
const base = '/api/recordings'
const audio = document.querySelector('audio')
let key = '', offset = 0, generation = 0, peopleOpen = false, speakerGroups = new Map(), pendingAudioSeek = null
let transcriptSegmentNodes = []
const error = e => { $('message').textContent = e.message }
function view(page) {
  for (const name of ['setup','login','library','detail','settings','people']) $(name).hidden = name !== page
  if (page !== 'settings') { $('new-key').hidden = true; $('new-key').textContent = '' }
  $('lock').hidden = !['library','detail','settings','people'].includes(page)
  $('settings-link').hidden = !['library','detail','people'].includes(page)
  $('people-link').hidden = !['library','detail','settings','people'].includes(page)
  if (page !== 'detail' && audio.hasAttribute('src')) {
    audio.removeAttribute('src')
    audio.load()
  }
  if (page === 'login') {
    generation++
    key = ''
    $('search').value = ''
    for (const field of ['list','words','notes','speakers','people-list','name','status']) $(field).replaceChildren()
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
  if (!res.ok) throw Error((await res.json().catch(()=>({}))).detail || 'Request failed')
  return res.json()
}
function recorded(r) {
  return r.captured ? r.captured.replace('T',' ') + ' (device clock)' :
    'Imported ' + new Date(r.created*1000).toLocaleString()
}
function recordingStatus(r) {
  return r.status + (r.error ? ' · ' + r.error : '')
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
  if (data.conversation_title) {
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
      const extras = [item[main], item.owner && 'Owner: ' + item.owner,
        item.due && 'Due: ' + item.due, item.context, item.kind === 'suggestion' && 'Suggested']
        .filter(Boolean)
      li.append(document.createTextNode(extras.join(' · ')))
      for (const ref of (item.segment_ids || [])) {
        const number = Number(String(ref).match(/\d+/)?.[0])
        const segment = transcriptSegmentNodes[number - 1]
        if (!segment) continue
        const link = document.createElement('button')
        link.className = 'evidence-link'
        link.textContent = 'S' + number
        link.setAttribute('aria-label', 'Play supporting transcript segment ' + number)
        link.onclick = () => { audio.currentTime = segment.start; audio.play() }
        li.append(' ', link)
      }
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
      const name = prompt('Enter or choose an existing person name:')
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
  if (key) {
    const r = await api(base + '/' + key)
    if (seq !== generation) return
    $('name').textContent = r.name
    $('status').textContent = recorded(r) + ' · ' + recordingStatus(r)
    $('summary-mode').value = r.summary_mode || 'automatic'
    $('words').replaceChildren()
    transcriptSegmentNodes = []
    renderSpeakers(r)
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
        line.append(jump, text)
        const labels = document.createElement('small')
        labels.className = 'speaker-labels'
        for (const speakerId of segment.speaker_ids || []) {
          const group = speakerGroups.get(speakerId)
          const label = group?.person?.name || `Speaker ${Number(speakerId.match(/(\d+)$/)?.[1] || 0) + 1}`
          labels.append(document.createTextNode(label), document.createTextNode(' · '))
        }
        if (labels.childNodes.length) { labels.lastChild.remove(); line.append(labels) }
        if (r.diarization && r.diarization.status === 'ready') {
          const speaker = document.createElement('small')
          speaker.className = 'speaker-label'
          const number = segment.speaker_id && Number(segment.speaker_id.match(/(\d+)$/)?.[1])
          speaker.textContent = number === undefined || number === null ? 'Speaker unidentified · automatic labels' :
            `Speaker ${number + 1} · automatic, unverified`
          line.append(speaker)
        }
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
        `${m.speakers ?? '?'} anonymous clusters · ${(m.processing_seconds || 0).toFixed(2)}s on ${m.gpu_name || 'local device'}. ` +
        'Labels are unverified; short segments can remain unidentified.'
    } else $('diarization-status').textContent = `Speaker analysis ${d.status}` + (d.error ? ` · ${d.error}` : '')
    const url = base + '/' + key + '/audio'
    if (audio.getAttribute('src') !== url) audio.src = url
    view('detail')
    return
  }
  const rows = await api(base + '?' + new URLSearchParams({q:$('search').value, offset}))
  if (seq !== generation) return
  view('library')
  $('list').replaceChildren()
  let currentDay = ''
  for (const r of rows) {
    const day = r.captured ? r.captured.slice(0,10) : new Date(r.created*1000).toLocaleDateString()
    if (day !== currentDay) {
      currentDay = day
      const heading = document.createElement('h2')
      heading.className = 'day-heading'
      heading.textContent = r.captured ? new Date(day + 'T00:00:00').toLocaleDateString() : day
      $('list').append(heading)
    }
    const button = document.createElement('button')
    const info = document.createElement('span')
    const tag = document.createElement('b')
    tag.textContent = recordingStatus(r)
    info.append(recorded(r), '  ·  ', tag)
    button.append(r.name, info)
    button.onclick = () => { location.hash = r.id }
    $('list').append(button)
  }
  if (!rows.length) $('list').textContent = offset || $('search').value ?
    'No more results.' : 'Import a recording or sync your Pocket to get started.'
  $('prev').hidden = !offset
  $('next').hidden = rows.length < 50
}
audio.addEventListener('timeupdate', () => {
  const current = transcriptSegmentNodes.find(s => audio.currentTime >= s.start && audio.currentTime < s.end)
  for (const s of transcriptSegmentNodes) s.node.classList.toggle('playing', s === current)
})
audio.addEventListener('loadedmetadata', () => {
  if (pendingAudioSeek && pendingAudioSeek.id === key) {
    audio.currentTime = pendingAudioSeek.start
    pendingAudioSeek = null
  }
})
function route() {
  peopleOpen = false
  key = /^#[a-f0-9]{64}$/.test(location.hash) ? location.hash.slice(1) : ''
  $('message').textContent = ''
  refresh().catch(error)
}
window.onhashchange = route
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
$('settings-link').onclick = () => openSettings().catch(error)
$('people-link').onclick = () => openPeople().catch(error)
async function openPeople() {
  peopleOpen = true
  const people = await api('/api/people')
  $('people-list').replaceChildren()
  if (!people.length) $('people-list').textContent = 'No identified people yet. Assign a name to a speaker in a recording.'
  for (const person of people) {
    const card = document.createElement('section')
    card.className = 'person-card'
    const heading = document.createElement('h2')
    heading.textContent = `${person.name} · ${person.sample_count} voice samples`
    card.append(heading)
    const controls = document.createElement('div')
    controls.className = 'row'
    const rename = document.createElement('button')
    rename.textContent = 'Rename'
    rename.onclick = async () => {
      const name = prompt('Rename person:', person.name)
      if (name?.trim()) { await api(`/api/people/${person.id}/rename`, {name:name.trim()}); await openPeople() }
    }
    const merge = document.createElement('button')
    merge.textContent = 'Merge into…'
    merge.onclick = async () => {
      const target = prompt('Enter the existing person name to merge into:')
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
          peopleOpen = false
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
}
$('people-back').onclick = () => { peopleOpen = false; view(key ? 'detail' : 'library'); refresh().catch(error) }
$('person-form').onsubmit = async e => {
  e.preventDefault()
  try { await api('/api/people', {name:$('person-name').value.trim()}); $('person-name').value = ''; await openPeople() }
  catch(e) { error(e) }
}
$('settings-back').onclick = () => { location.hash = ''; view('library'); refresh().catch(error) }
async function openSettings() {
  const data = await api('/api/account')
  $('account-name').textContent = 'Signed in as ' + data.username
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
  if (!document.hidden && $('login').hidden && !peopleOpen) refresh().catch(error)
}, 6000)
if ('serviceWorker' in navigator) navigator.serviceWorker.register('/sw.js').catch(error)
fetch('/api/setup/status').then(r=>r.json()).then(s=>{
  if (s.required) view('setup')
  else { view('login'); route() }
}).catch(error)
