// OpenPocketPro web shell. Only appearance is stored on this client.
const paths = {
  today:'M3 10 12 3l9 7v10H3ZM9 20v-6h6v6',
  home:'M3 5c4-2 6-1 9 1 3-2 5-3 9-1v15c-4-2-6-1-9 1-3-2-5-3-9-1ZM12 6v15',
  tasks:'M19 11v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2h9M8 11l4 4L22 4',
  memory:'M9 3 4 6v5l-2 3 3 5h4l3 2 3-2h4l3-5-2-3V6l-5-3-3 2ZM12 5v16M4 11l4 1 1 3m11-4-4 1-1 3',
  settings:'M10 2h4l1 3 3 1 3 1 1 4-2 2v2l1 3-3 3-4-1-2 2-4-1-1-3-4-1-1-4 2-2V8l2-3h3ZM16 12a4 4 0 1 1-8 0 4 4 0 1 1 8 0',
  search:'M18 10a8 8 0 1 1-16 0 8 8 0 1 1 16 0Zm-2 6 6 6',
  wave:'M3 10v4m4-8v12m5-15v18m5-14v10m4-7v4',
  bookmark:'M6 3h12v18l-6-4-6 4Z',
  star:'M12 2c0 6-3 10-10 10 7 0 10 4 10 10 0-6 3-10 10-10-7 0-10-4-10-10Z',
  people:'M15 7a4 4 0 1 1-8 0 4 4 0 1 1 8 0M3 21v-2c0-7 16-7 16 0v2M18 4q5 3 0 7m2 4q3 1 2 6',
  device:'M8 2h8q3 0 3 3v14q0 3-3 3H8q-3 0-3-3V5q0-3 3-3ZM10 18h4',
  sync:'M4 10a8 8 0 0 1 14-4l2 3m0-5v5h-5m5 5a8 8 0 0 1-14 4l-2-3m0 5v-5h5',
  logout:'M10 4H4v16h6m-1-8h13m-5-5 5 5-5 5',
  next:'m9 5 7 7-7 7', circle:'M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0',
  link:'M9 15l6-6M10 6l2-2a4 4 0 0 1 6 6l-2 2m-2 6-2 2a4 4 0 0 1-6-6l2-2',
  pulse:'M3 12h4l3-8 4 16 3-8h4', contrast:'M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M12 3v18',
  chip:'M7 7h10v10H7ZM10 3v4m4-4v4m-4 10v4m4-4v4M3 10h4m-4 4h4m10-4h4m-4 4h4',
  lock:'M6 11h12v10H6ZM8 11V8a4 4 0 0 1 8 0v3', dots:'M5 12h.01M12 12h.01M19 12h.01',
  edit:'M4 20l1-5L16 4l4 4L9 19Z', trash:'M4 7h16M9 7V4h6v3M6 7l1 14h10l1-14', flag:'M5 21V4h13l-3 4 3 4H5',
  check:'M4 12l5 5L20 6', clock:'M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M12 7v6l4 2'
}
function icon(name) {
  const svg=document.createElementNS('http://www.w3.org/2000/svg','svg')
  svg.setAttribute('viewBox','0 0 24 24')
  svg.setAttribute('aria-hidden','true')
  const path=document.createElementNS(svg.namespaceURI,'path')
  path.setAttribute('d',paths[name])
  svg.append(path)
  return svg
}
const go=hash=>{ if (location.hash==='#'+hash) route(); else location.hash=hash }
const more=(text,hash,cls='plain')=>button(text,()=>go(hash),cls)
function heading(title,action) {
  const row=el('div',null,'row heading')
  row.append(el('h2',title))
  if(action) row.append(action)
  return row
}
function tile(title,detail,symbol,handler) {
  const node=button('',handler,'tile')
  const body=el('span')
  body.append(el('strong',title))
  if (detail) body.append(el('span',detail,'meta'))
  node.append(icon(symbol),body,icon('next'))
  return node
}
// Actions that are useful but not the main one. A native disclosure, closed by an outside click or Escape.
function menu(label,items) {
  const box=el('details',null,'menu'),face=el('summary'),list=el('div')
  face.append(icon('dots'),el('span',label))
  list.append(...items.filter(Boolean))
  box.append(face,list)
  return box
}
function iconButton(symbol,label,handler,cls) {
  const node=button('',handler,cls)
  node.append(icon(symbol),el('span',label))
  return node
}
// One-field replacement for prompt(). Resolves to null when cancelled.
function ask(title,value='',choices=[]) {
  const form=$('entry-form'),box=$('editor'),input=el('input'),save=el('button','Save','primary'),names=el('datalist')
  const close=button('×',()=>box.close(),'close')
  close.type='button'
  close.setAttribute('aria-label','Cancel')
  form.replaceChildren(heading(title,close),input,names,save)
  input.value=value
  input.maxLength=120
  input.setAttribute('aria-label',title)
  names.id='ask-choices'
  names.append(...choices.map(name=>new Option(name,name)))
  if(choices.length)input.setAttribute('list',names.id)
  return new Promise(done=>{
    let answer=null
    form.onsubmit=event=>{event.preventDefault();answer=input.value;box.close()}
    box.addEventListener('close',()=>done(answer),{once:true})
    box.showModal()
    input.select()
  })
}
const empty=text=>el('p',text,'empty')
const stamp=n=>n?new Date(n*1000).toLocaleString():'Not reported'
const connected=g=>g?.updated && Date.now()/1000-g.updated<=120
let focusPerson='', journalMode='Conversations', taskFilter='Open', memoryFilter='Review', scope='All', deviceData
let deferredSearch, findSeq=0, timer, loadingTimer, profileLoaded=false
function applyTheme(mode) {
  document.documentElement.dataset.theme=mode
  try {localStorage.setItem('opp-theme',mode)} catch {}
}
try {applyTheme(localStorage.getItem('opp-theme')||'system')} catch {}
function showStatus(data) {
  deviceData=data
  const g=data.gateways[0]
  const status=!g?.updated?'Connect Pocket':!connected(g)?'Offline':g.status==='error'?'Check sync':g.pending?g.pending+' pending':'Online'
  const indicator=$('indicator')
  indicator.replaceChildren(icon('device'),el('span',status+(g?.battery!=null?' · '+g.battery+'%':'')))
  indicator.classList.toggle('online',!!connected(g) && g.status!=='error')
}
function contextPanel(title,...nodes) {
  const box=$('context')
  box.replaceChildren(heading(title),...nodes)
  box.hidden=false
}
function workspaceView(page) {
  const locked=['setup','login'].includes(page)
  document.body.dataset.page=page
  $('top').hidden=locked
  $('context').hidden=true
  $('context').replaceChildren()
  const section=({detail:'home',library:'home',people:'memory',preferences:'settings',
    'devices-page':'settings',studio:'settings',jobs:'settings'})[page]||page
  for(const btn of $('tabs').children) {
    const on=btn.id===section+'-link'
    btn.classList.toggle('active',on)
    if (on) btn.setAttribute('aria-current','page')
    else btn.removeAttribute('aria-current')
  }
  if (locked) {
    profileLoaded=false
    deviceData=null
    findSeq++
    for(const id of ['finder','editor']) $(id).close()
    for(const id of ['today','memory','tasks','preferences','devices-page','matches','entry-form','indicator']) $(id).replaceChildren()
    $('query').value=''
    $('participant').length=1
  } else if(!profileLoaded) {
    profileLoaded=true
    api('/api/preferences').then(p=>applyTheme(p.appearance)).catch(error)
    api('/api/processing').then(showStatus).catch(error)
  }
}
let libraryZone
const noon=iso=>new Date(iso.slice(0,10)+'T12:00:00')
/** "Today", "Yesterday", "Tomorrow", then a plain date. Library days follow the library's own timezone. */
function dayName(iso,long=false) {
  const today=dayStamp(libraryZone).day
  const near={0:'Today',1:'Yesterday','-1':'Tomorrow'}[Math.round((noon(today)-noon(iso))/864e5)]
  return near||noon(iso).toLocaleDateString([],{weekday:long?'long':undefined,month:long?'long':'short',day:'numeric',
    year:iso.slice(0,4)===today.slice(0,4)?undefined:'numeric'})
}
function conversationCard(item,day=false) {
  const node=button('',()=>openChapter(item.id),'story')
  const body=el('span')
  const duration=item.duration>0 ? audioClock(item.duration) : null
  body.append(el('strong',item.title),el('span',[day && dayName(item.start),clock(item.start),duration,
    item.people.join(', '),item.status!=='ready' && 'Summary '+item.status].filter(Boolean).join('  ·  '),'meta'))
  if(item.summary)body.append(el('span',item.summary,'preview'))
  node.append(icon('wave'),body,icon(item.marked?'bookmark':'next'))
  return node
}
function dayStamp(zone) {
  const now=new Date()
  const parts=Object.fromEntries(new Intl.DateTimeFormat('en-CA',{timeZone:zone,year:'numeric',month:'2-digit',day:'2-digit',hourCycle:'h23',hour:'2-digit'}).formatToParts(now).map(p=>[p.type,p.value]))
  return {day:[parts.year,parts.month,parts.day].join('-'),hour:Number(parts.hour),
    date:now.toLocaleDateString([],{weekday:'long',month:'long',day:'numeric',timeZone:zone})}
}
function reviewTiles(d) {
  const count=d.items.filter(x=>x.kind==='memory' && x.state==='suggested').length
  const tiles=[]
  if(count)tiles.push(tile('Memory review',count+' to review','memory',()=>{memoryFilter='Review';go('memory')}))
  if(d.reviews.length)tiles.push(tile('Speaker matches',d.reviews.length+' awaiting confirmation','people',()=>{memoryFilter='Speakers';go('memory')}))
  return tiles
}
async function today(seq) {
  const [journal,d,people,device]=await Promise.all([api('/api/timeline'),api('/api/organizer'),api('/api/people'),api('/api/processing')])
  if(seq!==generation)return
  view('today')
  showStatus(device)
  libraryZone=journal.timezone
  const {day,hour,date}=dayStamp(journal.timezone)
  const current=journal.days.find(x=>x.date===day)
  const recent=journal.days.flatMap(x=>[...x.items].reverse()).slice(0,5)
  const root=$('today')
  root.replaceChildren(el('div',date,'eyebrow'),el('h1','Good '+(hour>4 && hour<12?'morning':hour>11 && hour<18?'afternoon':'evening')))
  const hero=el('section',null,'brief')
  const label=el('div','Daily briefing','kicker')
  label.prepend(icon('star'))
  hero.append(label,el('p',current?.overview||current?.digest?.at(-1)?.text||
    (current?'Your briefing will appear as today’s conversations finish processing.':'Your day is open. New conversations will appear here as they sync.')))
  const detail=current?.items.length||0
  const action=button(detail?'Read today’s journal  →':'Browse journal  →',()=>{
    journalMode=detail?'Daily memories':'Conversations';$('search').value=''; $('journal-date').value=detail?day:''; offset=0; go('journal')
  })
  const actions=el('div',null,'actions')
  actions.append(action)
  if(current?.digest?.length)actions.append(iconButton('star','Review with AI',()=>reviewAnalysis(day,true),'ghost'))
  hero.append(actions)
  root.append(hero)
  const tasks=d.items.filter(i=>i.kind==='task')
  const open=tasks.filter(i=>['accepted','waiting'].includes(i.state))
  const suggestions=tasks.filter(i=>i.state==='suggested')
  const focus=el('div',null,'stack')
  for(const item of open.slice(0,4))focus.append(entryRow(item,people))
  if(!open.length)focus.append(tile('Set a priority','Add a task for today','tasks',()=>editEntry(null,'task',people)))
  const follow=el('div',null,'stack')
  for(const item of suggestions.slice(0,3))follow.append(entryRow(item,people))
  if(!suggestions.length)follow.append(empty('No new task suggestions.'))
  root.append(heading('Recent conversations',more('Journal →','journal')))
  const stories=el('div',null,'stack')
  stories.append(...recent.map(r=>conversationCard(r,true)))
  if(!recent.length)stories.append(empty('Your synced conversations will appear here.'))
  root.append(stories)
  const waiting=reviewTiles(d)
  contextPanel('Priorities',focus,heading('Suggested tasks',suggestions.length>3 && button('See all '+suggestions.length,()=>{taskFilter='Suggested';go('tasks')},'plain')),
    follow,...waiting.length?[heading('For review'),...waiting]:[])
}
function pills(root,labels,value,select,counts={}) {
  root.replaceChildren(...labels.map(name=>{
    const b=button(name,()=>select(name),name===value?'selected':'')
    b.setAttribute('aria-pressed',String(name===value))
    if(counts[name])b.append(el('span',counts[name],'count'))
    return b
  }))
}
function formatSource(source) {
  const row=el('div',null,'row')
  if(source.active)row.append(button('Source conversation',()=>{$('editor').close();openChapter(source.conversation)},'plain'))
  row.append(button('Listen · '+audioClock(source.start),()=>{$('editor').close();openAudio(source.recording,source.start)},'plain'))
  if(source.stated_due)row.append(el('span','Reported due · '+source.stated_due,'meta'))
  return row
}
function openAudio(id,start) {
  pendingAudioSeek={id,start,play:true}
  go(id)
}
function entryRow(item,people) {
  const row=el('div',null,'entry')
  const task=item.kind==='task'
  const late=item.due && item.state!=='completed' && item.due<dayStamp(libraryZone).day
  const info=[item.due && (late?'Overdue · ':'')+dayName(item.due),item.owner,
    item.category!=='personal' && item.category,people.find(p=>p.id===item.person)?.name].filter(Boolean)
  const link=button('',()=>editEntry(item,item.kind,people),'entry-body')
  link.append(el('strong',item.text))
  const meta=el('span',info.join(' · '),'meta'+(late?' late':''))
  if(item.priority==='high'){
    const flag=el('span','High','flag')
    flag.prepend(icon('flag'))
    meta.prepend(flag)
  }
  if(meta.textContent)link.append(meta)
  if(task && ['accepted','completed','waiting'].includes(item.state)) {
    const done=item.state==='completed'
    const check=button('',()=>changeEntry(item,done?'accepted':'completed'),'plain')
    check.append(icon(done?'check':'circle'))
    check.setAttribute('aria-label',done?'Reopen':'Complete')
    row.append(check)
  }
  row.append(link)
  if(item.state==='suggested') {
    for(const [label,state] of [['Accept','accepted'],['Dismiss','dismissed']]){
      const b=button(label,()=>changeEntry(item,state),'compact '+state)
      row.append(b)
    }
  }
  return row
}
async function changeEntry(item,state) {
  await api('/api/entries',{...item,state})
  $('editor').close()
  await route()
}
function editEntry(item,kind,people) {
  const task=kind==='task', form=$('entry-form')
  form.replaceChildren(heading((item?'Edit ':'New ')+kind,button('×',()=>$('editor').close(),'close')))
  form.querySelector('button').type='button'
  function field(label,name,options,type='text') {
    const wrap=el('label',label)
    const input=el(options?'select':name==='text'?'textarea':'input')
    input.name=name
    if(options)for(const opt of options)input.add(new Option(...(Array.isArray(opt)?opt:[opt,opt])))
    else if(name!=='text')input.type=type
    if(item?.[name]!=null)input.value=item[name]
    wrap.append(input);form.append(wrap)
    return input
  }
  const text=field(task?'Task':'Memory','text')
  text.required=true;text.maxLength=1500
  field('Status','state',task?['accepted','waiting','completed','suggested','dismissed']:['accepted','suggested','dismissed'])
  if(task){
    field('Priority','priority',['normal','high','low'])
    field('Due date','due',null,'date')
    field('Owner or waiting on','owner').maxLength=100
  }
  field('Category','category',task?['personal','work']:['personal','work','interests','dates','people'])
  field('Person','person',[['No link',''],...people.map(p=>[p.name,p.id])])
  if(item?.sources?.length) {
    form.append(el('h3','Evidence'))
    for(const source of item.sources)form.append(formatSource(source))
  }
  form.querySelectorAll('button').forEach(b=>b.type='button')
  const save=el('button','Save '+kind,'primary')
  const problem=el('p','','issue')
  form.append(problem,save)
  form.onsubmit=async event=>{
    event.preventDefault()
    const body=Object.fromEntries(new FormData(form))
    save.disabled=true
    try {
      await changeEntry({...body,id:item?.id,updated:item?.updated,kind,due:body.due||null,person:body.person||null},body.state)
    } catch(e){problem.textContent=e.message}
    finally{save.disabled=false}
  }
  $('editor').showModal()
}
async function organizerPage(seq,kind) {
  const [data,people]=await Promise.all([api('/api/organizer'),api('/api/people')])
  if(seq!==generation)return
  const task=kind==='task',page=task?'tasks':'memory'
  view(page)
  const root=$(page)
  const header=el('div',null,'row')
  header.append(el('h1',task?'Tasks':'Memory'),button('+ New '+kind,()=>editEntry(null,kind,people),'primary'))
  const tabs=el('div',null,'pills')
  const filter=task?taskFilter:memoryFilter
  const all=data.items.filter(i=>i.kind===kind)
  const inArea=i=>!task||scope==='All'||scope.toLowerCase()===i.category
  const total=state=>all.filter(i=>i.state===state && inArea(i)).length
  pills(tabs,task?['Open','Suggested','Waiting','Completed','Dismissed']:['Review','Saved','Personal','Work','Interests','Dates','Speakers','Dismissed'],
    filter,value=>{if(task)taskFilter=value;else memoryFilter=value;route()},
    task?{Open:total('accepted'),Suggested:total('suggested'),Waiting:total('waiting')}:{Review:total('suggested'),Speakers:data.reviews.length})
  root.replaceChildren(header)
  if(!task) root.append(tile('People & relationships',people.length+' people · Voice samples and history','people',()=>go('people')))
  root.append(tabs)
  if(task) {
    const areas=el('div',null,'pills minor')
    pills(areas,['All','Personal','Work'],scope,v=>{scope=v;route()})
    root.append(areas)
  }
  const list=el('div',null,'stack')
  if(filter==='Speakers'){
    for(const review of data.reviews)list.append(tile('Possible match · '+review.name,review.speaker+' · Listen before confirming','wave',()=>go(review.recording)))
    if(!data.reviews.length)list.append(empty('No pending voice matches.'))
  } else {
    const state=({Open:'accepted',Review:'suggested',Saved:'accepted'})[filter]||filter.toLowerCase()
    const rows=all.filter(i=>task ? i.state===state && inArea(i) :
      ['Personal','Work','Interests','Dates'].includes(filter)?i.state==='accepted' && i.category===state:i.state===state)
    for(const item of rows)list.append(entryRow(item,people))
    if(!rows.length)list.append(empty('No '+filter.toLowerCase()+' '+(task?'tasks':'memories')+' here.'))
  }
  root.append(list)
  const suggested=all.filter(i=>i.state==='suggested' && inArea(i))
  if(task && filter!=='Suggested' && suggested.length){
    const stack=el('div',null,'stack')
    stack.append(...suggested.slice(0,5).map(i=>entryRow(i,people)))
    contextPanel('Suggested tasks',stack,...suggested.length>5?[button('See all '+suggested.length,()=>{taskFilter='Suggested';route()},'plain')]:[])
  }
  const waiting=reviewTiles(data)
  if(!task && filter!=='Review' && waiting.length)contextPanel('For review',...waiting)
}

function infoRow(label,value) {
  const node=el('div',null,'info')
  node.append(el('span',label),el('strong',String(value??'Not reported')))
  return node
}
async function settingsPage(seq,hash) {
  const root=$('preferences')
  const processing=['devices','health','studio','connect','sync'].includes(hash)
  const data=processing?await api('/api/processing'):null
  const system=['privacy','health'].includes(hash)?await api('/api/system'):null
  if(seq!==generation)return
  view('preferences')
  if(data)showStatus(data)
  const groups={
    'Pocket & sync':[['devices','Pocket & gateways','device','Battery, storage and last sync'],['connect','Connection setup','link','Link a paired Mac step by step'],
      ['sync','Sync preferences','sync','Wi-Fi or Bluetooth transfers'],['health','Health & troubleshooting','pulse','Check the server, worker and failures']],
    'AI & processing':[['providers','AI Providers','star','Manual analysis with your own accounts'],['models','Local AI models','chip','Transcription and summary models'],
      ['jobs','Processing queue & history','clock','Jobs, retries and reprocessing'],['studio','Processing Studio','wave','Watch or replay a processing run']],
    'Account & app':[['appearance','Appearance','contrast','System, light or dark'],['account','Account & security','people','Password, upload keys and assistant access'],
      ['privacy','Privacy & retention','lock','What is stored and where']]}
  const sections=Object.values(groups).flat()
  if(hash==='settings'){
    root.replaceChildren(el('h1','Settings'))
    for(const [name,rows] of Object.entries(groups)){
      const group=el('div',null,'stack')
      for(const [path,label,symbol,detail] of rows)group.append(tile(label,detail,symbol,()=>go(path)))
      root.append(el('h2',name,'group'),group)
    }
    contextPanel('Your library',tile('Private processing','Automatic processing stays in your lab.','lock',()=>go('privacy')))
    return
  }
  root.replaceChildren(more('‹ Settings','settings'),el('h1',sections.find(r=>r[0]===hash)?.[1]||'Settings'))
  if(hash==='appearance'){
    const choices=el('div',null,'pills')
    const select=async mode=>{
      const saved=await api('/api/preferences?mode='+mode.toLowerCase(),'')
      applyTheme(saved.appearance)
      draw()
    }
    const draw=()=>pills(choices,['System','Light','Dark'],({light:'Light',dark:'Dark',system:'System'})[document.documentElement.dataset.theme||'system'],select)
    draw();root.append(choices)
  }
  if(hash==='privacy')root.append(infoRow('Automatic AI processing','Self-hosted'),infoRow('Original recordings',system.recordings+' retained · '+(system.audio_bytes/1048576).toFixed(1)+' MB'),
    infoRow('Automatic deletion','Off'),infoRow('Search index','Private SQLite'),
    el('p','Voice profiles and requested translations stay on the server. Dismissing a suggestion hides it from search. Its source recording and transcript remain available.'),
    more('Manage credentials','account'))
  if(hash==='connect'){
    const steps=[['Check pairing','Use the Mac already paired with Pocket Libre. Keep the original pairing and local downloads.'],
      ['Create an upload key','Create a dedicated gateway key under Account. Store it securely.'],['Install on the paired Mac','Run the installer in Terminal. Use the saved upload key or enter the new one.'],
      ['Check the connection',data.gateways.some(connected)?'Gateway online. Check the last verified upload under Devices.':'Waiting for a gateway heartbeat. Check Mac permissions and private network access.']]
    let step=0
    const panel=el('div',null,'panel')
    function renderStep(){
      panel.replaceChildren(el('div','Step '+(step+1)+' of 4','eyebrow'),heading(steps[step][0]),el('p',steps[step][1]))
      if(step===1)panel.append(more('Open account','account'))
      if(step===2)panel.append(el('code','curl -fsSL https://raw.githubusercontent.com/Tinzia-Labs/OpenPocketPro/main/scripts/install_macos_gateway.sh -o /tmp/pocket.sh && bash /tmp/pocket.sh'))
      const controls=el('div',null,'row')
      if(step)controls.append(button('Back',()=>{step--;renderStep()}))
      controls.append(button(step===3?'Devices':'Next',()=>{if(step===3)go('devices');else{step++;renderStep()}},'primary'))
      panel.append(controls)
    }
    renderStep();root.append(panel)
  }
  if(hash==='studio') {
    root.append(el('p','Watch a processing run or replay stored transcript cues with original audio.'))
    for(const r of data.recordings)root.append(tile(r.name,r.status,'wave',()=>openStudio(r.id)))
    if(!data.recordings.length)root.append(empty('Import a recording to begin.'))
  }
  if(hash==='devices'||hash==='sync'){
    if(!data.gateways.length)root.append(empty('No linked gateways.'))
    for(const g of data.gateways){
      const panel=el('section',null,'panel')
      panel.append(heading(g.name))
      if(hash==='devices'){
        for(const [name,value] of [['Gateway',!g.updated?'Waiting for setup':connected(g)?'Online':'Offline'],
          ['Last heartbeat',stamp(g.updated)],['Last sync',stamp(g.last_sync)],['Pocket last seen',stamp(g.device_seen)],
          ['Battery',g.battery!=null?g.battery+'%':null],['Storage',g.total_mb?g.used_mb+' / '+g.total_mb+' MB':null],
          ['Firmware',g.firmware],['Pending uploads',g.pending],['Transfer',g.transport],['Failures',g.failures],['Last error',g.last_error||'None reported']])
          panel.append(infoRow(name,value))
      }else{
        const controls=el('div',null,'pills')
        const value=g.preference||'auto'
        pills(controls,['Wi-Fi first','Bluetooth only'],value==='auto'?'Wi-Fi first':'Bluetooth only',async selection=>{
          await api('/api/devices/'+g.id+'/sync?mode='+(selection==='Wi-Fi first'?'auto':'bluetooth'),'')
          await route()
        })
        panel.append(controls,el('p',!g.applied?'Preference stored on the server. This gateway has not reported preference support.':g.applied===value?'Applied by gateway.':'Waiting for gateway acknowledgement.'))
      }
      root.append(panel)
    }
    root.append(more('Connection setup','connect'),more('Diagnostics','health'))
  }
  if(hash==='health'){
    const failures=data.recordings.filter(r=>r.status==='failed')
    root.append(infoRow('Private API','Connected'),infoRow('Background worker',system.worker),infoRow('Gateways online',data.gateways.filter(connected).length),
      infoRow('Failed recordings',failures.length),infoRow('Failed conversations',data.conversations.filter(c=>c.status==='failed').length),
      el('p','For sync issues, check Mac Bluetooth permissions and the private network. For failed jobs, review the stage and retry from Processing.'),
      more('Review failed jobs','jobs'),button('Check again',route))
  }
}
function markText(text) {
  const node=el('span',null,'snippet')
  for (const part of text.split('\u0001')){
    const [hit,rest]=part.split('\u0002')
    if(rest===undefined)node.append(document.createTextNode(hit))
    else node.append(el('mark',hit),document.createTextNode(rest))
  }
  return node
}
async function openResult(hit){
  $('finder').close()
  switch(hit.kind){
    case 'digest': journalMode='Daily memories'; $('journal-date').value=hit.day;$('search').value='';offset=0;go('journal');break
    case 'person': focusPerson=hit.target;go('people');break
    case 'task': case 'memory': {
      const [d,people]=await Promise.all([api('/api/organizer'),api('/api/people')])
      const item=d.items.find(i=>i.id===hit.target)
      if(item)editEntry(item,item.kind,people)
      break
    }
    case 'recording':go(hit.recording);break
    default:openChapter(hit.target)
  }
}
async function findAll(offset=0){
  const n=++findSeq
  const q=$('query').value.trim(),root=$('matches')
  if(!offset)root.replaceChildren()
  if(!q){root.append(empty('Try a name, topic or quoted phrase.'));return}
  const status=empty('Searching your library…')
  root.append(status)
  try {
    const data=await api('/api/search',{q,offset,participant:$('participant').value,
      after:$('after').value||null,before:$('before').value||null})
    if(n!==findSeq)return
    status.remove()
    if(!data.results.length)root.append(empty('No matches. Try fewer words or clear the filters.'))
    for(const hit of data.results){
      const card=el('div',null,'result')
      const b=button('',()=>openResult(hit),'result-link')
      b.append(el('span',hit.kind+' · '+hit.day,'eyebrow'),el('strong',hit.title),markText(hit.snippet))
      card.append(b)
      if(hit.recording && hit.start!=null)card.append(button('▶ '+audioClock(hit.start),()=>{
        $('finder').close();openAudio(hit.recording,hit.start)
      },'plain'))
      root.append(card)
    }
    if(data.more){
      const next=button('More matches',()=>{next.remove();findAll(offset+40)})
      root.append(next)
    }
  } catch(e){status.textContent=e.message}
}
async function showSearch(){
  if($('tabs').hidden || $('editor').open)return
  $('finder').showModal();$('query').focus()
  const current=$('participant').value
  const people=await api('/api/people')
  $('participant').replaceChildren(new Option('Everyone',''),...people.map(p=>new Option(p.name,p.id)))
  if(people.some(p=>p.id===current))$('participant').value=current
  findAll()
}
function initWorkspace(){
  for(const name of ['today','home','tasks','memory','settings']){
    const link=$(name+'-link')
    link.prepend(icon(name))
    link.onclick=()=>go(name==='home'?'journal':name==='today'?'today':name)
  }
  $('settings-back').onclick=$('jobs-back').onclick=()=>go('settings')
  $('people-back').onclick=()=>go('memory')
  $('back').onclick=()=>go('journal')
  $('lock').prepend(icon('logout'))
  $('signout').onclick=()=>$('lock').click()
  $('lookup').prepend(icon('search'))
  $('lookup').onclick=()=>showSearch().catch(error)
  $('indicator').onclick=()=>go('devices')
  $('finder').querySelector('button').onclick=()=>$('finder').close()
  for(const id of ['query','after','before','participant'])$(id).oninput=()=>{
    findSeq++;clearTimeout(deferredSearch);deferredSearch=setTimeout(findAll,180)
  }
  $('journal-date').onchange=()=>{offset=0;route()}
  document.addEventListener('click',e=>{
    for(const box of document.querySelectorAll('.menu[open]'))
      if(!box.contains(e.target)||e.target.closest('.menu button'))box.open=false
  })
  document.addEventListener('keydown',e=>{
    const open=e.key==='Escape' && document.querySelector('.menu[open]')
    if(open){open.open=false;open.firstChild.focus()}
    if($('tabs').hidden||$('editor').open)return
    if((e.metaKey||e.ctrlKey)&&e.key.toLowerCase()==='k'){e.preventDefault();showSearch().catch(error)}
    if(e.altKey && /^[1-5]$/.test(e.key) && !$('finder').open){e.preventDefault();$('tabs').children[Number(e.key)-1].click()}
  })
  const online=()=>{
    $('network').hidden=navigator.onLine
    $('network').textContent='Offline. Reconnect to your private network to load or save changes.'
  }
  addEventListener('offline',online)
  addEventListener('online',()=>{online();if(!$('editor').open)route()})
  online()
  setInterval(()=>{
    if(!document.hidden && !$('tabs').hidden)api('/api/processing').then(showStatus).catch(error)
  },60000)
}
