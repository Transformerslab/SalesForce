// Sales Force on Supabase -- อ่านไฟล์ Excel (.xlsx) ในเบราว์เซอร์ของผู้ใช้ (ไม่อัปโหลดไฟล์ไปที่ใด)
// แปลงมาจาก XlsxReader / GuessHeaderRow / SuggestMap ใน reference/server.cs
// ใช้เฉพาะความสามารถของเบราว์เซอร์ (DecompressionStream + DOMParser) ไม่มีไลบรารีภายนอก
// ป้องกันไฟล์ผิดปกติ: ไม่รับ DTD, จำกัดขนาดที่ขยายแล้ว (150 MB ต่อไฟล์ภายใน / 400 MB รวม) และจำนวนเซลล์ (3,000,000)
(function () {
  'use strict';
  const MAIN = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
  const RELNS = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
  const ENTRY_MAX = 150000000, TOTAL_MAX = 400000000, CELL_MAX = 3000000;
  const bad = msg => { const e = new Error(msg); e.xlsx = true; return e; };

  // ---------- ZIP ----------
  function readZip(buf) {
    const u8 = new Uint8Array(buf), dv = new DataView(buf);
    if (u8.length < 22 || u8[0] !== 0x50 || u8[1] !== 0x4B) throw bad('ไม่ใช่ไฟล์ .xlsx');
    let eocd = -1;
    for (let i = u8.length - 22; i >= Math.max(0, u8.length - 65557); i--) if (dv.getUint32(i, true) === 0x06054b50) { eocd = i; break; }
    if (eocd < 0) throw bad('โครงสร้างไฟล์ zip ไม่ถูกต้อง');
    const count = dv.getUint16(eocd + 10, true); let p = dv.getUint32(eocd + 16, true);
    if (count === 0xFFFF || p === 0xFFFFFFFF) throw bad('ไม่รองรับไฟล์ zip64');
    const entries = new Map(); let total = 0;
    const td = new TextDecoder('utf-8');
    for (let i = 0; i < count; i++) {
      if (p + 46 > u8.length || dv.getUint32(p, true) !== 0x02014b50) throw bad('โครงสร้างไฟล์ zip ไม่ถูกต้อง');
      const method = dv.getUint16(p + 10, true), csize = dv.getUint32(p + 20, true), usize = dv.getUint32(p + 24, true);
      const nlen = dv.getUint16(p + 28, true), xlen = dv.getUint16(p + 30, true), clen = dv.getUint16(p + 32, true), loc = dv.getUint32(p + 42, true);
      const name = td.decode(u8.subarray(p + 46, p + 46 + nlen));
      total += usize; if (total > TOTAL_MAX) throw bad('ไฟล์ขยายแล้วใหญ่ผิดปกติ');
      entries.set(name, { method, csize, usize, loc });
      p += 46 + nlen + xlen + clen;
    }
    return { u8, dv, entries };
  }
  async function inflate(z, name, max) {
    const e = z.entries.get(name); if (!e) throw bad('ไม่พบ ' + name);
    if (e.usize > max) throw bad('ไฟล์ภายในใหญ่ผิดปกติ');
    const lp = e.loc;
    if (lp + 30 > z.u8.length || z.dv.getUint32(lp, true) !== 0x04034b50) throw bad('โครงสร้างไฟล์ zip ไม่ถูกต้อง');
    const start = lp + 30 + z.dv.getUint16(lp + 26, true) + z.dv.getUint16(lp + 28, true);
    if (start + e.csize > z.u8.length) throw bad('ไฟล์ไม่สมบูรณ์');
    const data = z.u8.subarray(start, start + e.csize);
    if (e.method === 0) return data;
    if (e.method !== 8) throw bad('ไม่รองรับการบีบอัดแบบนี้');
    const rd = new Blob([data]).stream().pipeThrough(new DecompressionStream('deflate-raw')).getReader();
    const parts = []; let n = 0;
    for (;;) {
      const { done, value } = await rd.read(); if (done) break;
      n += value.length; if (n > max) { try { rd.cancel(); } catch (x) { /* ignore */ } throw bad('ไฟล์ภายในใหญ่ผิดปกติ'); }
      parts.push(value);
    }
    const out = new Uint8Array(n); let o = 0; for (const x of parts) { out.set(x, o); o += x.length; }
    return out;
  }
  async function loadXml(z, name, max) {
    const txt = new TextDecoder('utf-8').decode(await inflate(z, name, max || ENTRY_MAX));
    if (/<!DOCTYPE/i.test(txt)) throw bad('ไฟล์มี DTD (ไม่อนุญาต)');
    const doc = new DOMParser().parseFromString(txt, 'application/xml');
    if (doc.getElementsByTagName('parsererror').length) throw bad('XML ไม่ถูกต้อง: ' + name);
    return doc;
  }
  const kids = (el, ns, ln) => Array.from(el.childNodes).filter(n => n.nodeType === 1 && n.localName === ln && n.namespaceURI === ns);
  // ข้อความของ <si>/<is>: ต่อ <t> ทุกตัว ยกเว้นที่อยู่ใต้ <rPh> (คำอ่านภาษาญี่ปุ่น)
  const txtOf = el => Array.from(el.getElementsByTagNameNS(MAIN, 't')).filter(t => !(t.parentNode && t.parentNode.localName === 'rPh' && t.parentNode.namespaceURI === MAIN)).map(t => t.textContent).join('');

  async function open(buf) {
    const z = readZip(buf);
    const wb = await loadXml(z, 'xl/workbook.xml'), rels = await loadXml(z, 'xl/_rels/workbook.xml.rels');
    const targets = new Map();
    for (const r of Array.from(rels.getElementsByTagName('*'))) if (r.localName === 'Relationship' && !targets.has(r.getAttribute('Id'))) targets.set(r.getAttribute('Id'), r.getAttribute('Target'));
    const sheets = [];
    for (const sh of Array.from(wb.getElementsByTagNameNS(MAIN, 'sheet'))) {
      const rid = sh.getAttributeNS(RELNS, 'id'); if (!rid || !targets.has(rid)) continue;
      const tg = targets.get(rid) || ''; const path = tg.startsWith('/') ? tg.replace(/^\/+/, '') : 'xl/' + tg;
      if (z.entries.has(path)) sheets.push({ name: sh.getAttribute('name') || '', path });
    }
    if (!sheets.length) throw bad('ไม่พบ Sheet');
    let shared = [];
    if (z.entries.has('xl/sharedStrings.xml')) shared = Array.from((await loadXml(z, 'xl/sharedStrings.xml')).getElementsByTagNameNS(MAIN, 'si')).map(txtOf);
    return { z, sheets, shared };
  }
  const NUM = /^\s*[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?\s*$/;
  // เซลล์ = {s: ข้อความ} หรือ {n: ตัวเลข}; rows = Map(เลขแถว -> Map(เลขคอลัมน์ -> เซลล์)) ตามลำดับในไฟล์
  async function readSheet(wbk, path) {
    const doc = await loadXml(wbk.z, path, ENTRY_MAX);
    const rows = new Map(); let maxRow = 0, maxCol = 0, cells = 0;
    for (const el of Array.from(doc.getElementsByTagName('*'))) {
      if (el.localName !== 'c') continue;
      const r = el.getAttribute('r'); if (r == null) continue;
      let i = 0, col = 0; while (i < r.length && /[A-Za-z]/.test(r[i])) { col = col * 26 + (r[i].toUpperCase().charCodeAt(0) - 64); i++; }
      const rs = r.slice(i); if (col < 1 || col > 16384 || !/^\d+$/.test(rs)) continue;
      const row = +rs; if (row < 1 || row > 1048576) continue;
      if (++cells > CELL_MAX) throw bad('จำนวนเซลล์มากเกินไป');
      const t = el.getAttribute('t'); const vEl = kids(el, MAIN, 'v')[0]; const v = vEl ? vEl.textContent : null; let cell = null;
      if (t === 's') { if (v != null && /^\s*\d+\s*$/.test(v) && +v < wbk.shared.length) cell = { s: wbk.shared[+v] }; }
      else if (t === 'inlineStr') { const isEl = kids(el, MAIN, 'is')[0]; if (isEl) cell = { s: txtOf(isEl) }; }
      else if (t === 'str') { if (v != null) cell = { s: v }; }
      else if (t === 'b') { if (v != null) cell = { s: v === '1' ? 'TRUE' : 'FALSE' }; }
      else if (t === 'e') { cell = null; }
      else if (v != null && NUM.test(v) && isFinite(+v)) cell = { n: +v };
      else if (v != null && v !== '') cell = { s: v };
      if (!cell || (cell.s != null && cell.s.trim() === '')) continue;
      let rr = rows.get(row); if (!rr) rows.set(row, rr = new Map());
      rr.set(col, cell); if (row > maxRow) maxRow = row; if (col > maxCol) maxCol = col;
    }
    return { rows, maxRow, maxCol };
  }

  // ---------- ตัวช่วยของตัวนำเข้า ----------
  const colName = n => { let s = ''; while (n > 0) { n--; s = String.fromCharCode(65 + n % 26) + s; n = Math.floor(n / 26); } return s; };
  const colNum = l => { let n = 0; for (const ch of String(l || '').trim().toUpperCase()) { if (ch < 'A' || ch > 'Z') return 0; n = n * 26 + ch.charCodeAt(0) - 64; } return n; };
  const fmtNum = n => { if (Number.isInteger(n)) return Math.abs(n) < 1e21 ? n.toFixed(0) : String(n); const s = Math.abs(n) < 1e21 ? n.toFixed(10) : String(n); return s.includes('.') && !s.includes('e') ? s.replace(/0+$/, '').replace(/\.$/, '') : s; };
  const cellTxt = c => !c ? '' : c.s != null ? c.s.trim() : c.n != null ? fmtNum(c.n) : '';
  const hdrKey = s => Array.from(String(s || '')).filter(ch => /[\p{L}\p{Nd}]/u.test(ch)).join('').toLowerCase();
  const MONTHS = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
  function monthIdx(key) {
    if (key.length < 3) return 0;
    for (let i = 0; i < 12; i++) if (key === MONTHS[i] || (key.startsWith(MONTHS[i]) && key.length <= 12 && /^\p{L}*$/u.test(key.slice(3)))) return i + 1;
    return 0;
  }
  const P_HDR = ['team', 'company', 'companyth', 'products', 'status', 'sales', 'effdate', 'estpremium', 'probability', 'insurer'];
  const B_HDR = ['team', 'product', 'products', 'biz', 'businesstype', 'type', 'annual', 'member', 'sales'];
  function guessHeaderRow(sh, kind) {
    let best = 0, bestScore = 0;
    for (const rn of Array.from(sh.rows.keys()).filter(k => k <= 40).sort((a, b) => a - b)) {
      const keys = Array.from(sh.rows.get(rn).values()).map(c => hdrKey(cellTxt(c)));
      const score = kind === 'prospect' ? keys.filter(k => P_HDR.includes(k)).length : keys.filter(k => monthIdx(k) > 0).length + keys.filter(k => B_HDR.includes(k)).length;
      if (score > bestScore) { bestScore = score; best = rn; }
    }
    return bestScore >= (kind === 'prospect' ? 4 : 6) ? best : 0;
  }
  const SYN_P = { team: ['team'], month: ['month'], company: ['company', 'companyth', 'บริษัท'], products: ['products', 'product'], status: ['status'], sales: ['sales', 'salesname'],
    effDate: ['effdate', 'effectivedate'], members: ['member'], estPremium: ['estpremium', 'estimatepremium'], commPct: ['comm', 'commpercent'],
    insurerQuot: ['insurerquotations', 'insurerquotation'], probability: ['probability'], remark: ['remarkaction', 'remark'], insurer: ['insurer'] };
  const SYN_B = { team: ['team'], member: ['member', 'sales', 'salesmember', 'salesname'], product: ['product', 'products'], biz: ['biz', 'businesstype', 'type', 'nbrw'], annual: ['annual', 'fy', 'year', 'yearly'] };
  function suggestMap(sh, hr, kind) {
    const res = {}; const hdr = hr > 0 ? sh.rows.get(hr) : null; if (!hdr) return res;
    const cols = Array.from(hdr.entries()).sort((a, b) => a[0] - b[0]);
    for (const [f, names] of Object.entries(kind === 'prospect' ? SYN_P : SYN_B)) for (const [ci, c] of cols) if (names.includes(hdrKey(cellTxt(c)))) { res[f] = colName(ci); break; }
    if (kind !== 'prospect') for (const [ci, c] of cols) { const mi = monthIdx(hdrKey(cellTxt(c))); if (mi > 0 && !res['m' + mi]) res['m' + mi] = colName(ci); }
    return res;
  }
  // ข้อมูลที่ส่งให้ฐานข้อมูลตรวจ: เฉพาะคอลัมน์ที่แมป ของแถวใต้หัวตาราง + เซลล์ที่มีเลขปีในแถวก่อนหัวตาราง
  function extract(sh, headerRow, mapping) {
    const hr = +headerRow || 0;
    const cols = new Map();
    for (const v of Object.values(mapping || {})) { const n = colNum(v); if (n > 0) cols.set(n, String(v).trim().toUpperCase()); }
    const val = c => (c.n != null ? c.n : c.s);
    const pre = [], rows = [];
    for (const [rn, r] of sh.rows) {
      if (rn < hr) { for (const c of r.values()) { const t = cellTxt(c); if (/(^|[^0-9])20[2-3][0-9]([^0-9]|$)/.test(t)) pre.push(t); } continue; }
      if (rn <= hr) continue;
      const o = {}; let any = false;
      for (const [n, l] of cols) { const c = r.get(n); if (c) { o[l] = val(c); any = true; } }
      if (any) rows.push([rn, o]);
    }
    rows.sort((a, b) => a[0] - b[0]);
    return { hdr: hr >= 1 && sh.rows.has(hr), pre, rows };
  }
  function preview(sh, hr) {
    const maxCol = Math.min(sh.maxCol, 40), from = Math.max(1, hr > 0 ? hr - 2 : 1), out = [];
    for (let rn = from; rn < from + 18 && rn <= sh.maxRow; rn++) {
      const r = sh.rows.get(rn), cells = [];
      for (let ci = 1; ci <= maxCol; ci++) { const t = cellTxt(r && r.get(ci)); cells.push(t.length > 60 ? t.slice(0, 60) + '…' : t); }
      out.push({ row: rn, cells });
    }
    const hrow = hr > 0 ? sh.rows.get(hr) : null, columns = [];
    for (let ci = 1; ci <= maxCol; ci++) columns.push({ col: colName(ci), header: hrow && hrow.get(ci) ? cellTxt(hrow.get(ci)) : '' });
    return { columns, preview: out };
  }
  window.SFXlsx = { open, readSheet, guessHeaderRow, suggestMap, extract, preview, cellTxt, colName, colNum };
})();
