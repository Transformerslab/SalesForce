// Sales Force on Supabase -- ตัวแปลงคำเรียก /api/* ของหน้าเว็บเดิม ไปเป็นการเรียก Supabase (Auth + ฟังก์ชัน api_* ในฐานข้อมูล)
// หน้าเว็บ (index.html) ยังเรียก fetch('/api/...') เหมือนเดิมทุกอย่าง ตัวนี้ดักไว้แล้วส่งต่อให้ Supabase
// กติกาสิทธิ์ทั้งหมดตรวจในฐานข้อมูล (ดู sql/*.sql) ไม่ใช่ที่ไฟล์นี้
(function () {
  'use strict';
  const cfg = window.SF_CONFIG || {};
  const realFetch = window.fetch.bind(window);
  const json = (status, body) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });
  const configured = cfg.url && cfg.anonKey && !/YOUR-/.test(cfg.url + cfg.anonKey);
  if (!configured || !window.supabase) {
    const why = !window.supabase ? 'โหลดไลบรารี Supabase ไม่สำเร็จ' : 'ยังไม่ได้ตั้งค่า Supabase ในไฟล์ config.js';
    window.fetch = (u, o) => (String(u).startsWith('/api/') ? Promise.resolve(json(503, { error: why })) : realFetch(u, o));
    return;
  }
  const sb = window.supabase.createClient(cfg.url, cfg.anonKey, { auth: { persistSession: true, autoRefreshToken: true, storageKey: 'sf-auth', detectSessionInUrl: false } });
  window.__sb = sb;

  // ชื่อผู้ใช้ -> อีเมลภายใน (hex ของ UTF-8 รองรับภาษาไทย) ต้องตรงกับ public._email_for ในฐานข้อมูล
  const hex = s => Array.from(new TextEncoder().encode(s)).map(b => b.toString(16).padStart(2, '0')).join('');
  const emailFor = un => 'u' + hex(un) + '@sf.internal';
  const STATUS = { PT400: 400, PT401: 401, PT403: 403, PT404: 404, PT405: 403, PT409: 409, PT429: 429, '42501': 403 };

  function fromErr(e) {
    if (!e) return json(500, { error: 'เกิดข้อผิดพลาดของระบบ' });
    if (e.code === 'PGRST301' || /jwt/i.test(e.message || '') && /expired|invalid/i.test(e.message || '')) return json(401, { error: 'หมดเวลาการเข้าสู่ระบบ กรุณาเข้าสู่ระบบใหม่' });
    const st = STATUS[e.code];
    if (!st) return json(e.code ? 500 : 503, { error: e.code ? 'เกิดข้อผิดพลาดของระบบ' : 'เชื่อมต่อเซิร์ฟเวอร์ไม่ได้' });
    const body = { error: e.message };
    if (e.code === 'PT405') body.mustChange = true;
    if (e.code === '42501') body.error = 'ไม่มีสิทธิ์ใช้งาน';
    return json(st, body);
  }
  async function rpc(fn, args) {
    const { data, error } = await sb.rpc(fn, args || {});
    if (error) return fromErr(error);
    if (data && data._error) { const { status, message, ...rest } = data._error; return json(status, { error: message, ...rest }); }
    return json(200, data);
  }
  const needSession = async () => (await sb.auth.getSession()).data.session;
  const dec = decodeURIComponent;
  const notYet = () => json(501, { error: 'ฟังก์ชันนี้ยังไม่ได้ย้ายมาใช้กับ Supabase (อยู่ในแผนระยะถัดไป)' });

  // Export: ฟังก์ชันในฐานข้อมูลตรวจสิทธิ์แล้วคืน {filename, csv} หน้าเว็บแปลงเป็น .xlsx ที่มีชนิดข้อมูลจริง (web/xlsx-write.js)
  async function csv(fn, args) {
    const { data, error } = await sb.rpc(fn, args || {});
    if (error) return fromErr(error);
    if (data && data._error) { const { status, message, ...rest } = data._error; return json(status, { error: message, ...rest }); }
    return new Response(data.csv, { status: 200, headers: { 'Content-Type': 'text/csv; charset=utf-8', 'Content-Disposition': 'attachment; filename="' + (data.filename || 'export.csv') + '"' } });
  }

  // ---- นำเข้า Excel (ระยะที่ 5): ไฟล์ถูกอ่านในเบราว์เซอร์นี้เท่านั้น (web/xlsx-local.js) ไม่ถูกอัปโหลด ----
  // เก็บไฟล์ที่อ่านแล้วไว้ในหน่วยความจำของแท็บนี้ (สูงสุด 3 ไฟล์ / 30 นาที) ส่งเฉพาะค่าของคอลัมน์ที่แมปไปให้ฐานข้อมูลตรวจและนำเข้า
  const IMP = new Map();
  const impGc = () => { for (const [k, v] of IMP) if (Date.now() - v.created > 30 * 60000) IMP.delete(k); };
  const impGone = () => json(404, { error: 'เซสชันนำเข้าหมดอายุหรือไม่พบ — อัปโหลดไฟล์ใหม่' });
  async function impSheet(s, name) {
    if (!s.cache.has(name)) {
      const meta = s.wbk.sheets.find(x => x.name === name);
      try { s.cache.set(name, await window.SFXlsx.readSheet(s.wbk, meta.path)); } catch (e) { s.cache.set(name, null); }
    }
    return s.cache.get(name);
  }
  async function impPayload(s, r) {
    if (!r || !s.wbk.sheets.some(x => x.name === r.sheet)) return null;
    const sh = await impSheet(s, r.sheet);
    return sh ? window.SFXlsx.extract(sh, r.headerRow, r.mapping) : { error: true };
  }
  async function impUpload(init) {
    impGc();
    let fname = 'file.xlsx';
    try { fname = decodeURIComponent(new Headers(init && init.headers).get('X-File-Name') || fname); } catch (e) { /* ใช้ชื่อเดิม */ }
    fname = Array.from(fname).filter(ch => !/[\u0000-\u001f\u007f-\u009f]/.test(ch)).join('');
    if (fname.length > 120) fname = fname.slice(-120);
    if (!/\.xlsx$/i.test(fname)) return json(400, { error: 'รองรับเฉพาะไฟล์ .xlsx' });
    const buf = init && init.body instanceof ArrayBuffer ? init.body : null;
    if (!buf) return json(400, { error: 'ไม่พบไฟล์' });
    if (buf.byteLength > 15000000) return json(413, { error: 'ไฟล์ใหญ่เกิน 15 MB' });
    let wbk;
    try { wbk = await window.SFXlsx.open(buf); } catch (e) {
      const r = await rpc('api_admin_import_event', { b: { event: 'reject', fileName: fname, reason: e && e.xlsx ? e.message : 'โครงสร้างไฟล์ผิดปกติ' } });
      if (r.status !== 200) return r;
      return json(400, { error: 'อ่านไฟล์ไม่ได้: ไม่ใช่ไฟล์ Excel (.xlsx) ที่ถูกต้อง — ไม่มีข้อมูลถูกเปลี่ยน' });
    }
    const s = { fileName: fname, wbk, cache: new Map(), created: Date.now() };
    const sheets = [];
    for (const x of wbk.sheets) {
      const sh = await impSheet(s, x.name);
      if (!sh) { sheets.push({ name: x.name, rows: 0, cols: 0, kindGuess: null, error: 'อ่าน Sheet นี้ไม่ได้' }); continue; }
      const kg = window.SFXlsx.guessHeaderRow(sh, 'prospect') > 0 ? 'prospect' : window.SFXlsx.guessHeaderRow(sh, 'budget') > 0 ? 'budget' : null;
      sheets.push({ name: x.name, rows: sh.maxRow, cols: sh.maxCol, kindGuess: kg, error: null });
    }
    const r = await rpc('api_admin_import_event', { b: { event: 'upload', fileName: fname, sheets: wbk.sheets.length, kb: Math.floor(buf.byteLength / 1024) } });
    if (r.status !== 200) return r;   // ไม่มีสิทธิ์ ฯลฯ: ทิ้งไฟล์ที่อ่านแล้ว
    const mine = Array.from(IMP.entries()).sort((a, b) => a[1].created - b[1].created);
    if (mine.length >= 3) IMP.delete(mine[0][0]);
    const sid = Array.from(crypto.getRandomValues(new Uint8Array(16))).map(b => b.toString(16).padStart(2, '0')).join('');
    IMP.set(sid, s);
    return json(200, { sessionId: sid, fileName: fname, sheets });
  }
  async function impSheetView(sid, q) {
    impGc(); const s = IMP.get(sid); if (!s) return impGone();
    const name = q.name || '', kind = q.kind === 'budget' ? 'budget' : 'prospect';
    if (!s.wbk.sheets.some(x => x.name === name)) return json(400, { error: 'ไม่พบ Sheet' });
    const sh = await impSheet(s, name); if (!sh) return json(400, { error: 'อ่าน Sheet นี้ไม่ได้' });
    const h0 = /^\s*[+-]?\d+\s*$/.test(q.headerRow || '') ? parseInt(q.headerRow, 10) : NaN;
    const hr = h0 > 0 ? h0 : window.SFXlsx.guessHeaderRow(sh, kind);
    const pv = window.SFXlsx.preview(sh, hr);
    return json(200, { name, headerRow: hr, guessed: isNaN(h0), totalRows: sh.maxRow, columns: pv.columns, preview: pv.preview, suggest: window.SFXlsx.suggestMap(sh, hr, kind) });
  }
  async function impAnalyze(sid, b) {
    impGc(); const s = IMP.get(sid); if (!s) return impGone();
    return rpc('api_admin_import_analyze', { r: b || {}, sh: await impPayload(s, b) });
  }
  async function impCommit(sid, b) {
    impGc(); const s = IMP.get(sid); if (!s) return impGone();
    if (!b || b.confirm !== true) return json(400, { error: 'ต้องกดยืนยันก่อนนำเข้า' });
    const r = await rpc('api_admin_import_commit', { r: b, sh: await impPayload(s, b), p_file: s.fileName });
    if (r.status === 200) IMP.delete(sid);   // นำเข้าเสร็จ: ทิ้งไฟล์ที่อ่านไว้
    return r;
  }
  async function impCancel(sid) {
    impGc(); const s = IMP.get(sid); if (!s) return impGone();
    IMP.delete(sid);
    return rpc('api_admin_import_event', { b: { event: 'cancel', fileName: s.fileName } });
  }

  // ตารางเส้นทาง: [method, regex, handler(match, body, query, init)]  query = พารามิเตอร์หลัง ? เป็น object
  const routes = [
    ['GET', /^\/api\/demo-users$/, async () => json(200, [])],
    ['GET', /^\/api\/me$/, async () => (await needSession()) ? rpc('api_me') : json(401, { error: 'กรุณาเข้าสู่ระบบ' })],
    ['POST', /^\/api\/login$/, async (m, b) => {
      const un = String(b?.username || '').trim().toLowerCase();
      const { error } = await sb.auth.signInWithPassword({ email: emailFor(un), password: String(b?.password || '') });
      if (error) {
        const limited = error.status === 429 || /rate/i.test(error.code || '');
        return json(limited ? 429 : 401, { error: limited ? 'ลองผิดหลายครั้ง กรุณารอสักครู่แล้วลองใหม่' : 'ชื่อผู้ใช้หรือรหัสผ่านไม่ถูกต้อง' });
      }
      const r = await sb.rpc('api_login_ok');
      if (r.error) { await sb.auth.signOut(); return fromErr(r.error); }
      return json(200, r.data);
    }],
    ['POST', /^\/api\/logout$/, async () => { await sb.auth.signOut(); return json(200, {}); }],
    ['POST', /^\/api\/register$/, async (m, b) => {
      const chk = await sb.rpc('api_register_check', { p_username: b?.username || '', p_name: b?.name || '', p_password: b?.password || '' });
      if (chk.error) return fromErr(chk.error);
      const { error } = await sb.auth.signUp({ email: chk.data.email, password: String(b.password), options: { data: { username: chk.data.username, name: chk.data.name } } });
      if (error) return json(error.status === 429 ? 429 : 400, { error: error.status === 429 ? 'สมัครบ่อยเกินไป กรุณาลองใหม่ภายหลัง' : 'สมัครไม่สำเร็จ กรุณาลองใหม่' });
      await sb.auth.signOut();   // ผู้สมัครใหม่ยังไม่ได้รับอนุมัติ ไม่ให้คง session ไว้
      return json(200, { ok: true });
    }],
    ['POST', /^\/api\/forgot-password$/, (m, b) => rpc('api_forgot_password', { p_username: String(b?.username || '') })],
    ['POST', /^\/api\/me\/password$/, (m, b) => rpc('api_change_password', { p_current: b?.current || '', p_new: b?.new || '' })],
    ['GET', /^\/api\/ui-config$/, () => rpc('api_ui_config')],
    ['GET', /^\/api\/admin\/exports$/, () => rpc('api_admin_exports', {})],
    ['PUT', /^\/api\/admin\/exports$/, (m, b) => rpc('api_admin_export_set', { b: b || {} })],
    ['POST', /^\/api\/bgt\/export-check$/, (m, b) => rpc('api_export_check', { b: b || {} })],
    ['GET', /^\/api\/admin\/master$/, () => rpc('api_admin_master', {})],
    ['POST', /^\/api\/admin\/master$/, (m, b) => rpc('api_admin_master_add', { b: b || {} })],
    ['PUT', /^\/api\/admin\/master$/, (m, b) => rpc('api_admin_master_update', { b: b || {} })],
    ['PUT', /^\/api\/admin\/master\/order$/, (m, b) => rpc('api_admin_master_order', { b: b || {} })],
    ['PUT', /^\/api\/admin\/master\/insurer-sort$/, (m, b) => rpc('api_admin_insurer_sort', { b: b || {} })],
    ['DELETE', /^\/api\/admin\/master$/, (m, b) => rpc('api_admin_master_delete', { b: b || {} })],
    ['PUT', /^\/api\/admin\/ui-config$/, (m, b) => rpc('api_admin_set_ui_config', { b: b || {} })],
    ['GET', /^\/api\/admin\/users$/, () => rpc('api_admin_users')],
    ['PUT', /^\/api\/admin\/users\/([^/]+)$/, (m, b) => rpc('api_admin_update_user', { p_id: dec(m[1]), b: b || {} })],
    ['DELETE', /^\/api\/admin\/users\/([^/]+)$/, (m) => rpc('api_admin_delete_user', { p_id: dec(m[1]) })],
    ['POST', /^\/api\/admin\/users\/([^/]+)\/reject$/, (m) => rpc('api_admin_reject_user', { p_id: dec(m[1]) })],
    ['POST', /^\/api\/admin\/users\/([^/]+)\/reset-password$/, (m) => rpc('api_admin_reset_password', { p_id: dec(m[1]) })],
    ['POST', /^\/api\/admin\/users\/([^/]+)\/reset-dismiss$/, (m) => rpc('api_admin_reset_dismiss', { p_id: dec(m[1]) })],
    ['GET', /^\/api\/admin\/teams$/, () => rpc('api_admin_teams')],
    ['POST', /^\/api\/admin\/teams$/, (m, b) => rpc('api_admin_create_team', { b: b || {} })],
    ['PUT', /^\/api\/admin\/teams\/([^/]+)$/, (m, b) => rpc('api_admin_update_team', { p_id: dec(m[1]), b: b || {} })],
    ['DELETE', /^\/api\/admin\/teams\/([^/]+)$/, (m) => rpc('api_admin_delete_team', { p_id: dec(m[1]) })],
    ['POST', /^\/api\/admin\/teams\/reorder$/, (m, b) => rpc('api_admin_reorder_teams', { b: b || {} })],
    ['POST', /^\/api\/admin\/teams\/transfer$/, (m, b, q) => rpc('api_admin_team_transfer', { q, b: b || {} })],
    ['DELETE', /^\/api\/admin\/teams\/moves\/(\d+)$/, (m) => rpc('api_admin_cancel_move', { p_id: +m[1] })],
    ['POST', /^\/api\/admin\/teams\/([^/]+)\/manager$/, (m, b) => rpc('api_admin_team_manager', { p_id: dec(m[1]), b: b || {} })],
    ['GET', /^\/api\/admin\/prospects\/trash$/, () => rpc('api_admin_prospects_trash')],
    ['POST', /^\/api\/admin\/prospects\/([^/]+)\/restore$/, (m) => rpc('api_admin_prospect_restore', { p_id: dec(m[1]) })],
    ['POST', /^\/api\/admin\/users\/([^/]+)\/transfer-deals$/, (m, b) => rpc('api_admin_transfer_deals', { p_id: dec(m[1]), b: b || {} })],
    ['GET', /^\/api\/admin\/audit$/, () => rpc('api_admin_audit')],
    ['GET', /^\/api\/admin\/backup$/, () => rpc('api_admin_backup')],
    // ---- นำเข้า Excel (ระยะที่ 5) ----
    ['POST', /^\/api\/admin\/import\/upload$/, (m, b, q, init) => impUpload(init)],
    ['GET', /^\/api\/admin\/import\/batches$/, () => rpc('api_admin_import_batches')],
    ['POST', /^\/api\/admin\/import\/clear-sample-prospects$/, () => rpc('api_admin_import_clear_sample')],
    ['POST', /^\/api\/admin\/import\/batches\/(\d+)\/rollback$/, (m) => rpc('api_admin_import_rollback', { p_id: +m[1] })],
    ['GET', /^\/api\/admin\/import\/([0-9a-f]{32})\/sheet$/, (m, b, q) => impSheetView(m[1], q)],
    ['POST', /^\/api\/admin\/import\/([0-9a-f]{32})\/analyze$/, (m, b) => impAnalyze(m[1], b)],
    ['POST', /^\/api\/admin\/import\/([0-9a-f]{32})\/commit$/, (m, b) => impCommit(m[1], b)],
    ['DELETE', /^\/api\/admin\/import\/([0-9a-f]{32})$/, (m) => impCancel(m[1])],
    // ---- Prospect (ระยะที่ 2) ----
    ['GET', /^\/api\/prospects\/meta$/, () => rpc('api_prospects_meta')],
    ['GET', /^\/api\/prospects\/today$/, () => rpc('api_prospects_today')],
    ['GET', /^\/api\/prospects\/dashboard$/, (m, b, q) => rpc('api_prospects_dashboard', { q })],
    ['GET', /^\/api\/prospects\/check-duplicate$/, (m, b, q) => rpc('api_prospects_check_duplicate', { q })],
    ['GET', /^\/api\/prospects\/export\.csv$/, (m, b, q) => csv('api_prospects_export', { q })],
    ['GET', /^\/api\/prospects$/, (m, b, q) => rpc('api_prospects', { q })],
    ['POST', /^\/api\/prospects$/, (m, b) => rpc('api_prospect_create', { b: b || {} })],
    ['GET', /^\/api\/prospects\/([^/]+)\/remarks$/, (m) => rpc('api_prospect_remarks', { p_id: dec(m[1]) })],
    ['PUT', /^\/api\/prospects\/([^/]+)$/, (m, b) => rpc('api_prospect_update', { p_id: dec(m[1]), b: b || {} })],
    ['DELETE', /^\/api\/prospects\/([^/]+)$/, (m) => rpc('api_prospect_delete', { p_id: dec(m[1]) })],
    // Budget (ระยะที่ 3)
    ['GET', /^\/api\/bgt\/meta$/, () => rpc('api_bgt_meta')],
    ['GET', /^\/api\/bgt\/targets$/, (m, b, q) => rpc('api_bgt_targets', { q })],
    ['PUT', /^\/api\/bgt\/targets$/, (m, b, q) => rpc('api_bgt_targets_save', { q, b: b || {} })],
    ['POST', /^\/api\/bgt\/targets\/copy-prev$/, (m, b, q) => rpc('api_bgt_targets_copy_prev', { q })],
    ['GET', /^\/api\/bgt\/ind-targets$/, (m, b, q) => rpc('api_bgt_ind_targets', { q })],
    ['PUT', /^\/api\/bgt\/ind-targets$/, (m, b, q) => rpc('api_bgt_ind_targets_save', { q, b: b || {} })],
    ['GET', /^\/api\/bgt\/actuals$/, (m, b, q) => rpc('api_bgt_actuals', { q })],
    ['PUT', /^\/api\/bgt\/actuals$/, (m, b) => rpc('api_bgt_actuals_save', { b: b || {} })],
    ['POST', /^\/api\/bgt\/clear-sample$/, () => rpc('api_bgt_clear_sample')],
    ['GET', /^\/api\/bgt\/performance$/, (m, b, q) => rpc('api_bgt_performance', { q })]
  ];
  const PUBLIC = [/^\/api\/login$/, /^\/api\/register$/, /^\/api\/forgot-password$/, /^\/api\/logout$/, /^\/api\/demo-users$/, /^\/api\/me$/];

  window.fetch = async function (input, init) {
    const url = typeof input === 'string' ? input : (input && input.url) || '';
    if (!url.startsWith('/api/')) return realFetch(input, init);
    const method = ((init && init.method) || 'GET').toUpperCase();
    const path = url.split('?')[0];
    const query = Object.fromEntries(new URLSearchParams(url.includes('?') ? url.slice(url.indexOf('?') + 1) : ''));
    let body = null;
    if (init && typeof init.body === 'string') { try { body = JSON.parse(init.body); } catch { body = null; } }
    try {
      for (const [mt, re, h] of routes) {
        if (mt !== method) continue;
        const m = path.match(re);
        if (!m) continue;
        if (!PUBLIC.some(p => p.test(path)) && !(await needSession())) return json(401, { error: 'กรุณาเข้าสู่ระบบ' });
        return await h(m, body, query, init);
      }
      return notYet();
    } catch (e) {
      return json(503, { error: 'เชื่อมต่อเซิร์ฟเวอร์ไม่ได้ กรุณาลองใหม่' });
    }
  };
})();
