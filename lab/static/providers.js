// All credentials live on the owner's server. Store no transcript or token in web storage.
const providerTasks={summary:'Conversation summary',briefing:'Daily briefing',tasks:'Task extraction',
  memory:'Memory extraction',assistant:'Assistant question'}
const providerAPI='/api/providers'
function usageLink(){
  const link=el('a','Manage usage')
  link.href='https://chatgpt.com/settings/usage'
  link.target='_blank'
  link.rel='noopener noreferrer'
  return link
}
function providerSelect(label,choices,current,change){
  const row=el('label',label+' ')
  const select=el('select')
  for(const [value,name,disabled] of choices){
    const option=new Option(name,value)
    option.disabled=Boolean(disabled)
    select.add(option)
  }
  if(current)select.value=current
  if(change)select.onchange=()=>change(select.value)
  row.append(select)
  return row
}
async function providersPage(seq){
  const root=$('preferences')
  const status=await api(providerAPI)
  if(seq!==generation)return
  view('preferences')
  contextPanel('Privacy',el('p','Automatic processing stays local. Review the exact text before each ChatGPT request. No audio is sent.'))
  function draw(s){
    if(seq!==generation)return
    root.replaceChildren(more('‹ Settings','settings'),el('h1','AI Providers'))
    const notice=el('p',s.notice||'')
    notice.setAttribute('role','status')
    const controls=el('fieldset',null,'stack')
    const run=async(path,payload={})=>{
      controls.disabled=true
      notice.textContent='Checking…'
      try{
        const result=await api(providerAPI+path,payload)
        if(seq!==generation)return
        if(path==='/pair'){
          const pairing=el('section',null,'panel')
          pairing.append(el('p','Run the Mac helper in the project folder. Enter this code privately within 15 minutes.'),
            el('code','.venv-chatgpt/bin/python -m lab.connect_chatgpt --open --server '+location.origin),
            el('p',result.code),button('Check connection',()=>providersPage(seq)))
          notice.replaceChildren(pairing)
        }else draw(result)
      }catch(e){
        if(seq!==generation)return
        try{draw(await api(providerAPI))}catch{}
        if(seq===generation)error(e)
      }finally{controls.disabled=false}
    }
    const local=el('section',null,'panel')
    local.append(heading('Ollama · default'),el('p',s.local),button('Check local availability',()=>run('/local')),more('Local models','models'))
    const chat=el('section',null,'panel')
    chat.append(heading('ChatGPT'))
    if(!s.connected){
      chat.append(el('p','Connect your own account using the Mac helper. No audio or transcript is shared during sign-in.'),
        button('Continue with ChatGPT',()=>run('/pair'),'primary'))
    }else{
      chat.append(el('p',s.email||'Account connected'),usageLink(),
        button('Refresh available models',()=>run('/available')))
      if(s.limited)chat.append(el('p','Usage limit reached. Review usage before retesting.'))
      if(s.models.length){
        const model=providerSelect('Model',s.models.map(m=>[m.slug,m.name]),s.model)
        const confirmCredits=el('label',' I confirmed credits are off')
        const toggle=el('input')
        toggle.type='checkbox'
        confirmCredits.prepend(toggle)
        const test=button('Test with synthetic text and select',()=>run('/check',{
          model:model.querySelector('select').value,credits_off:toggle.checked}))
        test.disabled=true
        toggle.onchange=()=>{test.disabled=!toggle.checked}
        chat.append(el('p','Using ChatGPT plan. Disable credits and set the app limit below 100% in Manage usage.'),model,confirmCredits,test)
      }
      if(s.model)chat.append(el('p','Tested model · '+s.model))
      chat.append(button('Disconnect ChatGPT',async()=>{
        if(confirm('Disconnect ChatGPT and return all manual analyses to Ollama?'))await run('/disconnect')
      }))
    }
    const routes=el('section',null,'panel stack')
    routes.append(heading('Manual analyses'),el('p','Choose a provider for each review. Automatic processing remains local.'))
    for(const [task,label] of Object.entries(providerTasks)){
      routes.append(providerSelect(label,[['ollama','Ollama'],['chatgpt','ChatGPT',!s.ready]],s.routes[task],
        provider=>run('/route',{task,provider})))
    }
    controls.append(local,chat,routes)
    root.append(notice,controls)
    if(s.result)root.append(el('pre',s.result,'analysis-result'))
  }
  draw(status)
}

function reviewAnalysis(source,briefing=false){
  const dialog=el('dialog',null,'analysis-review')
  const header=el('div',null,'row')
  header.append(heading(briefing?'Daily briefing':'Analyze conversation'),button('Close',()=>dialog.close()))
  const output=el('section',null,'stack')
  const query=el('textarea')
  query.placeholder='Question about this conversation'
  query.hidden=true
  let task=briefing?'briefing':'summary'
  let revision=0
  const reset=()=>{revision++;output.replaceChildren();query.hidden=task!=='assistant'}
  dialog.append(header)
  if(!briefing)dialog.append(providerSelect('Analysis',Object.entries(providerTasks).filter(([k])=>k!=='briefing'),
    task,value=>{task=value;reset()}))
  query.oninput=reset
  const preview=button(briefing?'Preview daily summaries':'Preview selected transcript',async()=>{
    reset()
    const attempt=revision
    const selection={task,source,question:task==='assistant'?query.value:''}
    preview.disabled=true
    try{
      const p=await api(providerAPI+'/preview',selection)
      if(revision!==attempt)return
      const external=p.provider==='chatgpt'
      const send=button(external?'Send this text to ChatGPT once':'Run locally',async()=>{
        if(attempt!==revision)return
        revision++
        const sent=revision
        output.replaceChildren(el('p','Working…'))
        preview.disabled=true
        try{
          const a=await api(providerAPI+'/run',{...selection,ticket:p.ticket,send_to_chatgpt:external})
          if(sent===revision)output.replaceChildren(el('p','Preview only · '+a.seconds+' s · library unchanged'),el('pre',a.result,'analysis-result'))
        }catch(e){if(sent===revision)output.replaceChildren(el('p',e.message),usageLink())}
        finally{preview.disabled=false}
      },'primary')
      output.append(el('p',(external?'Using ChatGPT plan':'Local Ollama')+' · '+p.model))
      if(external)output.append(usageLink())
      output.append(el('pre',p.text,'analysis-result'),send)
    }catch(e){if(revision===attempt)output.replaceChildren(el('p',e.message))}
    finally{preview.disabled=false}
  })
  dialog.append(query,preview,output)
  const dismiss=()=>dialog.close()
  window.addEventListener('hashchange',dismiss)
  dialog.onclose=()=>{reset();window.removeEventListener('hashchange',dismiss);dialog.remove()}
  document.body.append(dialog)
  dialog.showModal()
}
