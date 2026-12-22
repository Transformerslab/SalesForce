// Sales Force on Supabase -- สร้างไฟล์ Excel (.xlsx) ในเบราว์เซอร์ (ไม่มีไลบรารีภายนอก ไม่ส่งข้อมูลไปที่ใด)
// แต่ละคอลัมน์มีชนิดจริงของ Excel: Number / Percentage / วันที่ / Text จึงรวมยอด เรียง และทำ Pivot ได้ทันที
// คอลัมน์ = { h: หัวตาราง, t: ชนิด, w: ความกว้าง } ; ค่าของชนิด pct/pct0 เป็นสัดส่วน (0.25 = 25%)
// ข้อความทุกช่องเขียนเป็น Text จึงไม่มีทางถูกตีความเป็นสูตร (กันสูตรแฝงในชื่อบริษัท/หมายเหตุ)
(function () {
  'use strict';
  // ลำดับ = เลข style ใน cellXfs (0 = ปกติ, 1 = หัวตาราง)
  const TYPES = ['', 'head', 'text', 'int', 'money', 'pct', 'pct0', 'date', 'datetime', 'plain'];
  const FMT = { text: 49, int: 3, money: 4, pct: 10, pct0: 9, date: 164, datetime: 165, plain: 1 };
  const WIDTH = { text: 16, int: 11, money: 16, pct: 12, pct0: 13, date: 12, datetime: 17, plain: 8 };
  const NUMERIC = ['int', 'money', 'pct', 'pct0', 'plain'];

  const esc = s => String(s).slice(0, 32767)
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\uFFFE\uFFFF]/g, '')
    .replace(/[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/g, '')
    .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
  const colName = n => { let s = ''; while (n > 0) { n--; s = String.fromCharCode(65 + n % 26) + s; n = Math.floor(n / 26); } return s; };
  // 'YYYY-MM-DD' หรือ 'YYYY-MM-DD HH:MM[:SS]' -> เลขวันที่ของ Excel (null = ไม่ใช่วันที่)
  function serial(v) {
    const m = /^(\d{4})-(\d\d)-(\d\d)(?:[ T](\d\d):(\d\d)(?::(\d\d))?)?/.exec(String(v)); if (!m) return null;
    const n = Date.UTC(+m[1], +m[2] - 1, +m[3], +(m[4] || 0), +(m[5] || 0), +(m[6] || 0)) / 86400000 + 25569;
    return n >= 61 ? n : null;
  }
  function cell(ref, v, type) {
    if (v == null || v === '') return '';
    const st = TYPES.indexOf(type);
    if (NUMERIC.includes(type)) {
      const n = typeof v === 'number' ? v : /^\s*-?\d+(\.\d+)?\s*$/.test(v) ? Number(v) : NaN;
      if (Number.isFinite(n)) return `<c r="${ref}" s="${st}"><v>${n}</v></c>`;
    } else if (type === 'date' || type === 'datetime') {
      const n = serial(v); if (n != null) return `<c r="${ref}" s="${st}"><v>${n}</v></c>`;
    }
    // ค่าที่ไม่ใช่ตัวเลข/วันที่ในคอลัมน์นั้น (เช่น TBA, Non-active) เก็บเป็นข้อความตามจริง
    return `<c r="${ref}" s="${TYPES.indexOf(type === 'head' ? 'head' : 'text')}" t="inlineStr"><is><t xml:space="preserve">${esc(v)}</t></is></c>`;
  }
  const HEAD = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n', MAIN = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
  const OD = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships', PK = 'http://schemas.openxmlformats.org/package/2006';

  function sheetXml(sh, first) {
    const last = colName(sh.cols.length), n = sh.rows.length + 1;
    const body = [`<row r="1">${sh.cols.map((c, i) => cell(colName(i + 1) + 1, c.h, 'head')).join('')}</row>`];
    sh.rows.forEach((r, y) => body.push(`<row r="${y + 2}">${sh.cols.map((c, i) => cell(colName(i + 1) + (y + 2), r[i], c.t)).join('')}</row>`));
    // เบอร์โทร/เลขผู้เสียภาษีเป็นข้อความโดยตั้งใจ (ไม่ให้เลข 0 นำหน้าหาย) จึงปิดเครื่องหมายเตือนสามเหลี่ยมเขียว
    const txt = sh.cols.map((c, i) => c.t === 'text' ? `${colName(i + 1)}1:${colName(i + 1)}${n}` : '').filter(Boolean).join(' ');
    return `${HEAD}<worksheet xmlns="${MAIN}"><sheetViews><sheetView${first ? ' tabSelected="1"' : ''} workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>` +
      `<cols>${sh.cols.map((c, i) => `<col min="${i + 1}" max="${i + 1}" width="${c.w || WIDTH[c.t]}" customWidth="1"/>`).join('')}</cols>` +
      `<sheetData>${body.join('')}</sheetData><autoFilter ref="A1:${last}${n}"/>` +
      (txt ? `<ignoredErrors><ignoredError sqref="${txt}" numberStoredAsText="1"/></ignoredErrors>` : '') + '</worksheet>';
  }
  function stylesXml() {
    const xf = TYPES.map(t => t === 'head' ? '<xf numFmtId="49" fontId="1" fillId="2" borderId="0" xfId="0" applyNumberFormat="1" applyFont="1" applyFill="1"/>'
      : `<xf numFmtId="${FMT[t] || 0}" fontId="0" fillId="0" borderId="0" xfId="0"${FMT[t] ? ' applyNumberFormat="1"' : ''}/>`).join('');
    return `${HEAD}<styleSheet xmlns="${MAIN}"><numFmts count="2"><numFmt numFmtId="164" formatCode="dd/mm/yyyy"/><numFmt numFmtId="165" formatCode="dd/mm/yyyy\\ hh:mm"/></numFmts>` +
      '<fonts count="2"><font><sz val="11"/><name val="Calibri"/><family val="2"/></font><font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="Calibri"/><family val="2"/></font></fonts>' +
      '<fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill><fill><patternFill patternType="solid"><fgColor rgb="FF1B3A8A"/><bgColor indexed="64"/></patternFill></fill></fills>' +
      '<borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>' +
      `<cellXfs count="${TYPES.length}">${xf}</cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>`;
  }

  // ---------- ZIP ----------
  const CRC = Array.from({ length: 256 }, (_, i) => { let c = i; for (let k = 0; k < 8; k++) c = c & 1 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1; return c >>> 0; });
  const crc32 = u8 => { let c = 0xFFFFFFFF; for (let i = 0; i < u8.length; i++) c = CRC[(c ^ u8[i]) & 255] ^ (c >>> 8); return (c ^ 0xFFFFFFFF) >>> 0; };
  async function deflate(u8) { return new Uint8Array(await new Response(new Blob([u8]).stream().pipeThrough(new CompressionStream('deflate-raw'))).arrayBuffer()); }
  async function zip(files) {
    const te = new TextEncoder(), parts = [], central = []; let off = 0;
    for (const [name, xml] of files) {
      const nm = te.encode(name), raw = te.encode(xml), data = await deflate(raw), crc = crc32(raw);
      const head = (sig, extra) => {
        const b = new DataView(new ArrayBuffer(extra ? 46 : 30)); let p = 0; const u2 = v => { b.setUint16(p, v, true); p += 2; }, u4 = v => { b.setUint32(p, v, true); p += 4; };
        u4(sig); if (extra) u2(20); u2(20); u2(0x0800); u2(8); u2(0); u2(0x21); u4(crc); u4(data.length); u4(raw.length); u2(nm.length); u2(0);
        if (extra) { u2(0); u2(0); u2(0); u4(0); u4(off); }
        return new Uint8Array(b.buffer);
      };
      central.push(head(0x02014b50, true), nm); const lh = head(0x04034b50, false);
      parts.push(lh, nm, data); off += lh.length + nm.length + data.length;
    }
    const clen = central.reduce((a, x) => a + x.length, 0), e = new DataView(new ArrayBuffer(22));
    e.setUint32(0, 0x06054b50, true); e.setUint16(8, files.length, true); e.setUint16(10, files.length, true); e.setUint32(12, clen, true); e.setUint32(16, off, true);
    return new Blob([...parts, ...central, new Uint8Array(e.buffer)], { type: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' });
  }

  // sheets = [{ name, cols: [{h, t, w}], rows: [[...]] }]
  function build(sheets) {
    const part = 'application/vnd.openxmlformats-officedocument.spreadsheetml.';
    return zip([
      ['[Content_Types].xml', `${HEAD}<Types xmlns="${PK}/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="${part}sheet.main+xml"/><Override PartName="/xl/styles.xml" ContentType="${part}styles+xml"/>${sheets.map((_, i) => `<Override PartName="/xl/worksheets/sheet${i + 1}.xml" ContentType="${part}worksheet+xml"/>`).join('')}</Types>`],
      ['_rels/.rels', `${HEAD}<Relationships xmlns="${PK}/relationships"><Relationship Id="rId1" Type="${OD}/officeDocument" Target="xl/workbook.xml"/></Relationships>`],
      ['xl/workbook.xml', `${HEAD}<workbook xmlns="${MAIN}" xmlns:r="${OD}"><sheets>${sheets.map((s, i) => `<sheet name="${esc(s.name.replace(/[\[\]:*?\/\\]/g, ' ').slice(0, 31))}" sheetId="${i + 1}" r:id="rId${i + 1}"/>`).join('')}</sheets></workbook>`],
      ['xl/_rels/workbook.xml.rels', `${HEAD}<Relationships xmlns="${PK}/relationships">${sheets.map((_, i) => `<Relationship Id="rId${i + 1}" Type="${OD}/worksheet" Target="worksheets/sheet${i + 1}.xml"/>`).join('')}<Relationship Id="rId${sheets.length + 1}" Type="${OD}/styles" Target="styles.xml"/></Relationships>`],
      ['xl/styles.xml', stylesXml()],
      ...sheets.map((s, i) => [`xl/worksheets/sheet${i + 1}.xml`, sheetXml(s, i === 0)])
    ]);
  }
  async function download(name, sheets) {
    const a = document.createElement('a'); a.href = URL.createObjectURL(await build(sheets)); a.download = name;
    document.body.appendChild(a); a.click(); a.remove(); setTimeout(() => URL.revokeObjectURL(a.href), 5000);
  }

  // CSV จากฐานข้อมูล (ทุกช่องอยู่ในเครื่องหมายคำพูด) -> แถวของข้อความ; เอา ' ที่ใส่กันสูตรออก เพราะช่อง Text ใน .xlsx ไม่ถูกตีความเป็นสูตรอยู่แล้ว
  function parseCsv(txt) {
    const rows = []; let row = [], s = '', q = false; txt = txt.replace(/^\uFEFF/, '');
    const push = () => { row.push(/^'[=+\-@\t\r]/.test(s) ? s.slice(1) : s); s = ''; };
    for (let i = 0; i < txt.length; i++) {
      const c = txt[i];
      if (q) { if (c !== '"') s += c; else if (txt[i + 1] === '"') { s += '"'; i++; } else q = false; }
      else if (c === '"') q = true;
      else if (c === ',') push();
      else if (c === '\n') { push(); rows.push(row); row = []; }
      else if (c !== '\r') s += c;
    }
    if (s !== '' || row.length) { push(); rows.push(row); }
    return rows;
  }
  window.SFXlsxOut = { build, download, parseCsv };
})();
