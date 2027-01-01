'use strict';
(() => {
const app = document.getElementById('app');
const plane = location.pathname === '/saas/provider' ? 'provider' : 'organization';
const apiRoot = '/api/v1';
const control = '/saas/control';
let pair = null, entry = null, selected = null, current = 'overview', epoch = 0, page = null, theme = false;
let directoryCursor = null, directoryRows = [], expiryTimer = null;
const fmt = new Intl.NumberFormat('en');
const val = (x) => x == null ? 'Not verified' : typeof x === 'number' ? fmt.format(x) : String(x);
const human = (x) => x == null ? 'Not verified' : String(x).replaceAll('_',' ').replace(/^./,c=>c.toUpperCase());
const minor = (number,currency,digits) => {
  if (!Number.isSafeInteger(number) || !/^[A-Z]{3}$/.test(currency || '') || !Number.isInteger(digits) || digits<0 || digits>4) return 'Not verified';
  const magnitude=String(Math.abs(number)).padStart(digits+1,'0');
  const whole=digits?magnitude.slice(0,-digits):magnitude;
  return currency+' '+(number<0?'-':'')+whole.replace(/\B(?=(\d{3})+(?!\d))/g,',')+(digits?'.'+magnitude.slice(-digits):'');
};
const date = x => x ? String(x).slice(0,10) : 'Not recorded';
const $ = (tag, props={}, ...children) => {
  const el=document.createElement(tag);
  for(const [key,value] of Object.entries(props)){
    if(value==null)continue;
    if(key==='class') el.className=value;
    else if(key==='on') for(const [event,fn] of Object.entries(value))el.addEventListener(event,fn);
    else if(key==='text')el.textContent=value;
    else if(key==='value')el.value=value;
    else el.setAttribute(key,String(value));
  }
  for(const child of children.flat(Infinity)) if(child!=null)el.append(child instanceof Node?child:document.createTextNode(String(child)));
  return el;
};
const button=(label,fn,cls='')=>$('button',{type:'button',class:cls,on:{click:fn}},label);
const badge=(state,style)=>$('span',{class:'tag '+(style||(['active','fulfilled','closed','confirmed','approved','verified'].includes(state)?'good':['expired','suspended','rejected','failed','revoked'].includes(state)?'bad':'warn'))},human(state));
const empty=(text)=>$('div',{class:'empty'},text);
const notice=(text,err=false)=>$('div',{class:'notice'+(err?' error':''),role:err?'alert':'status'},text);
const kv=(label,value)=>$('div',{class:'kv'},$('span',{},label),$('span',{},value??'Not verified'));
const card=(name,sub,...children)=>$('section',{class:'card'},$('header',{class:'cardhead'},$('div',{},$('h2',{},name),sub?$('p',{},sub):null)),...children);
const body=(...children)=>$('div',{class:'body'},...children);
const stack=(...children)=>$('div',{class:'stack'},...children);
const grid=(...children)=>$('div',{class:'grid'},...children);
const table=(headers,rows,description)=>rows.length?$('div',{class:'tablewrap'},$('table',{'aria-label':description},$('thead',{},$('tr',{},headers.map(h=>$('th',{scope:'col'},h)))),$('tbody',{},rows.map(r=>$('tr',{},r.map((c,i)=>$('td',{'data-label':headers[i]||'Action'},c))))))):body(empty('No matching records.'));
const metric=(label,value,caption)=>$('div',{class:'metric'},$('div',{class:'eyebrow'},label),$('div',{class:'metric-value'},value),$('small',{},caption));
const brand=()=>$('div',{class:'brand'},$('div',{class:'mark','aria-hidden':'true'},'✚'),$('div',{},$('strong',{},'Clinic System Pro'),$('small',{},plane==='provider'?'Provider command center':'Organization console')));
function toggleTheme(){theme=!theme;document.documentElement.classList.toggle('dark',theme)}
function clearSession(){clearTimeout(expiryTimer);expiryTimer=null;epoch++;pair=null;entry=null;selected=null;page=null;directoryRows=[];directoryCursor=null;current='overview';}
function installPair(result){
  clearTimeout(expiryTimer);pair=result;
  try{
    const token=result.access_token.split('.')[1].replaceAll('-','+').replaceAll('_','/');
    const exp=JSON.parse(atob(token.padEnd(Math.ceil(token.length/4)*4,'='))).exp;
    if(!Number.isFinite(exp))throw new Error('Invalid expiry');
    expiryTimer=setTimeout(()=>{clearSession();login('Session expired. Sign in again.');},Math.max(0,Math.min(2147483647,exp*1000-Date.now())));
  }catch{clearSession();throw new Error('Session expiry not confirmed.');}
}
async function request(path, method='GET', data=null, useAuth=true){
  const reference=pair;
  const headers={'Accept':'application/json'};
  if(useAuth&&pair)headers.Authorization='Bearer '+pair.access_token;
  if(data!==null)headers['Content-Type']='application/json';
  let response;
  try{response=await fetch(apiRoot+path,{method,headers,body:data===null?undefined:JSON.stringify(data),cache:'no-store',credentials:'omit',redirect:'error'});}
  catch{throw Object.assign(new Error('Connection unavailable. No action was retried.'),{status:0});}
  let payload;try{payload=await response.json()}catch{payload=null}
  if(useAuth&&reference!==pair)throw Object.assign(new Error('Session changed'),{status:499});
  if(!response.ok||payload?.success!==true){
    if(response.status===401&&useAuth){clearSession();login('Your session ended. Sign in again.');}
    const message=response.status===403?'Access is not available in this scope.':response.status===409?'The reviewed state has changed. Refresh before continuing.':response.status===429?'Too many requests. Try again later.':response.status===401?'Sign in was not accepted.':'The server did not confirm this request.';
    throw Object.assign(new Error(message),{status:response.status});
  }
  return payload.data;
}
function login(message='',challenge=null){
  const local=++epoch, form=$('form',{class:'form',autocomplete:'off'});
  const error=$('div',{role:'alert'});
  const email=$('input',{type:'email',id:'email',required:'',autocomplete:'username'});
  const password=$('input',{type:'password',id:'password',required:'',autocomplete:'current-password'});
  const factor=$('input',{type:'password',id:'factor',required:'',autocomplete:'one-time-code',maxlength:32});
  form.append(challenge?$('label',{for:'factor'},'Authenticator or recovery code',factor):[$('label',{for:'email'},'Email address',email),$('label',{for:'password'},'Password',password)][0]);
  if(!challenge)form.append($('label',{for:'password'},'Password',password));
  const submit=$('button',{type:'submit',class:'primary'},challenge?'Verify and continue':'Sign in');
  form.append(error,submit);
  form.addEventListener('submit',async ev=>{
    ev.preventDefault();if(submit.disabled)return;submit.disabled=true;error.replaceChildren();
    const payload=challenge?{challenge_token:challenge,factor:factor.value}:{email:email.value,password:password.value};
    password.value='';factor.value='';
    try{
      const result=await request(challenge?'/auth/mfa/complete':'/auth/login','POST',payload,false);
      if(local!==epoch)return;
      if(result.mfa_required===true){login('',result.challenge_token);return;}
      if(!result.access_token||!result.refresh_token)throw new Error('Session not confirmed.');
      installPair(result);await discover();
    }catch(e){if(local===epoch){error.replaceChildren(notice(e.message,true));submit.disabled=false;}}
    finally{delete payload.password;delete payload.factor;}
  });
  app.replaceChildren($('div',{class:'login'},
    $('aside',{class:'login-aside'},brand(),$('div',{},$('div',{class:'eyebrow'},'Commercial operations'),$('h1',{},plane==='provider'?'One command center. Clear accountability.':'Your organization, in control.'),$('p',{},plane==='provider'?'Review organizations, commercial commitments and customer relationships within your assigned authority.':'Manage your subscription, licensed locations, resource usage and support relationships in one dedicated workspace.')),$('div',{class:'eyebrow'},'Clinical access remains separate')),
    $('main',{id:'main',class:'login-main'},$('section',{class:'login-box'},$('div',{},badge('Staged environment','warn'),$('h1',{},challenge?'Verify your identity':'Welcome back'),$('p',{},challenge?'Complete the required second factor.':'Use your authorized CSP account.')),message?notice(message,true):null,form,challenge?button('Start over',()=>{clearSession();login()}):null,$('small',{},'Synthetic test environment only. No live activation or payment processing.')))));
}
async function signOut(){
  const saved=pair;clearSession();login('Signed out locally.');
  if(saved){try{const r=await fetch(apiRoot+'/auth/logout',{method:'POST',headers:{Authorization:'Bearer '+saved.access_token,'Content-Type':'application/json'},body:JSON.stringify({refresh_token:saved.refresh_token}),credentials:'omit',cache:'no-store',redirect:'error'});if(!r.ok&&!pair)login('Local session cleared. Server revocation was not confirmed.');}catch{if(!pair)login('Local session cleared. Server revocation was not confirmed.');}}
}
function top(){return $('header',{class:'top'},brand(),$('div',{class:'top-right'},badge('Staged','warn'),button(theme?'Light mode':'Theme',e=>{toggleTheme();e.currentTarget.textContent=theme?'Light mode':'Theme'}),button('Sign out',signOut)));}
async function discover(){
  const local=++epoch;
  try{
    const result=await request(control+'/console/entry');
    if(local!==epoch)return;
    if(result.plane!==plane){await signOut();login('This account belongs to the '+(result.plane==='provider'?'provider':'organization')+' console. Use its separate entry point.');return;}
    entry=result;
    if(plane==='organization'&&!entry.clinic_selected){
      const match=entry.organizations.find(x=>x.id===entry.selected_organization);
      if(match){selected=match;await navigate('overview');return;}
    }
    await choose();
  }catch(e){if(local===epoch){clearSession();login(e.message);}}
}
async function choose(more=false){
  const local=++epoch;selected=null;page=null;
  app.replaceChildren(top(),$('main',{id:'main',class:'chooser'},$('h1',{},'Choose an organization'),empty('Checking available organizations…')));
  try{
    if(entry.role==='platform_owner'){
      if(!more){directoryRows=[];directoryCursor=null;}
      const d=await request(control+'/platform/organizations?limit=25'+(directoryCursor?'&cursor='+encodeURIComponent(directoryCursor):''));
      if(local!==epoch)return;
      directoryRows.push(...d.items.map(x=>({id:x.organization_id,name:x.name,roles:['platform_owner']})));directoryCursor=d.next_cursor;
    }else{directoryRows=entry.organizations;directoryCursor=null;}
    if(local!==epoch)return;
    const select=(org)=>async()=>{
      if(plane==='organization'&&(entry.clinic_selected||entry.selected_organization!==org.id)){
        if(!confirm('Switch to organization-level authority? CSP will rotate the current session. Existing delegated authority may require re-verification.'))return;
        ++epoch;app.replaceChildren(top(),$('main',{id:'main',class:'chooser'},empty('Verifying organization scope…')));
        try{installPair(await request('/auth/tenant-context','POST',{organization_id:org.id}));await discover();}catch(e){clearSession();login('Organization switch was not confirmed. Sign in again.');}
        return;
      }
      selected=org;await navigate('overview');
    };
    app.replaceChildren(top(),$('main',{id:'main',class:'chooser'},$('div',{},$('div',{class:'eyebrow'},'Scope selection'),$('h1',{},'Choose an organization'),$('p',{},'Only server-authorized organizations appear here.')),card('Available organizations','Select the scope for this workspace.',...directoryRows.map(x=>$('button',{type:'button',class:'listbutton',on:{click:select(x)}},$('div',{},x.name,$('small',{},x.roles.map(human).join(' · '))),'›')),directoryRows.length?null:body(empty('No available organizations.')),directoryCursor?body(button('Load more',()=>choose(true))):null)));
  }catch(e){if(local===epoch)app.replaceChildren(top(),$('main',{id:'main',class:'chooser'},notice(e.message,true),button('Retry',()=>choose())));}
}
const isOwner=()=>entry?.role==='platform_owner';
const isCustomer=()=>plane==='organization';
const has=(role)=>selected?.roles?.includes(role);
const managementPath=()=>isCustomer()?'/organizations/'+selected.id+'/management':isOwner()?'/platform/organizations/'+selected.id+'/management':'/provider/organizations/'+selected.id+'/management';
const scope=()=>'/organizations/'+selected.id;
const supportScope=()=>isCustomer()?scope():'/provider'+scope();
const read=path=>request(control+path);
const nav=()=>{
  const out=[];
  if(isCustomer()||isOwner()||has('commercial_admin'))out.push(['overview','Overview','◉'],['locations','Locations & plan','▦'],['usage','Usage & budgets','▥']);
  if(isCustomer()||isOwner())out.push(['commercial','Commercial records','▤']);
  if(isCustomer()&&(has('organization_admin')))out.push(['governance','Governance','◇']);
  if(isCustomer()||(!isOwner()&&(has('support_officer')||has('account_manager')||has('incident_officer'))))out.push(['support','Customer success','◌']);
  if(isCustomer())out.push(['roadmap','Product roadmap','☆']);
  if(isOwner())out.push(['moderation','Product moderation','☆']);
  if(isOwner()||(isCustomer()&&has('organization_admin')))out.push(['lifecycle','Exports & offboarding','⇥']);
  return out;
};
const titles={overview:['Organization overview','Subscription, locations and resource status'],locations:['Locations & plan','Reviewed site capacity and regional price commitments'],usage:['Usage & budgets','Resource allowances, reservations and reviewed limits'],commercial:['Commercial records','Quote and fulfillment history; native currency only'],governance:['Governance','Commercial memberships and verified delegations'],support:['Customer success','Scoped cases and relationship records'],roadmap:['Product roadmap','Moderated ideas and organization feedback'],moderation:['Product moderation','Proposals awaiting owner review'],lifecycle:['Exports & offboarding','Controlled commercial export and retention review']};
function shell(main,subtitle='',operations=[]){
  const tabs=nav();const active=titles[current]||['Workspace',''];
  const mobile=$('select',{'aria-label':'Workspace section',on:{change:e=>navigate(e.target.value)}},tabs.map(([key,label])=>$('option',{value:key,selected:key===current?'':null},label)));
  const rail=$('aside',{class:'rail'},$('div',{class:'scope'},$('div',{class:'eyebrow'},isCustomer()?'Organization scope':'Provider scope'),$('strong',{},selected.name),$('small',{},selected.roles.map(human).join(' · '))),$('nav',{class:'nav','aria-label':'Commercial workspace'},tabs.map(([key,label,icon])=>$('button',{type:'button','aria-current':key===current?'page':null,on:{click:()=>navigate(key)}},$('span',{class:'navicon','aria-hidden':'true'},icon),label))),$('div',{class:'mobile-only mobile-nav'},mobile),$('div',{class:'railfooter'},$('small',{},'Commercial authority only'),$('br'),$('small',{},'Clinical permissions unchanged')));
  const heading=$('div',{class:'heading'},$('div',{},$('div',{class:'eyebrow'},isCustomer()?'Organization / '+selected.name:'Provider / '+selected.name),$('h1',{},active[0]),$('p',{},subtitle||active[1])),$('div',{class:'actions'},...operations,button('Change scope',()=>choose()),button('Refresh',()=>navigate(current))));
  app.replaceChildren(top(),$('div',{class:'layout'},rail,$('main',{id:'main',class:'content'},heading,$('div',{class:'statusline'},$('span',{class:'dot'}),'Staged workspace · No production activation · No live merchant processing'),main,$('footer',{class:'footer'},'Recorded, authorized commercial data only. Clinical workflows and patient billing remain separate.'))));
}
async function navigate(key){
  if(!selected)return;
  if(!nav().some(x=>x[0]===key))key=nav()[0]?.[0];
  if(!key){await choose();return;}
  const local=++epoch;current=key;page=null;shell(empty('Loading authorized data…'));
  try{
    let data;
    if(['overview','locations','usage'].includes(key))data=await read(managementPath());
    else if(key==='commercial')data=await read(scope()+'/commercial');
    else if(key==='governance')data=await Promise.all([read(scope()+'/governance/members?limit=25'),read(scope()+'/governance/delegates')]);
    else if(key==='support')data=await read(supportScope()+'/support/cases?limit=25&offset=0');
    else if(key==='roadmap')data=await read(scope()+'/product/ideas?limit=25&offset=0');
    else if(key==='moderation')data=await read('/product/moderation?limit=25&offset=0');
    else if(key==='lifecycle')data=await Promise.all([read(scope()+'/lifecycle/retention'),read(scope()+'/lifecycle/exports'),read(scope()+'/lifecycle/offboarding')]);
    if(local!==epoch)return;
    page=data;
    const render={overview,locations,usage,commercial,governance,support,roadmap,moderation,lifecycle}[key];
    shell(render(data));
  }catch(e){if(local===epoch)shell(notice(e.message,true));}
}
const resourceTitles={ai_credits:'AI credits',storage_bytes:'Private chat storage',message_units:'Messages',integration_requests:'Integration requests'};
function resources(period){
  if(!period)return empty('No applicable reviewed usage period.');
  return Object.entries(period.resources||{}).map(([key,r])=>{
    const known=r.used!==null&&r.used!==undefined, limit=r.limit, reserved=r.reserved;
    return $('div',{class:'resource'},$('div',{class:'row'},$('h3',{},resourceTitles[key]||human(key)),$('strong',{},known?val(r.used)+' / '+val(limit):'Not verified')),
      known&&Number.isFinite(limit)&&limit>0?$('progress',{class:'meter',max:limit,value:Math.min(limit,r.used+(reserved||0)),'aria-label':resourceTitles[key]+' consumed and reserved'}):null,
      $('small',{},known?val(reserved)+' reserved · '+val(r.remaining)+' remaining':'Partial storage coverage · total unknown'));
  });
}
function sites(d){return table(['Location','Physical country','Time zone','Status'],(d.sites||[]).map(s=>[$('div',{},$('strong',{},s.name),$('br'),$('small',{},s.parent_clinic_id?'Branch':'Primary / independent site')),val(s.physical_country),val(s.timezone),badge(s.status)]),'Authorized sites');}
function policy(d){const p=d.policy;return body(p?[
  kv('Plan',human(p.plan)),kv('Policy state',badge(p.state)),kv('Assessed sites',val(p.assessed_sites)+' / '+val(p.capacity)),kv('Plan revision',val(p.plan_version)),kv('Region',d.region?.legal_country??'Not verified')
]:empty('No current verified plan policy.'));}
function moneyRows(d){return (d.commercial?.term_currency_totals||[]).map(x=>[x.currency,minor(x.quoted_minor,x.currency,x.minor_digits),minor(x.verified_fulfilled_minor,x.currency,x.minor_digits),minor(x.unverified_or_disputed_minor,x.currency,x.minor_digits)]);}
function overview(d){
  const p=d.period;const s=d.sites||[];const q=d.commercial?.quote_status_counts||{};
  return stack($('div',{class:'metrics'},metric('Reviewed plan',d.policy?human(d.policy.plan):'Not verified',d.policy?'Policy version '+val(d.policy.plan_version):'No current policy'),metric('Recorded locations',val(s.length),d.policy?val(d.policy.capacity)+' assessed capacity':'Capacity not verified'),metric('Subscription period',p?human(p.state):'Not recorded',p?date(p.ends_on)+' · term end':'No applicable period'),metric('Commercial records',val(Object.values(q).reduce((a,b)=>a+b,0)),'Recorded quote statuses')),
    grid(stack(card('Organization locations','Current organization roster',sites(d)),card('Commercial position','Recorded synthetic term cohort · no actual revenue',table(['Currency','Quoted','Verified fulfilled','Unresolved'],moneyRows(d),'Term quote amounts'))),
    card('Resource availability',p?date(p.starts_on)+' to '+date(p.ends_on):'No applicable period',body(resources(p)))),
    card('Reviewed subscription','Policy and regional context',d.policy?$('div',{class:'policy-band'},[['Plan',human(d.policy.plan)],['Policy state',badge(d.policy.state)],['Assessed capacity',val(d.policy.assessed_sites)+' / '+val(d.policy.capacity)],['Region',val(d.region?.legal_country)],['Plan revision',val(d.policy.plan_version)]].map(([label,value])=>$('div',{},$('div',{class:'eyebrow'},label),$('strong',{},value)))):policy(d)),
    isOwner()||has('commercial_admin')?cost(p):null);
}
function cost(p){return card('Provider cost exposure','Partial recorded and reserved costs',body(p?.provider_cost?[
  kv('Currency',p.provider_cost.currency),kv('Recorded + reserved (minor units)',val(p.provider_cost.recorded_and_reserved_minor)),kv('Reviewed ceiling (minor units)',val(p.provider_cost.limit_minor)),notice('Full cost-to-serve is not verified.')
]:empty('Provider cost data not available.')));}
function locations(d){return grid(stack(card('Organization locations','Organization site roster',sites(d)),card('Reviewed monthly charges','Separate native currencies; no inferred taxes or invoice',table(['Charge','Country','Currency','Monthly amount'],(d.policy?.charges||[]).map(c=>[human(c.kind)+(c.clinic_id?' #'+c.clinic_id:''),c.country,c.currency,minor(c.monthly_minor,c.currency,c.minor_digits)]),'Reviewed monthly charges'))),card('Legal and plan profile','Reviewed regional identity',body(kv('Legal name',d.region?.legal_name),kv('Legal country',d.region?.legal_country),kv('Region version',val(d.region?.version))),policy(d)));}
function usage(d){const p=d.period;return stack(grid(card('Resource allowances',p?date(p.starts_on)+' → '+date(p.ends_on):'No applicable period',body(resources(p))),card('Usage controls','Optional usage only',body(kv('Period',p?badge(p.state):'Not recorded'),kv('Optional usage',p?p.optional_usage_available?'Available':'Unavailable':'Not verified'),kv('Storage coverage','Private chat · partial'),kv('Automatic top-ups','Not available'),notice('Clinical access is not altered by commercial limits.')))),card('Reviewed budgets','Server-recorded limits and reservations',table(['Resource','Revision','Effective cap','Reserved','Remaining'],Object.entries(p?.budgets||{}).map(([key,b])=>[resourceTitles[key]||human(key),val(b.revision),val(b.effective_limit_units),val(b.reserved_units),val(b.remaining_units)]),'Resource budgets')),(isOwner()||has('commercial_admin'))?cost(p):null);}
function commercial(d){const rows=(d.quotes||[]).map(x=>[human(x.quote?.snapshot?.kind),badge(x.commitment?.status),minor(x.quote?.due_minor,x.quote?.currency,x.quote?.minor_digits),date(x.quote?.expires_at),button('Review',()=>quoteDetail(x.quote.id))]);return stack($('div',{class:'metrics'},metric('Quote records',val(rows.length),'Most recent up to 100'),metric('Requests',val(d.requests?.length),'Most recent up to 100'),metric('Active sites',val(d.active_sites),'Current scope'),metric('Reserved sites',val(d.reserved_sites),'Recorded commitments')),card('Quote register','Inspect reviewed amounts and immutable evidence',table(['Type','State','Due','Expires',''],rows,'Quote register')));}
async function quoteDetail(id){const local=++epoch;shell(empty('Loading reviewed quote…'));try{const d=await read(scope()+'/commercial/quotes/'+encodeURIComponent(id));if(local!==epoch)return;const q=d.quote,c=d.commitment;shell(stack(grid(card('Quote details','Immutable commercial quotation',body(kv('Type',human(q.snapshot?.kind)),kv('Status',badge(c.status)),kv('Due',minor(q.due_minor,q.currency,q.minor_digits)),kv('Expires',date(q.expires_at)),kv('Term start',q.snapshot?.cycle_start),kv('Term end',q.snapshot?.cycle_end))),card('Fulfillment', 'Recorded staged receipt',body(kv('Receipt',d.receipt?'Present':'Not recorded'),kv('Reconciliation',human(c.reconciliation_code)),kv('Evidence',d.events?.length+' recorded events'),notice('No live merchant processing in this workspace.')))),card('Evidence history','Payment event state only',table(['Event','Received'],(d.events||[]).map(x=>[human(x.event||x.kind||'recorded event'),date(x.received_at)]),'Quote evidence'))),'Reviewed quote', [button('Back to quotes',()=>navigate('commercial'))]);}catch(e){if(local===epoch)shell(notice(e.message,true));}}
function governance([members,delegates]){return stack(card('Commercial memberships','First 25 authorized non-patient memberships',table(['Member','Commercial role','Clinical role','Status','Site grants'],(members.items||[]).map(m=>['User #'+m.user_id,human(m.commercial_role),human(m.clinical_role),badge(m.membership_status),val(m.active_site_grant_count)]),'Memberships'),members.next_cursor?body(notice('Additional memberships are available through the authorized API.')):null),card('Verified delegates','Authority is rechecked on every commercial action',table(['Member','Action','Currency','Ceiling (minor units)','Expires','State'],(delegates.items||[]).map(g=>['User #'+g.user_id,human(g.action),g.currency,val(g.maximum_minor),date(g.expires_at),badge(g.revoked_at?'revoked':'recorded')]),'Buyer delegates')));}
async function paginate(path, renderer,offset){const local=++epoch;shell(empty('Loading authorized page…'));try{const d=await read(path+offset);if(local===epoch)shell(renderer(d));}catch(e){if(local===epoch)shell(notice(e.message,true));}}
function support(d){return stack(isCustomer()?$('div',{class:'row'},button('New support case',newCase,'primary')):null,card('Case worklist','First 25 cases in your authorized scope',table(['Subject','Category','Priority','Status',''],(d.items||[]).map(x=>[$('strong',{},x.ticket.subject),human(x.ticket.category),human(x.state.priority),badge(x.state.status),button('Open',()=>caseDetail(x.ticket.id))]),'Support cases'),d.next_offset!=null?body(button('Next page',()=>paginate(supportScope()+'/support/cases?limit=25&offset=',support,d.next_offset))):null));}
function newCase(){
  const local=++epoch,form=$('form',{class:'form'}),category=$('select',{id:'category'},(has('organization_admin')?['technical','billing','training','feature','feedback','bug','security_safety']:['billing','technical','security_safety']).map(x=>$('option',{value:x},human(x)))),subject=$('input',{id:'subject',required:'',maxlength:160}),description=$('textarea',{id:'description',required:'',maxlength:2000,rows:5}),check=$('input',{id:'safe',type:'checkbox',required:''}),feedback=$('div',{role:'alert'}),submit=$('button',{type:'submit',class:'primary'},'Submit case');
  const operation=crypto.randomUUID();
  form.append($('label',{for:'category'},'Category',category),$('label',{for:'subject'},'Subject',subject),$('label',{for:'description'},'Description (no patient data or credentials)',description),$('label',{class:'check',for:'safe'},check,'I confirm there is no patient data or credentials.'),feedback,submit);
  form.addEventListener('submit',async e=>{e.preventDefault();if(submit.disabled||!check.checked)return;submit.disabled=true;const payload={id:operation,category:category.value,subject:subject.value,description:description.value,no_patient_data:true};[category,subject,description,check].forEach(x=>x.disabled=true);
    try{const result=await request(control+scope()+'/tickets','POST',payload);if(local===epoch)await caseDetail(result.id);}
    catch(ex){if(local===epoch){feedback.replaceChildren(notice(ex.message+' Review the case register before attempting a new submission.',true));}}
  });
  shell(card('New support case','Confidential security/safety reports remain restricted to the reporter and authorized incident officers.',body(form)),'Create a recorded support request',[button('Back to cases',()=>navigate('support'))]);
}
async function caseDetail(id){const local=++epoch;shell(empty('Loading scoped case…'));try{const d=await read(supportScope()+'/support/cases/'+encodeURIComponent(id));if(local!==epoch)return;shell(grid(card('Conversation',d.ticket.subject,body($('div',{class:'resource detail'},$('div',{class:'row'},$('h3',{},'Original request'),badge(d.ticket.confidential?'confidential':'submitted',d.ticket.confidential?'warn':'good')),$('p',{},d.ticket.description||'No description recorded.'),$('small',{},date(d.ticket.created_at))),(d.events||[]).length?d.events.map(e=>$('div',{class:'resource detail'},$('div',{class:'row'},$('h3',{},human(e.kind)),badge(e.status)),e.body?$('p',{},e.body):null,$('small',{},date(e.created_at)))):empty('No subsequent messages.'))),card('Case details','Server-authorized case state',body(kv('Category',human(d.ticket.category)),kv('State',badge(d.state.status)),kv('Priority',human(d.state.priority)),kv('Revision',val(d.state.revision))))),d.ticket.subject,[button('Back to cases',()=>navigate('support'))]);}catch(e){if(local===epoch)shell(notice(e.message,true));}}
function roadmap(d){return card('Moderated ideas','Publication is reviewed; small voting cohorts are suppressed.',table(['Idea','Status','Your organization','Community votes'],(d.items||[]).map(x=>[$('div',{},$('strong',{},x.title??'Reviewed idea'),x.summary?$('p',{},x.summary):null),badge(x.status),x.my_organization_vote?'Voted':'Not voted',x.community_votes==null?'Not disclosed':val(x.community_votes)]),'Product ideas'));}
function moderation(d){return card('Review queue','Proposals awaiting independent anonymous review',table(['Proposal','Summary','Created'],(d.items||[]).map(x=>[$('strong',{},x.title??'Reviewed proposal'),x.summary??'Not recorded',date(x.created_at)]),'Moderation proposals'));}
function lifecycle([r,e,o]){return stack(grid(card('Retention review','Commercial metadata only',body(kv('Policy',r.configured?'Configured':'Not configured'),kv('Retention',r.configured?val(r.retention_days)+' days':'Not verified'),kv('Access window',r.configured?val(r.access_hours)+' hours':'Not verified'),kv('Legal hold',r.configured?r.legal_hold?'Active':'Not active':'Not verified'))),card('Offboarding','No clinical termination or data deletion',body(kv('State',badge(o.state)),kv('New commercial commitments',o.new_commercial_commitments_frozen?'Frozen':'Not frozen'),kv('Archive review',o.archive_review_eligible?'Eligible for review':'Not eligible'),kv('Pending reconciliation',val(o.pending_commercial_reconciliation_count)),notice('Clinical access remains unchanged. Physical deletion is not authorized.')))),card('Commercial export register','Access expiry and retention are separate',table(['Export','Created','Expires','Retain until'],(e.items||[]).map(x=>[String(x.id??'').slice(0,8),date(x.created_at),date(x.expires_at),date(x.minimum_retain_until)]),'Export records')));}
window.addEventListener('pagehide',()=>{clearSession();app.replaceChildren()});
window.addEventListener('pageshow',e=>{if(e.persisted)login('Session cleared. Sign in again.')});
login();
})();
