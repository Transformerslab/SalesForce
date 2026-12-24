// Sales Force -- โค้ดหน้าเว็บ (ย้ายออกจาก index.html เพื่อให้ CSP ห้ามสคริปต์ inline ได้)
// กันการถูกฝังในกรอบของเว็บอื่น (GitHub Pages ตั้ง header X-Frame-Options / frame-ancestors ไม่ได้)
if (window.top !== window.self) { document.documentElement.innerHTML = '<p>เปิดหน้านี้ในกรอบของเว็บอื่นไม่ได้</p>'; throw new Error('framed'); }
const $ = s => document.querySelector(s);
const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const num = n => Number(n||0).toLocaleString('en-US',{maximumFractionDigits:0});
const num2 = n => Number(n||0).toLocaleString('en-US',{maximumFractionDigits:2});
const thb = n => '฿'+num(n);
// ---------- วันที่ (ระยะที่ 11): ทุกหน้าจอแสดง DD/MM/YYYY (ค.ศ.) ส่วนค่าที่รับส่งกับฐานข้อมูลยังเป็น YYYY-MM-DD ----------
const dmy=s=>String(s??'').replace(/^(\d{4})-(\d\d)-(\d\d)/,'$3/$2/$1');            // 'YYYY-MM-DD[ เวลา]' -> 'DD/MM/YYYY[ เวลา]'
const dmyt=s=>dmy(String(s??'').slice(0,16));                                      // ถึงนาที
const my=s=>String(s??'').replace(/^(\d{4})-(\d\d)$/,'$2/$1');                      // 'YYYY-MM' -> 'MM/YYYY'
// ประวัติที่บันทึกไว้ก่อนเปลี่ยนรูปแบบ (แก้เฉพาะวันที่ที่ระบบเขียน ไม่แตะข้อความที่คนพิมพ์)
const dmyHist=t=>String(t??'').replace(/(^ตั้งวันติดตาม |^กู้คืนรายการที่ถูกลบ \(ลบเมื่อ )(\d{4})-(\d\d)-(\d\d)/,'$1$4/$3/$2');
// อ่านวันที่ที่พิมพ์ (วัน/เดือน/ปี; ปี พ.ศ. แปลงเป็น ค.ศ. ให้) คืน 'YYYY-MM-DD', '' = ว่าง, null = ไม่ถูกต้อง
function parseDmy(t){
  t=String(t).trim(); if(!t) return '';
  const m=/^(\d{1,2})[\/.\- ](\d{1,2})[\/.\- ](\d{4})$/.exec(t)||/^(\d\d)(\d\d)(\d{4})$/.exec(t); if(!m) return null;
  let d=+m[1], mo=+m[2], y=+m[3]; if(y>2400&&y<2700) y-=543;
  const x=new Date(Date.UTC(y,mo-1,d)); if(y<1990||y>2100||x.getUTCMonth()!==mo-1||x.getUTCDate()!==d) return null;
  return x.toISOString().slice(0,10);
}
// ช่องวันที่: พิมพ์ DD/MM/YYYY หรือกดปุ่มปฏิทิน (ช่องของเบราว์เซอร์แสดงรูปแบบตามภาษาเครื่อง จึงใช้เป็นตัวเลือกวันเท่านั้น)
const dateBox=(name,iso,label)=>`<span class="dt"><input type="text" data-dt="${name}" inputmode="numeric" maxlength="10" placeholder="DD/MM/YYYY" autocomplete="off" value="${esc(dmy(iso))}" aria-label="${esc(label)} (วัน/เดือน/ปี)"><span class="dt-b"><svg viewBox="0 0 24 24" width="17" height="17" aria-hidden="true"><path fill="none" stroke="currentColor" stroke-width="2" d="M4 6h16v14H4zM4 10h16M8 3v5M16 3v5"/></svg><input type="date" name="${name}" value="${esc(iso)}" min="1990-01-01" max="2100-12-31" tabindex="-1" aria-label="เลือก${esc(label)}จากปฏิทิน"></span></span>`;
function setDate(fm,name,iso){ const t=fm.querySelector(`[data-dt="${name}"]`); fm.elements[name].value=iso; t.value=dmy(iso); t.setCustomValidity('') }
function wireDates(fm,onPick){
  fm.querySelectorAll('[data-dt]').forEach(t=>{ const name=t.dataset.dt, d=fm.elements[name];
    const read=()=>{ const v=parseDmy(t.value); d.value=v||''; t.setCustomValidity(v===null?'กรุณากรอกวันที่เป็น DD/MM/YYYY เช่น 31/12/2026':''); return v };
    t.oninput=e=>{ if(e.inputType&&e.inputType.startsWith('insert')&&t.selectionStart===t.value.length){ const n=t.value.replace(/\D/g,''); if(/^\d{2}$|^\d\d\/\d{2}$/.test(t.value)&&n.length<8) t.value+='/' } read() };
    t.onchange=()=>{ const v=read(); if(v){t.value=dmy(v); onPick&&onPick(name,v)} };
    d.onclick=()=>{ try{d.showPicker()}catch{} };
    d.onchange=()=>{ t.value=dmy(d.value); t.setCustomValidity(''); if(d.value) onPick&&onPick(name,d.value) } });
}
const ymShift=(ym,n)=>{const k=+ym.slice(0,4)*12+ +ym.slice(5,7)-1+n; return Math.floor(k/12)+'-'+String(k%12+1).padStart(2,'0')};
// เลือกเดือนแบบ MM/YYYY ตั้งแต่ from ถึง to เดือนนับจากเดือนปัจจุบัน
const monthOpts=(cur,from,to)=>Array.from({length:to-from+1},(_,i)=>ymShift(cur,from+i)).map(m=>`<option value="${m}" ${m===cur?'selected':''}>${my(m)}</option>`).join('');
// กล่องแจ้งเตือนกลางจอ ปิดแล้วพากลับไปที่ช่องที่ต้องแก้
function alertBox(title,text,back){
  const host=document.createElement('div'); host.className='modalbg'; host.id='alertBg'; host.style.zIndex=3000; host.setAttribute('role','alertdialog'); host.setAttribute('aria-modal','true'); host.setAttribute('aria-labelledby','alertT');
  host.innerHTML=`<div class="modal alertm"><h2 id="alertT">⚠ ${esc(title)}</h2><p>${esc(text)}</p><div class="row-end"><button type="button" class="act" id="alertOk">ตกลง</button></div></div>`;
  document.body.appendChild(host); const done=()=>{host.remove(); if(back) back.focus()};
  $('#alertOk').onclick=done; host.onkeydown=e=>{if(e.key==='Escape') done(); if(e.key==='Tab') e.preventDefault()}; $('#alertOk').focus();
}
const H = {'X-Requested-With':'salesforce','Content-Type':'application/json'};
async function api(path,method='GET',body){
  const r = await fetch(path,{method,headers:H,body:body?JSON.stringify(body):undefined});
  let d=null; try{d=await r.json()}catch{} return {status:r.status,data:d};
}
let me=null, current=null;
// ตำแหน่ง (ระยะที่ 8): Admin / VP / AVP / M / AM / Sale Rep.
const roleTh={Admin:'Admin — ดูแลระบบ เห็นทุกทีม',VP:'VP — เฉพาะทีมที่ได้รับสิทธิ์',AVP:'AVP — เฉพาะทีมที่ได้รับสิทธิ์',M:'M — เห็นทั้งทีมของตัวเอง',AM:'AM — เห็นเฉพาะงานของตัวเอง','Sale Rep.':'Sale Rep. — เห็นเฉพาะงานของตัวเอง'};
// ตำแหน่งที่ดูได้หลายทีม (เลือกทีมได้) / ไม่สังกัดทีม
const WIDE=['Admin','VP','AVP'];
const wide=()=>WIDE.includes(me.role);
const teamless=r=>WIDE.includes(r);
const isExec=r=>r==='VP'||r==='AVP';                 // ต้องให้ Admin ติ๊กทีมที่ดูได้
const isSales=r=>r==='AM'||r==='Sale Rep.';          // เห็นเฉพาะงานของตัวเอง
const NO_TEAM='<div class="box empty"><b>ยังไม่ได้รับสิทธิ์ดูทีมใด</b>ให้ Admin ติ๊กทีมที่ดูได้ที่ จัดการสิทธิ์ > ผู้ใช้ แล้วรีเฟรชหน้านี้</div>';
const has = m => me.modules.includes(m);
// ระยะที่ 9: ตำแหน่งที่ Admin ตั้งเพิ่มใช้สิทธิ์ (role) ของตำแหน่งหลัก แต่แสดงชื่อของตัวเอง (position)
const posName=u=>u.position||u.role;
const roleLabel=u=>posName(u)===u.role?(roleTh[u.role]||u.role):posName(u)+' — สิทธิ์เดียวกับ '+u.role;
// ตัวเลือกที่เปิดใช้ + ค่าเดิมของรายการนั้น (กรณีถูกปิดใช้ไปแล้ว ค่าเดิมต้องไม่หายตอนบันทึก)
const withCur=(arr,...cur)=>[...arr,...new Set(cur.flat().filter(x=>x&&!arr.includes(x)))];

// ---------- เมนูหลัก: เฉพาะ Budget และ Prospect ----------
const NAV=[
 {key:'budget',abbr:'฿',label:'Budget',need:'budget',page:'budget'},
 {key:'prospect',abbr:'◎',label:'Prospect',need:'prospect',page:'prospect'}
];
// ชื่อหัวข้อ/ลำดับที่แอดมินตั้ง (โหลดจาก /api/ui-config; ถ้าโหลดไม่ได้ใช้ค่าเริ่มต้นในโค้ด)
let UI={groups:[]};
async function loadUi(){ const r=await api('/api/ui-config'); if(r.status===200&&r.data?.groups) UI=r.data; }
const uiItems=(g,fallback)=>{ const x=UI.groups.find(v=>v.group===g); return x?x.items:fallback.map(([key,label])=>({key,label,defaultLabel:label})) };
const uiLabel=(g,k,def)=>uiItems(g,[]).find(i=>i.key===k)?.label||def;
const DEF_ORD={nav:['budget','prospect'],budget:['dash','perf','rank','entry','target'],prospect:['today','dash','list']};
const uiCustom=g=>{ const ord=uiItems(g,[]).map(i=>i.key); return ord.length>0 && ord.some((k,n)=>k!==DEF_ORD[g][n]) };
const uiOrdered=(g,list)=>{ const ord=uiItems(g,[]).map(i=>i.key); return ord.length?[...list].sort((a,b)=>ord.indexOf(a[0]??a.key)-ord.indexOf(b[0]??b.key)):list };
const visibleNav = () => uiOrdered('nav',NAV).filter(it => has(it.need)).map(it=>({...it,label:uiLabel('nav',it.key,it.label)}));
const firstLeaf = () => visibleNav()[0] || null;
function findLeaf(key){ return visibleNav().find(it=>it.key===key) || null; }
function renderNav(){
  $('#nav').innerHTML = visibleNav().map(it=>`<button type="button" class="nv ${current===it.key?'on':''}" aria-current="${current===it.key?'page':'false'}" data-go="${it.key}"><span class="ab" aria-hidden="true">${esc(it.abbr)}</span><span class="lb">${esc(it.label)}</span></button>`).join('');
  $('#adminLink').classList.toggle('hide',!has('admin')); $('#adminLink').classList.toggle('on',current==='admin');
  $('#adminLink').textContent='⚙ จัดการสิทธิ์ผู้ใช้'+(me.pending>0?' · รออนุมัติ '+me.pending:'')+(me.resetReqs>0?' · ขอรีเซ็ตรหัส '+me.resetReqs:'');
}
$('#nav').onclick = e => { const t=e.target.closest('[data-go]'); if(t) go(t.dataset.go); };
$('#adminLink').onclick = () => go('admin');
function go(key){
  current=key; renderNav();
  const leaf = key==='admin' ? {label:'จัดการสิทธิ์ผู้ใช้',page:'admin'} : findLeaf(key);
  $('#title').textContent=leaf.label; $('#crumb').textContent='';
  // ลิงก์ "ตารางเป้าปี 2027 จากภาพต้นฉบับ" ของระบบเดิมถูกตัดออก: หน้านั้นสร้างจาก Excel จริงและไม่ได้ย้ายมา (ดู README)
  $('#scopeBadge').textContent=''; $('#page').onclick=null;
  ({prospect:renderProspect,budget:renderBudget,admin:renderAdmin})[leaf.page]();
}

// ---------- Login ----------
async function init(){
  $('#userSel').innerHTML='<option value="__other" selected>-</option>';
  const r=await api('/api/me'); if(r.status===200) enter(r.data);
}
$('#loginBtn').onclick=async()=>{
  const un=$('#userSel').value==='__other'?$('#userTxt').value.trim().toLowerCase():$('#userSel').value;
  const r=await api('/api/login','POST',{username:un,password:$('#pw').value});
  if(r.status===200) enter(r.data); else $('#loginErr').textContent=r.data?.error||'เข้าสู่ระบบไม่สำเร็จ';
};
$('#userSel').onchange=()=>{const o=$('#userSel').value==='__other'; $('#userTxt').classList.toggle('hide',!o); $('#pw').value=o?'':'Demo@2027'; if(o)$('#userTxt').focus()};
$('#pw').onkeydown=e=>{if(e.key==='Enter')$('#loginBtn').click()};
$('#toReg').onclick=e=>{e.preventDefault();$('#loginForm').classList.add('hide');$('#regForm').classList.remove('hide');$('#rUser').focus()};
$('#regDone').onclick=()=>{$('#regOk').classList.add('hide');$('#loginForm').classList.remove('hide');$('#userTxt').value=$('#regOkUser').textContent;$('#pw').value='';$('#pw').focus()};
$('#toLogin').onclick=e=>{e.preventDefault();$('#regForm').classList.add('hide');$('#loginForm').classList.remove('hide')};
$('#regBtn').onclick=async()=>{
  const err=$('#regErr'); err.textContent='';
  const username=$('#rUser').value.trim().toLowerCase(), name=$('#rName').value.trim(), password=$('#rPw').value;
  if(password!==$('#rPw2').value){err.textContent='รหัสผ่านและการยืนยันไม่ตรงกัน';return}
  $('#regBtn').disabled=true; const r=await api('/api/register','POST',{username,name,password}); $('#regBtn').disabled=false;
  if(r.status!==200){err.textContent=r.data?.error||'สมัครไม่สำเร็จ';return}
  $('#regOkUser').textContent=username; $('#regForm').classList.add('hide'); $('#regOk').classList.remove('hide');
  ['#rUser','#rName','#rPw','#rPw2'].forEach(s=>$(s).value='');
};
// ลืมรหัสผ่าน: ฝากคำขอให้ผู้ดูแล (ไม่บอกว่ามีชื่อผู้ใช้นี้หรือไม่)
const loginPane=id=>['loginForm','regForm','regOk','fgForm','fgOk'].forEach(x=>$('#'+x).classList.toggle('hide',x!==id));
$('#toForgot').onclick=e=>{e.preventDefault();loginPane('fgForm');$('#fgErr').textContent='';$('#fgUser').value=$('#userTxt').value.trim();$('#fgUser').focus()};
$('#fgBack').onclick=e=>{e.preventDefault();loginPane('loginForm')};
$('#fgUser').onkeydown=e=>{if(e.key==='Enter')$('#fgBtn').click()};
$('#fgBtn').onclick=async()=>{
  const username=$('#fgUser').value.trim().toLowerCase(), err=$('#fgErr'); err.textContent='';
  if(!username){err.textContent='กรุณากรอกชื่อผู้ใช้';$('#fgUser').focus();return}
  $('#fgBtn').disabled=true; const r=await api('/api/forgot-password','POST',{username}); $('#fgBtn').disabled=false;
  if(r.status!==200){err.textContent=r.data?.error||'ส่งคำขอไม่สำเร็จ';return}
  $('#fgOkUser').textContent=username; loginPane('fgOk');
};
$('#fgDone').onclick=()=>{loginPane('loginForm');$('#userTxt').value=$('#fgOkUser').textContent;$('#pw').value='';$('#loginErr').textContent='';$('#pw').focus()};
// เปลี่ยนรหัสผ่าน (ผู้ใช้เปลี่ยนเอง / ถูกบังคับเมื่อผู้ดูแลรีเซ็ตให้)
function pwModal(force){
  const bg=document.createElement('div'); bg.className='modalbg'; const inp='style="width:100%;margin:6px 0 12px;padding:10px"';
  bg.innerHTML=`<div class="modal" style="width:min(420px,100%)"><h2>เปลี่ยนรหัสผ่าน</h2>${force?'<p class="hint">ผู้ดูแลระบบรีเซ็ตรหัสผ่านให้คุณ กรุณาตั้งรหัสใหม่ก่อนใช้งาน</p>':''}
   <label>รหัสผ่านปัจจุบัน${force?' (รหัสชั่วคราว)':''}</label><input id="cpOld" type="password" autocomplete="current-password" ${inp}>
   <label>รหัสผ่านใหม่ (ตั้งอะไรก็ได้ อย่างน้อย 8 ตัว)</label><input id="cpNew" type="password" autocomplete="new-password" ${inp}>
   <label>ยืนยันรหัสผ่านใหม่</label><input id="cpNew2" type="password" autocomplete="new-password" ${inp}>
   <div class="err" id="cpErr"></div><button class="act" id="cpOk">บันทึก</button> <button id="cpNo">${force?'ออกจากระบบ':'ยกเลิก'}</button></div>`;
  document.body.appendChild(bg); ['#cpOld','#cpNew','#cpNew2'].forEach(s=>addEye(bg.querySelector(s)));
  bg.querySelector('#cpNo').onclick=()=>force?$('#out').click():bg.remove();
  bg.querySelector('#cpOk').onclick=async()=>{
    const e=bg.querySelector('#cpErr'); e.style.color='var(--bad)'; e.textContent='';
    const n=bg.querySelector('#cpNew').value; if(n!==bg.querySelector('#cpNew2').value){e.textContent='รหัสผ่านใหม่และการยืนยันไม่ตรงกัน';return}
    const r=await api('/api/me/password','POST',{current:bg.querySelector('#cpOld').value,new:n});
    if(r.status!==200){e.textContent=r.data?.error||'ไม่สำเร็จ';return}
    me.mustChange=false; bg.remove(); if(force) enter(me); else alert('เปลี่ยนรหัสผ่านแล้ว');
  };
  bg.querySelector('#cpOld').focus();
}
$('#pwBtn').onclick=()=>pwModal(false);
// ปุ่มรูปตา: โชว์/ซ่อนรหัสผ่าน
const EYE_ON='<svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M1 12s4-8 11-8 11 8 11 8-4 8-11 8-11-8-11-8z"/><circle cx="12" cy="12" r="3"/></svg>';
const EYE_OFF='<svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M17.94 17.94A10.9 10.9 0 0 1 12 20c-7 0-11-8-11-8a19.8 19.8 0 0 1 5.06-5.94M9.9 4.24A10.9 10.9 0 0 1 12 4c7 0 11 8 11 8a19.8 19.8 0 0 1-3.17 4.19M14.12 14.12a3 3 0 1 1-4.24-4.24"/><line x1="1" y1="1" x2="23" y2="23"/></svg>';
function addEye(inp){
  if(!inp||inp.parentElement.classList.contains('pwwrap')) return;
  const w=document.createElement('span'); w.className='pwwrap'; const cs=getComputedStyle(inp);
  w.style.margin=cs.marginTop+' 0 '+cs.marginBottom; inp.style.margin='0'; inp.parentNode.insertBefore(w,inp); w.appendChild(inp);
  const b=document.createElement('button'); b.type='button'; b.className='eye'; b.innerHTML=EYE_ON; b.title='แสดงรหัสผ่าน'; b.setAttribute('aria-label','แสดง/ซ่อนรหัสผ่าน');
  b.onclick=()=>{const show=inp.type==='password'; inp.type=show?'text':'password'; b.innerHTML=show?EYE_OFF:EYE_ON; b.title=show?'ซ่อนรหัสผ่าน':'แสดงรหัสผ่าน'; inp.focus()};
  w.appendChild(b);
}
['#pw','#rPw','#rPw2'].forEach(s=>addEye($(s)));
$('#out').onclick=async()=>{await api('/api/logout','POST');location.reload()};
function enter(u){
  me=u; $('#loginView').classList.add('hide'); $('#shell').classList.remove('hide');
  if(u.mustChange){ $('#nav').innerHTML=''; $('#page').innerHTML=''; pwModal(true); return }
  $('#meName').textContent=u.name; $('#meRole').textContent=roleLabel(u)+(u.team?' · '+u.team:'');
  loadUi().finally(()=>{ const leaf=firstLeaf(); if(leaf) go(leaf.key); else {$('#nav').innerHTML=''; $('#title').textContent='ไม่มีเมนูที่ใช้งานได้'; $('#page').innerHTML='<div class="box soon"><b>ยังไม่ได้รับสิทธิ์</b>ติดต่อผู้ดูแลระบบเพื่อขอสิทธิ์ใช้งาน</div>'} });
}

// ---------- Prospect Detail ----------
let PM=null, page=1, sort='id', dir='asc';
const F={team:'All',month:'All',prob:'All',status:'All',products:'All',sales:'All',q:'',due:'All',effYear:'All',effMonth:'All'};
let TODAY='';const addDays=n=>{const x=new Date();x.setDate(x.getDate()+n);return x.getFullYear()+'-'+String(x.getMonth()+1).padStart(2,'0')+'-'+String(x.getDate()).padStart(2,'0')};
const stageCls=p=>p<0?'sNA':'s'+Math.round(p*100);
const stageOption=v=>v.value<0?"nonactive · พักติดตาม":v.label+" — "+v.stage;
let prospectDensity="compact";
const probLabel=p=>{const x=PM.probabilities.find(v=>Math.abs(v.value-p)<1e-9);return x?stageOption(x):p};
const opt=(arr,cur,all='All')=>`<option value="All">${all}</option>`+arr.map(v=>{const val=typeof v==='object'?v.value:v,lab=typeof v==='object'?v.label:v;return `<option value="${esc(val)}" ${String(val)===String(cur)?'selected':''}>${esc(lab)}</option>`}).join('');
let pTab=null, DT='All', DY='All', DM='All';   // ตัวกรองหน้าภาพรวม: ทีม / ปีและเดือนของ Eff. Date
const refreshView=()=>({today:renderToday,dash:renderDash,list:loadP})[pTab]();
// ชนิดคอลัมน์ของไฟล์ Export Prospect (คอลัมน์ที่ไม่ระบุ = Text รวมเบอร์โทร/เลขผู้เสียภาษี เพื่อไม่ให้เลข 0 นำหน้าหาย)
const P_XCOLS={'Month':{t:'plain'},'Company (TH)':{t:'text',w:34},'Company (Eng)':{t:'text',w:30},'Address (TH)':{t:'text',w:30},'Address (Eng)':{t:'text',w:30},'Eff. Date':{t:'date'},'Member':{t:'int'},'EST Premium':{t:'money'},'Comm. %':{t:'pct'},'EST Comm.':{t:'money'},'Insurer - Quotations':{t:'text',w:22},'% Probability':{t:'pct0',w:14},'Stage':{t:'text',w:20},'Remark / Action':{t:'text',w:40},'Next Action':{t:'text',w:28},'Next Date':{t:'date'},'Reason':{t:'text',w:26},'Reason Detail':{t:'text',w:34},'FC Prem':{t:'money'},'FC Comm.':{t:'money'},'Bookingdate':{t:'date'},'Lost To Broker':{t:'text',w:26},'Win-back Date':{t:'date'},'Renewed From':{t:'text',w:14}};
const xname=n=>{const d=new Date(),z=v=>String(v).padStart(2,'0'); return `${n}-${z(d.getDate())}-${z(d.getMonth()+1)}-${d.getFullYear()}.xlsx`};
async function renderProspect(){
  const r=await api('/api/prospects/meta'); if(r.status!==200){$('#page').innerHTML=`<div class="box err">${esc(r.data?.error||'เปิดไม่ได้')}</div>`;return}
  PM=r.data; page=1;
  if(isExec(me.role)&&!PM.teams.length){$('#scopeBadge').textContent='ขอบเขตข้อมูล: ยังไม่มีทีม'; $('#page').innerHTML=NO_TEAM; return}
  const PT=uiItems('prospect',[['today','งานวันนี้'],['dash','ภาพรวม'],['list','รายการทั้งหมด']]).map(i=>[i.key,i.label]);
  if(!pTab) pTab = uiCustom('prospect') ? PT[0][0] : isSales(me.role) ? 'today' : 'dash';
  $('#page').innerHTML=`<div class="ptabs" id="ptabs">${PT.map(([k,l])=>`<button type="button" data-pt="${k}" class="${pTab===k?'on':''}">${esc(l)}</button>`).join('')}</div><div id="pview"></div>`;
  $('#ptabs').onclick=e=>{const b=e.target.closest('[data-pt]'); if(b && b.dataset.pt!==pTab){pTab=b.dataset.pt; renderProspect()}};
  ({today:renderToday,dash:renderDash,list:renderProspectList})[pTab]();
}
const dueBadge=(p)=>{ if(!p.nextDate) return p.probability>0?'<span class="due none">ยังไม่ตั้งวัน</span>':''; const diff=Math.round((new Date(p.nextDate)-new Date(TODAY))/864e5);
  return (diff<0?`<span class="due over">เลยกำหนด ${-diff} วัน</span>`:diff===0?'<span class="due today">วันนี้</span>':`<span class="due soon${diff<=7?' wk':''}">อีก ${diff} วัน</span>`)+` <span class="hint">${esc(dmy(p.nextDate))}</span>`};
const scopeText=()=>me.role==='Admin'||me.seesAll?'ทุกทีม':isExec(me.role)?`ทีมที่ได้รับสิทธิ์${PM&&PM.teams?' ('+PM.teams.join(', ')+')':''}`:me.role==='M'?`ทีม ${me.team}`:`เฉพาะของ ${me.name}`;
// ---------- งานวันนี้ ----------
async function renderToday(){
  const r=await api('/api/prospects/today'); const v=$('#pview'); if(!v) return;
  if(r.status!==200){v.innerHTML=`<div class="box err">${esc(r.data?.error||'โหลดไม่สำเร็จ')}</div>`;return}
  const d=r.data; TODAY=d.today; $('#scopeBadge').textContent='ขอบเขตข้อมูล: '+scopeText();
  const wb=d.groups.winback||[], nWb=d.counts.winback||0, all=[...d.groups.overdue,...d.groups.today,...d.groups.week,...wb]; window._items=Object.fromEntries(all.map(p=>[p.id,p]));
  const who=isSales(me.role)?'ของฉัน':me.role==='M'?'ของทีม '+me.team:isExec(me.role)&&!me.seesAll?'ของทีมที่ได้รับสิทธิ์':'ของทุกทีม';
  const card=(p,cls)=>`<div class="tk ${cls}"><div class="tk-h"><b>${esc(p.company)}</b><span class="tag ${stageCls(p.probability)}">${esc(p.probability<0?'Non-active':Math.round(p.probability*100)+'%')}</span></div>
    <div class="tk-m">${!isSales(me.role)?esc(p.sales)+' · ':''}${esc(p.products)} · ${esc(p.status)} · EST ${thb(p.estPremium)}${p.effDate?' · Eff. '+esc(dmy(p.effDate)):''}</div>
    ${(p.contactTh||p.contactEn||p.tel||p.mobile)?`<div class="tk-m">${esc([[p.contactTh,p.contactEn].filter(Boolean).join(' / '),p.tel?'Tel '+p.tel:'',p.mobile].filter(Boolean).join(' · '))}</div>`:''}
    <div class="tk-n">${dueBadge(p)}${p.nextAction?` <span>${esc(p.nextAction)}</span>`:''}</div>
    ${p.remark?`<div class="tk-m">“${esc(p.remark)}”</div>`:''}
    <div class="tk-a"><span class="lbl">ตั้งวันติดตามใหม่:</span>${[3,7,14].map(n=>`<button type="button" class="snz" data-snz="${n}" data-id="${esc(p.id)}">+${n} วัน</button>`).join('')}<button type="button" class="act go" data-edit="${esc(p.id)}">อัปเดต</button></div></div>`;
  const sec=(k,title,cls,list,more)=>list.length?`<div class="tkh ${cls}">${title}<span class="n">${d.counts[k]}</span></div><div class="tklist">${list.map(p=>card(p,cls)).join('')}</div>${d.counts[k]>list.length?`<p class="hint">แสดง ${list.length} จาก ${d.counts[k]} รายการ — ดูทั้งหมดที่แท็บ "รายการทั้งหมด"</p>`:''}`:'';
  // ลูกค้าที่ไม่ต่ออายุและถึงเวลาตามกลับ (ระยะที่ 14)
  const wbCard=p=>`<div class="tk wb"><div class="tk-h"><b>${esc(p.company)}</b><span class="tag ${stageCls(0)}">${p.status==='Renew Business'?'ไม่ต่ออายุ':'Lose'}</span></div>
    <div class="tk-m">${!isSales(me.role)?esc(p.sales)+' · ':''}${esc(p.products)} · EST ${thb(p.estPremium)} · Eff. ${esc(dmy(p.effDate))||'—'}</div>
    <div class="tk-m">เหตุผล: ${esc(p.reason||'ไม่ระบุ')}${p.reasonNote?' — '+esc(p.reasonNote):''}${p.lostTo?' · ย้ายไป <b>'+esc(p.lostTo)+'</b>':''}</div>
    ${(p.contactTh||p.contactEn||p.tel||p.mobile)?`<div class="tk-m">${esc([[p.contactTh,p.contactEn].filter(Boolean).join(' / '),p.tel?'Tel '+p.tel:'',p.mobile].filter(Boolean).join(' · '))}</div>`:''}
    <div class="tk-n">วันตามกลับ ${esc(dmy(p.winbackDate))}</div>
    <div class="tk-a"><span class="lbl">เลื่อนวันตามกลับ:</span>${[7,30,90].map(n=>`<button type="button" class="snz" data-wbz="${n}" data-id="${esc(p.id)}">+${n} วัน</button>`).join('')}${p.canEdit&&p.effDate?`<button type="button" class="act go" data-renew="${esc(p.id)}">เสนอใหม่ปีถัดไป</button>`:''}<button type="button" class="sec" data-edit="${esc(p.id)}">ดู/แก้ไข</button></div></div>`;
  const wbSec=nWb?`<div class="tkh wb">ถึงเวลาตามลูกค้ากลับ<span class="n">${nWb}</span></div><div class="tklist">${wb.map(wbCard).join('')}</div>`:'';
  const total=d.counts.overdue+d.counts.today+d.counts.week;
  v.innerHTML=`<p class="scope">งานติดตาม${who}</p>
   <div class="sumcards"><div class="card over"><div class="l">เลยกำหนด</div><div class="v">${d.counts.overdue}</div></div><div class="card today"><div class="l">ถึงกำหนดวันนี้</div><div class="v">${d.counts.today}</div></div>
    <div class="card"><div class="l">ภายใน 7 วัน</div><div class="v">${d.counts.week}</div></div></div>
   <div id="tkErr" class="err"></div>
   ${total===0&&nWb?'':total===0?'<div class="box empty"><b>ไม่มีงานค้างติดตาม 🎉</b>ไม่มีดีลที่เลยกำหนด ถึงกำหนดวันนี้ หรือภายใน 7 วัน</div>':
     sec('overdue','เลยกำหนด','over',d.groups.overdue)+sec('today','ถึงกำหนดวันนี้','today',d.groups.today)+sec('week','ภายใน 7 วัน','wk',d.groups.week)}${wbSec}`;
  v.onclick=async e=>{const b=e.target.closest('button'); if(!b) return;
    if(b.dataset.edit) return openForm(window._items[b.dataset.edit]);
    if(b.dataset.renew) return openForm(renewDraft(window._items[b.dataset.renew]));
    if(b.dataset.snz||b.dataset.wbz){ const p=window._items[b.dataset.id]; b.disabled=true;
      const rr=await api('/api/prospects/'+encodeURIComponent(p.id),'PUT',{...p,...(b.dataset.snz?{nextDate:addDays(+b.dataset.snz)}:{winbackDate:addDays(+b.dataset.wbz)}),updatedAt:p.updatedAt??''});
      if(rr.status===200) renderToday(); else {$('#tkErr').textContent=rr.data?.error||('บันทึกไม่สำเร็จ ('+rr.status+')'); b.disabled=false} } };
}
// ---------- ภาพรวม (Dashboard) ----------
const fm=n=>Math.abs(n)>=1e6?(n/1e6).toLocaleString('en-US',{maximumFractionDigits:1})+'M':Math.abs(n)>=1e3?(n/1e3).toFixed(0)+'K':num(n);
const thbM=n=>'฿'+fm(n);
// กราฟ Pipeline และ EST รายเดือน (แท็บรายการทั้งหมด ใต้สรุปรายเดือน) ใช้ตัวกรองเดียวกับรายการ
function chartsHTML(d){
  const maxS=Math.max(1,...d.stages.map(s=>s.estPremium)), maxM=Math.max(1,...d.months.map(m=>m.estPremium));
  const stageRows=d.stages.map(s=>`<div class="frow ${s.value===1?'s100':s.value===0?'s0':s.value<0?'sNA':''}"><div class="nm">${esc(s.label==='N/A'?'Non-active':s.label)}<small>${esc(s.stage)}</small></div><div><div class="bw"><i style="width:${Math.max(s.deals?2:0,s.estPremium/maxS*100)}%"></i></div></div><div class="vl"><b>${num(s.deals)}</b> ดีล<br><span class="hint">${fm(s.estPremium)}</span></div></div>`).join('');
  const mName=m=>/^\d{4}-\d\d$/.test(m)?my(m):'ไม่ระบุ';
  const monthCols=d.months.map(m=>`<div class="mc" title="${mName(m.month)}: EST ${num(m.estPremium)} · Won ${num(m.wonPremium)} · ${num(m.deals)} ดีล"><div class="v">${fm(m.estPremium)}</div><div class="bar2" style="height:${Math.max(2,m.estPremium/maxM*130)}px"><i style="height:${m.estPremium?Math.min(100,m.wonPremium/m.estPremium*100):0}%"></i></div><div class="m">${mName(m.month)}</div></div>`).join('');
  return `<div class="dgrid"><div class="box"><h3>Pipeline ตามสถานะ</h3>${stageRows}<p class="note">แถบ = EST Premium ของแต่ละสถานะ · ตัวเลขขวา = จำนวนดีลและยอด EST</p></div>
    <div class="box"><h3>EST Premium รายเดือน (ตาม Eff. Date)</h3><div class="mchart">${monthCols||'<div class="empty">ไม่มีข้อมูล</div>'}</div><div class="lg"><span>EST Premium</span><span class="w">ส่วนที่ Won แล้ว</span></div></div></div>`;
}
// สรุปการต่ออายุ (หน้าภาพรวม) นับเฉพาะเคส Status = Renew Business
function renewalHTML(w,by){
  const t=w?.total; if(!t||t.renewed+t.lost+t.pending===0) return '';
  const pc=x=>x==null?'—':x+'%', maxR=Math.max(1,...w.reasons.map(x=>x.deals));
  const row=(x,b)=>`<tr${b?' class="tot"':''}><td>${b?'<b>รวม</b>':esc(x.name)}</td><td class="n">${num(x.renewed)}</td><td class="n">${num(x.lost)}</td><td class="n">${num(x.pending)}</td><td class="n"><b>${pc(x.rate)}</b></td><td class="n">${num(x.renewedEst)}</td><td class="n">${num(x.lostEst)}</td></tr>`;
  return `<div class="box" id="renewBox"><h3>การต่ออายุ (เฉพาะ Renew Business)</h3><div class="tbl"><table><tr><th>${by==='team'?'Team':'Sales'}</th><th class="n">ต่อแล้ว</th><th class="n">ไม่ต่อ</th><th class="n">กำลังติดตาม</th><th class="n">อัตราต่ออายุ</th><th class="n">เบี้ยที่ต่อได้</th><th class="n">เบี้ยที่เสียไป</th></tr>${w.by.map(x=>row(x)).join('')}${row(t,true)}</table></div>
    <p class="note">อัตราต่ออายุ = ต่อแล้ว (Won) ÷ (ต่อแล้ว + ไม่ต่อ (Lose)) ไม่รวมเคสที่กำลังติดตาม</p></div>
   ${t.lost?`<div class="dgrid"><div class="box" id="lostWhy"><h3>เหตุผลที่ไม่ต่ออายุ</h3>${w.reasons.map(x=>`<div class="frow s0"><div class="nm">${esc(x.name)}</div><div><div class="bw"><i style="width:${x.deals/maxR*100}%"></i></div></div><div class="vl"><b>${num(x.deals)}</b> เคส<br><span class="hint">${fm(x.est)}</span></div></div>`).join('')}</div>
    <div class="box" id="lostTo"><h3>ย้ายไป Broker ไหน</h3>${w.brokers.length?`<div class="tbl"><table><tr><th>Broker</th><th class="n">เคส</th><th class="n">เบี้ยที่เสียไป</th></tr>${w.brokers.map(x=>`<tr><td>${esc(x.name)}</td><td class="n">${num(x.deals)}</td><td class="n">${num(x.est)}</td></tr>`).join('')}</table></div>`:'<p class="hint">ยังไม่มีเคสที่ระบุชื่อ Broker</p>'}</div></div>`:''}`;
}
async function renderDash(){
  const v=$('#pview'); if(!v) return;
  const r=await api('/api/prospects/dashboard?'+new URLSearchParams({team:DT,effYear:DY,effMonth:DM})); if(r.status!==200){v.innerHTML=`<div class="box err">${esc(r.data?.error||'โหลดไม่สำเร็จ')}</div>`;return}
  const d=r.data,k=d.kpi; $('#scopeBadge').textContent='ขอบเขตข้อมูล: '+scopeText()+(wide()&&DT!=='All'?` · ${DT}`:'');
  const years=[...new Set([...(d.years||[]),...(DY==='All'?[]:[+DY])])].sort((a,b)=>a-b), effOn=DY!=='All'||DM!=='All';
  const filt=`<div class="filters" id="dFilt" style="margin-bottom:14px">${wide()&&PM.teams.length>1?`<div><label for="dTeam">Team</label><select id="dTeam">${opt(PM.teams,DT)}</select></div>`:''}
    <div><label for="dYear">ปี (Eff. Date)</label><select id="dYear">${opt(years,DY,'ทุกปี')}</select></div>
    <div><label for="dMonth">เดือน (Eff. Date)</label><select id="dMonth">${opt(MTH.map((m,i)=>({value:i+1,label:m})),DM,'ทุกเดือน')}</select></div>
    ${effOn?'<button type="button" class="sec" id="dClr">ล้างตัวกรองวันที่</button>':''}</div>${effOn&&d.noEff?`<p class="note">ไม่รวม ${num(d.noEff)} เคสที่ยังไม่ใส่ Eff. Date</p>`:''}`;
  const bd=d.breakdown.length?`<div class="box"><h3>${d.by==='team'?'แยกตามทีม':'แยกตามเซลส์'}</h3><div class="tbl"><table><tr><th>${d.by==='team'?'Team':'Sales'}</th><th class="n">Deals</th><th class="n">EST Premium</th><th class="n">FC Premium</th><th class="n">FC Comm.</th><th class="n">Won</th><th class="n">Win rate</th><th class="n">เลยกำหนด</th></tr>`+
    d.breakdown.map(b=>`<tr><td>${esc(b.name)}</td><td class="n">${num(b.deals)}</td><td class="n">${num(b.estPremium)}</td><td class="n">${num(b.fcPremium)}</td><td class="n">${num(b.fcComm)}</td><td class="n">${num(b.won)}</td><td class="n">${b.winRate==null?'—':b.winRate+'%'}</td><td class="n">${b.overdue?`<span class="due over">${b.overdue}</span>`:'0'}</td></tr>`).join('')+`</table></div></div>`:'';
  v.innerHTML=`${filt}<div class="sumcards">
    <div class="card"><div class="l">Deals ทั้งหมด</div><div class="v">${num(k.deals)}</div><div class="csub">กำลังดำเนินการ ${num(k.openDeals)} · Non-active ${num(k.nonActive)}</div></div>
    <div class="card"><div class="l">EST Premium</div><div class="v" title="${thb(k.estPremium)}">${thbM(k.estPremium)}</div></div>
    <div class="card"><div class="l">FC Premium</div><div class="v" title="${thb(k.fcPremium)}">${thbM(k.fcPremium)}</div><div class="csub">Won ${fm(k.wonPremium)} + Pipeline ถ่วงน้ำหนัก ${fm(k.openFcPremium)}</div></div>
    <div class="card"><div class="l">FC Comm.</div><div class="v" title="${thb(k.fcComm)}">${thbM(k.fcComm)}</div></div>
    <div class="card"><div class="l">Win rate</div><div class="v">${k.winRate==null?'—':k.winRate+'%'}</div><div class="csub">Won ${num(k.wonDeals)} / Lose ${num(k.loseDeals)}</div></div>
    <div class="card over act-card" data-gol="overdue"><div class="l">งานเลยกำหนด</div><div class="v">${num(k.overdue)}</div><div class="csub">แตะเพื่อดูรายการ</div></div></div>
   ${bd}
   ${renewalHTML(d.renewal,d.by)}
   <p class="note">วิธีคิด: FC Premium = EST Premium × %Probability (Non-active นับ 0) และ FC Comm. = EST Comm. × %Probability — <b>คำนวณจากสูตรนี้เสมอ ไม่ใช้ค่า FC ที่พิมพ์ใน Excel</b> · Win rate = Won ÷ (Won + Lose) นับตามจำนวนดีล ไม่รวมดีลที่ยังเปิดอยู่และ Non-active</p>`;
  if($('#dTeam')) $('#dTeam').onchange=e=>{DT=e.target.value; renderDash()};
  $('#dYear').onchange=e=>{DY=e.target.value; renderDash()}; $('#dMonth').onchange=e=>{DM=e.target.value; renderDash()};
  if($('#dClr')) $('#dClr').onclick=()=>{DY=DM='All'; renderDash()};
  v.onclick=e=>{const c=e.target.closest('[data-gol]'); if(c){F.due=c.dataset.gol; F.effYear=DY; F.effMonth=DM; if(wide()&&DT!=='All') F.team=DT; pTab='list'; renderProspect()}};
}
function renderProspectList(){
  const teamSel = PM.teams.length>1 ? `<div><label>Team</label><select data-f="team">${opt(PM.teams,F.team)}</select></div>` : `<div><label>Team</label><select disabled><option>${esc(PM.teams[0])}</option></select></div>`;
  const salesSel = isSales(me.role) ? `<div><label>Sales</label><select disabled><option>${esc(me.name)}</option></select></div>` : `<div><label>Sales</label><select data-f="sales">${opt(PM.sales.filter(s=>F.team==='All'||s.team===F.team).map(s=>s.name),F.sales)}</select></div>`;
  $('#pview').innerHTML=`<p class="scope" id="scope"></p><div class="cards" id="kpi"></div><div class="duebar" id="dueBar"></div><div class="mobbar mobonly"><button type="button" class="sec" id="ftoggle">ตัวกรอง ▾</button><button type="button" class="act" id="addM">+ เพิ่ม Prospect</button></div>
   <div class="box" id="fbox"><div class="filters" id="filters">${teamSel}
     <div><label>Month</label><select data-f="month">${opt(PM.months.map(m=>({value:m,label:m==='TBA'?'TBA':new Date(2027,+m-1,1).toLocaleString('en',{month:'short'})+' ('+m+')'})).concat([{value:'(blank)',label:'(ไม่ระบุ)'}]),F.month)}</select></div>
     <div><label>% Probability / Stage</label><select data-f="prob">${opt(PM.probabilities.map(p=>({value:p.value,label:stageOption(p)})),F.prob)}</select></div>
     <div><label>Status</label><select data-f="status">${opt(PM.statuses,F.status)}</select></div>
     <div><label>Products</label><select data-f="products">${opt(PM.productsAll||PM.products,F.products)}</select></div>
     ${salesSel}
     <div><label for="fEffY">ปี (Eff. Date)</label><select id="fEffY" data-f="effYear">${opt(F.effYear==='All'?[]:[+F.effYear],F.effYear,'ทุกปี')}</select></div>
     <div><label for="fEffM">เดือน (Eff. Date)</label><select id="fEffM" data-f="effMonth">${opt(MTH.map((m,i)=>({value:i+1,label:m})),F.effMonth,'ทุกเดือน')}</select></div>
     <div><label>ค้นหา (บริษัท/ผู้ติดต่อ/Tax ID/Remark)</label><input data-f="q" value="${esc(F.q)}" placeholder="พิมพ์เพื่อค้นหา"></div>
     <button class="sec" id="clr">ล้างตัวกรอง</button><span style="flex:1"></span>
     ${PM.canExport?'<button class="sec" id="exp">Export Excel</button>':''}<button class="act" id="add">+ เพิ่ม Prospect</button></div></div>
   <details class="box"><summary><b>สรุปรายเดือน</b> <span class="hint">(ตามตัวกรองทั้งหมด ยกเว้น Month)</span></summary><div id="monBody"></div></details>
   <div id="pcharts"></div>
   <div class="box"><div class="prospect-table-head"><h3>รายการ Prospect</h3><label>คอลัมน์ที่แสดง<select id="density"><option value="compact">ติดตามงาน</option><option value="full">ทุกคอลัมน์</option></select></label></div><div class="tbl" id="ptblWrap"><table id="tbl"></table></div><div class="pcards" id="pcards"></div><div class="pager" id="pager"></div><div class="err" id="listErr"></div></div>`;
  const density = $('#density');
  density.value = prospectDensity;
  const setColumns = () => {
    prospectDensity = density.value;
    $('#tbl').classList.toggle('compact', prospectDensity === 'compact');
  };
  setColumns();
  density.onchange = setColumns;
  $('#filters').onchange=e=>{const k=e.target.dataset.f; if(!k) return; F[k]=e.target.value; if(k==='team'){F.sales='All'; const s=document.querySelector('[data-f="sales"]'); if(s) s.innerHTML=opt(PM.sales.filter(x=>F.team==='All'||x.team===F.team).map(x=>x.name),'All')} page=1; loadP()};
  let tm; $('#filters').oninput=e=>{if(e.target.dataset.f==='q'){F.q=e.target.value;clearTimeout(tm);tm=setTimeout(()=>{page=1;loadP()},300)}};
  $('#clr').onclick=()=>{Object.assign(F,{team:'All',month:'All',prob:'All',status:'All',products:'All',sales:'All',q:'',due:'All',effYear:'All',effMonth:'All'});renderProspect()};
  $('#add').onclick=()=>openForm(null); $('#addM').onclick=()=>openForm(null);
  if(matchMedia('(max-width:800px)').matches && F.team==='All' && F.month==='All' && F.prob==='All' && F.status==='All' && F.products==='All' && F.sales==='All' && F.effYear==='All' && F.effMonth==='All' && !F.q) $('#fbox').classList.add('collapsed');
  $('#ftoggle').onclick=()=>$('#fbox').classList.toggle('collapsed');
  $('#dueBar').onclick=e=>{const b=e.target.closest('[data-due]'); if(!b) return; F.due=b.dataset.due; page=1; loadP()};
  if($('#exp')) $('#exp').onclick=async()=>{ const r=await fetch('/api/prospects/export.csv?'+qs(),{headers:H});
    if(!r.ok){let d=null;try{d=await r.json()}catch{} $('#listErr').textContent=d?.error||('Export ไม่สำเร็จ ('+r.status+')');return}
    const [hd,...rows]=SFXlsxOut.parseCsv(await r.text());
    await SFXlsxOut.download(xname('prospects'),[{name:'Prospect',cols:hd.map(h=>({h,...(P_XCOLS[h]||{t:'text'})})),rows}])};
  loadP();
}
const bookCell=p=>p.probability!==1?'':p.bookingDate?esc(dmy(p.bookingDate)):'<span class="due none">ยังไม่ใส่</span>';
const canRenew=p=>p.canEdit&&p.effDate&&!p.renewedTo;
const renewBtns=p=>canRenew(p)?` <button type="button" class="sec rn" data-renew="${esc(p.id)}">${p.probability===0?'เสนอใหม่ปีถัดไป':'ต่ออายุ'}</button>${p.probability===0?'':` <button type="button" class="sec rn" data-norenew="${esc(p.id)}">ไม่ต่ออายุ</button>`}`:'';
const renewInfo=p=>(p.renewedFrom?`<div class="nxa">ต่อจากเคส ${esc(p.renewedFrom)}</div>`:'')+(p.renewedTo?`<div class="nxa">เคสปีถัดไป: ${esc(p.renewedTo)}</div>`:'');
function nextCell(p){
  let h='';
  if(p.tracked){
    if(!p.nextDate) h=p.probability>0?'<span class="due none">ยังไม่ตั้งวัน</span>':'';
    else{ const diff=Math.round((new Date(p.nextDate)-new Date(TODAY))/864e5);
      h=diff<0?`<span class="due over">เลยกำหนด ${-diff} วัน</span>`:diff===0?'<span class="due today">วันนี้</span>':`<span class="due soon${diff<=7?' wk':''}">อีก ${diff} วัน</span>`;
      h+=` <span class="hint">${esc(dmy(p.nextDate))}</span>`; }
  }
  if(p.nextAction) h+=`<div class="nxa" title="${esc(p.nextAction)}">${esc(p.nextAction)}</div>`;
  const rs=p.reason?p.reason+(p.reasonNote?' — '+p.reasonNote:''):'';
  if(rs) h+=`<div class="nxa" title="${esc(rs)}">เหตุผล: ${esc(rs)}</div>`;
  if(p.lostTo) h+=`<div class="nxa" title="${esc(p.lostTo)}">ย้ายไป: ${esc(p.lostTo)}</div>`;
  if(p.winbackDate) h+=`<div class="nxa">ตามกลับ ${esc(dmy(p.winbackDate))}</div>`;
  return h;
}
const qs=()=>new URLSearchParams({...F,sort,dir,page,pageSize:50}).toString();
let chartSeq=0;
async function loadCharts(){
  const n=++chartSeq, r=await api('/api/prospects/dashboard?'+new URLSearchParams(F)), box=$('#pcharts'); if(!box||n!==chartSeq) return;
  if(r.status!==200){box.innerHTML=`<div class="box err">${esc(r.data?.error||'โหลดกราฟไม่สำเร็จ')}</div>`;return}
  const d=r.data; box.innerHTML=chartsHTML(d);
  const years=[...new Set([...(d.years||[]),...(F.effYear==='All'?[]:[+F.effYear])])].sort((a,b)=>a-b);
  $('#fEffY').innerHTML=opt(years,F.effYear,'ทุกปี'); $('#fEffM').value=F.effMonth;
}
// keepCharts = เปลี่ยนแค่การเรียงหรือหน้า ข้อมูลในกราฟไม่เปลี่ยน
async function loadP(keepCharts){
  if(keepCharts!==true) loadCharts();
  const r=await api('/api/prospects?'+qs()); if(r.status!==200){$('#listErr').textContent='โหลดข้อมูลไม่สำเร็จ ('+r.status+')';return}
  const d=r.data;
  $('#scopeBadge').textContent='ขอบเขตข้อมูล: '+scopeText();
  const effT=[F.effMonth!=='All'?MTH[F.effMonth-1]:'',F.effYear!=='All'?F.effYear:''].filter(Boolean).join(' ');
  $('#scope').innerHTML=`พบ ${d.total} รายการตามตัวกรอง${effT?` · เฉพาะ Eff. Date ${esc(effT)} <button type="button" class="sec" id="effClr">แสดงทุกช่วง</button>`:''}`;
  if(effT) $('#effClr').onclick=()=>{F.effYear=F.effMonth='All'; page=1; loadP()};
  TODAY=d.today; const du=d.due;
  $('#dueBar').innerHTML='<span>งานที่ต้องติดตาม:</span>'+[['All','ทั้งหมด',null,''],['overdue','เลยกำหนด',du.overdue,'over'],['today','ถึงกำหนดวันนี้',du.today,'today'],['week','ภายใน 7 วัน',du.week,''],['nodate','ยังไม่ตั้งวันติดตาม',du.nodate,'']]
    .map(([k,l,n,c])=>`<button class="chipb ${F.due===k?'on':''} ${c}" data-due="${k}">${l}${n==null?'':` <b>${n}</b>`}</button>`).join('');
  $('#kpi').innerHTML=[['Deals',num(d.kpi.deals)+(d.kpi.nonActive?` <span class="hint">(Non-active ${d.kpi.nonActive})</span>`:'')],['EST Premium',thb(d.kpi.estPremium)],['FC Premium (ถ่วงน้ำหนัก %)',thb(d.kpi.fcPremium)],['FC Comm.',thb(d.kpi.fcComm)]].map(k=>`<div class="card"><div class="l">${k[0]}</div><div class="v">${k[1]}</div></div>`).join('');
  $('#monBody').innerHTML='<table><tr><th>Month</th><th class="n">Deals</th><th class="n">EST Premium</th><th class="n">FC Premium</th><th class="n">FC Comm.</th></tr>'+d.monthly.filter(m=>m.deals>0).map(m=>`<tr><td>${esc(m.month)}</td><td class="n">${num(m.deals)}</td><td class="n">${num(m.estPremium)}</td><td class="n">${num(m.fcPremium)}</td><td class="n">${num(m.fcComm)}</td></tr>`).join('')+'</table>';
  const th=(k,l,cls='')=>`<th class="${cls}" ${k?`data-s="${k}" style="cursor:pointer"`:''}>${l}${sort===k?(dir==='asc'?' ▲':' ▼'):''}</th>`;
  $('#tbl').innerHTML=`<tr>${th('team','Team')}<th>Month</th>${th('company','Company (TH / Eng)')}<th>Business Type</th><th>Contact Person</th><th>Tel</th><th>Mobile</th><th>Tax ID</th><th>Address</th><th>Products</th><th>Status</th><th>Sales</th><th>Eff. Date</th><th class="n">Member</th>${th('estPremium','EST Premium','n')}<th class="n">Comm.%</th><th class="n">EST Comm.</th><th>Insurer - Quotations</th>${th('probability','% Probability')}<th>Remark / Action</th>${th('nextDate','ติดตามถัดไป')}<th class="n fc">FC Prem</th><th class="n fc">FC Comm.</th><th>Insurer</th><th>Bookingdate</th><th></th></tr>`+
   (d.items.length?d.items.map(p=>`<tr><td>${esc(p.team)}</td><td>${esc(p.month)}</td><td class="co" title="${esc(p.company+(p.companyEn?' / '+p.companyEn:''))}">${esc(p.company)}${p.companyEn?`<div class="nxa">${esc(p.companyEn)}</div>`:''}${renewInfo(p)}</td>
     <td class="co" title="${esc(p.businessType)}">${esc(p.businessType)}</td><td>${esc(p.contactTh)}${p.contactEn?`<div class="nxa">${esc(p.contactEn)}</div>`:''}</td><td>${esc(p.tel)}</td><td>${esc(p.mobile)}</td><td>${esc(p.taxId)}</td>
     <td class="co" title="${esc([p.addressTh,p.addressEn].filter(Boolean).join('\n'))}">${esc(p.addressTh)}${p.addressEn?`<div class="nxa">${esc(p.addressEn)}</div>`:''}</td><td>${esc(p.products)}</td><td>${esc(p.status)}</td><td>${esc(p.sales)}</td><td>${esc(dmy(p.effDate))}</td><td class="n">${num(p.members)}</td>
     <td class="n">${num(p.estPremium)}</td><td class="n">${(p.commPct*100).toFixed(1)}%</td><td class="n">${num(p.estComm)}</td><td>${esc((p.insurerQuot||[]).join(' / '))}</td>
     <td>${p.canEdit?`<select data-prob="${esc(p.id)}" class="tag ${stageCls(p.probability)}">${PM.probabilities.map(v=>`<option value="${v.value}" ${v.value===p.probability?'selected':''}>${esc(stageOption(v))}</option>`).join('')}</select>`:`<span class="tag ${stageCls(p.probability)}">${esc(probLabel(p.probability))}</span>`}</td>
     <td class="co" title="${esc(p.remark)}">${esc(p.remark)}</td><td>${nextCell(p)}</td><td class="n fc">${num(p.fcPrem)}</td><td class="n fc">${num(p.fcComm)}</td><td>${esc(p.insurer||'')}</td><td>${bookCell(p)}</td>
     <td>${p.canEdit?`<button class="sec" data-edit="${esc(p.id)}">แก้ไข</button>`:''}${p.canDelete?` <button class="sec" data-del="${esc(p.id)}">ลบ</button>`:''}${renewBtns(p)}</td></tr>`).join(''):'<tr><td colspan="26" class="hint">ไม่พบรายการตามตัวกรอง</td></tr>');
  $('#pcards').innerHTML=d.items.length?d.items.map(p=>`<div class="pc"><div class="pc-h"><b>${esc(p.company)}</b><span class="hint">${esc(p.team)}${!isSales(me.role)?' · '+esc(p.sales):''}</span></div>
    ${p.companyEn?`<div class="pc-m">${esc(p.companyEn)}</div>`:''}${renewInfo(p)}
    <div class="pc-m">${esc(p.products)} · ${esc(p.status)}${p.month?' · เดือน '+esc(p.month):''}${p.businessType?'<br>ธุรกิจ: '+esc(p.businessType):''}<br>EST ${thb(p.estPremium)} · FC ${thb(p.fcPrem)}${p.probability===1?'<br>Bookingdate: '+bookCell(p):''}</div>
    ${(p.contactTh||p.contactEn||p.tel||p.mobile||p.taxId||p.addressTh||p.addressEn)?`<div class="pc-m">${[p.contactTh,p.contactEn].filter(Boolean).length?'ผู้ติดต่อ: '+esc([p.contactTh,p.contactEn].filter(Boolean).join(' / '))+'<br>':''}${p.tel?'Tel: <a href="tel:'+esc(p.tel)+'">'+esc(p.tel)+'</a>':''}${p.tel&&p.mobile?' · ':''}${p.mobile?'Mobile: <a href="tel:'+esc(p.mobile)+'">'+esc(p.mobile)+'</a>':''}${(p.tel||p.mobile)&&p.taxId?'<br>':''}${p.taxId?'Tax ID: '+esc(p.taxId):''}${p.addressTh||p.addressEn?'<br>ที่อยู่: '+esc([p.addressTh,p.addressEn].filter(Boolean).join(' / ')):''}</div>`:''}
    <div class="pc-s">${p.canEdit?`<select data-prob="${esc(p.id)}" class="tag ${stageCls(p.probability)}">${PM.probabilities.map(v=>`<option value="${v.value}" ${v.value===p.probability?'selected':''}>${esc(stageOption(v))}</option>`).join('')}</select>`:`<span class="tag ${stageCls(p.probability)}">${esc(probLabel(p.probability))}</span>`}${nextCell(p)}</div>
    ${p.remark?`<div class="pc-m">“${esc(p.remark)}”</div>`:''}
    <div class="pc-a">${p.canEdit?`<button class="sec" data-edit="${esc(p.id)}">แก้ไข</button>`:''}${p.canDelete?`<button class="sec" data-del="${esc(p.id)}">ลบ</button>`:''}${renewBtns(p)}</div></div>`).join(''):'<div class="box empty">ไม่พบรายการตามตัวกรอง</div>';
  const pages=Math.max(1,Math.ceil(d.total/d.pageSize));
  $('#pager').innerHTML=`<button class="sec" id="pv" ${page<=1?'disabled':''}>ก่อนหน้า</button> หน้า ${page}/${pages} <button class="sec" id="nx" ${page>=pages?'disabled':''}>ถัดไป</button>`;
  $('#pv').onclick=()=>{page--;loadP(true)}; $('#nx').onclick=()=>{page++;loadP(true)};
  window._items=Object.fromEntries(d.items.map(p=>[p.id,p]));
  const listClick=async e=>{const t=e.target;
    if(t.dataset.s){ if(sort===t.dataset.s) dir=dir==='asc'?'desc':'asc'; else{sort=t.dataset.s;dir='asc'} return loadP(true) }
    if(t.dataset.edit) openForm(window._items[t.dataset.edit]);
    if(t.dataset.renew) return openForm(renewDraft(window._items[t.dataset.renew]));
    if(t.dataset.norenew) return lostForm(window._items[t.dataset.norenew]);
    if(t.dataset.del && confirm('ลบรายการนี้?\n(Admin กู้คืนได้จากเมนู จัดการสิทธิ์ > ดีลที่ถูกลบ)')){const r=await api('/api/prospects/'+encodeURIComponent(t.dataset.del),'DELETE'); if(r.status===200) loadP(); else $('#listErr').textContent=r.data?.error||'ลบไม่สำเร็จ'}};
  $('#tbl').onclick=listClick; $('#pcards').onclick=listClick;
  const listChange=async e=>{const id=e.target.dataset.prob; if(!id) return; const p=window._items[id]; const np=parseFloat(e.target.value); const resetSel=()=>{e.target.value=String(p.probability)};
    if(np===1){ resetSel(); openForm({...p,probability:1},'ใส่ Bookingdate และเลือก Insurer ที่ปิดการขาย แล้วกดบันทึก เพื่อเปลี่ยนสถานะเป็น Won'); return }
    if(np===0||np<0){ resetSel(); openForm({...p,probability:np,reason:'',reasonNote:''},np===0?'เลือกเหตุผลที่แพ้ (Lose) ก่อนบันทึก':'เลือกเหตุผลที่พักไว้ (Non-active) ก่อนบันทึก'); return }
    const r=await api('/api/prospects/'+encodeURIComponent(id),'PUT',{...p,probability:np,updatedAt:p.updatedAt??'',nextDate:(np>0&&np<1&&!p.nextDate)?addDays(7):p.nextDate}); if(r.status===200) loadP(); else {$('#listErr').textContent=r.data?.error||'บันทึกไม่สำเร็จ'; loadP()}};
  $('#tbl').onchange=listChange; $('#pcards').onchange=listChange;
}
// popup เตือนบริษัทซ้ำ (ชื่อไทย/อังกฤษ/Tax ID) — คืน true ถ้าผู้ใช้เลือก "บันทึกต่อ"
function dupPopup(list,block,entered){
  block=block||list.some(x=>x.block);
  const enteredHtml=entered&&(entered.th||entered.en)?`<p style="background:#f4f6fb;border-radius:8px;padding:8px 10px;margin:8px 0"><span class="hint">ชื่อที่คุณกรอก</span><br>ไทย: <b>${esc(entered.th||'-')}</b> · อังกฤษ: <b>${esc(entered.en||'-')}</b><br><span class="hint">ถ้าตรงกันเพียงชื่อเดียว (ชื่ออีกภาษาต่างกัน) อาจเกิดจากพิมพ์ผิด กรุณาตรวจทานก่อน</span></p>`:'';
  return new Promise(res=>{
    const host=document.createElement('div'); host.className='modalbg'; host.id='dupBg'; host.style.zIndex=3000; host.setAttribute('role','alertdialog');
    const other=list.filter(x=>!x.mine);
    if(block){
      host.innerHTML=`<div class="modal" style="max-width:600px"><h2 style="color:#b42318">⛔ บันทึกไม่ได้ — บริษัทนี้มีทีมอื่นดูแลอยู่แล้ว</h2>
      <p>ตรวจพบว่าบริษัทนี้ (ตรวจจากชื่อไทย / ชื่ออังกฤษ / Tax ID) มีทีมอื่นดูแลอยู่แล้ว ระบบไม่อนุญาตให้บันทึกซ้ำ เพื่อไม่ให้ทำงานทับกัน (ชื่อไทย ชื่ออังกฤษ หรือ Tax ID อย่างใดอย่างหนึ่งตรงกันก็ถือว่าซ้ำ)</p>${enteredHtml}
      <div class="tbl"><table><tr><th>ทีม</th><th>ผู้ดูแล</th><th>บริษัท</th><th>สถานะ</th><th>ตรงกันที่</th></tr>${list.map(x=>`<tr${x.block?' style="background:#fdecec"':''}><td><b>${esc(x.team)}</b></td><td>${esc(x.sales)}</td><td>${esc(x.company)}${x.companyEn?`<div class="nxa">${esc(x.companyEn)}</div>`:''}</td><td>${esc(x.stage)}</td><td>${esc((x.matchBy||[]).join(' + '))}</td></tr>`).join('')}</table></div>
      <p class="hint" style="margin-top:10px">สิ่งที่ทำได้: ติดต่อผู้ดูแลหรือ M ของทีมที่ดูแลอยู่ก่อน · ถ้าต้องเปลี่ยนผู้ดูแล ให้ผู้ดูแลระบบ (Admin) โอนดีลเดิมให้ทีมที่เหมาะสม · ถ้ากรอกชื่อหรือ Tax ID ผิด ให้กลับไปแก้</p>
      <div class="row-end"><button class="act" id="dupNo">กลับไปแก้ไข</button></div></div>`;
      document.body.appendChild(host); $('#dupNo').onclick=()=>{host.remove(); res(false)}; $('#dupNo').focus(); return;
    }
    host.innerHTML=`<div class="modal" style="max-width:600px"><h2 style="color:#b42318">⚠ พบบริษัทนี้ในระบบแล้ว</h2>
      <p>${other.length?'บริษัทนี้มีทีมอื่นดูแลอยู่แล้ว':'บริษัทนี้มีรายการอยู่ในระบบแล้ว'} (ตรวจจากชื่อไทย / ชื่ออังกฤษ / Tax ID) กรุณาประสานงานกับผู้ดูแลก่อน เพื่อไม่ให้ทำงานทับกัน</p>${enteredHtml}
      <div class="tbl"><table><tr><th>ทีม</th><th>ผู้ดูแล</th><th>บริษัท</th><th>สถานะ</th><th>ตรงกันที่</th></tr>${list.map(x=>`<tr><td><b>${esc(x.team)}</b>${x.mine?'':' <span class="hint">(ทีมอื่น)</span>'}</td><td>${esc(x.sales)}</td><td>${esc(x.company)}${x.companyEn?`<div class="nxa">${esc(x.companyEn)}</div>`:''}</td><td>${esc(x.stage)}</td><td>${esc((x.matchBy||[]).join(' + '))}</td></tr>`).join('')}</table></div>
      <p class="hint" style="margin-top:10px">ถ้าบันทึกต่อ ระบบจะจดในประวัติของรายการและบันทึกการตรวจสอบ (audit log) ว่ารับทราบแล้วว่าซ้ำกับทีมใด</p>
      <div class="row-end"><button class="act" id="dupNo">ยกเลิก ไม่บันทึก</button><button class="sec" id="dupYes">บันทึกต่อ (รับทราบว่าซ้ำ)</button></div></div>`;
    document.body.appendChild(host);
    const done=v=>{host.remove(); res(v)}; $('#dupNo').onclick=()=>done(false); $('#dupYes').onclick=()=>done(true); $('#dupNo').focus();
  });
}
const OTHER='อื่นๆ';   // เหตุผลที่ต้องพิมพ์รายละเอียด (ฐานข้อมูลบังคับซ้ำใน _p_parse)
// ---------- ต่ออายุ / ไม่ต่ออายุ (ระยะที่ 14): สร้างเคสใหม่ของปีถัดไป เคสเดิมไม่ถูกแก้ ----------
const nextYear=iso=>(+iso.slice(0,4)+1)+(iso.slice(4)==='-02-29'?'-02-28':iso.slice(4));
function renewDraft(p,eff){
  const e=eff||nextYear(p.effDate);
  return {...p,id:'',renewedFrom:p.id,srcEff:p.effDate,srcProb:p.probability,renewedTo:'',effDate:e,month:String(+e.slice(5,7)),status:p.probability===0?'New Business':'Renew Business',probability:0.25,
    insurerQuot:(p.insurerQuot||[]).filter(i=>PM.insurers.includes(i)),insurer:'',bookingDate:'',remark:'',nextAction:'',nextDate:addDays(7),reason:'',reasonNote:'',lostTo:'',winbackDate:'',history:[],updatedAt:''};
}
// เคสเดิมยังไม่ปิด: เตือนว่าเคสนั้นยังค้างอยู่ ต้องปิดผลของปีนั้นแยกต่างหาก
const openNote=(id,eff,pr,lost)=>pr===0||pr===1?'':`<p class="warnbox" id="openNote">เคส ${esc(id)} (ปี ${esc(eff.slice(0,4))}) ยังไม่ปิด (${pr<0?'Non-active':Math.round(pr*100)+'%'}) ${lost?`ถ้าลูกค้าไม่ได้ทำกรมธรรม์ปี ${esc(eff.slice(0,4))} กับเรา ให้กดยกเลิก แล้วเปลี่ยนเคสนั้นเป็น 0% (Lose) แทน`:'อย่าลืมปรับเป็น Won หรือ Lose ตามผลจริงของปีนั้นด้วย'}</p>`;
function lostForm(p){
  const d=renewDraft(p), y=d.effDate.slice(0,4);
  $('#modalHost').innerHTML=`<div class="modalbg"><div class="modal" style="max-width:620px"><h2>ไม่ต่ออายุปี ${y}</h2>
   <p style="margin:0 0 4px"><b>${esc(p.company)}</b> · ${esc(p.products)} · EST ${thb(p.estPremium)}</p>
   <p class="hint" style="margin:0 0 12px">ระบบจะบันทึกเป็นเคสปี ${y} สถานะ Lose ส่วนเคส ${esc(p.id)} (Eff. Date ${esc(dmy(p.effDate))}) และยอดของปีนั้นไม่เปลี่ยน</p>${openNote(p.id,p.effDate,p.probability,true)}
   <form class="grid" id="lf" autocomplete="off">
    <div class="f two"><label>เหตุผลที่ไม่ต่ออายุ *</label><select name="reason"><option value="">— เลือกเหตุผล —</option>${PM.loseReasons.map(x=>`<option>${esc(x)}</option>`).join('')}</select></div>
    <div class="f"><label>Eff. Date รอบใหม่ *</label>${dateBox('effDate',d.effDate,'Eff. Date รอบใหม่')}</div>
    <div class="f full hide" id="lfNote"><label>ระบุเหตุผล (อื่นๆ) *</label><input name="reasonNote" maxlength="200" placeholder="อื่นๆ คืออะไร"></div>
    <div class="f two"><label>ย้ายไป Broker ไหน (ถ้าทราบ)</label><input name="lostTo" maxlength="200" placeholder="ชื่อ Broker หรือบริษัทที่ลูกค้าย้ายไป"></div>
    <div class="f"><label>วันตามกลับ (ถ้าต้องการ)</label>${dateBox('winbackDate','','วันตามกลับ')}</div>
    <div class="f full"><label>Remark</label><textarea name="remark" rows="2" maxlength="1000"></textarea><span class="hint">ถ้าใส่วันตามกลับ เคสจะขึ้นในแท็บ "งานวันนี้" ล่วงหน้า 7 วัน แนะนำให้ตั้งก่อนครบอายุรอบหน้าราว 3 เดือน</span></div>
    <div class="err full" id="lfe"></div></form>
   <div class="row-end"><button class="sec" id="lfNo">ยกเลิก</button><button class="act" id="lfOk">บันทึกไม่ต่ออายุ</button></div></div></div>`;
  const f=$('#lf'); wireDates(f);
  f.reason.onchange=()=>$('#lfNote').classList.toggle('hide',f.reason.value!==OTHER);
  $('#lfNo').onclick=()=>$('#modalHost').innerHTML='';
  $('#lfOk').onclick=async()=>{
    if(!f.reportValidity()) return;
    if(!f.reason.value) return alertBox('ยังบันทึกไม่ได้','กรุณาเลือกเหตุผลที่ไม่ต่ออายุ',f.reason);
    if(f.reason.value===OTHER&&!f.reasonNote.value.trim()) return alertBox('กรุณาใส่เหตุผล','เลือกเหตุผล "อื่นๆ" ต้องระบุด้วยว่าคืออะไร จึงจะบันทึกได้',f.reasonNote);
    if(!f.effDate.value) return alertBox('ยังบันทึกไม่ได้','กรุณาใส่ Eff. Date รอบใหม่',f.querySelector('[data-dt=effDate]'));
    const b=$('#lfOk'); b.disabled=true;
    const r=await api('/api/prospects','POST',{...d,effDate:f.effDate.value,month:String(+f.effDate.value.slice(5,7)),status:'Renew Business',probability:0,nextDate:'',reason:f.reason.value,reasonNote:f.reason.value===OTHER?f.reasonNote.value:'',lostTo:f.lostTo.value,winbackDate:f.winbackDate.value,remark:f.remark.value});
    if(r.status===200){$('#modalHost').innerHTML='';refreshView()} else {b.disabled=false; $('#lfe').textContent=r.data?.error||('บันทึกไม่สำเร็จ ('+r.status+')')}
  };
}
// แก้ปีของ Eff. Date ในเคสเดิม -> ถามก่อนว่าต่ออายุหรือแก้วันที่ผิด (คืน 'renew' | 'fix' | null)
function yearPopup(d,eff){
  return new Promise(res=>{
    const y0=d.effDate.slice(0,4), y1=eff.slice(0,4), host=document.createElement('div'); host.className='modalbg'; host.id='yearBg'; host.style.zIndex=3000; host.setAttribute('role','alertdialog'); host.setAttribute('aria-modal','true'); host.setAttribute('aria-labelledby','yearT');
    host.innerHTML=`<div class="modal alertm" style="max-width:520px"><h2 id="yearT">⚠ เปลี่ยนปีจาก ${y0} เป็น ${y1}</h2>
      <p>ถ้าแก้ปีในเคสเดิม <b>ยอด EST และ Budget ของปี ${y0} จะหายไป</b></p>
      ${d.renewedTo?`<p>เคสนี้มีเคสปีถัดไปอยู่แล้ว: <b>${esc(d.renewedTo)}</b></p>`:`<p>ถ้าลูกค้าต่ออายุ ให้เลือก "ต่ออายุ" ระบบจะสร้างเคสปี ${y1} ให้ และเก็บเคสปี ${y0} ไว้เหมือนเดิม</p>`}
      <div class="row-end" style="flex-wrap:wrap"><button type="button" class="sec" id="yrNo">ยกเลิก</button><button type="button" class="sec" id="yrFix">ใส่ปีผิด แก้ในเคสเดิม</button>${d.renewedTo?'':`<button type="button" class="act" id="yrNew">ต่ออายุเป็นเคสปี ${y1}</button>`}</div></div>`;
    document.body.appendChild(host); const done=v=>{host.remove(); res(v)};
    $('#yrNo').onclick=()=>done(null); $('#yrFix').onclick=()=>done('fix'); if($('#yrNew')) $('#yrNew').onclick=()=>done('renew');
    host.onkeydown=e=>{if(e.key==='Escape') done(null)}; ($('#yrNew')||$('#yrNo')).focus();
  });
}
function openForm(p,notice){
  const isNew=!p?.id, renew=isNew&&!!p?.renewedFrom; const d=p||{team:wide()?PM.teams[0]:me.team,month:'',company:'',products:PM.products[0],status:PM.statuses[0],sales:isSales(me.role)?me.name:'',effDate:'',members:0,estPremium:0,commPct:0.07,insurerQuot:[],probability:0.25,remark:'',insurer:'',nextAction:'',nextDate:addDays(7),reason:'',reasonNote:'',bookingDate:'',lostTo:'',winbackDate:'',history:[]};
  const salesOpts=t=>PM.sales.filter(s=>s.team===t).map(s=>s.name);
  if(!d.sales) d.sales=salesOpts(d.team)[0]||'';
  const hist=(d.history||[]);
  $('#modalHost').innerHTML=`<div class="modalbg"><div class="modal"><h2>${renew?'ต่อจากเคส '+esc(d.renewedFrom)+' เป็นเคสปี '+esc(d.effDate.slice(0,4)):isNew?'เพิ่ม Prospect':'แก้ไข Prospect '+esc(d.id)}</h2>${renew?`<p class="hint" id="rnNote">ตรวจข้อมูลแล้วกดบันทึก ระบบจะสร้างเป็นเคสใหม่ เคส ${esc(d.renewedFrom)} (Eff. Date ${esc(dmy(d.srcEff))}) และยอดของปีนั้นไม่เปลี่ยน</p>${openNote(d.renewedFrom,d.srcEff,d.srcProb,false)}`:''}${!isNew&&(canRenew(d)||d.renewedFrom||d.renewedTo)?`<div class="rnbar">${renewBtns(d)}${d.renewedFrom?`<span class="hint">ต่อจากเคส ${esc(d.renewedFrom)}</span>`:''}${d.renewedTo?`<span class="hint">เคสปีถัดไป: ${esc(d.renewedTo)}</span>`:''}</div>`:''}${notice?`<div class="err">${esc(notice)}</div>`:''}
   <form class="grid" id="fm" autocomplete="off"><div class="sect">ข้อมูลลูกค้า</div>
    <div class="f"><label>Team</label>${wide()?`<select name="team">${PM.teams.map(t=>`<option ${t===d.team?'selected':''}>${esc(t)}</option>`).join('')}</select>`:`<input class="ro" value="${esc(d.team)}" disabled>`}</div>
    <div class="f"><label>Sales</label>${isSales(me.role)?`<input class="ro" value="${esc(d.sales)}" disabled>`:`<select name="sales" id="salesSel">${salesOpts(d.team).map(s=>`<option ${s===d.sales?'selected':''}>${esc(s)}</option>`).join('')}</select>`}</div>
    <div class="f"><label>Month</label><select name="month"><option value="">(ไม่ระบุ)</option>${PM.months.map(m=>`<option ${m===d.month?'selected':''}>${m}</option>`).join('')}</select></div>
    <div class="f two"><label>Company (TH) *</label><input name="company" required maxlength="200" value="${esc(d.company)}" placeholder="ชื่อบริษัทภาษาไทย"></div>
    <div class="f"><label>Eff. Date</label>${dateBox('effDate',d.effDate,'Eff. Date')}</div>
    <div class="f two"><label>Company (Eng)</label><input name="companyEn" maxlength="200" value="${esc(d.companyEn||'')}" placeholder="Company name in English"></div>
    <div class="f"><label>Business Type (ลักษณะธุรกิจ)</label><input name="businessType" maxlength="200" value="${esc(d.businessType||'')}" placeholder="เช่น ผลิตชิ้นส่วนยานยนต์"></div>
    <div class="f full"><label>Address (TH) ที่อยู่บริษัท</label><textarea name="addressTh" rows="2" maxlength="500">${esc(d.addressTh||'')}</textarea></div>
    <div class="f full"><label>Address (Eng)</label><textarea name="addressEn" rows="2" maxlength="500">${esc(d.addressEn||'')}</textarea></div>
    <div class="f"><label>Tax ID (เลขประจำตัวผู้เสียภาษี)</label><input name="taxId" maxlength="20" inputmode="numeric" pattern="[0-9\\- ]*" title="ตัวเลขเท่านั้น (13 หลักสำหรับนิติบุคคลไทย)" value="${esc(d.taxId||'')}"></div>
    <div class="f"><label>Products</label><select name="products">${withCur(PM.products,d.products).map(x=>`<option ${x===d.products?'selected':''}>${esc(x)}</option>`).join('')}</select></div>
    <div class="f"><label>Status</label><select name="status">${PM.statuses.map(x=>`<option ${x===d.status?'selected':''}>${esc(x)}</option>`).join('')}</select></div>
    <div class="sect">ผู้ติดต่อ</div>
    <div class="f"><label>Contact Person (TH)</label><input name="contactTh" maxlength="200" value="${esc(d.contactTh||'')}"></div>
    <div class="f"><label>Contact Person (Eng)</label><input name="contactEn" maxlength="200" value="${esc(d.contactEn||'')}"></div>
    <div class="f"></div>
    <div class="f"><label>Tel (เบอร์ที่ทำงาน)</label><input name="tel" type="tel" maxlength="50" value="${esc(d.tel||'')}" placeholder="เช่น 02-123-4567 ต่อ 101"></div>
    <div class="f"><label>Mobile (มือถือ)</label><input name="mobile" type="tel" maxlength="50" value="${esc(d.mobile||'')}" placeholder="เช่น 081-234-5678"></div>
    <div class="sect">ตัวเลข</div>
    <div class="f"><label>EST Premium (฿)</label><input type="number" min="0" step="any" name="estPremium" value="${d.estPremium}"></div>
    <div class="f"><label>Comm. %</label><input type="number" min="0" max="100" step="any" name="commPct" value="${+(d.commPct*100).toFixed(4)}"></div>
    <div class="f"><label>EST Comm. (คำนวณอัตโนมัติ)</label><input class="ro" id="estComm" disabled></div>
    <div class="sect">สถานะการขายและงานที่ต้องทำต่อ</div>
    <div class="f"><label>% Probability</label><select name="probability" id="probSel">${PM.probabilities.map(v=>`<option value="${v.value}" ${v.value===d.probability?'selected':''}>${esc(stageOption(v))}</option>`).join('')}</select></div>
    <div class="f"><label>Stage (ตาม % ที่เลือก)</label><input class="ro" id="stage" disabled></div>
    <div class="f"><label>FC Prem / FC Comm. (อัตโนมัติ)</label><input class="ro" id="fc" disabled></div>
    <div class="f hide" id="reasonBox"><label id="reasonLabel">เหตุผล *</label><select name="reason"></select></div>
    <div class="f two hide" id="noteBox"><label>ระบุเหตุผล (อื่นๆ) *</label><input name="reasonNote" maxlength="200" placeholder="อื่นๆ คืออะไร เช่น ลูกค้าควบรวมกิจการ" value="${esc(d.reasonNote||'')}"></div>
    <div class="f two hide" id="lostBox"><label>ย้ายไป Broker ไหน (ถ้าทราบ)</label><input name="lostTo" maxlength="200" placeholder="ชื่อ Broker หรือบริษัทที่ลูกค้าย้ายไป" value="${esc(d.lostTo||'')}"></div>
    <div class="f hide" id="winBox"><label>วันตามกลับ (ถ้าต้องการ)</label>${dateBox('winbackDate',d.winbackDate||'','วันตามกลับ')}</div>
    <div class="f two" id="nextBox"><label>งานที่ต้องทำต่อ (Next action)</label><input name="nextAction" maxlength="200" placeholder="เช่น โทรติดตามใบเสนอราคา" value="${esc(d.nextAction)}"></div>
    <div class="f" id="nextDateBox"><label id="nextDateLabel">วันติดตามครั้งถัดไป</label>${dateBox('nextDate',d.nextDate,'วันติดตาม')}</div>
    <div class="f hide" id="insBox"><label>Insurer ที่ปิดการขาย *</label><select name="insurer"><option value="">—</option>${withCur(PM.insurers,d.insurer,d.insurerQuot||[]).map(i=>`<option ${i===d.insurer?'selected':''}>${esc(i)}</option>`).join('')}</select></div>
    <div class="f hide" id="bookBox"><label>Bookingdate *</label>${dateBox('bookingDate',d.bookingDate||'','Bookingdate')}</div>
    <div class="f full"><label>Remark / Action</label><textarea name="remark" rows="2" maxlength="1000">${esc(d.remark)}</textarea>${isNew?'':'<span class="hint">ทุกครั้งที่แก้ข้อความแล้วกดบันทึก ระบบเก็บข้อความเดิมไว้ ดูย้อนหลังตามวันที่ได้จากปฏิทิน หรือดูทั้งหมดที่ History Remark ด้านล่าง</span>'}</div>
    ${isNew?'':'<div class="full rcal" id="rcal"><b>Remark ย้อนหลัง</b> <span class="hint">กำลังโหลด…</span></div>'}
    <details class="more"><summary>ข้อมูลเพิ่มเติม (ไม่บังคับ)</summary><div class="grid">
      <div class="f"><label>Member (จำนวนพนักงาน)</label><input type="number" min="0" name="members" value="${d.members}"></div>
      <div class="f full"><label>Insurer - Quotations (เลือกได้หลายบริษัท)</label><div class="chips">${withCur(PM.insurers,d.insurerQuot||[]).map(i=>`<label><input type="checkbox" name="iq" value="${esc(i)}" ${(d.insurerQuot||[]).includes(i)?'checked':''}>${esc(i)}</label>`).join('')}</div></div>
    </div></details>
    ${hist.length?`<div class="hist"><b>ประวัติการเปลี่ยนแปลงล่าสุด</b>${hist.map(h=>`<div>${esc(dmyt(h.time))} · ${esc(h.user)} · ${esc(dmyHist(h.text))}</div>`).join('')}</div>`:''}
    <div class="err full" id="fe"></div></form>
   <div class="row-end"><button class="sec" id="cancel">ยกเลิก</button><button class="act" id="save">บันทึก</button></div></div></div>`;
  const fm=$('#fm'); let prevProb=d.probability;
  const fillReason=(pr)=>{const list=pr===0?PM.loseReasons:PM.pauseReasons; const cur=fm.reason.value||d.reason||'';
    fm.reason.innerHTML='<option value="">— เลือกเหตุผล —</option>'+list.map(x=>`<option ${x===cur?'selected':''}>${esc(x)}</option>`).join('')};
  const recalc=()=>{const prem=+fm.estPremium.value||0,pc=(+fm.commPct.value||0)/100,pr=+fm.probability.value;const ec=prem*pc;
    $('#estComm').value=num2(ec); $('#stage').value=PM.probabilities.find(v=>v.value===pr).stage; $('#fc').value=num(prem*Math.max(0,pr))+' / '+num(ec*Math.max(0,pr));
    const needReason=(pr===0||pr<0), tracked=(pr!==0&&pr!==1);
    $('#reasonBox').classList.toggle('hide',!needReason); $('#reasonLabel').textContent=pr===0?'เหตุผลที่แพ้ (Lose) *':'เหตุผลที่พักไว้ (Non-active) *';
    $('#noteBox').classList.toggle('hide',!needReason||fm.reason.value!==OTHER);
    $('#nextBox').classList.toggle('hide',!tracked); $('#nextDateBox').classList.toggle('hide',!tracked);
    $('#nextDateLabel').textContent=pr<0?'วันทบทวน (กลับมาดูอีกครั้ง)':'วันติดตามครั้งถัดไป';
    $('#insBox').classList.toggle('hide',pr!==1); $('#bookBox').classList.toggle('hide',pr!==1);
    $('#lostBox').classList.toggle('hide',pr!==0); $('#winBox').classList.toggle('hide',pr!==0)};
  fm.oninput=fm.onchange=recalc; fillReason(d.probability); recalc();
  fm.probability.addEventListener('change',()=>{const pr=+fm.probability.value; if(pr===0||pr<0){fm.reason.value='';fillReason(pr)}
    if(pr===0||pr===1) setDate(fm,'nextDate',fm.nextDate.value);   // ช่องถูกซ่อน: ทิ้งข้อความวันที่ที่พิมพ์ค้าง ไม่ให้กันการบันทึก
    if(pr!==1) setDate(fm,'bookingDate',fm.bookingDate.value);
    if(pr!==0) setDate(fm,'winbackDate',fm.winbackDate.value);
    if(pr!==0&&pr!==1&&!fm.nextDate.value) setDate(fm,'nextDate',addDays(7)); prevProb=pr; recalc()});
  if(fm.team) fm.team.onchange=()=>{$('#salesSel').innerHTML=salesOpts(fm.team.value).map(s=>`<option>${esc(s)}</option>`).join('')};
  wireDates(fm,(name,v)=>{if(name==='effDate'&&!fm.month.value) fm.month.value=String(+v.slice(5,7))});
  $('#cancel').onclick=()=>$('#modalHost').innerHTML='';
  if(!isNew) remarkCal(d.id);
  document.querySelectorAll('.rnbar button').forEach(b=>b.onclick=()=>b.dataset.renew?openForm(renewDraft(d)):lostForm(d));
  $('#save').onclick=async()=>{
    const pr=+fm.probability.value;
    if(!fm.reportValidity()) return;
    if((pr===0||pr<0)&&!fm.reason.value){$('#fe').textContent='กรุณาเลือกเหตุผล'; alertBox('ยังบันทึกไม่ได้','กรุณาเลือกเหตุผลที่'+(pr===0?'แพ้ (Lose)':'พักไว้ (Non-active)')+' ก่อนบันทึก',fm.reason); return}
    if((pr===0||pr<0)&&fm.reason.value===OTHER&&!fm.reasonNote.value.trim()){$('#fe').textContent='กรุณาระบุเหตุผล (อื่นๆ)'; alertBox('กรุณาใส่เหตุผล','เลือกเหตุผล "อื่นๆ" ต้องระบุด้วยว่าคืออะไร จึงจะบันทึกได้',fm.reasonNote); return}
    if(pr===1&&!fm.insurer.value){$('#fe').textContent='เมื่อเลือก 100% (Won) ต้องเลือก Insurer ที่ปิดการขาย'; alertBox('ยังบันทึกไม่ได้','เปลี่ยนเป็น Won ต้องเลือก Insurer ที่ปิดการขายก่อนบันทึก',fm.insurer); return}
    if(pr===1&&!fm.bookingDate.value){$('#fe').textContent='เมื่อเลือก 100% (Won) ต้องใส่ Bookingdate'; alertBox('กรุณาใส่ Bookingdate','เปลี่ยนเป็น Won ต้องใส่ Bookingdate (วัน/เดือน/ปี) จึงจะบันทึกได้',fm.querySelector('[data-dt=bookingDate]')); return}
    if(!isNew&&d.effDate&&fm.effDate.value&&fm.effDate.value.slice(0,4)>d.effDate.slice(0,4)){
      const a=await yearPopup(d,fm.effDate.value); if(!a) return;
      if(a==='renew') return openForm({...renewDraft(d,fm.effDate.value),team:fm.team?.value??d.team,sales:fm.sales?.value??d.sales,company:fm.company.value,companyEn:fm.companyEn.value,addressTh:fm.addressTh.value,addressEn:fm.addressEn.value,businessType:fm.businessType.value,
        contactTh:fm.contactTh.value,contactEn:fm.contactEn.value,tel:fm.tel.value,mobile:fm.mobile.value,taxId:fm.taxId.value,products:fm.products.value,members:+fm.members.value||0,estPremium:+fm.estPremium.value||0,commPct:(+fm.commPct.value||0)/100});
    }
    let confirmDup=false;
    const idCh=renew?false:isNew||fm.company.value.trim()!==(d.company||'')||fm.companyEn.value.trim()!==(d.companyEn||'')||fm.taxId.value.trim()!==(d.taxId||'');
    if(idCh){ const qd=new URLSearchParams({company:fm.company.value,companyEn:fm.companyEn.value,taxId:fm.taxId.value,exclude:isNew?'':d.id,team:fm.team?.value??d.team});
      const dup=(await api('/api/prospects/check-duplicate?'+qd)).data||{}; const dm=dup.matches||[];
      if(dm.length){ if(!await dupPopup(dm,dup.block,{th:fm.company.value.trim(),en:fm.companyEn.value.trim()})) return; confirmDup=true } }
    const body={team:fm.team?.value??d.team,sales:fm.sales?.value??d.sales,month:fm.month.value,company:fm.company.value,companyEn:fm.companyEn.value,addressTh:fm.addressTh.value,addressEn:fm.addressEn.value,businessType:fm.businessType.value,
      contactTh:fm.contactTh.value,contactEn:fm.contactEn.value,tel:fm.tel.value,mobile:fm.mobile.value,taxId:fm.taxId.value,effDate:fm.effDate.value,products:fm.products.value,status:fm.status.value,
      members:+fm.members.value||0,estPremium:+fm.estPremium.value||0,commPct:(+fm.commPct.value||0)/100,probability:pr,
      insurerQuot:[...fm.querySelectorAll('[name=iq]:checked')].map(x=>x.value),insurer:fm.insurer.value,remark:fm.remark.value,
      nextAction:fm.nextAction.value,nextDate:fm.nextDate.value,reason:(pr===0||pr<0)?fm.reason.value:null,reasonNote:(pr===0||pr<0)&&fm.reason.value===OTHER?fm.reasonNote.value:'',bookingDate:pr===1?fm.bookingDate.value:'',lostTo:pr===0?fm.lostTo.value:'',winbackDate:pr===0?fm.winbackDate.value:''};
    if(renew) body.renewedFrom=d.renewedFrom;
    if(!isNew) body.updatedAt=d.updatedAt??'';
    body.confirmDup=confirmDup;
    const send=()=>isNew?api('/api/prospects','POST',body):api('/api/prospects/'+encodeURIComponent(d.id),'PUT',body);
    let r=await send();
    if(r.status===409&&r.data?.dup){ if(!await dupPopup(r.data.matches||[],r.data.block,{th:fm.company.value.trim(),en:fm.companyEn.value.trim()})) return; body.confirmDup=true; r=await send(); }
    if(r.status===200){$('#modalHost').innerHTML='';refreshView()} else $('#fe').textContent=r.data?.error||('บันทึกไม่สำเร็จ ('+r.status+')');
  };
}
// ---------- ปฏิทิน Remark ย้อนหลัง: เลือกวันที่ -> ข้อความของวันนั้น / ไม่เลือก -> ข้อความล่าสุด ----------
async function remarkCal(id){
  const r=await api('/api/prospects/'+encodeURIComponent(id)+'/remarks'); const host=$('#rcal'); if(!host) return;
  if(r.status!==200){host.innerHTML=`<b>Remark ย้อนหลัง</b> <span class="err">${esc(r.data?.error||'โหลดไม่สำเร็จ')}</span>`;return}
  const {remarks,activity,today}=r.data; const rd=new Set(remarks.map(x=>x.date)), ad=new Set(activity.map(x=>x.date));
  let sel='', ym=((remarks[0]||activity[0]||{}).date||today).slice(0,7);
  const line=(x,full)=>`<div class="rc-i"><span class="hint">${full===true?`<b>${dmy(x.date)}</b> `:''}${esc(x.time)} น. · ${esc(x.user)}</span><div>${x.text?esc(dmyHist(x.text)):'<span class="hint">(ลบข้อความ Remark ออก)</span>'}</div></div>`;
  const shift=n=>{const [y,m]=ym.split('-').map(Number), k=y*12+m-1+n; ym=Math.floor(k/12)+'-'+String(k%12+1).padStart(2,'0')};
  const draw=()=>{
    const [y,m]=ym.split('-').map(Number), first=new Date(Date.UTC(y,m-1,1)).getUTCDay(), n=new Date(Date.UTC(y,m,0)).getUTCDate();
    let cells='<i></i>'.repeat(first);
    for(let i=1;i<=n;i++){const s=ym+'-'+String(i).padStart(2,'0'), has=rd.has(s)?'has':ad.has(s)?'chg':'';
      cells+=`<button type="button" data-rd="${s}" class="${has}${s===sel?' on':''}${s===today?' now':''}" aria-pressed="${s===sel}" aria-label="${dmy(s)}${has==='has'?' มี Remark':has==='chg'?' มีการเปลี่ยนแปลง':''}">${i}</button>`}
    let body;
    if(sel){ const a=remarks.filter(x=>x.date===sel), c=activity.filter(x=>x.date===sel);
      body=`<div class="rc-h"><b>วันที่ ${dmy(sel)}</b> <button type="button" class="sec" data-rclear="1">ดูล่าสุด</button></div>`+(a.length?a.map(x=>line(x)).join(''):'<p class="hint">ไม่มี Remark ที่บันทึกในวันนี้</p>')+(c.length?`<div class="rc-s">การเปลี่ยนแปลงอื่นในวันนี้</div>${c.map(x=>line(x)).join('')}`:'');
    } else body=remarks.length?`<div class="rc-h"><b>Remark ล่าสุด</b> <span class="hint">${dmy(remarks[0].date)}</span></div>${line(remarks[0])}`:'<div class="rc-h"><b>Remark ล่าสุด</b></div><p class="hint">ยังไม่มี Remark ที่บันทึกไว้</p>';
    host.innerHTML=`<b>Remark ย้อนหลัง</b><div class="rc-w"><div class="rc-c"><div class="rc-n"><button type="button" class="sec" data-rm="-1" aria-label="เดือนก่อนหน้า">‹</button><span>${MTH[m-1]} ${y}</span><button type="button" class="sec" data-rm="1" aria-label="เดือนถัดไป">›</button></div>
      <div class="rc-g">${['อา','จ','อ','พ','พฤ','ศ','ส'].map(x=>`<em>${x}</em>`).join('')}${cells}</div><div class="hint rc-l"><span class="k has"></span>มี Remark <span class="k chg"></span>มีการเปลี่ยนแปลงอื่น</div></div><div class="rc-b" aria-live="polite">${body}</div></div>
      <div class="rc-all"><div class="rc-h"><b>History Remark</b> <span class="hint">ทั้งหมด ${remarks.length} ครั้ง · ล่าสุดอยู่บนสุด</span></div><div class="rc-list" tabindex="0" role="region" aria-label="Remark ทั้งหมดของเคสนี้">${remarks.length?remarks.map(x=>line(x,true)).join(''):'<p class="hint">ยังไม่มี Remark ที่บันทึกไว้</p>'}</div></div>`;
  };
  host.onclick=e=>{const t=e.target.dataset; if(t.rd) sel=sel===t.rd?'':t.rd; else if(t.rclear) sel=''; else if(t.rm) shift(+t.rm); else return; draw()};
  draw();
}
// ---------- Budget = เป้ายอดขาย (Target) เทียบยอดจริง (Actual) ----------
const bn=v=>v==null?'-':Number(v).toLocaleString('en-US',{maximumFractionDigits:0});
const bz=v=>(v==null||Number(v)===0)?'-':bn(v);           // แบบ Excel: 0 แสดงเป็น "-"
const bp=v=>v==null?'-':Number(v).toFixed(2)+'%';
const bM=v=>{v=Number(v||0);const a=Math.abs(v);return a>=1e6?(v/1e6).toLocaleString('en-US',{maximumFractionDigits:1})+'M':a>=1e3?(v/1e3).toFixed(0)+'K':bn(v)};
const MTH=['ม.ค.','ก.พ.','มี.ค.','เม.ย.','พ.ค.','มิ.ย.','ก.ค.','ส.ค.','ก.ย.','ต.ค.','พ.ย.','ธ.ค.'];
const LV={'Critical':'critical','Below Target':'below','Near Target':'near','Achieved':'achieved','Outstanding':'outstanding'};
const chip=s=>`<span class="tgt-status" ${LV[s]?`data-level="${LV[s]}"`:''}>${esc(s)}</span>`;
const PERIODS=[['month','รายเดือน'],['quarter','รายไตรมาส'],['ytd','YTD (ม.ค. ถึงเดือนที่เลือก)'],['year','ทั้งปี']];
const KIND={prem:'Premium',comm:'Commission'};
let BM=null,BF=null,bTab=null,BDIRTY=false;
window.addEventListener('beforeunload',e=>{if(BDIRTY){e.preventDefault();e.returnValue=''}});
const isMgr=()=>!isSales(BM.role);
const bWide=()=>WIDE.includes(BM.role);
const pn=s=>{s=String(s??'').trim(); if(s==='') return null; if(s==='-') return 0; const ng=/^\(.*\)$/.test(s); s=s.replace(/[(),฿\s]/g,''); if(s===''||!/^-?\d+(\.\d+)?$/.test(s)) return NaN; const v=Number(s); return ng?-v:v};
const fv=(v,z)=>v==null?'':(z&&Number(v)===0?'':Number(v).toLocaleString('en-US',{maximumFractionDigits:2}));
const periodText=d=>d.period==='month'?`เดือน ${MTH[d.month-1]} ${d.year}`:d.period==='quarter'?`ไตรมาส ${d.label} ${d.year} (${MTH[d.months[0]-1]}–${MTH[d.months[2]-1]})`:d.period==='ytd'?`YTD ${MTH[0]}–${MTH[d.month-1]} ${d.year}`:`ทั้งปี ${d.year}`;
const toast=(t,k='ok')=>{const m=$('#bmsg'); if(m){m.className=k==='ok'?'tgt-msg ok':'tgt-msg bad'; m.textContent=t; m.scrollIntoView({block:'nearest'})}};
async function renderBudget(){
  const r=await api('/api/bgt/meta'); if(r.status!==200){$('#page').innerHTML=`<div class="box err">${esc(r.data?.error||'เปิดไม่ได้')}</div>`;return}
  BM=r.data; BDIRTY=false;
  if(isExec(BM.role)&&!BM.teams.length){$('#scopeBadge').textContent='ขอบเขตข้อมูล: ยังไม่มีทีม'; $('#page').innerHTML=NO_TEAM; return}
  if(!BF) BF={year:BM.year,month:BM.month,period:'ytd',kind:'prem',team:'All',product:'All',biz:'All'};
  { const vis=bVisible(); if(!vis.includes(bTab)) bTab=vis[0]; }
  $('#scopeBadge').textContent='ขอบเขตข้อมูล: '+(BM.role==='Admin'||me.seesAll?'ทุกทีม':isExec(BM.role)?'ทีมที่ได้รับสิทธิ์ ('+BM.teams.map(t=>t.team).join(', ')+')':BM.role==='M'?'ทีม '+BM.team:'เฉพาะของฉัน')+(BM.role==='Admin'?' · ดูอย่างเดียว (Admin แก้ Budget ไม่ได้)':'');
  $('#page').innerHTML=`<div id="tgt-app" class="tgt"><div class="ptabs" id="btabs"></div><div id="bmsg" class="tgt-msg" role="status"></div><div id="bbody"></div></div>`;
  $('#btabs').onclick=e=>{const b=e.target.closest('[data-bt]'); if(b) bGo(b.dataset.bt)};
  bGo(bTab,true);
}
const bVisible=()=>uiItems('budget',[['dash','ภาพรวม'],['perf','ผลงาน'],['rank','อันดับ'],['entry','กรอกยอดจริง'],['target','ตั้งเป้า']]).map(i=>i.key).filter(k=>k==='dash'||k==='perf'||(k==='rank'?BM.canRank:k==='entry'?BM.canEntry:k==='target'?BM.canTarget:false));
function bTabs(){
  const T=uiItems('budget',[['dash','ภาพรวม'],['perf','ผลงาน'],['rank','อันดับ'],['entry','กรอกยอดจริง'],['target','ตั้งเป้า']]).filter(i=>bVisible().includes(i.key));
  $('#btabs').innerHTML=T.map(i=>`<button type="button" data-bt="${i.key}" class="${bTab===i.key?'on':''}">${esc(i.label)}</button>`).join('');
}
function bGo(t,force){
  if(!force&&BDIRTY&&!confirm('มีข้อมูลที่ยังไม่ได้บันทึก ต้องการออกจากหน้านี้และทิ้งการแก้ไขหรือไม่?')) return;
  BDIRTY=false; bTab=t; bTabs(); const m=$('#bmsg'); m.textContent=''; m.className='tgt-msg';
  ({dash:bDash,perf:bPerf,rank:bRank,entry:bEntry,target:bTarget})[t]();
}
// ----- ตัวกรองกลาง (ใช้ร่วมทุกแท็บ) -----
function filterBar(){
  const sel=(id,l,opts,cur)=>`<div><label for="${id}">${l}</label><select id="${id}">${opts.map(([v,t])=>`<option value="${esc(v)}" ${String(v)===String(cur)?'selected':''}>${esc(t)}</option>`).join('')}</select></div>`;
  return `<div class="tgt-panel tgt-filters">`+
   sel('fYear','ปีงบ',BM.years.map(y=>[y,y]),BF.year)+sel('fPeriod','ช่วงเวลา',PERIODS,BF.period)+sel('fMonth',BF.period==='ytd'?'ถึงเดือน':'เดือนอ้างอิง',MTH.map((t,i)=>[i+1,t]),BF.month)+
   (bWide()?sel('fTeam','ทีม',[['All','ทุกทีม'],...BM.teams.map(t=>[t.team,t.team+' ('+t.division+')'])],BF.team):'')+
   sel('fProd','Product',[['All','ทุก Product'],...BM.products.map(p=>[p,p])],BF.product)+sel('fBiz','ประเภท',[['All','NB + RW'],['NB','NB — New Business'],['RW','RW — Renewal']],BF.biz)+
   `<div><label>วัดผลด้วย</label><div class="tgt-seg" id="fKind">${Object.entries(KIND).map(([k,l])=>`<button type="button" data-k="${k}" class="${BF.kind===k?'on':''}">${l}</button>`).join('')}</div></div></div>`;
}
function bindFilter(re){
  const g=(id,k,num)=>{const e=$('#'+id); if(e) e.onchange=()=>{BF[k]=num?+e.value:e.value; re()}};
  g('fYear','year',1);g('fPeriod','period');g('fMonth','month',1);g('fTeam','team');g('fProd','product');g('fBiz','biz');
  $('#fKind').onclick=e=>{const b=e.target.closest('[data-k]'); if(b){BF.kind=b.dataset.k; re()}};
}
async function perf(){
  const q=new URLSearchParams({year:BF.year,month:BF.month,period:BF.period,team:bWide()?BF.team:'All',product:BF.product,biz:BF.biz});
  const r=await api('/api/bgt/performance?'+q); const v=$('#bres');
  if(r.status!==200){v.innerHTML=`<div class="box err">${esc(r.data?.error||'โหลดไม่สำเร็จ')}</div>`;return null}
  return r.data;
}
const kpi=(l,v,s,t)=>`<div class="tgt-kpi"><small>${l}</small><strong${t?` title="${esc(t)}"`:''}>${v}</strong>${s?`<small>${s}</small>`:''}</div>`;
function rankRows(rows,key,desc=true){   // อันดับร่วมเมื่อค่าเท่ากัน (1,2,2,4)
  const ok=rows.filter(r=>key(r)!=null).sort((a,b)=>desc?key(b)-key(a):key(a)-key(b)); let rk=0,last=null;
  ok.forEach((r,i)=>{if(last===null||key(r)!==last){rk=i+1;last=key(r)} r._rank=rk}); return ok;
}
// ===== ภาพรวม =====
function monthlyChart(mo,kind){
  const P=kind==='prem'?'Prem':'Comm',W=720,H=230,base=200,bw=20,gw=W/12;
  const bud=mo.map(x=>x['budget'+P]),act=mo.map(x=>x.hasData?x['actual'+P]:null),mx=Math.max(1,...bud,...act.map(a=>a||0)),h=v=>Math.max(v>0?2:0,v/mx*(base-26));
  const g=mo.map((x,i)=>{const cx=i*gw+gw/2; return `<g><title>${MTH[i]}: เป้า ${bn(bud[i])} · ยอดจริง ${act[i]==null?'ยังไม่บันทึก':bn(act[i])}</title>
    <rect x="${cx-bw-1}" y="${base-h(bud[i])}" width="${bw}" height="${h(bud[i])}" rx="3" fill="#bcd0ee"/>
    ${act[i]==null?`<text x="${cx+bw/2}" y="${base-4}" text-anchor="middle" font-size="10" fill="#8aa0bd">–</text>`:`<rect x="${cx+1}" y="${base-h(act[i])}" width="${bw}" height="${h(act[i])}" rx="3" fill="${act[i]>=bud[i]&&bud[i]>0?'#13875a':'#12365b'}"/>`}
    <text x="${cx}" y="${base+16}" text-anchor="middle" font-size="11" fill="#456079">${MTH[i]}</text></g>`}).join('');
  return `<svg viewBox="0 0 ${W} ${H}" width="100%" role="img" aria-label="เป้าเทียบยอดจริงรายเดือน"><text x="2" y="12" font-size="11" fill="#456079">สูงสุด ${bM(mx)}</text><line x1="0" y1="${base}" x2="${W}" y2="${base}" stroke="#d8e2ec"/>${g}</svg>
   <div class="tgt-lg"><span class="b1">เป้า</span><span class="b2">ยอดจริง</span><span class="b3">ยอดจริงถึงเป้า</span></div>`;
}
function memberTable(rows,kind,opt={}){
  const K=kind==='prem'?{t:'indTargetPrem',a:'actualPrem',ach:'achPrem',tc:'teamContribution',sc:'salesContribution'}:{t:'indTargetComm',a:'actualComm',ach:'achComm',tc:'teamContributionComm',sc:'salesContributionComm'};
  rows.forEach(r=>{r._t=r[K.t];r._a=r[K.a];r._ach=r[K.ach];r._tc=r[K.tc];r._sc=r[K.sc];r._rem=r._t>0?Math.max(r._t-r._a,0):null});
  rankRows(rows.filter(r=>r.hasData),r=>r._a); rows.forEach(r=>{if(!r.hasData) r._rank=null});
  return rows;
}
async function bDash(){
  $('#bbody').innerHTML=filterBar()+'<div id="bres" class="tgt-panel">กำลังโหลด…</div>'; bindFilter(bDash);
  const d=await perf(); if(!d) return; const k=d[BF.kind],kn=KIND[BF.kind];
  const note=!d.hasData?`<div class="tgt-banner">ยังไม่มีการบันทึกยอดจริงในช่วงนี้ (No Data) — ตัวเลข Actual แสดงเป็น 0 แต่ไม่ได้หมายถึงยอดขาย 0 บาท</div>`:'';
  const noTgt=k.budget<=0?`<div class="tgt-banner">${d.scope==='self'?'ยังไม่มีเป้าของคุณในช่วงนี้ (ไม่มีเคสที่ Effective ในช่วงนี้ และหัวหน้ายังไม่ได้ตั้งยอด)':'ไม่มีเป้าในช่วง/ตัวกรองนี้'} — Achievement แสดงเป็น "-"</div>`:'';
  const st=StatusLike(k.ach,k.budget>0,d.hasData);
  let h=`<div class="tgt-sub">${periodText(d)} · ${kn}${BF.biz!=='All'?' · '+BF.biz:''}${BF.product!=='All'?' · '+esc(BF.product):''}${(d.scope==='company'||d.scope==='group')&&BF.team!=='All'?` · ทีม ${esc(BF.team)} <button type="button" class="sec" id="allT">ดูทุกทีม</button>`:''}</div>${note}${noTgt}
   <div class="tgt-grid">${kpi('เป้า'+(d.period==='month'?'เดือนนี้':'ช่วงที่เลือก'),'฿'+bn(k.budget),`เป้าทั้งปี ฿${bn(k.annualBudget)}`,bn(k.budget))}
   ${kpi('ยอดจริง (Actual)','฿'+bn(k.actual),d.lastUpdated?'อัปเดตล่าสุด '+esc(dmyt(d.lastUpdated)):'')}
   ${kpi('Achievement',bp(k.ach),chip(st))}
   ${kpi('ยังขาดอีก (Remaining)','฿'+bn(k.remaining),k.surplus>0?'เกินเป้า ฿'+bn(k.surplus):'')}
   ${kpi('YTD Budget','฿'+bn(k.ytdBudget),'ม.ค.–'+MTH[d.month-1])}${kpi('YTD Actual','฿'+bn(k.ytdActual),'YTD Achievement '+bp(k.ytdAch))}
   ${kpi('ปีก่อน (ช่วงเดียวกัน)',k.prevActual==null?'-':'฿'+bn(k.prevActual),'YOY Growth '+bp(k.yoy))}
   ${d.scope==='self'?kpi('เดือน '+MTH[d.month-1],'฿'+bn(k.monthActual),'เป้า ฿'+bn(k.monthBudget)):kpi('Top Team',d.topTeam?esc(d.topTeam.name):'-',d.topTeam?'ยอด Premium ฿'+bn(d.topTeam.actualPrem):'ยังไม่มีข้อมูล')}</div>
   <div class="tgt-two"><div class="tgt-panel"><h2>เป้า vs ยอดจริง รายเดือน — ${kn} ${d.year}</h2>${monthlyChart(d.monthly,BF.kind)}</div>
   <div class="tgt-panel"><h2>NB vs RW — ${periodText(d)}</h2>${splitHTML(d)}</div></div>`;
  if(d.teams.length){
    h+=`<div class="tgt-panel"><h2>ผลงานรายทีม ${d.scope==='company'||d.scope==='group'?'<small>(กดที่ทีมเพื่อดูรายคน)</small>':''}</h2><div class="tgt-scroll"><table><thead><tr><th>Team</th><th>Division</th><th>เป้า</th><th>ยอดจริง</th><th>Achievement</th><th>ยังขาด</th><th>สถานะ</th></tr></thead><tbody>`+
    d.teams.map(t=>{const b=BF.kind==='prem'?t.budgetPrem:t.budgetComm,a=BF.kind==='prem'?t.actualPrem:t.actualComm,ac=BF.kind==='prem'?t.achPrem:t.achComm; const s=StatusLike(ac,b>0,t.hasData);
      return `<tr ${d.scope==='company'||d.scope==='group'?`class="tgt-click" data-drill="${esc(t.team)}"`:''}><td><b>${esc(t.team)}</b> <small>${esc(t.product)}</small>${t.manager||(t.leaders||[]).length?`<div class="hint">${[t.manager?'M: '+esc(t.manager):'',(t.leaders||[]).length?'VP/AVP: '+t.leaders.map(esc).join(', '):''].filter(Boolean).join(' · ')}</div>`:''}</td><td>${esc(t.division)}</td><td>${bz(b)}</td><td>${t.hasData?bn(a):'-'}</td><td>${bp(ac)}</td><td>${b>0?bn(Math.max(b-a,0)):'-'}</td><td>${chip(s)}</td></tr>`}).join('')+`</tbody></table></div></div>`;
  }
  // รวมยอดตามผู้ดูแล (VP / AVP): ทีมหนึ่งมีผู้ดูแลได้หลายคน จึงไม่บวกแถวเข้าด้วยกัน
  if(d.leaders&&d.leaders.length&&BF.team==='All'){
    h+=`<div class="tgt-panel"><h2>รวมยอดตาม VP / AVP <small>(ยอดรวมของทีมที่แต่ละคนดูแล — ทีมที่มีผู้ดูแลหลายคนแสดงในทุกคน ยอดรวมบริษัทดูจากด้านบนซึ่งนับทีมละครั้ง)</small></h2><div class="tgt-scroll"><table><thead><tr><th>ผู้ดูแล</th><th class="lt">ทีม</th><th>เป้า</th><th>ยอดจริง</th><th>Achievement</th><th>สถานะ</th></tr></thead><tbody>`+
    d.leaders.map(g=>{const b=BF.kind==='prem'?g.budgetPrem:g.budgetComm,a=BF.kind==='prem'?g.actualPrem:g.actualComm,ac=BF.kind==='prem'?g.achPrem:g.achComm;
      return `<tr><td>${g.name?`<b>${esc(g.name)}</b> <small>${esc(posName(g))}</small>`:'<span class="hint">ยังไม่มีผู้ดูแล</span>'}</td><td class="lt">${g.teams.map(esc).join(', ')}</td><td>${bz(b)}</td><td>${g.hasData?bn(a):'-'}</td><td>${bp(ac)}</td><td>${chip(StatusLike(ac,b>0,g.hasData))}</td></tr>`}).join('')+`</tbody></table></div></div>`;
  }
  if(d.scope!=='self'&&(d.scope==='team'||BF.team!=='All')){
    const rows=memberTable(d.members.map(x=>({...x})),BF.kind); const top=rows.filter(r=>r._rank).sort((a,b)=>a._rank-b._rank).slice(0,5);
    h+=`<div class="tgt-panel"><h2>Sales Ranking ในทีม (Top 5 ตามยอดจริง)</h2>${top.length?`<div class="tgt-scroll"><table><thead><tr><th>#</th><th>Sales</th><th>ยอดจริง</th><th>% ของเป้าตัวเอง</th><th>สัดส่วนยอดทีม</th></tr></thead><tbody>${top.map(r=>`<tr><td>${r._rank}</td><td>${esc(r.name)}</td><td>${bn(r._a)}</td><td>${bp(r._ach)}</td><td>${bp(r._sc)}</td></tr>`).join('')}</tbody></table></div>`:'<p class="tgt-note">ยังไม่มีข้อมูลยอดจริง</p>'}</div>`;
  }
  if(d.exec) h+=execHTML(d.exec,d.year);
  $('#bres').outerHTML=`<div id="bres">${h}</div>`;
  const rs=$('#bres'); rs.onclick=e=>{const t=e.target.closest('[data-drill]'); if(t){BF.team=t.dataset.drill; bDash()} if(e.target.id==='allT'){BF.team='All'; bDash()}};
}
function StatusLike(ach,hasT,hasD){return !hasT?'No Target':!hasD?'No Data':ach<50?'Critical':ach<80?'Below Target':ach<100?'Near Target':ach<120?'Achieved':'Outstanding'}
function splitHTML(d){
  if(!d.split.length) return '<p class="tgt-note">แสดงเฉพาะตำแหน่ง M ขึ้นไป</p>';
  return d.split.map(s=>{const b=BF.kind==='prem'?s.budgetPrem:s.budgetComm,a=BF.kind==='prem'?s.actualPrem:s.actualComm,pc=b>0?Math.min(100,a/b*100):0;
    return `<div class="tgt-bar"><div class="tgt-bar-h"><b>${s.biz==='NB'?'NB — New Business':'RW — Renewal'}</b><span>${bn(a)} / ${bn(b)} <small>(${bp(b>0?a/b*100:null)})</small></span></div><div class="tgt-bar-t"><i style="width:${pc}%"></i></div></div>`}).join('')+
    `<p class="tgt-note">แยกคำนวณทีละประเภท ไม่นำ Achievement มาเฉลี่ยกัน — ใช้ ยอดจริงรวม ÷ เป้ารวม ในขอบเขตเดียวกัน</p>`;
}
function execHTML(x,y){
  const row=r=>`<tr class="${/Total/.test(r.label)?'tgt-tot-row':''}"><td>${esc(r.label)}</td>${r.per.map(v=>`<td>${bz(v)}</td>`).join('')}<td><b>${bz(r.total)}</b></td><td>${bp(r.pct)}</td><td>${r.prev==null?'-':bp(r.vsPrev)}</td></tr>`;
  const th=`<thead><tr><th>Metric</th>${x.divisions.map(d=>`<th>${esc(d)} Division</th>`).join('')}<th>Total ${y}</th><th>% of Total</th><th>vs ${y-1}</th></tr></thead>`;
  return `<div class="tgt-two"><div class="tgt-panel"><h2>Executive Summary — NB vs RW (เป้า ${y})</h2><div class="tgt-scroll"><table>${th}<tbody>${x.nbrw.map(row).join('')}</tbody></table></div></div>
   <div class="tgt-panel"><h2>Executive Summary — Products (เป้า ${y})</h2><div class="tgt-scroll"><table>${th}<tbody>${x.products.map(row).join('')}</tbody></table></div><p class="tgt-note">Division และ Product ของแต่ละทีม Admin กำหนดที่ จัดการสิทธิ์ &gt; ทีมและลูกทีม</p></div></div>`;
}
// ===== ผลงาน (ทีม + รายบุคคล) =====
let PS={col:'_rank',dir:1,q:''};
async function bPerf(){
  $('#bbody').innerHTML=filterBar()+'<div id="bres" class="tgt-panel">กำลังโหลด…</div>'; bindFilter(bPerf);
  const d=await perf(); if(!d) return; const kind=BF.kind,kn=KIND[kind];
  const rows=memberTable(d.members.map(x=>({...x})),kind);
  const cols=[['_rank','Rank'],['name','Sales'],['team','Team'],['_t','เป้ารายบุคคล'],['_a','ยอดจริง '+kn],['_ach','Achievement %'],['_tc','% ต่อเป้าทีม'],['_sc','% ของยอดทีม'],['_rem','ยังขาด'],['status','สถานะ'],['lastUpdated','อัปเดตล่าสุด']];
  const draw=()=>{
    const q=PS.q.trim().toLowerCase(); let rs=rows.filter(r=>!q||r.name.toLowerCase().includes(q)||r.team.toLowerCase().includes(q));
    rs=rs.sort((a,b)=>{const x=a[PS.col],y=b[PS.col]; if(x==null&&y==null) return 0; if(x==null) return 1; if(y==null) return -1; return (typeof x==='string'?x.localeCompare(y):x-y)*PS.dir});
    $('#ptb').innerHTML=rs.map(r=>`<tr><td>${r._rank??'-'}</td><td>${esc(r.name)}</td><td>${esc(r.team)}</td><td>${r.hasTarget?bn(r._t):'<small>No Target</small>'}</td><td>${r.hasData?bn(r._a):'<small>No Data</small>'}</td><td>${bp(r.hasTarget?r._ach:null)}</td><td>${r.hasData?bp(r._tc):'-'}</td><td>${r.hasData?bp(r._sc):'-'}</td><td>${r._rem==null?'-':bn(r._rem)}</td><td>${chip(r.status)}</td><td>${esc(dmyt(r.lastUpdated)||'-')}</td></tr>`).join('')||'<tr><td colspan="11">ไม่พบรายการ</td></tr>';
    $('#pth').innerHTML='<tr>'+cols.map(([k,l])=>`<th data-s="${k}" tabindex="0" role="button" aria-sort="${PS.col===k?(PS.dir>0?'ascending':'descending'):'none'}">${l}${PS.col===k?(PS.dir>0?' ▲':' ▼'):''}</th>`).join('')+'</tr>';
  };
  let h=`<div class="tgt-sub">${periodText(d)} · ${kn}</div>`;
  if(d.teams.length) h+=`<div class="tgt-panel"><h2>รายทีม</h2><div class="tgt-scroll"><table><thead><tr><th>Team</th><th>Division</th><th>เป้า</th><th>ยอดจริง</th><th>Achievement</th><th>ยังขาด</th><th>สถานะ</th><th>อัปเดตล่าสุด</th></tr></thead><tbody>${d.teams.map(t=>{const b=kind==='prem'?t.budgetPrem:t.budgetComm,a=kind==='prem'?t.actualPrem:t.actualComm,ac=kind==='prem'?t.achPrem:t.achComm;return `<tr><td><b>${esc(t.team)}</b></td><td>${esc(t.division)}</td><td>${bz(b)}</td><td>${t.hasData?bn(a):'-'}</td><td>${bp(ac)}</td><td>${b>0?bn(Math.max(b-a,0)):'-'}</td><td>${chip(StatusLike(ac,b>0,t.hasData))}</td><td>${esc((t.lastUpdated||'').slice(0,16)||'-')}</td></tr>`}).join('')}</tbody></table></div></div>`;
  h+=`<div class="tgt-panel"><div class="tgt-tool"><h2>รายบุคคล</h2><div class="tgt-tool"><input id="pq" type="search" placeholder="ค้นหาชื่อ/ทีม" aria-label="ค้นหา" value="${esc(PS.q)}">${me.canExport?'<button type="button" class="sec" id="pExp">Export Excel</button>':''}</div></div>
   <div class="tgt-scroll"><table><thead id="pth"></thead><tbody id="ptb"></tbody></table></div>
   <p class="tgt-note">Achievement % = ยอดจริง ÷ เป้ารายบุคคล (ยอดที่หัวหน้าตั้ง หรือ EST ตาม Eff. Date ถ้าไม่ได้ตั้ง) · % ต่อเป้าทีม = ยอดจริงรายบุคคล ÷ เป้าทีม · % ของยอดทีม = ยอดจริงรายบุคคล ÷ ยอดจริงรวมทีม (คนละฐานคำนวณ) · ไม่มีเป้ารายบุคคล = No Target, ยังไม่บันทึกยอด = No Data (ไม่นับเป็น Critical)</p></div>`;
  $('#bres').outerHTML=`<div id="bres">${h}</div>`; draw();
  $('#pth').onclick=e=>{const t=e.target.closest('[data-s]'); if(!t) return; if(PS.col===t.dataset.s) PS.dir*=-1; else {PS.col=t.dataset.s;PS.dir=1} draw()};
  $('#pq').oninput=e=>{PS.q=e.target.value; draw()};
  const pc=v=>v==null?'':+(v/100).toFixed(6);   // หน้าจอใช้หน่วย % (80.56) Excel ใช้สัดส่วน (0.8056)
  if($('#pExp')) $('#pExp').onclick=async()=>await exportOk('performance')&&SFXlsxOut.download(`performance-${d.year}-${d.label}-${kind}.xlsx`,[{name:'Performance',
    cols:[{h:'Rank',t:'plain'},{h:'Sales',t:'text',w:26},{h:'Team',t:'text',w:10},{h:'Individual Target',t:'money',w:18},{h:'Actual '+kn,t:'money',w:20},{h:'Achievement %',t:'pct',w:15},{h:'Team Target Contribution %',t:'pct',w:27},{h:'Sales Contribution %',t:'pct',w:21},{h:'Remaining',t:'money'},{h:'Status',t:'text'},{h:'Last Updated',t:'datetime'}],
    rows:rows.map(r=>[r._rank,r.name,r.team,r.hasTarget?r._t:'',r.hasData?r._a:'',r.hasTarget?pc(r._ach):'',r.hasData?pc(r._tc):'',r.hasData?pc(r._sc):'',r._rem,r.status,r.lastUpdated])}]);
}
// ===== อันดับ (Leaderboard) =====
let RK={scope:'ind',crit:'a_prem'};
async function bRank(){
  $('#bbody').innerHTML=filterBar()+'<div id="bres" class="tgt-panel">กำลังโหลด…</div>'; bindFilter(bRank);
  const d=await perf(); if(!d) return;
  if(RK.scope==='team'&&!d.teams.length) RK.scope='ind';
  const crits={a_prem:['ยอด Premium สูงสุด',r=>r.actualPrem,bn],a_comm:['ยอด Commission สูงสุด',r=>r.actualComm,bn],ach_prem:['Achievement % (Premium) สูงสุด',r=>r.achPrem,bp],ach_comm:['Achievement % (Commission) สูงสุด',r=>r.achComm,bp],contrib:['สัดส่วนต่อยอดทีม (Sales Contribution) สูงสุด',r=>r.salesContribution,bp]};
  if(RK.scope==='team'&&['contrib'].includes(RK.crit)) RK.crit='a_prem';
  const [cl,key,fmt]=crits[RK.crit];
  const src=RK.scope==='team'?d.teams.map(t=>({name:t.team,sub:t.division+' · '+t.product,actualPrem:t.actualPrem,actualComm:t.actualComm,achPrem:t.achPrem,achComm:t.achComm,hasData:t.hasData})):d.members.map(m=>({name:m.name,sub:m.team,...m}));
  const elig=src.filter(r=>r.hasData&&key(r)!=null); const ranked=rankRows(elig,key);
  const medal={1:'gold',2:'silver',3:'bronze'}; const top=ranked.filter(r=>r._rank<=3);
  const noRank=src.length-elig.length;
  let h=`<div class="tgt-sub">${periodText(d)}</div><div class="tgt-panel tgt-filters"><div><label for="rkS">ประเภทอันดับ</label><select id="rkS"><option value="ind" ${RK.scope==='ind'?'selected':''}>รายบุคคล</option>${d.teams.length>1?`<option value="team" ${RK.scope==='team'?'selected':''}>รายทีม</option>`:''}</select></div>
   <div><label for="rkC">เกณฑ์</label><select id="rkC">${Object.entries(crits).filter(([k])=>!(RK.scope==='team'&&k==='contrib')).map(([k,v])=>`<option value="${k}" ${RK.crit===k?'selected':''}>${v[0]}</option>`).join('')}</select></div></div>`;
  h+=top.length?`<div class="tgt-podium">${top.map(r=>`<div class="tgt-medal ${medal[r._rank]}"><span class="rk">#${r._rank}</span><b>${esc(r.name)}</b><small>${esc(r.sub||'')}</small><strong>${fmt(key(r))}</strong></div>`).join('')}</div>`:'<div class="tgt-banner">ยังไม่มีข้อมูลสำหรับจัดอันดับในช่วงนี้</div>';
  h+=`<div class="tgt-panel"><h2>อันดับทั้งหมด — ${cl}</h2><div class="tgt-scroll"><table><thead><tr><th>#</th><th>${RK.scope==='team'?'Team':'Sales'}</th><th>${RK.scope==='team'?'Division · Product':'Team'}</th><th>ยอด Premium</th><th>ยอด Commission</th><th>Achievement (Prem)</th></tr></thead><tbody>${ranked.map(r=>`<tr><td>${r._rank}</td><td>${esc(r.name)}</td><td>${esc(r.sub||'')}</td><td>${bn(r.actualPrem)}</td><td>${bn(r.actualComm)}</td><td>${bp(r.achPrem)}</td></tr>`).join('')||'<tr><td colspan="6">ไม่มีข้อมูล</td></tr>'}</tbody></table></div>
   <p class="tgt-note">ยอดเท่ากันได้อันดับร่วม · ${noRank>0?`ไม่จัดอันดับ ${noRank} รายการที่ยังไม่มียอดบันทึก${RK.crit.startsWith('ach')?' หรือไม่มีเป้า':''} · `:''}ยอดขายสูงสุด กับ Achievement สูงสุด เป็นการวัดผลคนละแบบ จึงเป็นเกณฑ์แยกกัน</p></div>`;
  $('#bres').outerHTML=`<div id="bres">${h}</div>`;
  $('#rkS').onchange=e=>{RK.scope=e.target.value; bRank()}; $('#rkC').onchange=e=>{RK.crit=e.target.value; bRank()};
}
// ===== ตารางกรอกข้อมูลแบบสเปรดชีต (ใช้ร่วม ตั้งเป้า / ยอดจริง) =====
function pasteInto(e){
  const inp=e.target.closest('.tgt-in'); if(!inp) return; const txt=(e.clipboardData||window.clipboardData).getData('text'); if(!/[\t\n]/.test(txt)) return;   // ค่าเดียว = วางตามปกติ
  e.preventDefault(); const tb=inp.closest('table'); const trs=[...tb.querySelectorAll('tr[data-row]')]; const r0=trs.indexOf(inp.closest('tr')), c0=+inp.dataset.m;
  const grid=txt.replace(/\r/g,'').replace(/\n$/,'').split('\n').map(l=>l.split('\t')); let n=0;
  grid.forEach((cells,i)=>{const tr=trs[r0+i]; if(!tr) return; cells.forEach((v,j)=>{const t=tr.querySelector(`.tgt-in[data-m="${c0+j}"]`); if(t&&!t.readOnly){t.value=v.trim(); t.dispatchEvent(new Event('input',{bubbles:true})); n++}})});
  toast(`วางข้อมูลแล้ว ${n} ช่อง — ตรวจสอบแล้วกด "บันทึกทั้งหมด"`);
}
function recalc(tb){
  const cols=+tb.dataset.cols; const val=t=>{const v=pn(t.value); return v==null||isNaN(v)||v===0?+(t.dataset.est||0):v};   // ช่องว่างของเป้ารายบุคคล = EST อัตโนมัติ
  const sums={}; const rowsBy={};
  tb.querySelectorAll('tr[data-row]').forEach(tr=>{const vs=[...tr.querySelectorAll('.tgt-in[data-m]')].filter(x=>+x.dataset.m<cols).map(val); const tot=vs.reduce((a,b)=>a+b,0); const c=tr.querySelector('.rt'); if(c) c.textContent=bz(tot);
    (rowsBy[tr.dataset.sec]??=[]).push(vs.concat([tot]));});
  const colSum=(arr)=>arr.reduce((a,v)=>v.map((x,i)=>x+(a[i]||0)),[]);
  Object.entries(rowsBy).forEach(([s,arr])=>{sums[s]=colSum(arr); const sr=tb.querySelector(`tr[data-subof="${s}"]`); if(sr) [...sr.querySelectorAll('td[data-c]')].forEach(td=>td.textContent=bz(sums[s][+td.dataset.c]))});
  const gr=tb.querySelector('tr[data-grand]'); const all=colSum(Object.values(sums)); if(gr&&all.length) [...gr.querySelectorAll('td[data-c]')].forEach(td=>td.textContent=bz(all[+td.dataset.c]));
  const al=tb.querySelector('tr[data-alloc]'); if(al&&all.length){const tv=JSON.parse(tb.dataset.team||'[]'); [...al.querySelectorAll('td[data-c]')].forEach(td=>{const c=+td.dataset.c; const d=(tv[c]??0)-all[c]; td.textContent=d===0?'-':bn(d); td.className=d<0?'over':d>0?'under':''})}
}
function sheetHTML(kind,secs,o){
  // secs: [{id,title,rows:[{label,cls,vals,canEdit,idx,del}],sub}] ; o:{grandLabel,teamVals,allocLabel}
  const head=`<thead><tr><th>${o.first||'Team'}</th>${MTH.map(m=>`<th>${m}</th>`).join('')}<th>Total</th></tr></thead>`;
  let body='';
  secs.forEach(s=>{
    body+=s.rows.map(r=>`<tr data-row data-sec="${s.id}" data-idx="${r.idx}"><td class="tgt-lbl">${esc(r.label)}${r.canEdit&&r.del?` <button type="button" class="tgt-x" data-del="${r.idx}" title="ลบแถวนี้" aria-label="ลบแถว ${esc(r.label)}">✕</button>`:''}</td>${r.vals.map((v,i)=>`<td><input class="tgt-in${r.canEdit?' ed':''}" inputmode="decimal" autocomplete="off" data-k="${kind}" data-m="${i}" aria-label="${esc(r.label)} ${MTH[i]}" value="${fv(v,true)}" ${r.est&&r.est[i]?`data-est="${r.est[i]}" placeholder="${fv(r.est[i],true)}"`:''} ${r.canEdit?'':'readonly tabindex="-1"'}></td>`).join('')}<td class="rt">${bz(r.vals.reduce((a,b,i)=>a+(b||r.est?.[i]||0),0))}</td></tr>`).join('');
    if(s.sub) body+=`<tr class="tgt-tot-row" data-subof="${s.id}"><td>${s.sub}</td>${Array.from({length:13},(_,c)=>`<td data-c="${c}"></td>`).join('')}</tr>`;
  });
  if(o.grandLabel) body+=`<tr class="tgt-grand" data-grand><td>${o.grandLabel}</td>${Array.from({length:13},(_,c)=>`<td data-c="${c}"></td>`).join('')}</tr>`;
  if(o.teamVals) body+=`<tr class="tgt-tot-row"><td>เป้าทีม (${esc(o.teamName)})</td>${o.teamVals.concat([o.teamVals.reduce((a,b)=>a+b,0)]).map(v=>`<td>${bz(v)}</td>`).join('')}</tr><tr class="tgt-alloc" data-alloc><td>ยังไม่ได้จัดสรร (เป้าทีม − รวมรายบุคคล)</td>${Array.from({length:13},(_,c)=>`<td data-c="${c}"></td>`).join('')}</tr>`;
  return `<div class="tgt-scroll tgt-sheet"><table class="tgt-sheettbl" data-cols="12" ${o.teamVals?`data-team='${JSON.stringify(o.teamVals.concat([o.teamVals.reduce((a,b)=>a+b,0)]))}'`:''}>${head}<tbody>${body}</tbody></table></div>`;
}
function wireSheet(root,onDirty){
  root.querySelectorAll('table.tgt-sheettbl').forEach(recalc); if(root._w) return; root._w=1;
  root.addEventListener('input',e=>{const i=e.target.closest('.tgt-in'); if(!i) return; BDIRTY=true; i.classList.remove('bad'); recalc(i.closest('table')); onDirty&&onDirty(i)});
  root.addEventListener('paste',pasteInto);
  root.addEventListener('focusin',e=>{if(e.target.classList.contains('tgt-in')&&!e.target.readOnly) setTimeout(()=>e.target.select(),0)});
  root.addEventListener('focusout',e=>{const i=e.target; if(i.classList&&i.classList.contains('tgt-in')&&i.dataset.k){const v=pn(i.value); if(v!=null&&!isNaN(v)) i.value=fv(v,i.dataset.z!=='0'&&i.dataset.k!=='act')}});
}
// ===== ตั้งเป้า =====
let TG=null;
async function bTarget(){
  TG=TG||{year:BF.year,mode:'team',team:'',lines:[],del:[]}; TG.lines=[]; TG.del=[]; if(!bWide()||!BM.manageTeams.includes(TG.team)) TG.team=bWide()?(BM.manageTeams[0]||''):BM.team;
  const b=$('#bbody');
  b.innerHTML=`<div class="tgt-panel tgt-filters"><div><label for="tY">ปีงบ</label><select id="tY">${BM.years.map(y=>`<option ${y===TG.year?'selected':''}>${y}</option>`).join('')}</select></div>
   <div><label>รูปแบบ</label><div class="tgt-seg" id="tM"><button type="button" data-m="team" class="${TG.mode==='team'?'on':''}">เป้าทีม (Team / Product / NB-RW)</button><button type="button" data-m="ind" class="${TG.mode==='ind'?'on':''}">เป้ารายบุคคล (อัตโนมัติจาก EST)</button></div></div>
   ${TG.mode==='ind'&&bWide()?`<div><label for="tT">ทีม</label><select id="tT">${BM.manageTeams.map(t=>`<option ${t===TG.team?'selected':''}>${t}</option>`).join('')}</select></div>`:''}
   <div class="tgt-actions"><button type="button" class="act" id="tSave">บันทึกทั้งหมด</button>${TG.mode==='team'?'<button type="button" class="sec" id="tCopy">คัดลอกเป้าจากปีก่อน</button>':''}${me.canExport?'<button type="button" class="sec" id="tExp">Export Excel</button>':''}</div></div>
   <div id="tBody" class="tgt-panel">กำลังโหลด…</div>`;
  $('#tY').onchange=e=>{if(BDIRTY&&!confirm('มีข้อมูลที่ยังไม่ได้บันทึก ต้องการทิ้งการแก้ไขหรือไม่?')){e.target.value=TG.year;return} BDIRTY=false; TG.year=+e.target.value; bTarget()};
  $('#tM').onclick=e=>{const x=e.target.closest('[data-m]'); if(!x||x.dataset.m===TG.mode) return; if(BDIRTY&&!confirm('มีข้อมูลที่ยังไม่ได้บันทึก ต้องการทิ้งการแก้ไขหรือไม่?')) return; BDIRTY=false; TG.mode=x.dataset.m; bTarget()};
  if($('#tT')) $('#tT').onchange=e=>{if(BDIRTY&&!confirm('มีข้อมูลที่ยังไม่ได้บันทึก ต้องการทิ้งการแก้ไขหรือไม่?')){e.target.value=TG.team;return} BDIRTY=false; TG.team=e.target.value; bTarget()};
  $('#tSave').onclick=tSave; if($('#tExp')) $('#tExp').onclick=tExport; if($('#tCopy')) $('#tCopy').onclick=tCopy;
  await tLoad();
}
async function tLoad(){
  TG.del=[];
  if(TG.mode==='team'){
    const r=await api('/api/bgt/targets?year='+TG.year); if(r.status!==200){$('#tBody').innerHTML=`<div class="err">${esc(r.data?.error||'โหลดไม่สำเร็จ')}</div>`;return}
    TG.lines=r.data.lines.map(l=>({id:l.id,team:l.team,product:l.product,biz:l.biz,label:`${l.team} (${l.product})`,sec:l.biz,prem:l.prem.slice(),comm:l.comm.slice(),updatedAt:l.updatedAt||'',canEdit:l.canEdit}));
  } else {
    const r=await api(`/api/bgt/ind-targets?year=${TG.year}&team=${encodeURIComponent(TG.team)}`); if(r.status!==200){$('#tBody').innerHTML=`<div class="err">${esc(r.data?.error||'โหลดไม่สำเร็จ')}</div>`;return}
    TG.lines=r.data.rows.map(l=>({memberId:l.memberId,label:l.name,sec:'ind',prem:l.prem.slice(),comm:l.comm.slice(),est:{prem:l.estPrem||Array(12).fill(0),comm:l.estComm||Array(12).fill(0)},updatedAt:l.updatedAt||'',canEdit:true}));
    const t=await api('/api/bgt/targets?year='+TG.year); TG.teamVals={prem:Array(12).fill(0),comm:Array(12).fill(0)};
    if(t.status===200) t.data.lines.filter(l=>l.team===TG.team).forEach(l=>{for(let i=0;i<12;i++){TG.teamVals.prem[i]+=l.prem[i];TG.teamVals.comm[i]+=l.comm[i]}});
  }
  tDraw();
}
function tDraw(){
  const secs=k=>TG.mode==='team'?['RW','NB'].map(s=>({id:s,rows:TG.lines.map((l,idx)=>({l,idx})).filter(x=>x.l.sec===s).map(x=>({label:x.l.label,vals:x.l[k],canEdit:x.l.canEdit,idx:x.idx,del:true})),sub:`Total - ${s}`}))
    :[{id:'ind',rows:TG.lines.map((l,idx)=>({label:l.label,vals:l[k],est:l.est[k],canEdit:true,idx})),sub:null}];
  const o=k=>TG.mode==='team'?{grandLabel:k==='prem'?'Premium Total':'Comm Total',first:'Team'}:{grandLabel:'รวมรายบุคคล',first:'Sales',teamVals:TG.teamVals[k],teamName:TG.team};
  const add=TG.mode==='team'&&BM.manageTeams.length?`<div class="tgt-addrow"><b>เพิ่มแถวเป้า</b><select id="aTeam" aria-label="Team">${BM.manageTeams.map(t=>`<option>${t}</option>`).join('')}</select><select id="aProd" aria-label="Product">${(BM.productsActive||BM.products).map(p=>`<option>${esc(p)}</option>`).join('')}</select><select id="aBiz" aria-label="Type"><option value="RW">RW</option><option value="NB">NB</option></select><button type="button" class="sec" id="aBtn">+ เพิ่ม</button></div>`:'';
  $('#tBody').innerHTML=`<p class="tgt-note">${TG.mode==='team'?'แก้ตัวเลขในช่องได้โดยตรง หรือคัดลอกจาก Excel แล้ววาง (Ctrl+V) ที่ช่องแรกที่ต้องการ · ช่องว่าง/"-" = 0 · รวมรายเดือนและรวมทั้งปีคำนวณให้อัตโนมัติ · เป้าระดับ Division/Company คือผลรวมของเป้าทีม (ไม่ต้องกรอกซ้ำ จึงไม่มีการบวกซ้ำ)':'<b>ตัวเลขเอียงสีเทา = ดึงจาก EST ของเคสใน Prospect อัตโนมัติ</b> ตามเดือนของ Eff. Date และชื่อ Sale (นับทุกสถานะ) · พิมพ์ตัวเลขทับเดือนไหน เดือนนั้นใช้ยอดที่ตั้งเอง · ลบให้ว่างเพื่อกลับไปใช้ EST · Premium กับ Commission แยกกัน'}</p>${add}
   <h2 class="tgt-h">PREMIUM TARGET BY ${TG.mode==='team'?'ALL':'MEMBER'} — ${TG.year}</h2>${sheetHTML('prem',secs('prem'),o('prem'))}
   <h2 class="tgt-h cm">COMMISSION TARGET BY ${TG.mode==='team'?'ALL':'MEMBER'} — ${TG.year}</h2>${sheetHTML('comm',secs('comm'),o('comm'))}
   ${TG.lines.length?'':'<div class="tgt-banner">ยังไม่มีเป้าในปีนี้ — ใช้ "คัดลอกเป้าจากปีก่อน" หรือ "เพิ่มแถวเป้า"</div>'}`;
  const root=$('#tBody'); wireSheet(root);
  root.onclick=e=>{const d=e.target.closest('[data-del]'); if(d){tFlush(); const l=TG.lines[+d.dataset.del]; if(!confirm(`ลบแถว ${l.label} (${l.sec})? การลบมีผลเมื่อกดบันทึกทั้งหมด`)) return; if(l.id) TG.del.push(l.id); TG.lines.splice(+d.dataset.del,1); BDIRTY=true; tDraw()}
    if(e.target.id==='aBtn'){tFlush(); const team=$('#aTeam').value,product=$('#aProd').value,biz=$('#aBiz').value; if(TG.lines.some(l=>l.team===team&&l.product===product&&l.biz===biz)){toast(`มีแถว ${team} (${product}/${biz}) อยู่แล้ว`,'bad');return}
      TG.lines.push({team,product,biz,label:`${team} (${product})`,sec:biz,prem:Array(12).fill(0),comm:Array(12).fill(0),updatedAt:'',canEdit:true}); BDIRTY=true; tDraw()}};
}
function tFlush(){   // อ่านค่าจากช่องกรอกกลับเข้าโมเดล (ก่อนวาดใหม่/บันทึก) คืนค่า false ถ้ามีช่องที่ไม่ใช่ตัวเลข
  let ok=true;
  ['prem','comm'].forEach(k=>$('#tBody').querySelectorAll(`.tgt-in[data-k="${k}"]`).forEach(i=>{const l=TG.lines[+i.closest('tr').dataset.idx]; if(!l||!l.canEdit) return; const v=pn(i.value); if(isNaN(v)||(v??0)<0){i.classList.add('bad'); ok=false} else l[k][+i.dataset.m]=v??0}));
  return ok;
}
async function tSave(){
  if(!tFlush()){toast('มีช่องที่ไม่ใช่ตัวเลข หรือเป็นค่าติดลบ (ไฮไลต์สีแดง) กรุณาแก้ก่อนบันทึก','bad');return}
  $('#tSave').disabled=true; let r;
  if(TG.mode==='team') r=await api('/api/bgt/targets?year='+TG.year,'PUT',{lines:TG.lines.filter(l=>l.canEdit).map(l=>({id:l.id||null,team:l.team,product:l.product,biz:l.biz,prem:l.prem,comm:l.comm,updatedAt:l.updatedAt})),deleteIds:TG.del});
  else r=await api(`/api/bgt/ind-targets?year=${TG.year}&team=${encodeURIComponent(TG.team)}`,'PUT',{rows:TG.lines.map(l=>({memberId:l.memberId,prem:l.prem,comm:l.comm,updatedAt:l.updatedAt}))});
  $('#tSave').disabled=false;
  if(r.status===200){BDIRTY=false; toast(`บันทึกแล้ว (${r.data.saved??0} รายการ${r.data.deleted?`, ลบ ${r.data.deleted}`:''})`); await tLoad()} else toast(`บันทึกไม่สำเร็จ (${r.status}): ${r.data?.error||''}`+(r.status===409?' — กดแท็บนี้ใหม่เพื่อโหลดข้อมูลล่าสุด':''),'bad');
}
async function tCopy(){
  if(BDIRTY&&!confirm('มีข้อมูลที่ยังไม่ได้บันทึก การคัดลอกจะโหลดข้อมูลใหม่และทิ้งการแก้ไข ต้องการทำต่อหรือไม่?')) return;
  if(!confirm(`คัดลอกเป้าปี ${TG.year-1} มาเป็นปี ${TG.year}? (เฉพาะแถวที่ยังไม่มีในปี ${TG.year} ไม่เขียนทับของเดิม)`)) return;
  const r=await api('/api/bgt/targets/copy-prev?year='+TG.year,'POST'); BDIRTY=false;
  if(r.status===200){toast(`คัดลอกแล้ว ${r.data.copied} แถว (ข้าม ${r.data.skipped} แถวที่มีอยู่แล้ว)`); await tLoad()} else toast(r.data?.error||'คัดลอกไม่สำเร็จ','bad');
}
// ไฟล์ของ Budget สร้างในเบราว์เซอร์ จึงถามฐานข้อมูลก่อนทุกครั้งว่ายังมีสิทธิ์ Export (และบันทึก Audit log)
async function exportOk(kind){ const r=await api('/api/bgt/export-check','POST',{kind}); if(r.status===200) return true; toast(r.data?.error||'Export ไม่สำเร็จ','bad'); return false }
async function tExport(){
  if(!await exportOk('target')) return;
  tFlush(); const team=TG.mode==='team';
  const cols=[...(team?[{h:'Team',t:'text',w:10},{h:'Product',t:'text',w:12},{h:'Type',t:'text',w:8}]:[{h:'Sales',t:'text',w:26},{h:'Team',t:'text',w:10}]),...MTH.map((_,i)=>({h:'M'+(i+1),t:'money',w:15})),{h:'Total',t:'money',w:17}];
  SFXlsxOut.download(`target-${TG.mode}-${TG.year}.xlsx`,[['prem','Premium'],['comm','Commission']].map(([k,n])=>({name:`${n} Target ${TG.year}`,cols,
    rows:TG.lines.map(l=>{const v=l[k].map((x,i)=>x||l.est?.[k][i]||0); return [...(team?[l.team,l.product,l.biz]:[l.label,TG.team]),...v,v.reduce((a,b)=>a+b,0)]})})));
}
// ===== กรอกยอดจริง =====
let EF=null;
async function bEntry(){
  EF=EF||{}; EF.year=EF.year||BF.year; EF.month=EF.month||BF.month; EF.team=bWide()?(BM.manageTeams.includes(EF.team)?EF.team:BM.manageTeams[0]):BM.team;
  const b=$('#bbody');
  b.innerHTML=`<div class="tgt-panel tgt-filters"><div><label for="eY">ปี</label><select id="eY">${BM.years.map(y=>`<option ${y===EF.year?'selected':''}>${y}</option>`).join('')}</select></div>
   <div><label for="eM">เดือน</label><select id="eM">${MTH.map((m,i)=>`<option value="${i+1}" ${i+1===EF.month?'selected':''}>${m}</option>`).join('')}</select></div>
   ${bWide()?`<div><label for="eT">ทีม</label><select id="eT">${BM.manageTeams.map(t=>`<option ${t===EF.team?'selected':''}>${t}</option>`).join('')}</select></div>`:`<div><label>ทีม</label><b class="tgt-fix">${esc(EF.team)}</b></div>`}
   <div class="tgt-actions"><button type="button" class="act" id="eSave">บันทึกทั้งหมด</button>${me.canExport?'<button type="button" class="sec" id="eExp">Export Excel</button>':''}${BM.canClearSample&&BM.sampleCount>0?'<button type="button" class="sec" id="eClr">ล้างข้อมูลตัวอย่าง</button>':''}</div></div>
   <div id="eBody" class="tgt-panel">กำลังโหลด…</div>`;
  const chg=(id,k,num)=>{$(id).onchange=e=>{if(BDIRTY&&!confirm('มีข้อมูลที่ยังไม่ได้บันทึก ต้องการทิ้งการแก้ไขหรือไม่?')){e.target.value=EF[k];return} BDIRTY=false; EF[k]=num?+e.target.value:e.target.value; bEntry()}};
  chg('#eY','year',1); chg('#eM','month',1); if($('#eT')) chg('#eT','team');
  $('#eSave').onclick=eSave; if($('#eExp')) $('#eExp').onclick=eExport; if($('#eClr')) $('#eClr').onclick=eClear;
  const r=await api(`/api/bgt/actuals?year=${EF.year}&month=${EF.month}&team=${encodeURIComponent(EF.team)}`);
  if(r.status!==200){$('#eBody').innerHTML=`<div class="err">${esc(r.data?.error||'โหลดไม่สำเร็จ')}</div>`;return}
  EF.rows=r.data.rows; EF.product=r.data.product; eDraw();
}
function eDraw(){
  const cell=(v,c,i)=>`<td><input class="tgt-in ed" inputmode="decimal" autocomplete="off" data-k="act" data-m="${c}" data-r="${i}" aria-label="${esc(EF.rows[i].name)} ${['NB Premium','RW Premium','','NB Commission','RW Commission'][c]}" value="${fv(v,false)}"></td>`;
  const body=EF.rows.map((r,i)=>`<tr data-row data-sec="a" data-idx="${i}"><td class="tgt-lbl">${esc(r.name)}${r.sample?' <span class="tgt-tag">ตัวอย่าง</span>':''}</td>${cell(r.nbPrem,0,i)}${cell(r.rwPrem,1,i)}<td class="tt" data-t="p">-</td>${cell(r.nbComm,3,i)}${cell(r.rwComm,4,i)}<td class="tt" data-t="c">-</td>
    <td><input class="tgt-in ed rm" data-k="actr" data-m="6" maxlength="500" placeholder="หมายเหตุ / เหตุผลกรณีติดลบ" value="${esc(r.remark)}" aria-label="Remark ${esc(r.name)}"></td><td class="tgt-upd">${r.has?esc((r.updatedBy||'')+' · '+dmyt(r.updatedAt)):'<small>ยังไม่บันทึก</small>'}</td></tr>`).join('');
  $('#eBody').innerHTML=`<p class="tgt-note">กรอกยอดจริงของลูกทีมทุกคนในหน้าเดียว แล้วกด "บันทึกทั้งหมด" · <b>ช่องว่าง = ยังไม่บันทึก</b> (ต่างจาก 0 ที่หมายถึงบันทึกว่าไม่มียอด) · ยอดติดลบ (ยกเลิก/ปรับปรุง) ต้องใส่เหตุผลในช่อง Remark · แก้ซ้ำเดือนเดิมจะอัปเดตรายการเดิม ไม่สร้างซ้ำ · วางจาก Excel ได้ (Ctrl+V) · Product: <b>${esc(EF.product)}</b> (ตามทีม) · ยอดทีมรวมจากลูกทีมอัตโนมัติ</p>
   <h2 class="tgt-h">${esc(EF.team)} — ${MTH[EF.month-1]} ${EF.year}</h2><div class="tgt-scroll tgt-sheet"><table class="tgt-sheettbl tgt-act"><thead><tr><th>Sales</th><th>NB Premium</th><th>RW Premium</th><th>Total Premium</th><th>NB Commission</th><th>RW Commission</th><th>Total Commission</th><th>Remark</th><th>อัปเดตล่าสุด</th></tr></thead>
   <tbody>${body||'<tr><td colspan="9">ทีมนี้ยังไม่มีสมาชิก</td></tr>'}</tbody><tfoot><tr class="tgt-grand"><td>รวมทีม (อัตโนมัติ)</td><td data-f="0">-</td><td data-f="1">-</td><td data-f="p">-</td><td data-f="3">-</td><td data-f="4">-</td><td data-f="c">-</td><td></td><td></td></tr></tfoot></table></div>`;
  const tb=$('#eBody table'); const calc=()=>{const sum={};
    tb.querySelectorAll('tbody tr[data-row]').forEach(tr=>{const g=c=>{const v=pn(tr.querySelector(`.tgt-in[data-m="${c}"]`).value); return v==null||isNaN(v)?0:v}; const p=g(0)+g(1),c2=g(3)+g(4); tr.querySelector('[data-t="p"]').textContent=bn(p); tr.querySelector('[data-t="c"]').textContent=bn(c2); [0,1,3,4].forEach(c=>sum[c]=(sum[c]||0)+g(c)); sum.p=(sum.p||0)+p; sum.c=(sum.c||0)+c2});
    tb.querySelectorAll('tfoot [data-f]').forEach(td=>td.textContent=bn(sum[td.dataset.f]||0))};
  calc();
  const root=$('#eBody'); root.addEventListener('input',e=>{if(e.target.closest('.tgt-in')){BDIRTY=true;e.target.classList.remove('bad');calc()}}); root.addEventListener('paste',pasteInto);
  root.addEventListener('focusin',e=>{if(e.target.classList.contains('tgt-in')&&e.target.dataset.k==='act') setTimeout(()=>e.target.select(),0)});
  root.addEventListener('focusout',e=>{const i=e.target; if(i.dataset&&i.dataset.k==='act'){const v=pn(i.value); if(v!=null&&!isNaN(v)) i.value=fv(v,false)}});
}
async function eSave(){
  const tb=$('#eBody table'); let ok=true; const rows=[];
  tb.querySelectorAll('tbody tr[data-row]').forEach(tr=>{const r=EF.rows[+tr.dataset.idx]; const g=c=>{const i=tr.querySelector(`.tgt-in[data-m="${c}"]`); const v=pn(i.value); if(isNaN(v)){i.classList.add('bad'); ok=false} return isNaN(v)?null:v};
    const nbPrem=g(0),rwPrem=g(1),nbComm=g(3),rwComm=g(4),remark=tr.querySelector('.rm').value;
    if([nbPrem,rwPrem,nbComm,rwComm].some(v=>v!=null&&v<0)&&!remark.trim()){tr.querySelector('.rm').classList.add('bad'); ok=false}
    rows.push({memberId:r.memberId,nbPrem,rwPrem,nbComm,rwComm,remark,updatedAt:r.updatedAt||''})});
  if(!ok){toast('มีช่องที่ไม่ใช่ตัวเลข หรือยอดติดลบที่ยังไม่ได้ใส่เหตุผล (ไฮไลต์สีแดง)','bad');return}
  $('#eSave').disabled=true; const r=await api('/api/bgt/actuals','PUT',{team:EF.team,year:EF.year,month:EF.month,rows}); $('#eSave').disabled=false;
  if(r.status===200){BDIRTY=false; toast(`บันทึกแล้ว (${r.data.saved} รายการที่มีการเปลี่ยนแปลง)`); const m=await api('/api/bgt/meta'); if(m.status===200) BM=m.data; bEntry()} else toast(`บันทึกไม่สำเร็จ (${r.status}): ${r.data?.error||''}`+(r.status===409?' — กดแท็บนี้ใหม่เพื่อโหลดข้อมูลล่าสุด':''),'bad');
}
async function eExport(){
  if(!await exportOk('actual')) return;
  const rows=[];
  $('#eBody table').querySelectorAll('tbody tr[data-row]').forEach(tr=>{const r=EF.rows[+tr.dataset.idx]; const g=c=>{const x=tr.querySelector(`.tgt-in[data-m="${c}"]`).value,v=pn(x); return Number.isNaN(v)?x:v}; const a=g(0),b=g(1),c=g(3),d=g(4),sum=(x,y)=>(Number(x)||0)+(Number(y)||0);
    rows.push([r.name,a,b,sum(a,b),c,d,sum(c,d),tr.querySelector('.rm').value,r.updatedBy,r.updatedAt])});
  SFXlsxOut.download(`actual-${EF.team}-${EF.year}-${String(EF.month).padStart(2,'0')}.xlsx`,[{name:`Actual ${EF.year}-${String(EF.month).padStart(2,'0')}`,
    cols:[{h:'Sales',t:'text',w:26},...['NB Premium','RW Premium','Total Premium','NB Commission','RW Commission','Total Commission'].map(h=>({h,t:'money',w:18})),{h:'Remark',t:'text',w:34},{h:'Updated By',t:'text'},{h:'Updated At',t:'datetime'}],rows}]);
}
async function eClear(){
  if(!confirm('ล้างข้อมูลตัวอย่างทั้งหมด (ยอดจริงตัวอย่าง + เป้ารายบุคคลตัวอย่าง)? เป้าทีมที่นำเข้าจาก Excel และข้อมูลที่ผู้ใช้กรอกเองจะไม่ถูกลบ')) return;
  const r=await api('/api/bgt/clear-sample','POST'); if(r.status===200){BDIRTY=false; toast(`ล้างแล้ว: ยอดจริง ${r.data.actuals} รายการ, เป้ารายบุคคล ${r.data.individualTargets} รายการ`); const m=await api('/api/bgt/meta'); if(m.status===200) BM=m.data; bEntry()} else toast(r.data?.error||'ล้างไม่สำเร็จ','bad');
}

// ---------- จัดการสิทธิ์ผู้ใช้ ----------
function admToast(t,k){let m=document.getElementById('admToast');if(!m){m=document.createElement('div');m.id='admToast';m.setAttribute('role','status');m.style.cssText='position:fixed;right:16px;bottom:16px;max-width:380px;padding:10px 14px;border-radius:10px;color:#fff;z-index:30;font-size:14px';document.body.appendChild(m)}m.style.background=k==='bad'?'#a93226':'#117044';m.textContent=t;m.style.display='block';clearTimeout(m._t);m._t=setTimeout(()=>{m.style.display='none'},4500)}
let adminTab='users';
async function renderAdmin(){
  const T=[['users','ผู้ใช้และสิทธิ์'],...(me.role==='Admin'?[['exports','สิทธิ์ Export']]:[]),['teams','ทีมและลูกทีม'],...(me.role==='Admin'?[['master','ข้อมูลตัวเลือก']]:[]),['labels','ชื่อหัวข้อและลำดับ'],['import','นำเข้าข้อมูล'],...(me.role==='Admin'?[['trash','ดีลที่ถูกลบ']]:[]),['audit','Audit log']];
  if(!T.some(x=>x[0]===adminTab)) adminTab='users';
  $('#page').innerHTML=`<div class="tabs">${T.map(([k,l])=>`<button data-t="${k}" class="${adminTab===k?'on':''}">${l}</button>`).join('')}</div><div id="adm"></div>`;
  $('#page').onclick=e=>{if(e.target.dataset.t){adminTab=e.target.dataset.t;renderAdmin()}};
  adminTab==='users'?adminUsers():adminTab==='teams'?adminTeams():adminTab==='exports'?adminExports():adminTab==='master'?adminMaster():adminTab==='labels'?adminLabels():adminTab==='import'?adminImport():adminTab==='trash'?adminTrash():adminAudit();
}
// ---------- ชื่อหัวข้อและลำดับเมนู/แท็บ ----------
async function adminLabels(){
  const r=await api('/api/ui-config'); if(r.status!==200){$('#adm').innerHTML=`<div class="box err">${esc(r.data?.error||'เปิดไม่ได้')}</div>`;return}
  const G=r.data.groups.map(g=>({...g,items:g.items.map(i=>({...i}))}));
  const draw=()=>{
    $('#adm').innerHTML=`<div class="box"><b>ชื่อหัวข้อและลำดับ</b><p class="hint" style="margin:6px 0 0">เปลี่ยนชื่อที่แสดงและสลับลำดับของเมนูกับแท็บ (กดลูกศร ↑ ↓) · มีผลกับทุกคนหลังบันทึก · <b>ไม่เปลี่ยนสิทธิ์</b> ใครเห็นเมนูหรือแท็บไหนยังเป็นไปตามเดิม · ปล่อยช่องชื่อว่างเพื่อกลับไปใช้ชื่อเริ่มต้น · ถ้าสลับลำดับ หน้าแรกที่เปิดของเมนูนั้นจะเป็นหัวข้อบนสุดที่ผู้ใช้เห็น</p></div><div id="lmsg"></div>`+
    G.map((g,gi)=>`<div class="box"><h3>${esc(g.title)}</h3><div class="tbl"><table><tr><th>ลำดับ</th><th>ชื่อที่แสดง</th><th>ชื่อเริ่มต้น</th></tr>${g.items.map((i,n)=>`<tr data-g="${gi}" data-n="${n}"><td><button type="button" data-mv="-1" ${n===0?'disabled':''} aria-label="ขึ้น">↑</button><button type="button" data-mv="1" ${n===g.items.length-1?'disabled':''} aria-label="ลง">↓</button></td><td><input name="lb" maxlength="24" value="${esc(i.label===i.defaultLabel?'':i.label)}" placeholder="${esc(i.defaultLabel)}" style="width:200px"></td><td class="hint">${esc(i.defaultLabel)}</td></tr>`).join('')}</table></div></div>`).join('')+
    `<div class="box"><button class="act" id="lbSave">บันทึก</button> <button id="lbReset">คืนค่าเริ่มต้นทั้งหมด</button></div>`;
  };
  const sync=()=>document.querySelectorAll('#adm tr[data-g]').forEach(tr=>{ const i=G[+tr.dataset.g].items[+tr.dataset.n]; const v=tr.querySelector('[name=lb]').value.trim(); i.label=v||i.defaultLabel; i._v=v });
  const say=(t,bad)=>{ const m=$('#lmsg'); if(m){ m.innerHTML=`<div class="box ${bad?'err':'ok'}">${esc(t)}</div>` } };
  draw();
  $('#adm').onclick=async e=>{
    const mv=e.target.closest('[data-mv]');
    if(mv){ sync(); const tr=mv.closest('tr'), g=G[+tr.dataset.g], n=+tr.dataset.n, m=n+(+mv.dataset.mv); [g.items[n],g.items[m]]=[g.items[m],g.items[n]]; draw(); return }
    if(e.target.id==='lbReset'){ G.forEach(g=>g.items.forEach(i=>i.label=i.defaultLabel)); const ord={nav:DEF_ORD.nav,budget:DEF_ORD.budget,prospect:DEF_ORD.prospect}; G.forEach(g=>g.items.sort((a,b)=>ord[g.group].indexOf(a.key)-ord[g.group].indexOf(b.key))); draw(); say('คืนค่าเริ่มต้นในหน้าจอแล้ว — กด "บันทึก" เพื่อยืนยัน'); return }
    if(e.target.id==='lbSave'){
      sync(); const labels={}, order={};
      G.forEach(g=>{ order[g.group]=g.items.map(i=>i.key); g.items.forEach(i=>{ labels[g.group+'.'+i.key]=i._v||'' }) });
      const rr=await api('/api/admin/ui-config','PUT',{labels,order});
      if(rr.status===200){ UI=rr.data; renderNav(); if(current==='admin') $('#title').textContent='จัดการสิทธิ์ผู้ใช้'; admToast('บันทึกแล้ว'); adminLabels() } else say(rr.data?.error||'บันทึกไม่สำเร็จ',true);
    }
  };
}
// ---------- สิทธิ์ Export (ระยะที่ 10, เฉพาะ Admin): ติ๊กแล้วบันทึกทันที ----------
async function adminExports(){
  const r=await api('/api/admin/exports'); if(r.status!==200){$('#adm').innerHTML=`<div class="box err">${esc(r.data?.error||'เปิดไม่ได้')}</div>`;return}
  const us=r.data.users, cnt=()=>us.filter(u=>u.canExport&&u.active).length;
  $('#adm').innerHTML=`<div class="box"><b>สิทธิ์ Export ข้อมูล</b><p class="hint" style="margin:6px 0 0">ติ๊กเพื่อให้คนนั้น Export ไฟล์ Excel จาก Prospect และ Budget ได้ · <b>บันทึกทันทีที่ติ๊ก</b> · แต่ละคน Export ได้เฉพาะข้อมูลที่ตัวเองมองเห็นอยู่แล้ว · คนที่ไม่ติ๊กจะไม่เห็นปุ่ม Export · ทุกครั้งที่ Export บันทึกใน Audit log</p></div>
  <div class="box"><h3>Export ได้ <span id="xCnt">${cnt()}</span> คน</h3><div class="tbl"><table><tr><th>Export ได้</th><th>ผู้ใช้</th><th>ตำแหน่ง</th><th>ทีม</th><th>Export ล่าสุด</th></tr>${us.map((u,i)=>`<tr style="${u.active?'':'opacity:.6'}"><td><input type="checkbox" data-x="${i}" aria-label="ให้ ${esc(u.name)} Export ได้" ${u.canExport?'checked':''} ${u.always?'disabled':''}>${u.always?' <span class="hint">ได้เสมอ</span>':''}</td><td><b>${esc(u.name)}</b><div class="hint">${esc(u.id)}${u.active?'':' · ปิดใช้งาน'}</div></td><td>${esc(posName(u))}</td><td>${esc(u.team||'-')}</td><td>${esc(dmyt(u.last)||'-')}</td></tr>`).join('')}</table></div></div>`;
  $('#adm').onclick=null;
  $('#adm').onchange=async e=>{ const c=e.target; if(c.dataset.x===undefined) return; const u=us[+c.dataset.x], allow=c.checked; c.disabled=true;
    const rr=await api('/api/admin/exports','PUT',{id:u.id,allow}); c.disabled=false;
    if(rr.status===200){u.canExport=allow; $('#xCnt').textContent=cnt(); admToast((allow?'ให้สิทธิ์ Export แก่ ':'ถอนสิทธิ์ Export ของ ')+u.name+' แล้ว')} else {c.checked=!allow; admToast(rr.data?.error||'บันทึกไม่สำเร็จ','bad')} };
}
// ---------- ข้อมูลตัวเลือก (ระยะที่ 9, เฉพาะ Admin): Division / Product / Type / ตำแหน่ง / บริษัทประกัน ----------
const MASTER=[
 ['division','Division','กลุ่มงานของทีม ใช้แยกคอลัมน์ในรายงาน Budget',20,'ทีม'],
 ['bgt_product','Product ของทีม / Budget','ใช้ตอนเพิ่มทีมและตั้งเป้า Budget',30,'ทีม/เป้า/ยอด'],
 ['p_product','Products ของ Prospect','ใช้ในฟอร์มและตัวกรองของ Prospect',30,'ดีล'],
 ['type','Type ของผู้ใช้','ป้ายบอกประเภท ไม่มีผลต่อสิทธิ์',20,'ผู้ใช้'],
 ['position','ตำแหน่ง','ตำแหน่งใหม่ต้องเลือกว่าใช้สิทธิ์เหมือนตำแหน่งหลักใด ตำแหน่งหลักปิดหรือลบไม่ได้',20,'ผู้ใช้'],
 ['insurer','บริษัทประกัน','ใช้ในช่อง Insurer และ Insurer - Quotations ของ Prospect',40,'ดีล']];
const BASE_TH={VP:'VP (เห็นและแก้ทีมที่ Admin ติ๊กให้)',AVP:'AVP (เห็นและแก้ทีมที่ Admin ติ๊กให้)',M:'M (ทั้งทีมของตัวเอง ทีมละ 1 คน)',AM:'AM (เฉพาะงานของตัวเอง)','Sale Rep.':'Sale Rep. (เฉพาะงานของตัวเอง)'};
let masterKind='division';
async function adminMaster(){
  const r=await api('/api/admin/master'); if(r.status!==200){$('#adm').innerHTML=`<div class="box err">${esc(r.data?.error||'เปิดไม่ได้')}</div>`;return}
  const L=r.data.lists; let insSort=r.data.insurerSort||'manual';
  const draw=(msg,bad)=>{
    const [k,title,hint,max,unit]=MASTER.find(x=>x[0]===masterKind), it=L[k]||[], pos=k==='position', ins=k==='insurer', auto=ins&&insSort==='alpha';
    $('#adm').innerHTML=`<div class="box"><b>ข้อมูลตัวเลือก</b><p class="hint" style="margin:6px 0 0">เพิ่มรายการที่ใช้ในฟอร์มต่างๆ ได้เอง มีผลเมื่อผู้ใช้รีเฟรชหน้า · <b>ปิดใช้</b> = ไม่ให้เลือกในรายการใหม่ แต่ข้อมูลเดิมยังอยู่ครบ · <b>ลบ</b> ได้เฉพาะที่ไม่มีข้อมูลใช้ · เปลี่ยนชื่อไม่ได้ ให้เพิ่มชื่อใหม่แล้วปิดชื่อเดิม · ทุกการแก้ไขบันทึกใน Audit log</p>
     <div class="mkinds" role="group" aria-label="เลือกรายการ">${MASTER.map(([v,l])=>`<button type="button" data-mk="${v}" class="${v===k?'act':''}" aria-pressed="${v===k}">${esc(l)}</button>`).join('')}</div></div>
    <div class="box"><h3>${esc(title)} (${it.length})</h3><p class="hint" style="margin:0 0 10px">${esc(hint)}</p>
     <form id="mAdd" class="madd"><input name="name" maxlength="${max}" placeholder="ชื่อใหม่" aria-label="ชื่อใหม่" autocomplete="off">${pos?`<select name="base" aria-label="ใช้สิทธิ์เหมือน"><option value="">— ใช้สิทธิ์เหมือน —</option>${r.data.bases.map(b=>`<option value="${esc(b)}">${esc(BASE_TH[b]||b)}</option>`).join('')}</select>`:''}<button class="act">เพิ่ม</button> <span id="mMsg" role="status" style="color:var(--${bad?'bad':'ok'})">${esc(msg||'')}</span></form>
     ${ins?`<div class="msort"><label>เรียงลำดับ <select id="insSort"><option value="alpha" ${auto?'selected':''}>ตามตัวอักษร A–Z, ก–ฮ (อัตโนมัติ)</option><option value="manual" ${auto?'':'selected'}>จัดลำดับเอง (ปุ่ม ↑ ↓)</option></select></label> <span class="hint">${auto?'บริษัทที่เพิ่มใหม่เข้าตำแหน่งตามตัวอักษรเอง':'บริษัทที่เพิ่มใหม่จะต่อท้าย'} · หน้า Prospect ใช้ลำดับเดียวกันนี้</span></div>`:''}
     <div class="tbl"><table><tr><th>ลำดับ</th><th>ชื่อ</th>${pos?'<th>สิทธิ์</th>':''}<th>ใช้อยู่</th><th>สถานะ</th><th></th></tr>${it.map((x,i)=>`<tr data-n="${i}" style="${x.active?'':'opacity:.6'}"><td>${auto?i+1:`<button type="button" data-mmv="-1" ${i===0?'disabled':''} aria-label="ขึ้น">↑</button><button type="button" data-mmv="1" ${i===it.length-1?'disabled':''} aria-label="ลง">↓</button>`}</td><td><b>${esc(x.name)}</b></td>${pos?`<td>${x.fixed?'<span class="hint">ตำแหน่งหลัก</span>':'เหมือน '+esc(x.base)}</td>`:''}<td>${x.used} ${esc(unit)}</td><td>${x.active?'เปิดใช้':'ปิดใช้'}</td>
      <td class="acts">${x.fixed?'':`<button type="button" data-mact>${x.active?'ปิดใช้':'เปิดใช้'}</button> <button type="button" class="danger" data-mdel ${x.used?'disabled title="มีข้อมูลใช้อยู่ ลบไม่ได้ — ปิดใช้แทน"':''}>ลบ</button>`}</td></tr>`).join('')}</table></div></div>`;
  };
  const run=async(path,method,body,okText)=>{ const rr=await api(path,method,{kind:masterKind,...body}); if(rr.status===200) L[masterKind]=rr.data.items; draw(rr.status===200?okText:(rr.data?.error||'ไม่สำเร็จ'),rr.status!==200); return rr.status===200 };
  draw();
  $('#adm').onchange=async e=>{ if(e.target.id!=='insSort') return; const mode=e.target.value; e.target.disabled=true;
    const rr=await api('/api/admin/master/insurer-sort','PUT',{mode}); if(rr.status===200){insSort=mode; L.insurer=rr.data.items}
    draw(rr.status===200?(mode==='alpha'?'เรียงตามตัวอักษรแล้ว':'เปลี่ยนเป็นจัดลำดับเองแล้ว'):(rr.data?.error||'ไม่สำเร็จ'),rr.status!==200) };
  $('#adm').onsubmit=async e=>{ if(e.target.id!=='mAdd') return; e.preventDefault(); const f=e.target, name=f.elements.name.value.trim(), base=f.elements.base?f.elements.base.value:undefined;
    const say=t=>{const m=$('#mMsg'); m.style.color='var(--bad)'; m.textContent=t};
    if(!name){say('กรุณากรอกชื่อ');return} if(masterKind==='position'&&!base){say('กรุณาเลือกว่าใช้สิทธิ์เหมือนตำแหน่งใด');return}
    const rr=await api('/api/admin/master','POST',{kind:masterKind,name,base}); if(rr.status===200){L[masterKind]=rr.data.items; draw('เพิ่ม '+name+' แล้ว')} else say(rr.data?.error||'ไม่สำเร็จ') };
  $('#adm').onclick=async e=>{
    const b=e.target.closest('button'); if(!b||b.disabled) return;
    if(b.dataset.mk){masterKind=b.dataset.mk;draw();return}
    const tr=b.closest('tr[data-n]'); if(!tr) return; const it=L[masterKind], n=+tr.dataset.n, x=it[n];
    if(b.dataset.mmv){ const names=it.map(v=>v.name), m=n+(+b.dataset.mmv); [names[n],names[m]]=[names[m],names[n]]; await run('/api/admin/master/order','PUT',{names},'บันทึกลำดับแล้ว'); return }
    if(b.dataset.mact!==undefined){ await run('/api/admin/master','PUT',{name:x.name,active:!x.active},(x.active?'ปิดใช้ ':'เปิดใช้ ')+x.name+' แล้ว'); return }
    if(b.dataset.mdel!==undefined){ if(!confirm('ลบ '+x.name+' ออกจากรายการ?')) return; await run('/api/admin/master','DELETE',{name:x.name},'ลบ '+x.name+' แล้ว') }
  };
}
const ymNow=()=>new Date().toISOString().slice(0,7);
const optList=(arr,sel,ph)=>(ph!=null?`<option value="">${esc(ph)}</option>`:'')+arr.map(x=>{const v=Array.isArray(x)?x[0]:x,l=Array.isArray(x)?x[1]:x;return `<option value="${esc(v)}" ${v===sel?'selected':''}>${esc(l)}</option>`}).join('');
// ---------- ก. ทีมและลูกทีม ----------
async function adminTeams(){
  const r=await api('/api/admin/teams'); if(r.status!==200){$('#adm').innerHTML=`<div class="box err">${esc(r.data?.error||'เปิดไม่ได้')}</div>`;return}
  const D=r.data, teams=D.teams, active=teams.filter(t=>t.active);
  const members=teams.flatMap(t=>t.members.filter(m=>m.active).map(m=>({...m,team:t.name})));
  const pend=D.moves.filter(m=>m.status==='pending');
  $('#adm').innerHTML=`<div class="box"><b>จัดการทีมและลูกทีม</b><p class="hint" style="margin:6px 0 0">ทุกการแก้ไขบันทึกใน Audit log · ลบทีมที่มีข้อมูลไม่ได้ (ปิดใช้งานแทน) · เดือนปัจจุบัน ${esc(my(D.month))}</p></div><div id="tmsg"></div>
  <div class="box"><h3>รายชื่อทีม</h3><div class="tbl"><table><tr><th>ลำดับ</th><th>ชื่อทีม</th><th>Division</th><th>Product</th><th>VP / AVP</th><th>M</th><th>AM / Sale Rep.</th><th>ดีลเปิด</th><th>ใช้งาน</th><th></th></tr>`+
  teams.map((t,i)=>`<tr data-t="${esc(t.id)}" style="${t.active?'':'opacity:.6'}"><td><button data-up="${i}" ${i===0?'disabled':''} aria-label="ขึ้น">↑</button><button data-dn="${i}" ${i===teams.length-1?'disabled':''} aria-label="ลง">↓</button></td>
   <td><input name="name" value="${esc(t.name)}" maxlength="20" style="width:90px"></td>
   <td><select name="division">${optList(withCur(D.divisions,t.division),t.division)}</select></td><td><select name="product">${optList(withCur(D.products,t.product),t.product)}</select></td>
   <td>${(t.leaders||[]).length?t.leaders.map(x=>`${esc(x.name)} <span class="hint">${esc(posName(x))}</span>`).join('<br>'):'<span class="hint">ไม่มี</span>'}</td>
   <td>${t.manager?esc(t.manager.name)+(t.manager.type?` <span class="hint">${esc(t.manager.type)}</span>`:''):'<span class="hint">ไม่มี</span>'}</td>
   <td>${t.members.filter(m=>m.active).length}<div class="hint">${t.members.map(m=>`${esc(m.name)} (${esc(posName(m))}${m.type?' · '+esc(m.type):''}${m.active?'':' · ปิด'})`).join(', ')}</div></td>
   <td>${t.refs.openDeals}<div class="hint">ทั้งหมด ${t.refs.deals}</div></td>
   <td><input type="checkbox" name="active" ${t.active?'checked':''}></td>
   <td><button class="act" data-save="${esc(t.id)}">บันทึก</button> <button data-del="${esc(t.id)}" ${t.canDelete?'':'disabled title="มีข้อมูลอ้างอิง ลบไม่ได้ — ปิดใช้งานแทน"'}>ลบ</button> <span class="hint" data-msg></span></td></tr>`).join('')+
  `<tr id="newTeam"><td>+</td><td><input name="name" placeholder="ชื่อทีมใหม่" maxlength="20" style="width:90px"></td><td><select name="division">${optList(D.divisions,D.divisions[0])}</select></td><td><select name="product">${optList(D.products,D.products[0])}</select></td><td colspan="5"></td><td><button class="act" data-add="1">เพิ่มทีม</button> <span class="hint" data-msg></span></td></tr></table></div></div>
  <div class="box"><h3>ย้ายลูกทีม</h3><div class="tgt-tool" style="gap:10px;flex-wrap:wrap;display:flex;align-items:flex-end">
   <label>คน<br><select id="mvUser">${optList(members.map(m=>[m.id,`${m.name} (${m.team}) · ดีลเปิด ${m.openDeals}`]),'','— เลือกสมาชิก —')}</select></label>
   <label>ย้ายไปทีม<br><select id="mvTeam">${optList(active.map(t=>t.name),'','— เลือกทีม —')}</select></label>
   <label>เดือนที่มีผล<br><select id="mvEff">${monthOpts(D.month,-24,36)}</select></label>
   <label>เหตุผล<br><input id="mvReason" maxlength="200" style="width:200px" placeholder="เช่น ปรับโครงสร้างทีม"></label></div>
   <div id="mvDeals" style="margin-top:10px"></div><div style="margin-top:10px"><button id="mvPrev">ดูสรุปก่อนยืนยัน</button> <button class="act" id="mvGo" disabled>ยืนยันการย้าย</button></div><div id="mvOut" class="hint" style="margin-top:8px"></div>
   <p class="hint">ข้อมูลย้อนหลังไม่ย้ายตาม: ยอดจริงก่อนเดือนที่มีผลยังนับให้ทีมเดิม · ตั้งล่วงหน้าได้ ระบบจะใช้จริงเมื่อถึงเดือนนั้น</p></div>
  <div class="box"><h3>เปลี่ยน M ของทีม</h3><div style="display:flex;gap:10px;flex-wrap:wrap;align-items:flex-end">
   <label>ทีม<br><select id="mgTeam">${optList(active.map(t=>[t.id,t.name+(t.manager?' (ปัจจุบัน: '+t.manager.name+')':'')]),'','— เลือกทีม —')}</select></label>
   <label>M คนใหม่ (ต้องเป็นคนในทีมนั้น)<br><select id="mgUser"><option value="">— เลือกทีมก่อน —</option></select></label>
   <label>เดือนที่มีผล<br><select id="mgEff">${monthOpts(D.month,-24,0)}</select></label>
   <label>เหตุผล<br><input id="mgReason" maxlength="200" style="width:200px"></label><button class="act" id="mgGo">เปลี่ยน M</button></div><div id="mgOut" class="hint" style="margin-top:8px"></div>
   <p class="hint">1 ทีมมี M ได้ทีละ 1 คน · M คนเดิมจะกลับเป็น AM ของทีม (เปลี่ยนเป็น Sale Rep. ได้ที่หน้าผู้ใช้) · ผู้ดูแลหลายทีม (VP / AVP) กำหนดที่หน้าผู้ใช้ · ต้องมีผลไม่เกินเดือนปัจจุบัน</p></div>
  <div class="box"><h3>การย้ายล่วงหน้าที่ยังไม่มีผล (${pend.length})</h3>${pend.length?`<table><tr><th>คน</th><th>จาก → ไป</th><th>มีผล</th><th>ดีลเปิด</th><th>เหตุผล</th><th></th></tr>`+pend.map(m=>`<tr><td>${esc(m.userName)}</td><td>${esc(m.fromTeam)} → ${esc(m.toTeam)}</td><td>${esc(my(m.eff))}</td><td>${m.dealMode==='follow'?'ย้ายตามคน':m.dealMode==='stay'?'โอนให้ '+esc(m.dealToName||''):'-'}</td><td>${esc(m.reason)}</td><td><button data-cancel="${m.id}">ยกเลิก</button></td></tr>`).join('')+`</table>`:'<span class="hint">ไม่มี</span>'}</div>
  <details class="box"><summary><b>ประวัติคนในทีม</b></summary><div class="tbl"><table><tr><th>ประเภท</th><th>คน</th><th>ทีม</th><th>ตั้งแต่</th><th>ถึง</th></tr>`+D.history.filter(h=>h.from!=='2000-01'||h.to||true).map(h=>`<tr><td>${h.kind==='manager'?'M':'AM / Sale Rep.'}</td><td>${esc(h.userName)}</td><td>${esc(h.team)}</td><td>${h.from==='2000-01'?'เริ่มต้น':esc(h.from)}</td><td>${h.to?esc(h.to):'ปัจจุบัน'}</td></tr>`).join('')+`</table></div></details>`;
  const say=(sel,ok,t)=>{const m=typeof sel==='string'?$(sel):sel; if(m){m.style.color=ok?'var(--ok)':'var(--bad)'; m.textContent=t}};
  const byId=Object.fromEntries(teams.map(t=>[t.id,t]));
  // ย้ายลูกทีม: แสดงตัวเลือกจัดการดีลเปิด (บังคับเลือก)
  const refreshDeals=()=>{const uid=$('#mvUser').value, m=members.find(x=>x.id===uid); $('#mvGo').disabled=true; $('#mvOut').textContent='';
    if(!m){$('#mvDeals').innerHTML='';return}
    if(!m.openDeals){$('#mvDeals').innerHTML='<span class="hint">ไม่มีดีลที่ยังเปิดอยู่ — ไม่ต้องเลือกวิธีจัดการดีล</span>';return}
    const col=members.filter(x=>x.team===m.team&&x.id!==uid);
    $('#mvDeals').innerHTML=`<div class="box" style="border-color:#e0a82e"><b>มีดีลที่ยังเปิดอยู่ ${m.openDeals} รายการ — ต้องเลือกก่อนยืนยัน</b>
     <label style="display:block;margin-top:6px"><input type="radio" name="dm" value="follow"> ย้ายดีลตามคนไปทีมใหม่</label>
     <label style="display:block"><input type="radio" name="dm" value="stay" checked> ดีลอยู่ทีมเดิม (${esc(m.team)}) และโอนให้ <select id="mvTo">${optList(col.map(x=>[x.id,x.name]),'','— เลือกผู้รับโอน —')}</select> <span class="hint">(ตัวเลือกเริ่มต้น)</span></label></div>`};
  const mvBody=()=>{const uid=$('#mvUser').value; const m=members.find(x=>x.id===uid); const b={userId:uid,toTeam:$('#mvTeam').value,eff:$('#mvEff').value,reason:$('#mvReason').value};
    if(m&&m.openDeals){b.dealMode=document.querySelector('[name=dm]:checked')?.value; b.dealTo=$('#mvTo')?.value||null} return b};
  $('#mvUser').onchange=refreshDeals;
  $('#mvPrev').onclick=async()=>{const rr=await api('/api/admin/teams/transfer?preview=1','POST',mvBody()); if(rr.status===200){$('#mvOut').style.color='var(--ink)';$('#mvOut').innerHTML='<b>สรุป:</b> '+esc(rr.data.summary);$('#mvGo').disabled=false} else {say('#mvOut',false,rr.data?.error||'ไม่สำเร็จ');$('#mvGo').disabled=true}};
  $('#mvGo').onclick=async()=>{if(!confirm('ยืนยันการย้ายตามสรุปด้านบน?')) return; const rr=await api('/api/admin/teams/transfer','POST',mvBody()); if(rr.status===200){admToast(rr.data.applied?'ย้ายแล้ว':'ตั้งการย้ายล่วงหน้าแล้ว');adminTeams()} else say('#mvOut',false,rr.data?.error||'ไม่สำเร็จ')};
  $('#mgTeam').onchange=()=>{const t=byId[$('#mgTeam').value]; $('#mgUser').innerHTML=t?optList(t.members.filter(m=>m.active&&!m.placeholder).map(m=>[m.id,m.name]).concat(t.manager?[[t.manager.id,t.manager.name+' (M ปัจจุบัน)']]:[]),'','— เลือกคน —'):'<option value="">— เลือกทีมก่อน —</option>'};
  $('#mgGo').onclick=async()=>{const t=byId[$('#mgTeam').value]; if(!t){say('#mgOut',false,'เลือกทีมก่อน');return} if(!confirm('เปลี่ยน M ของทีม '+t.name+' ?')) return;
    const rr=await api('/api/admin/teams/'+encodeURIComponent(t.id)+'/manager','POST',{userId:$('#mgUser').value,eff:$('#mgEff').value,reason:$('#mgReason').value}); if(rr.status===200){admToast('เปลี่ยน M แล้ว');adminTeams()} else say('#mgOut',false,rr.data?.error||'ไม่สำเร็จ')};
  $('#adm').onclick=async e=>{const d=e.target.dataset, tr=e.target.closest('tr');
    if(d.add){const b={name:tr.querySelector('[name=name]').value,division:tr.querySelector('[name=division]').value,product:tr.querySelector('[name=product]').value}; const rr=await api('/api/admin/teams','POST',b); if(rr.status===200) adminTeams(); else say(tr.querySelector('[data-msg]'),false,rr.data?.error||'ไม่สำเร็จ'); return}
    if(d.save){const b={name:tr.querySelector('[name=name]').value,division:tr.querySelector('[name=division]').value,product:tr.querySelector('[name=product]').value,active:tr.querySelector('[name=active]').checked}; const rr=await api('/api/admin/teams/'+encodeURIComponent(d.save),'PUT',b); if(rr.status===200) adminTeams(); else say(tr.querySelector('[data-msg]'),false,rr.data?.error||'ไม่สำเร็จ'); return}
    if(d.del){if(!confirm('ลบทีมนี้ถาวร?')) return; const rr=await api('/api/admin/teams/'+encodeURIComponent(d.del),'DELETE'); if(rr.status===200) adminTeams(); else say(tr.querySelector('[data-msg]'),false,rr.data?.error||'ไม่สำเร็จ'); return}
    if(d.up!==undefined||d.dn!==undefined){const i=+(d.up??d.dn), j=d.up!==undefined?i-1:i+1; const ids=teams.map(t=>t.id); [ids[i],ids[j]]=[ids[j],ids[i]]; const rr=await api('/api/admin/teams/reorder','POST',{ids}); if(rr.status===200) adminTeams(); else say('#tmsg',false,rr.data?.error||'ไม่สำเร็จ'); return}
    if(d.cancel){if(!confirm('ยกเลิกการย้ายล่วงหน้านี้?')) return; const rr=await api('/api/admin/teams/moves/'+d.cancel,'DELETE'); if(rr.status===200) adminTeams(); else say('#tmsg',false,rr.data?.error||'ไม่สำเร็จ')}
  };
}
// ---------- ข. นำเข้าข้อมูลจาก Excel (Import Wizard 9 ขั้น) ----------
const IW_STEPS=['อัปโหลด','เลือก Sheet','ดูตัวอย่าง','แมปคอลัมน์','ตรวจข้อมูล','ตรวจซ้ำ','สรุปก่อนนำเข้า','ยืนยัน','ผลลัพธ์'];
const PF=[['team','Team *'],['company','Company (TH) *'],['products','Products *'],['status','Status *'],['sales','Sales *'],['probability','% Probability *'],['effDate','Eff. Date'],['members','Member'],['estPremium','EST Premium'],['commPct','Comm. %'],['insurerQuot','Insurer - Quotations'],['insurer','Insurer'],['remark','Remark / Action'],['month','Month (ไม่ใช้ — คำนวณจาก Eff. Date)']];
let IW=null;
// เซลล์วันที่ของ Excel เก็บเป็นเลขลำดับวัน: ในตัวอย่างข้อมูลแสดงเป็น DD/MM/YYYY (ค่าที่นำเข้าจริงฐานข้อมูลแปลงเองจากไฟล์)
const xDate=c=>/^\d{5}(\.\d+)?$/.test(c)&&+c>=32874&&+c<73416?dmy(new Date(Math.round((Math.floor(+c)-25569)*864e5)).toISOString().slice(0,10)):c;
const iwNew=()=>({step:1,sid:null,fileName:'',sheets:[],sheet:'',kind:'prospect',year:2027,metric:'prem',headerRow:0,prev:null,mapping:{},insMap:{},ownMap:{},dupMode:'skip',annualMode:'month',skipErrors:false,report:null,result:null,busy:false,batches:null,sample:0});
async function adminImport(){
  if(!IW) IW=iwNew();
  if(!IW.batches){const b=await api('/api/admin/import/batches'); if(b.status===200){IW.batches=b.data.batches;IW.sample=b.data.sampleProspects} else {$('#adm').innerHTML=`<div class="box err">${esc(b.data?.error||'เปิดไม่ได้')}</div>`;return}}
  iwRender();
}
const iwReq=(confirm)=>({kind:IW.kind,sheet:IW.sheet,headerRow:IW.headerRow,mapping:IW.mapping,insurerMap:IW.insMap,ownerMap:IW.ownMap,dupMode:IW.dupMode,year:IW.year,metric:IW.kind==='prospect'?null:IW.metric,annualMode:IW.annualMode,skipErrors:IW.skipErrors,confirm:confirm||undefined});
async function iwAnalyze(){IW.busy=true;iwRender();const r=await api('/api/admin/import/'+IW.sid+'/analyze','POST',iwReq());IW.busy=false;if(r.status===200){IW.report=r.data}else{IW.report=null;admToast(r.data?.error||'วิเคราะห์ไม่สำเร็จ','bad'); if(r.status===404){IW=iwNew();IW.batches=null}} iwRender()}
async function iwLoadSheet(){const r=await api(`/api/admin/import/${IW.sid}/sheet?name=${encodeURIComponent(IW.sheet)}&kind=${IW.kind==='prospect'?'prospect':'budget'}${IW.headerRow?'&headerRow='+IW.headerRow:''}`); if(r.status!==200){admToast(r.data?.error||'อ่าน Sheet ไม่ได้','bad');return false} IW.prev=r.data; IW.headerRow=r.data.headerRow; if(!Object.keys(IW.mapping).length||IW.mapFrom!==IW.sheet+'|'+IW.kind+'|'+IW.headerRow){IW.mapping={...r.data.suggest};IW.mapFrom=IW.sheet+'|'+IW.kind+'|'+IW.headerRow} return true}
function iwRender(){
  const S=IW, rep=S.report, st=S.step;
  const stepper=`<div class="tabs" style="flex-wrap:wrap">${IW_STEPS.map((l,i)=>`<button type="button" disabled class="${st===i+1?'on':''}">${i+1}. ${l}</button>`).join('')}</div>`;
  const note=`<p class="hint">ไฟล์ถูกอ่านในเบราว์เซอร์นี้เท่านั้น (ไม่อัปโหลดไฟล์ ส่งเฉพาะค่าของคอลัมน์ที่เลือกไปตรวจ/บันทึก) และจะถูกทิ้งทันทีเมื่อนำเข้าเสร็จหรือยกเลิก · ขั้น 1–7 เป็นการตรวจเท่านั้น (ไม่เขียนข้อมูลจริง) · ขั้น 8 นำเข้า “ทั้งหมดหรือไม่เลย”</p>`;
  const busy=S.busy?'<div class="hint">กำลังประมวลผล…</div>':'';
  let body='';
  const nav=(back,next,nextLabel,nextOk=true)=>`<div style="margin-top:12px;display:flex;gap:8px"><button data-iw="cancel">ยกเลิกและทิ้งไฟล์</button>${back?'<button data-iw="back">‹ ย้อนกลับ</button>':''}${next?`<button class="act" data-iw="next" ${nextOk&&!S.busy?'':'disabled'}>${nextLabel||'ถัดไป ›'}</button>`:''}</div>`;
  if(st===1){
    body=`<div class="box"><h3>1) อัปโหลดไฟล์ .xlsx</h3>${note}<input type="file" id="iwFile" accept=".xlsx"> ${busy}<div id="iwMsg" class="hint"></div></div>
    <div class="box"><h3>ประวัติการนำเข้า</h3>${(S.batches||[]).length?`<div class="tbl"><table><tr><th>#</th><th>ชนิด</th><th>เวลา</th><th>โดย</th><th>ไฟล์</th><th>เพิ่ม</th><th>อัปเดต</th><th>ข้าม</th><th></th></tr>`+S.batches.map(b=>`<tr><td>${b.id}</td><td>${{prospect:'Prospect',target:'Budget Target',actual:'Budget Actual'}[b.kind]||b.kind}${b.year?' '+b.year:''}</td><td>${esc(dmyt(b.at))}</td><td>${esc(b.by)}</td><td>${esc(b.fileName)}</td><td>${b.added}</td><td>${b.updated}</td><td>${b.skipped}</td><td>${b.rolledBack?'<span class="hint">ย้อนแล้ว '+esc(dmyt(b.rolledBackAt))+'</span>':`<button data-rb="${b.id}">ย้อนการนำเข้าครั้งนี้</button>`}</td></tr>`).join('')+`</table></div>`:'<span class="hint">ยังไม่มีการนำเข้า</span>'}
    <p class="hint">ย้อนได้เฉพาะแถวของ batch นั้นที่ยังไม่ถูกแก้ไขต่อ</p></div>
    <div class="box"><h3>ล้างข้อมูลตัวอย่าง</h3><p class="hint">ดีล Prospect ตัวอย่างที่มากับเดโม (ไม่เคยถูกแก้ไขและไม่ได้มาจากการนำเข้า) มี ${S.sample} รายการ — ไม่แตะดีลที่นำเข้า/ที่ผู้ใช้สร้างหรือแก้ไข · ส่วน Budget ใช้ปุ่ม “ล้างข้อมูลตัวอย่าง” เดิมในหน้า Budget</p><button data-iw="clearsample" ${S.sample?'':'disabled'}>ล้างดีลตัวอย่าง</button></div>`;
  } else if(st===2){
    body=`<div class="box"><h3>2) เลือก Sheet และชนิดข้อมูล</h3><p class="hint">ไฟล์: <b>${esc(S.fileName)}</b></p>
     <div class="tbl"><table><tr><th></th><th>Sheet</th><th>แถว</th><th>คอลัมน์</th><th>เดาว่าเป็น</th></tr>${S.sheets.map(s=>`<tr><td><input type="radio" name="sh" value="${esc(s.name)}" ${S.sheet===s.name?'checked':''} ${s.error?'disabled':''}></td><td>${esc(s.name)}</td><td>${s.rows}</td><td>${s.cols}</td><td>${s.error?esc(s.error):s.kindGuess==='prospect'?'Prospect':s.kindGuess==='budget'?'Budget (Jan–Dec)':'-'}</td></tr>`).join('')}</table></div>
     <div style="display:flex;gap:12px;flex-wrap:wrap;margin-top:10px;align-items:flex-end"><label>ชนิดข้อมูลที่จะนำเข้า<br><select id="iwKind"><option value="prospect" ${S.kind==='prospect'?'selected':''}>Prospect Detail (ดีล)</option><option value="target" ${S.kind==='target'?'selected':''}>Budget — Target (เป้า Team×Product×NB/RW)</option><option value="actual" ${S.kind==='actual'?'selected':''}>Budget — Actual (ยอดจริงรายเซลส์)</option></select></label>
     ${S.kind!=='prospect'?`<label>ปี<br><input type="number" id="iwYear" value="${S.year}" min="2024" max="2040" style="width:90px"></label><label>ไฟล์นี้เป็น<br><select id="iwMetric"><option value="prem" ${S.metric==='prem'?'selected':''}>Premium</option><option value="comm" ${S.metric==='comm'?'selected':''}>Commission</option></select></label>`:''}</div>
     ${S.kind!=='prospect'?'<p class="hint">ตัวนำเข้า Budget ทำตามรูปแบบที่ระบุ (แถว = Team×Product×NB/RW หรือ เซลส์ · คอลัมน์ = Jan–Dec + Annual) — ยังไม่เคยทดสอบกับไฟล์ Excel จริง</p>':''}${nav(true,true,null,!!S.sheet)}</div>`;
  } else if(st===3){
    const p=S.prev;
    const hdr=(p?.preview||[]).find(r=>r.row===S.headerRow), dateCol=new Set((hdr?.cells||[]).flatMap((c,i)=>/date|วันที่/i.test(c)?[i]:[]));
    body=`<div class="box"><h3>3) ดูตัวอย่างข้อมูล</h3><p class="hint">Sheet “${esc(S.sheet)}” · ระบบเดาแถวหัวตาราง = <b>${S.headerRow||'ไม่พบ'}</b> (แถวที่มีชื่อคอลัมน์) — แก้ได้ถ้าไม่ถูก</p>
     <label>แถวหัวตาราง <input type="number" id="iwHdr" value="${S.headerRow||''}" min="1" style="width:80px"></label> <button data-iw="rehdr">ใช้แถวนี้</button>
     <div class="tbl" style="margin-top:8px;max-height:340px"><table><tr><th>แถว</th>${(p?.columns||[]).map(c=>`<th>${c.col}</th>`).join('')}</tr>${(p?.preview||[]).map(r=>`<tr ${r.row===S.headerRow?'style="background:#eaf0ff;font-weight:600"':''}><td>${r.row}</td>${r.cells.map((c,i)=>`<td>${esc(r.row>S.headerRow&&dateCol.has(i)?xDate(c):c)}</td>`).join('')}</tr>`).join('')}</table></div>${nav(true,true,null,!!S.headerRow)}</div>`;
  } else if(st===4){
    const cols=S.prev?.columns||[]; const copt=(sel)=>`<option value="">— ไม่ใช้ —</option>`+cols.map(c=>`<option value="${c.col}" ${c.col===sel?'selected':''}>${c.col}${c.header?': '+esc(c.header):''}</option>`).join('');
    let fields;
    if(S.kind==='prospect') fields=PF;
    else fields=[['team',S.kind==='actual'?'Team (ไม่ใส่ = ทีมของเซลส์)':'Team *'],...(S.kind==='actual'?[['member','เซลส์/สมาชิก *']]:[]),['product','Product *'],['biz','Business Type (NB/RW) *'],...Array.from({length:12},(_,i)=>['m'+(i+1),['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'][i]+' *']),...(S.kind==='target'?[['annual','Annual (ใช้ตรวจเทียบกับผลรวมเดือน)']]:[])];
    body=`<div class="box"><h3>4) แมปคอลัมน์</h3><p class="hint">เลือกว่าคอลัมน์ไหนในไฟล์คือฟิลด์ใด (เติมให้อัตโนมัติจากชื่อหัวตาราง) · คอลัมน์ที่ระบบคำนวณเอง (EST Comm., FC Prem, FC Comm.) ไม่ต้องแมป — FC คำนวณใหม่ตามสูตรเสมอ</p>
     <div style="display:grid;grid-template-columns:repeat(auto-fill,minmax(250px,1fr));gap:8px">${fields.map(([k,l])=>`<label>${esc(l)}<br><select data-map="${k}">${copt(S.mapping[k])}</select></label>`).join('')}</div>${nav(true,true,'ตรวจข้อมูล ›')}</div>`;
  } else if(st===5){
    body=`<div class="box"><h3>5) ตรวจข้อมูล (ยังไม่เขียนข้อมูลจริง)</h3>${busy}${rep?iwCheckHtml(rep):''}${nav(true,true,'ตรวจซ้ำ ›',!!rep&&!rep.insurers.unresolved.length&&!rep.owners.unresolved.length)}</div>`;
  } else if(st===6){
    body=`<div class="box"><h3>6) ตรวจข้อมูลซ้ำ</h3>${busy}${rep?`<p>พบซ้ำกับข้อมูลที่มีอยู่แล้ว <b>${rep.counts.duplicates}</b> รายการ${S.kind==='prospect'?` · ซ้ำกันเองในไฟล์ ${rep.counts.inFileDuplicates} กลุ่ม`:''}</p><p class="hint">${S.kind==='prospect'?'กุญแจดีล: บริษัท (ไม่สนช่องว่าง/ตัวพิมพ์) + ทีม + Product + Status + Eff. Date':S.kind==='target'?'กุญแจ: ปี + ทีม + Product + NB/RW (ซ้ำเมื่อมีเป้าเดิมที่ไม่เป็นศูนย์)':'กุญแจ: ปี + เดือน + ทีม + คน + Product + NB/RW'}</p>`:''}
     <div>เมื่อพบข้อมูลซ้ำให้…<br><label><input type="radio" name="dup" value="skip" ${S.dupMode==='skip'?'checked':''}> ข้าม (ค่าเริ่มต้น)</label> <label><input type="radio" name="dup" value="update" ${S.dupMode==='update'?'checked':''}> อัปเดตของเดิมด้วยค่าในไฟล์</label> <label><input type="radio" name="dup" value="reject" ${S.dupMode==='reject'?'checked':''}> ปฏิเสธ (ถ้ามีซ้ำ จะนำเข้าไม่ได้จนกว่าจะเปลี่ยนโหมด/แก้ไฟล์)</label></div>
     <p class="hint">เลือกเป็นทั้ง batch (ยังไม่รองรับเลือกรายแถว)</p>${nav(true,true,'สรุป ›',!!rep&&rep.canCommit)}</div>`;
  } else if(st===7){
    body=`<div class="box"><h3>7) สรุปก่อนนำเข้า</h3>${busy}${rep?iwSummaryHtml(rep):''}${nav(true,true,'ไปขั้นยืนยัน ›',!!rep&&rep.canCommit)}</div>`;
  } else if(st===8){
    body=`<div class="box"><h3>8) ยืนยันการนำเข้า</h3>${rep?iwSummaryHtml(rep,true):''}<label style="display:block;margin:10px 0"><input type="checkbox" id="iwOk"> ฉันตรวจสอบสรุปแล้ว และยืนยันนำเข้า (ทั้งหมดหรือไม่เลย — ย้อนการนำเข้าได้ภายหลังถ้ายังไม่ถูกแก้ต่อ)</label>${busy}<div id="iwErr" class="err"></div>
     <div style="display:flex;gap:8px"><button data-iw="cancel">ยกเลิกและทิ้งไฟล์</button><button data-iw="back">‹ ย้อนกลับ</button><button class="act" data-iw="commit" id="iwCommit" disabled>นำเข้าตอนนี้</button></div></div>`;
  } else {
    const r=S.result;
    body=`<div class="box" style="border-color:#2e9d5b"><h3>9) ผลลัพธ์</h3>${r.batchId?`<p>นำเข้าสำเร็จ — batch <b>#${r.batchId}</b></p>`:'<p>ไม่มีข้อมูลใหม่ที่ต้องนำเข้า (ไม่มีอะไรเปลี่ยน)</p>'}
     <table><tr><td>เพิ่มใหม่</td><td><b>${r.added}</b></td></tr><tr><td>อัปเดต</td><td><b>${r.updated}</b></td></tr><tr><td>ข้าม (ซ้ำ)</td><td><b>${r.skipped}</b></td></tr><tr><td>แถวที่ข้ามเพราะอ่านไม่ผ่าน</td><td><b>${r.rejected}</b></td></tr>${r.newUsers?`<tr><td>บัญชีรอเปิดใช้ที่สร้างใหม่</td><td><b>${r.newUsers}</b> (ไปเปิดใช้/จับคู่ได้ที่แท็บ ผู้ใช้และสิทธิ์)</td></tr>`:''}${(r.newInsurers||[]).length?`<tr><td>ชื่อบริษัทประกันใหม่</td><td>${r.newInsurers.length}</td></tr>`:''}</table>
     <p class="hint">ไฟล์ต้นฉบับถูกทิ้งจากเบราว์เซอร์แล้ว (ไม่เคยถูกอัปโหลด)</p>
     <div style="display:flex;gap:8px;margin-top:8px">${r.batchId?`<button data-rb="${r.batchId}">ย้อนการนำเข้าครั้งนี้</button>`:''}<button class="act" data-iw="again">นำเข้าไฟล์อื่น</button></div><div id="iwErr" class="err"></div></div>`;
  }
  $('#adm').innerHTML=stepper+body;
  iwBind();
}
const bar=(o)=>Object.entries(o||{}).map(([k,v])=>`${esc(k)}: <b>${v}</b>`).join(' · ')||'-';
function iwCheckHtml(rep){
  const c=rep.counts; let h=`<p>อ่านแถวข้อมูล <b>${c.read}</b> · ผ่านการตรวจ <b>${c.valid}</b> · อ่านไม่ผ่าน <b>${c.rejected}</b></p>
   <div class="hint" style="line-height:1.8">ทีม — ${bar(rep.fileSummary.team)}<br>Product/ชนิด — ${bar(rep.fileSummary.product)}<br>Status/NB-RW — ${bar(rep.fileSummary.status)}${IW.kind==='prospect'?`<br>% Probability — ${bar(rep.fileSummary.probability)}`:''}</div>`;
  if(rep.blocking.length) h+=`<div class="box" style="border-color:#c0392b"><b>ยังนำเข้าไม่ได้:</b><ul>${rep.blocking.map(b=>`<li>${esc(b)}</li>`).join('')}</ul></div>`;
  if(rep.warnings.length) h+=`<div class="box" style="border-color:#e0a82e"><b>คำเตือน (ไม่บล็อก)</b><ul>${rep.warnings.map(w=>`<li>${esc(w.message)} <b>(${w.count} แถว)</b>${w.rows&&w.rows.length?` <span class="hint">เช่น แถว ${w.rows.join(', ')}</span>`:''}</li>`).join('')}</ul></div>`;
  if(rep.mismatches&&rep.mismatches.length) h+=`<div class="box" style="border-color:#e0a82e"><b>Annual ≠ ผลรวม 12 เดือน</b><ul>${rep.mismatches.map(m=>`<li>${esc(m)}</li>`).join('')}</ul><label>ยึดตัวเลขตาม: <select id="iwAnn"><option value="month" ${IW.annualMode==='month'?'selected':''}>รายเดือน (ค่าเริ่มต้น)</option><option value="annual" ${IW.annualMode==='annual'?'selected':''}>Annual (ส่วนต่างบวกเข้าเดือน ธ.ค.)</option></select></label></div>`;
  if(rep.errors.total) h+=`<label style="display:block;margin:6px 0"><input type="checkbox" id="iwSkipErr" ${IW.skipErrors?'checked':''}> ข้ามแถวที่อ่านไม่ผ่าน (${rep.errors.total} แถว) และนำเข้าที่เหลือ — ถ้าไม่ติ๊ก จะนำเข้าไม่ได้</label>`;
  if(rep.errors.total) h+=`<details class="box" style="border-color:#c0392b"><summary><b>แถวที่อ่านไม่ผ่าน ${rep.errors.total} แถว</b> (แสดง ${rep.errors.items.length})</summary><ul>${rep.errors.items.map(e=>`<li>แถว ${e.row}: ${esc(e.message)}</li>`).join('')}</ul></details>`;
  const ui=rep.insurers.unresolved;
  if(ui.length){ const known=IW.insList||[]; h+=`<div class="box"><b>ชื่อบริษัทประกันที่ต้องยืนยัน (${ui.length})</b> <span class="hint">รวมอัตโนมัติแล้ว ${rep.insurers.autoMerged} ชื่อ (ต่างกันแค่ตัวพิมพ์/ช่องว่าง) · ที่เหลือระบบไม่เดาเอง เพราะบางชื่ออาจเป็นคนละบริษัท</span>
   <div style="margin:6px 0"><button data-iw="insfile">ใช้ชื่อตามไฟล์ทั้งหมด</button> <button data-iw="inssug">ใช้ชื่อที่ระบบแนะนำ (ถ้ามี) ไม่งั้นตามไฟล์</button></div>
   <div class="tbl" style="max-height:340px"><table><tr><th>ชื่อในไฟล์ (รูปแบบที่พบ)</th><th>จำนวน</th><th>ให้ถือเป็น</th></tr>${ui.map(u=>`<tr><td>${u.variants.map(v=>esc(v.raw)).join(' / ')}</td><td>${u.count}</td><td><select data-ins="${esc(u.key)}"><option value="">— เลือก —</option><option value="${esc(u.useFile)}" ${IW.insMap[u.key]===u.useFile?'selected':''}>ชื่อใหม่: ${esc(u.useFile)}</option>${u.suggest?`<option value="${esc(u.suggest)}" ${IW.insMap[u.key]===u.suggest?'selected':''}>แนะนำ: ${esc(u.suggest)}</option>`:''}<option value="__none__" ${IW.insMap[u.key]==='__none__'?'selected':''}>ไม่ระบุ (ข้ามค่านี้)</option>${(IW.insurers||[]).map(x=>`<option value="${esc(x)}" ${IW.insMap[u.key]===x?'selected':''}>${esc(x)}</option>`).join('')}</select></td></tr>`).join('')}</table></div></div>`}
  const uo=rep.owners.unresolved;
  if(uo.length) h+=`<div class="box"><b>ชื่อเซลส์ที่ยังจับคู่กับบัญชีผู้ใช้ไม่ได้ (${uo.length} ชื่อ)</b> <span class="hint">ห้ามนำเข้าดีลที่ไม่มีเจ้าของ — เลือกบัญชีที่มีอยู่ หรือ “สร้างบัญชีรอเปิดใช้” (ผูกทีมตามแถวในไฟล์) หรือโอนให้ M ของทีม</span>
   <div class="tbl"><table><tr><th>ชื่อในไฟล์</th><th>แถว</th><th>ทีม</th><th>ให้เป็น</th></tr>${uo.map(o=>`<tr><td>${esc(o.name)}</td><td>${o.count}</td><td>${esc((o.teams||[]).join(', '))}</td><td><select data-own="${esc(o.key)}"><option value="">— เลือก —</option>${IW.kind==='prospect'?`<option value="__new__" ${IW.ownMap[o.key]==='__new__'?'selected':''}>สร้างบัญชีรอเปิดใช้ (ชื่อ “${esc(o.name)}”)</option><option value="__manager__" ${IW.ownMap[o.key]==='__manager__'?'selected':''}>M ของทีม</option>`:''}${o.suggestions.map(s=>`<option value="${esc(s.id)}" ${IW.ownMap[o.key]===s.id?'selected':''}>${esc(s.name)} (${esc(s.team)}${s.role==='M'?' · M':''}${s.active?'':' · ปิด'})</option>`).join('')}</select></td></tr>`).join('')}</table></div></div>`;
  if(!rep.blocking.length&&!ui.length&&!uo.length) h+=`<p style="color:var(--ok)"><b>✓ ผ่านการตรวจ — ไปขั้นถัดไปได้</b></p>`;
  h+=`<div style="margin:8px 0"><button data-iw="reanalyze">ตรวจใหม่อีกครั้ง</button></div>`;
  return h;
}
function iwSummaryHtml(rep,final){
  const c=rep.counts;
  return `<table><tr><td>แถวที่จะเพิ่มใหม่</td><td><b>${c.toAdd}</b></td></tr><tr><td>แถวที่จะอัปเดต</td><td><b>${c.toUpdate}</b></td></tr><tr><td>แถวที่ข้าม (ซ้ำ)</td><td><b>${c.skippedDuplicates}</b></td></tr><tr><td>แถวที่อ่านไม่ผ่าน</td><td><b>${c.rejected}</b></td></tr>${IW.kind==='prospect'&&rep.owners.willCreate.length?`<tr><td>บัญชีรอเปิดใช้ที่จะสร้าง</td><td><b>${rep.owners.willCreate.length}</b> (${esc(rep.owners.willCreate.map(x=>x.name+'/'+x.team).join(', '))})</td></tr>`:''}${rep.insurers.newNames.length?`<tr><td>ชื่อบริษัทประกันใหม่ที่จะเพิ่มในรายการ</td><td><b>${rep.insurers.newNames.length}</b></td></tr>`:''}</table>
   <div class="hint" style="line-height:1.8">ทีม — ${bar(rep.fileSummary.team)}<br>Product/ชนิด — ${bar(rep.fileSummary.product)}<br>Status/NB-RW — ${bar(rep.fileSummary.status)}${IW.kind==='prospect'?`<br>% Probability — ${bar(rep.fileSummary.probability)}`:''}</div>
   ${c.rejected?`<label style="display:block;margin-top:8px"><input type="checkbox" id="iwSkipErr" ${IW.skipErrors?'checked':''}> ข้ามแถวที่อ่านไม่ผ่าน (${c.rejected} แถว) และนำเข้าที่เหลือ — ถ้าไม่ติ๊ก จะนำเข้าไม่ได้</label>`:''}
   <p class="hint">โหมดข้อมูลซ้ำ: ${{skip:'ข้าม',update:'อัปเดต',reject:'ปฏิเสธ'}[IW.dupMode]}</p>`;
}
function iwBind(){
  const S=IW, root=$('#adm');
  const f=$('#iwFile'); if(f) f.onchange=async()=>{const file=f.files[0]; if(!file) return; S.busy=true;$('#iwMsg').textContent='กำลังอ่านไฟล์…';
    const buf=await file.arrayBuffer(); let r,d=null; try{r=await fetch('/api/admin/import/upload',{method:'POST',headers:{'X-Requested-With':'salesforce','Content-Type':'application/octet-stream','X-File-Name':encodeURIComponent(file.name)},body:buf}); try{d=await r.json()}catch{}}catch{r={status:0}}
    S.busy=false; if(r.status===200){const ins=await api('/api/prospects/meta'); S.insurers=ins.status===200?(ins.data.insurersAll||ins.data.insurers||[]):[]; Object.assign(S,{sid:d.sessionId,fileName:d.fileName,sheets:d.sheets,step:2,mapping:{},insMap:{},ownMap:{},report:null,result:null,headerRow:0,prev:null,sheet:(d.sheets.find(s=>s.kindGuess)||d.sheets[0]||{}).name||''}); const g=d.sheets.find(s=>s.name===S.sheet); S.kind=g&&g.kindGuess==='budget'?'target':'prospect'; iwRender()} else {$('#iwMsg').style.color='var(--bad)';$('#iwMsg').textContent=(d&&d.error)||'อัปโหลดไม่สำเร็จ'}};
  root.onclick=async e=>{const d=e.target.dataset;
    if(d.rb){ if(!confirm('ย้อนการนำเข้า batch #'+d.rb+' ? (ลบเฉพาะแถวของ batch นี้ ถ้ายังไม่ถูกแก้ต่อ)')) return; const r=await api('/api/admin/import/batches/'+d.rb+'/rollback','POST',{}); if(r.status===200){admToast(`ย้อนแล้ว: ลบ ${r.data.removed} คืนค่าเดิม ${r.data.restored}`); S.batches=null; S.sample=0; if(S.step===9) IW=iwNew(); adminImport()} else {admToast(r.data?.error||'ย้อนไม่สำเร็จ','bad'); const m=$('#iwErr'); if(m) m.textContent=r.data?.error||''} return}
    if(!d.iw) return;
    if(d.iw==='clearsample'){ if(!confirm('ลบดีล Prospect ตัวอย่าง '+S.sample+' รายการ? (ไม่แตะดีลที่นำเข้าหรือที่ผู้ใช้สร้าง/แก้ไข)')) return; const r=await api('/api/admin/import/clear-sample-prospects','POST',{}); if(r.status===200){admToast('ลบดีลตัวอย่าง '+r.data.removed+' รายการ'); S.batches=null; adminImport()} else admToast(r.data?.error||'ไม่สำเร็จ','bad'); return}
    if(d.iw==='cancel'){ if(S.sid) await api('/api/admin/import/'+S.sid,'DELETE'); IW=iwNew(); adminImport(); return}
    if(d.iw==='again'){ IW=iwNew(); adminImport(); return}
    if(d.iw==='back'){ S.step=Math.max(1,S.step-1); if(S.step===1){S.step=2} iwRender(); return}
    if(d.iw==='rehdr'){ S.headerRow=+$('#iwHdr').value||0; S.mapping={}; await iwLoadSheet(); iwRender(); return}
    if(d.iw==='reanalyze'){ await iwAnalyze(); return}
    if(d.iw==='insfile'){ (S.report?.insurers.unresolved||[]).forEach(u=>S.insMap[u.key]=u.useFile); await iwAnalyze(); return}
    if(d.iw==='inssug'){ (S.report?.insurers.unresolved||[]).forEach(u=>S.insMap[u.key]=u.suggest||u.useFile); await iwAnalyze(); return}
    if(d.iw==='commit'){ S.busy=true; iwRender(); const r=await api('/api/admin/import/'+S.sid+'/commit','POST',iwReq(true)); S.busy=false; if(r.status===200){S.result=r.data;S.step=9;S.batches=null;S.sample=0;S.sid=null;iwRender()} else {iwRender(); const m=$('#iwErr'); if(m) m.textContent=r.data?.error||'นำเข้าไม่สำเร็จ'} return}
    if(d.iw==='next'){
      if(S.step===2){ S.headerRow=0; S.mapping={}; if(!(await iwLoadSheet())) return; S.step=3 }
      else if(S.step===3){ S.step=4 }
      else if(S.step===4){ S.step=5; iwRender(); await iwAnalyze(); return }
      else if(S.step===5){ S.step=6 }
      else if(S.step===6){ S.step=7 }
      else if(S.step===7){ S.step=8 }
      iwRender(); return }
  };
  root.onchange=async e=>{const t=e.target;
    if(t.name==='sh'){S.sheet=t.value; const g=S.sheets.find(s=>s.name===t.value); if(g&&g.kindGuess){S.kind=g.kindGuess==='budget'?(S.kind==='prospect'?'target':S.kind):'prospect'} S.mapping={}; S.headerRow=0; iwRender()}
    if(t.id==='iwKind'){S.kind=t.value;S.mapping={};S.headerRow=0;iwRender()} if(t.id==='iwYear') S.year=+t.value||2027; if(t.id==='iwMetric') S.metric=t.value;
    if(t.dataset.map!==undefined){ if(t.value) S.mapping[t.dataset.map]=t.value; else delete S.mapping[t.dataset.map] }
    if(t.dataset.ins!==undefined){ if(t.value) S.insMap[t.dataset.ins]=t.value; else delete S.insMap[t.dataset.ins]; await iwAnalyze() }
    if(t.dataset.own!==undefined){ if(t.value) S.ownMap[t.dataset.own]=t.value; else delete S.ownMap[t.dataset.own]; await iwAnalyze() }
    if(t.name==='dup'){ S.dupMode=t.value; await iwAnalyze() }
    if(t.id==='iwAnn'){ S.annualMode=t.value; await iwAnalyze() }
    if(t.id==='iwSkipErr'){ S.skipErrors=t.checked; await iwAnalyze() }
    if(t.id==='iwOk'){ $('#iwCommit').disabled=!t.checked||S.busy||!(S.report&&S.report.canCommit) }
  };
}
const modTh={budget:'Budget',prospect:'Prospect',admin:'จัดการสิทธิ์'};
// สิทธิ์ admin ให้ตาม Admin เท่านั้น
const defMods=(role,team)=>role==='Admin'?['budget','prospect','admin']:teamless(role)?['budget','prospect']:team==='AE'?['budget']:['budget','prospect'];
async function adminUsers(){
  const r=await api('/api/admin/users'); if(r.status!==200){$('#adm').innerHTML=`<div class="box err">${esc(r.data?.error||'เปิดไม่ได้')}</div>`;return}
  const {users,allModules,roles,teams,isAdmin,types,grantTeams}=r.data;
  // ชื่อตำแหน่ง -> ระดับสิทธิ์ (ตำแหน่งที่ Admin ตั้งเพิ่มใช้สิทธิ์ของตำแหน่งหลัก)
  const BASE={}; (r.data.positions||[]).forEach(p=>BASE[p.name]=p.base); users.forEach(u=>BASE[posName(u)]=u.role); const baseOf=n=>BASE[n]||n;
  // บัญชีที่แก้ได้เฉพาะ Admin: บทบาทระดับสูง หรือมีสิทธิ์ admin
  const locked=u=>!isAdmin&&u.id!==me.id&&(teamless(u.role)||u.modules.includes('admin'));
  const pend=users.filter(u=>u.pending), act=users.filter(u=>!u.pending), forgot=act.filter(u=>u.resetRequestedAt);
  me.pending=pend.length; me.resetReqs=forgot.length; renderNav();
  const roleOpts=(cur)=>(roles.includes(cur)?'':`<option value="${esc(cur)}" selected>${esc(cur)}</option>`)+roles.map(x=>`<option value="${esc(x)}" ${x===cur?'selected':''}>${esc(x)}${baseOf(x)!==x?` (สิทธิ์ ${esc(baseOf(x))})`:''}</option>`).join('');
  const teamOpts=(cur)=>`<option value="">— เลือกทีม —</option>`+teams.map(t=>`<option ${t===cur?'selected':''}>${esc(t)}</option>`).join('');
  const modBox=(u,self,pre)=>allModules.map(m=>`<label><input type="checkbox" name="m" value="${m}" ${pre.includes(m)?'checked':''} ${(self||!isAdmin)&&m==='admin'||locked(u)?'disabled':''}>${modTh[m]}</label>`).join('');
  // Type (AE / Sale): เฉพาะตำแหน่งที่สังกัดทีม; ทีมที่ดูได้: เฉพาะ VP / AVP
  const typeSel=(cur,role,dis)=>`<select name="type" aria-label="Type" class="${teamless(role)?'hide':''}" ${dis?'disabled':''}><option value="">— เลือก Type —</option>${withCur(types,cur).map(x=>`<option ${x===cur?'selected':''}>${esc(x)}</option>`).join('')}</select><span class="hint ${teamless(role)?'':'hide'}" data-notype>-</span>`;
  const viewBox=(u,role)=>`<div class="vteams ${isExec(role)?'':'hide'}" data-view><b>ทีมที่ดูได้</b>${isAdmin?`<label><input type="checkbox" data-allteams ${grantTeams.length&&grantTeams.every(t=>u.viewTeams.includes(t))?'checked':''}>ทุกทีม</label>`:''}${grantTeams.map(t=>`<label><input type="checkbox" name="vt" value="${esc(t)}" ${u.viewTeams.includes(t)?'checked':''} ${isAdmin?'':'disabled'}>${esc(t)}</label>`).join('')}</div>`;
  $('#adm').innerHTML=`<div class="box"><b>วิธีกำหนดสิทธิ์</b><p class="hint" style="margin:6px 0 0">1) ให้พนักงานกด “สมัครสมาชิก” ที่หน้าเข้าสู่ระบบ → 2) คำขอจะขึ้นในกล่อง “รออนุมัติ” ด้านล่าง → 3) เลือก <b>ตำแหน่ง</b> <b>ทีม</b> และ <b>Type</b> แล้วกด อนุมัติ · <b>VP / AVP</b> เห็นและแก้ไขได้เฉพาะทีมที่ Admin ติ๊กใน “ทีมที่ดูได้” · <b>M</b> เห็นทั้งทีมของตัวเอง · <b>AM / Sale Rep.</b> เห็นเฉพาะงานของตัวเอง · การแก้ไขมีผลทันที (ผู้ใช้ต้องรีเฟรชหน้า) และบันทึกใน Audit log · ชื่อที่แสดงของ AM / Sale Rep. ต้องตรงกับชื่อเซลส์ในข้อมูล Prospect จึงจะเห็นดีลของตัวเอง</p></div>
  <div id="tmpbox"></div>`+
  (forgot.length?`<div class="box" id="fgBox" style="border-color:#e0a82e"><h3>ขอรีเซ็ตรหัสผ่าน (${forgot.length})</h3><p class="hint" style="margin:0 0 8px">ใครก็กดขอจากหน้าเข้าสู่ระบบได้ <b>ติดต่อเจ้าของบัญชีเพื่อยืนยันตัวตนก่อน</b> แล้วส่งรหัสชั่วคราวให้เจ้าของบัญชีโดยตรง</p><div class="tbl"><table><tr><th>ผู้ใช้</th><th>ตำแหน่ง / ทีม</th><th>เวลาที่ขอ</th><th></th></tr>`+
    forgot.map(u=>`<tr><td><b>${esc(u.name)}</b><div class="hint">${esc(u.id)}</div></td><td>${esc(posName(u))}${u.team?' · '+esc(u.team):''}</td><td>${esc(dmyt(u.resetRequestedAt))}</td>
     <td><button class="act" data-reset="${esc(u.id)}">รีเซ็ตรหัสผ่าน</button> <button data-nofg="${esc(u.id)}">ปิดคำขอ</button> <span class="hint" data-msg></span></td></tr>`).join('')+`</table></div></div>`:'')+
  (pend.length?`<div class="box" style="border-color:#e0a82e"><h3>รออนุมัติ (${pend.length})</h3><div class="tbl"><table><tr><th>ผู้สมัคร</th><th>ตำแหน่ง</th><th>ทีม</th><th>Type</th><th>เมนูที่ใช้ได้</th><th></th></tr>`+
    pend.map(u=>`<tr data-u="${esc(u.id)}" data-pend="1"><td><b>${esc(u.name)}</b><div class="hint">${esc(u.id)} · สมัคร ${esc(dmyt(u.createdAt))}</div></td>
     <td><select name="role">${roleOpts('Sale Rep.')}</select></td><td><select name="team">${teamOpts('')}</select>${viewBox(u,'Sale Rep.')}</td><td>${typeSel('','Sale Rep.')}</td>
     <td class="mods">${modBox(u,false,defMods('Sale Rep.',''))}</td>
     <td><button class="act" data-ok="${esc(u.id)}">อนุมัติ</button> <button data-no="${esc(u.id)}">ปฏิเสธ</button> <span class="hint" data-msg></span></td></tr>`).join('')+`</table></div></div>`:'')+
  `<div class="box"><h3>ผู้ใช้ทั้งหมด (${act.length})</h3><div class="tbl"><table><tr><th>ผู้ใช้</th><th>ตำแหน่ง</th><th>ทีม</th><th>Type</th><th>เมนูที่ใช้ได้</th><th>เปิดใช้งาน</th><th></th></tr>`+
    act.map(u=>{const self=u.id===me.id;return `<tr data-u="${esc(u.id)}"><td>${u.registered?`<input name="name" value="${esc(u.name)}" maxlength="80" style="width:150px">`:`<b>${esc(u.name)}</b>`}<div class="hint">${esc(u.id)}${u.registered&&!u.placeholder?' · สมัครเอง':''}${u.placeholder?' · บัญชีรอเปิดใช้ (สร้างจากการนำเข้า — เมื่อพร้อมใช้ ติ๊กเปิดใช้งานและรีเซ็ตรหัสผ่าน)':''}${u.mustChange?' · ต้องเปลี่ยนรหัส':''}${u.openDeals?` · ดีลเปิด <b>${u.openDeals}</b>`:''}</div></td>
     <td><select name="role" ${self||locked(u)?'disabled':''}>${roleOpts(posName(u))}</select>${locked(u)?'<div class="hint">แก้ได้เฉพาะ Admin</div>':''}</td>
     <td><select name="team" class="${teamless(u.role)?'hide':''}" ${(teamless(u.role)||u.team||locked(u))?'disabled':''} ${u.team&&!teamless(u.role)?'title="ย้ายทีมที่แท็บ ทีมและลูกทีม (เก็บประวัติ + จัดการดีลที่เปิดอยู่)"':''}><option value="">-</option>${teams.map(t=>`<option ${t===u.team?'selected':''}>${esc(t)}</option>`).join('')}${u.team&&!teams.includes(u.team)?`<option selected>${esc(u.team)}</option>`:''}</select>${u.team?'<div class="hint" data-mvhint>ย้ายทีม: แท็บ “ทีมและลูกทีม”</div>':''}${viewBox(u,u.role)}</td><td>${typeSel(u.type,u.role,locked(u))}${!teamless(u.role)&&!u.type?'<div class="hint" data-notset>ยังไม่ระบุ</div>':''}</td>
     <td class="mods">${modBox(u,self,u.modules)}</td>
     <td><input type="checkbox" name="active" ${u.active?'checked':''} ${self||locked(u)?'disabled':''}></td><td class="acts">${locked(u)?'':`<button class="act" data-save="${esc(u.id)}">บันทึก</button>`} ${self||locked(u)?'':`<button data-reset="${esc(u.id)}" title="ออกรหัสผ่านชั่วคราวให้ผู้ใช้">รีเซ็ตรหัสผ่าน</button>`} ${u.openDeals?`<button data-td="${esc(u.id)}" title="โอนดีลที่ยังเปิดอยู่ทั้งหมดให้คนอื่น (จำเป็นก่อนปิดบัญชี)">โอนดีลทั้งหมดให้…</button>`:''} ${isAdmin&&!self?`<button data-deluser="${esc(u.id)}" class="danger" title="ลบบัญชีออกจากระบบถาวร">ลบผู้ใช้</button>`:''} <span class="hint" data-msg></span></td></tr>`}).join('')+`</table></div></div>`;
  const rowBody=tr=>{const role=tr.querySelector('[name=role]').value, lv=baseOf(role); const b={role,team:tr.querySelector('[name=team]').value||null,active:tr.dataset.pend?true:tr.querySelector('[name=active]').checked,modules:[...tr.querySelectorAll('[name=m]:checked')].map(x=>x.value)};
    if(!teamless(lv)) b.type=tr.querySelector('[name=type]').value; if(isExec(lv)&&isAdmin) b.viewTeams=[...tr.querySelectorAll('[name=vt]:checked')].map(x=>x.value); return b};
  const rowBad=b=>!teamless(baseOf(b.role))&&!b.team?'กรุณาเลือกทีม':!teamless(baseOf(b.role))&&!b.type?'กรุณาเลือก Type':isExec(baseOf(b.role))&&isAdmin&&!b.viewTeams.length?'กรุณาติ๊กทีมที่ดูได้อย่างน้อย 1 ทีม':'';
  const say=(tr,ok,t)=>{const m=tr.querySelector('[data-msg]'); m.style.color=ok?'var(--ok)':'var(--bad)'; m.textContent=t};
  $('#adm').onclick=async e=>{
    const d=e.target.dataset; const tr=e.target.closest('tr');
    if(d.ok){ const body=rowBody(tr), bad=rowBad(body); if(bad){say(tr,false,bad);return}
      const rr=await api('/api/admin/users/'+encodeURIComponent(d.ok),'PUT',body); if(rr.status===200) adminUsers(); else say(tr,false,rr.data?.error||'ไม่สำเร็จ'); return }
    if(d.no){ if(!confirm('ปฏิเสธและลบคำขอสมัครของ '+d.no+' ?')) return; const rr=await api('/api/admin/users/'+encodeURIComponent(d.no)+'/reject','POST'); if(rr.status===200) adminUsers(); else say(tr,false,rr.data?.error||'ไม่สำเร็จ'); return }
    if(d.reset){ if(!confirm('ออกรหัสผ่านชั่วคราวให้ '+d.reset+' ?\nรหัสเดิมจะใช้ไม่ได้ทันที และผู้ใช้ต้องตั้งรหัสใหม่เมื่อเข้าครั้งแรก')) return;
      const rr=await api('/api/admin/users/'+encodeURIComponent(d.reset)+'/reset-password','POST');
      if(rr.status===200){ await adminUsers(); $('#tmpbox').innerHTML=`<div class="box" style="border-color:#2e9d5b"><b>รหัสผ่านชั่วคราวของ ${esc(d.reset)}:</b> <code style="font-size:16px;user-select:all">${esc(rr.data.tempPassword)}</code><p class="hint" style="margin:6px 0 0">แสดงครั้งเดียว — ส่งให้ผู้ใช้ทางช่องทางที่ปลอดภัย ผู้ใช้จะถูกบังคับให้เปลี่ยนรหัสเมื่อเข้าสู่ระบบ</p></div>`; $('#tmpbox').scrollIntoView({block:'center'}) }
      else say(tr,false,rr.data?.error||'ไม่สำเร็จ'); return }
    if(d.nofg){ if(!confirm('ปิดคำขอรีเซ็ตรหัสผ่านของ '+d.nofg+' ?\nรหัสผ่านเดิมยังใช้ได้ตามปกติ')) return;
      const rr=await api('/api/admin/users/'+encodeURIComponent(d.nofg)+'/reset-dismiss','POST'); if(rr.status===200){admToast('ปิดคำขอแล้ว'); adminUsers()} else say(tr,false,rr.data?.error||'ไม่สำเร็จ'); return }
    if(d.td){ const from=users.find(x=>x.id===d.td); const cand=users.filter(x=>!x.pending&&x.active&&x.id!==d.td&&!teamless(x.role)&&x.team); const same=cand.filter(x=>x.team===from.team);
      const pick=prompt('โอนดีลที่เปิดอยู่ '+from.openDeals+' รายการของ '+from.name+' ให้ใคร? พิมพ์รหัสผู้ใช้\n\nคนในทีมเดียวกัน: '+same.map(x=>x.id+' ('+x.name+')').join(', '),(same[0]||{}).id||''); if(!pick) return;
      const why=prompt('เหตุผล (บังคับ เก็บใน Audit log)','ลาออก/โอนงาน'); if(!why) return;
      const rr=await api('/api/admin/users/'+encodeURIComponent(d.td)+'/transfer-deals','POST',{toUserId:pick.trim(),reason:why}); if(rr.status===200){admToast('โอน '+rr.data.transferred+' ดีลแล้ว'); adminUsers()} else say(tr,false,rr.data?.error||'ไม่สำเร็จ'); return }
    if(d.deluser){ const x=users.find(v=>v.id===d.deluser);
      if(x.openDeals){say(tr,false,`ลบไม่ได้: ยังมีดีลที่เปิดอยู่ ${x.openDeals} รายการ — โอนดีลให้คนอื่นก่อน`);return}
      const typed=prompt(`ลบผู้ใช้ ${x.name} ออกจากระบบถาวร?\n\nบัญชีนี้จะเข้าระบบไม่ได้อีกและกู้คืนไม่ได้ (ถ้าต้องการหยุดใช้ชั่วคราว ให้เอาติ๊ก “เปิดใช้งาน” ออกแทน)\nดีลที่ปิดแล้วและยอด Budget เดิมยังอยู่ในชื่อเดิม\n\nพิมพ์ชื่อผู้ใช้ ${x.id} เพื่อยืนยัน`,''); if(typed==null) return;
      if(typed.trim()!==x.id){say(tr,false,'ชื่อผู้ใช้ที่พิมพ์ไม่ตรง — ยังไม่ได้ลบ');return}
      const rr=await api('/api/admin/users/'+encodeURIComponent(x.id),'DELETE'); if(rr.status===200){admToast('ลบผู้ใช้ '+x.name+' แล้ว'+(rr.data.kept?' (ดีล/ยอดเดิมยังอยู่ในชื่อเดิม)':'')); adminUsers()} else say(tr,false,rr.data?.error||'ไม่สำเร็จ'); return }
    if(d.save){ const body=rowBody(tr), bad=body.active&&d.save!==me.id?rowBad(body):''; if(bad){say(tr,false,bad);return} const nm=tr.querySelector('[name=name]'); if(nm) body.name=nm.value;
      if(d.save===me.id){body.role=posName(me);body.active=true;if(!body.modules.includes('admin'))body.modules.push('admin')}
      const rr=await api('/api/admin/users/'+encodeURIComponent(d.save),'PUT',body); say(tr,rr.status===200,rr.status===200?'บันทึกแล้ว':(rr.data?.error||'ไม่สำเร็จ')); }
  };
  $('#adm').onchange=e=>{const tr=e.target.closest('tr'); if(!tr) return;
    if(e.target.name==='role'){ const rl=baseOf(e.target.value), tl=teamless(rl), ts=tr.querySelector('[name=team]'); if(tl){if(ts.value) ts.dataset.was=ts.value; ts.disabled=true;ts.value=''} else {if(!ts.value&&ts.dataset.was) ts.value=ts.dataset.was; ts.disabled=!!(ts.value&&!tr.dataset.pend&&ts.dataset.was)}
      const show=(q,on)=>{const x=tr.querySelector(q); if(x) x.classList.toggle('hide',!on)}; show('[name=team]',!tl); show('[data-mvhint]',!tl); show('[name=type]',!tl); show('[data-notype]',tl); show('[data-view]',isExec(rl)) }
    if(e.target.dataset.allteams!==undefined) tr.querySelectorAll('[name=vt]').forEach(c=>c.checked=e.target.checked);
    if(e.target.name==='type'&&e.target.value) tr.querySelector('[data-notset]')?.remove();
    if(e.target.name==='vt'){ const all=tr.querySelector('[data-allteams]'); if(all) all.checked=[...tr.querySelectorAll('[name=vt]')].every(c=>c.checked) }
    if(tr.dataset.pend&&(e.target.name==='role'||e.target.name==='team')){ const m=defMods(baseOf(tr.querySelector('[name=role]').value),tr.querySelector('[name=team]').value); tr.querySelectorAll('[name=m]').forEach(c=>c.checked=m.includes(c.value)) } };
}
// ระยะที่ 7: แสดงข้อมูลก่อน/หลังแก้ไข (เฉพาะช่องที่เปลี่ยน; สร้างใหม่/ลบ แสดงทุกช่องที่มีค่า)
const AUD_SKIP=['owner_id','seq','updated_at','updated_by','created_at','batch'];
const audDate=v=>/^\d{4}-\d\d-\d\d( \d\d:\d\d(:\d\d)?)?$/.test(v)?dmy(v):/^\d{4}-\d\d$/.test(v)?my(v)
  :/^\d{4}-\d\d-\d\dT\d\d:\d\d/.test(v)&&!isNaN(Date.parse(v))?new Date(v).toLocaleString('en-GB',{timeZone:'Asia/Bangkok'}).replace(',',''):v;
const audVal=v=>v==null||v===''?'—':Array.isArray(v)?v.join(' / '):typeof v==='object'?JSON.stringify(v):audDate(String(v));
function auditDiff(a){
  if(!a.before&&!a.after) return '';
  const b=a.before||{}, f=a.after||{};
  const keys=[...new Set([...Object.keys(b),...Object.keys(f)])].filter(k=>!AUD_SKIP.includes(k)&&JSON.stringify(b[k])!==JSON.stringify(f[k])&&!(a.before==null&&(f[k]==null||f[k]===''))&&!(a.after==null&&(b[k]==null||b[k]==='')));
  if(!keys.length) return '';
  const head=!a.before?'ข้อมูลที่สร้าง':!a.after?'ข้อมูลก่อนลบ':'ก่อน → หลัง ('+keys.length+' ช่อง)';
  return `<details class="aud"><summary>${head}</summary><table><tr><th>ช่อง</th>${a.before?'<th>ก่อน</th>':''}${a.after?'<th>หลัง</th>':''}</tr>${keys.map(k=>`<tr><td>${esc(k)}</td>${a.before?`<td>${esc(audVal(b[k]))}</td>`:''}${a.after?`<td>${esc(audVal(f[k]))}</td>`:''}</tr>`).join('')}</table></details>`;
}
// ---------- ดีลที่ถูกลบ (กู้คืนได้ เฉพาะ Admin) ----------
async function adminTrash(){
  const r=await api('/api/admin/prospects/trash'); if(r.status!==200){$('#adm').innerHTML=`<div class="box err">${esc(r.data?.error||'เปิดไม่ได้')}</div>`;return}
  const it=r.data.items||[];
  $('#adm').innerHTML=`<div class="box"><b>ดีลที่ถูกลบ</b><p class="hint" style="margin:6px 0 0">ดีลที่ลบจากหน้า Prospect ถูกเก็บไว้ที่นี่พร้อมประวัติ กด “กู้คืน” เพื่อนำกลับด้วยรหัสและข้อมูลเดิม · ทุกการลบ/กู้คืนบันทึกใน Audit log พร้อมข้อมูลก่อนลบ · กู้คืนไม่ได้ถ้าบริษัทนี้มีทีมอื่นดูแลอยู่แล้ว หรือทีมถูกลบไปแล้ว</p></div><div id="trmsg"></div>
  <div class="box"><div class="tbl"><table><tr><th>กู้คืน</th><th>รหัส</th><th>บริษัท</th><th>ทีม · Sales</th><th>สถานะ</th><th>EST Premium</th><th>ลบเมื่อ · โดย</th></tr>${it.length?it.map(x=>`<tr><td><button class="act" data-restore="${esc(x.id)}">กู้คืน</button></td><td>${esc(x.id)}</td><td><b>${esc(x.company)}</b><div class="hint">${esc(x.products||'')} · ${esc(x.status||'')}</div></td><td>${esc(x.team)} · ${esc(x.sales||'')}</td><td>${esc(x.stage||'')}</td><td>${thb(x.estPremium)}</td><td>${esc(dmyt(x.deletedAt))}<div class="hint">${esc(x.deletedBy)}</div></td></tr>`).join(''):'<tr><td colspan="7" class="hint">ไม่มีดีลที่ถูกลบ</td></tr>'}</table></div></div>`;
  $('#adm').onclick=async e=>{const id=e.target.dataset.restore; if(!id) return; if(!confirm('กู้คืนดีล '+id+' ?')) return;
    const rr=await api('/api/admin/prospects/'+encodeURIComponent(id)+'/restore','POST');
    if(rr.status===200){admToast('กู้คืน '+id+' แล้ว'); adminTrash()} else $('#trmsg').innerHTML=`<div class="box err">${esc(rr.data?.error||'กู้คืนไม่สำเร็จ')}</div>`};
}
async function adminAudit(){
  const r=await api('/api/admin/audit');
  $('#adm').innerHTML=(me.role==='Admin'?`<div class="box"><b>สำรองข้อมูล</b><div class="note">ดาวน์โหลดสำเนาข้อมูลงานทั้งหมด (ผู้ใช้ ทีม ดีล Budget ประวัติ Audit log) เป็นไฟล์ JSON ไม่รวมรหัสผ่าน ไฟล์นี้มีข้อมูลเบี้ยจริง เก็บในที่ปลอดภัย ห้ามส่งต่อหรืออัปโหลดขึ้นบริการภายนอก</div>
    <button type="button" class="sec" id="bkDl">ดาวน์โหลดไฟล์สำรอง (JSON)</button> <span id="bkMsg" class="note"></span></div>`:'')+`<div class="box"><div class="tbl"><table><tr><th>เวลา</th><th>ผู้ใช้</th><th>การกระทำ</th><th>เป้าหมาย</th><th>ผล</th><th>รายละเอียด</th></tr>`+(r.data||[]).map(a=>`<tr><td>${esc(dmy(a.time))}</td><td>${esc(a.user)}</td><td>${esc(a.action)}</td><td>${esc(a.target)}${me.role==='Admin'&&a.action==='DELETE_PROSPECT'&&a.result==='OK'?'<div><button type="button" data-t="trash">ไปหน้ากู้คืน</button></div>':''}</td><td><span class="tag ${a.result.startsWith('OK')?'OK':'DENIED'}">${esc(a.result)}</span></td><td>${esc(a.detail)}${auditDiff(a)}</td></tr>`).join('')+`</table></div></div>`;
  if($('#bkDl')) $('#bkDl').onclick=async()=>{
    const b=$('#bkDl'); b.disabled=true; $('#bkMsg').textContent='กำลังเตรียมไฟล์…';
    try{
      const x=await api('/api/admin/backup');
      if(x.status!==200||!x.data?.data){ $('#bkMsg').textContent=x.data?.error||('สำรองข้อมูลไม่สำเร็จ ('+x.status+')'); return }
      const blob=new Blob([JSON.stringify(x.data.data,null,1)],{type:'application/json'});
      const a=document.createElement('a'); a.href=URL.createObjectURL(blob); a.download=x.data.filename||'salesforce-backup.json'; document.body.appendChild(a); a.click(); setTimeout(()=>{URL.revokeObjectURL(a.href);a.remove()},500);
      const n=Object.values(x.data.data.rows||{}).reduce((s,v)=>s+v,0); $('#bkMsg').textContent='ดาวน์โหลดแล้ว ('+n.toLocaleString('en-US')+' แถว)';
    } finally { b.disabled=false }
  };
}


init();
