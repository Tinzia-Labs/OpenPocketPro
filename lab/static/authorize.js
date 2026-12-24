// Runs only on /oauth/authorize. The server checks every value again.
const $ = id => document.getElementById(id)
const asked = Object.fromEntries(new URLSearchParams(location.search))
const fields = ['client_id','redirect_uri','response_type','code_challenge','code_challenge_method','resource','state']
const show = id => { for (const name of ['login','consent']) $(name).hidden = name !== id }

async function post(url, body) {
  const res = await fetch(url, {method:'POST', body:JSON.stringify(body),
    headers:{'Content-Type':'application/json','X-Pocket':'1'}})
  const data = await res.json().catch(() => ({}))
  if (!res.ok) throw Object.assign(Error(typeof data.detail === 'string' ? data.detail : 'Request failed. Start again from ChatGPT.'), {status:res.status})
  return data
}
async function ask(decision) {
  $('message').textContent = ''
  try {
    const body = Object.fromEntries(fields.map(name => [name, asked[name] || '']))
    const result = await post('/api/oauth/authorize', {...body, decision})
    if (result.redirect) location.assign(result.redirect)
    else show('consent')
  } catch(e) {
    show(e.status === 401 ? 'login' : '')
    if (e.status !== 401) $('message').textContent = e.message
  }
}
$('login').onsubmit = async e => {
  e.preventDefault()
  try {
    await post('/api/session', {username:$('username').value, password:$('password').value})
    $('password').value = ''
    await ask(null)
  } catch(e) { $('message').textContent = e.status === 401 ? 'Check your username and password.' : e.message }
}
$('allow').onclick = () => { $('allow').disabled = true; ask('allow').finally(() => { $('allow').disabled = false }) }
$('deny').onclick = () => ask('deny')
ask(null)
