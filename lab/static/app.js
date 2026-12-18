const $ = id => document.getElementById(id)
const base = '/api/recordings'
const audio = document.querySelector('audio')
let key = '', offset = 0, generation = 0
const error = e => { $('message').textContent = e.message }
function view(page) {
  for (const name of ['login','library','detail']) $(name).hidden = name !== page
  $('lock').hidden = page === 'login'
  if (page !== 'detail' && audio.hasAttribute('src')) {
    audio.removeAttribute('src')
    audio.load()
  }
  if (page === 'login') {
    generation++
    key = ''
    $('search').value = ''
    for (const field of ['list','words','notes','name','status']) $(field).replaceChildren()
  }
}
async function api(url, body, headers = {}) {
  const res = await fetch(url, {method: body === undefined ? 'GET' : 'POST',
    body, headers: {'X-Pocket':'1', ...headers}})
  if (res.status === 401) {
    view('login')
    throw Error(url === '/api/session' ? 'Check the owner key.' : '')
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
async function refresh() {
  const seq = ++generation
  if (key) {
    const r = await api(base + '/' + key)
    if (seq !== generation) return
    $('name').textContent = r.name
    $('status').textContent = recorded(r) + ' · ' + recordingStatus(r)
    $('notes').textContent = r.summary || 'No summary yet.'
    $('words').textContent = r.transcript || 'No transcript yet.'
    $('actions').hidden = !['ready','failed'].includes(r.status)
    $('summary').hidden = !r.transcript
    const url = base + '/' + key + '/audio'
    if (audio.getAttribute('src') !== url) audio.src = url
    view('detail')
    return
  }
  const rows = await api(base + '?' + new URLSearchParams({q:$('search').value, offset}))
  if (seq !== generation) return
  view('library')
  $('list').replaceChildren()
  for (const r of rows) {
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
function route() {
  key = /^#[a-f0-9]{64}$/.test(location.hash) ? location.hash.slice(1) : ''
  $('message').textContent = ''
  refresh().catch(error)
}
window.onhashchange = route
$('login').onsubmit = async e => {
  e.preventDefault()
  const token = $('key').value.trim()
  $('key').value = ''
  try {
    await api('/api/session', '', {Authorization:'Bearer ' + token})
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
  api(base + '/' + key + '/retry?full=' + full, '').then(route).catch(error)
}
$('summary').onclick = () => retry(false)
$('full').onclick = () => retry(true)
setInterval(() => {
  if (!document.hidden && $('login').hidden) refresh().catch(error)
}, 6000)
if ('serviceWorker' in navigator) navigator.serviceWorker.register('/sw.js').catch(error)
route()
