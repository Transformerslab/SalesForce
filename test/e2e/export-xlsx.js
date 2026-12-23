// E2E ทดสอบหน้า Budget กับ fake-supabase (ในเครื่องเท่านั้น) -- ข้อมูลสมมติจาก test/phase3_test.sql
const { chromium, devices } = require('playwright');
const BASE = process.env.SF_BASE; // ตั้งโดย run-e2e.sh
const SHOT = process.argv[2] || '.';
const results = [];
const ok = (c, m) => { results.push((c ? 'PASS: ' : 'FAIL: ') + m); };
const wait = ms => new Promise(r => setTimeout(r, ms));

async function session(browser, user, fn, opts = {}) {
  const ctx = await browser.newContext({ acceptDownloads: true, ...(opts.device || { viewport: { width: 1400, height: 900 } }) });
  const page = await ctx.newPage();
  const errs = [], bad = [];
  page.on('pageerror', e => errs.push('pageerror ' + e.message));
  page.on('console', m => { if (m.type() === 'error' && !/status of 4(00|09)/.test(m.text())) errs.push('console ' + m.text()); });
  page.on('response', r => { if (r.url().includes('/rest/v1/') && r.status() >= 400) bad.push(r.status() + ' ' + r.url().split('/rest/v1/')[1]); });
  page.on('dialog', d => d.accept());
  await page.goto(BASE);
  await page.fill('#userTxt', user).catch(async () => { await page.selectOption('#userSel', '__other'); await page.fill('#userTxt', user); });
  await page.fill('#pw', 'Passw0rd!x');
  await page.click('#loginBtn');
  const go = opts.go || 'budget';
  await page.waitForSelector(`#nav [data-go="${go}"]`, { timeout: 10000 });
  await page.click(`#nav [data-go="${go}"]`);
  await page.waitForSelector(go === 'budget' ? '#btabs button' : '#ptabs', { timeout: 10000 });
  await wait(800);
  await fn(page, bad);
  ok(errs.length === 0, `${user}: ไม่มี JavaScript error ${errs.join(' | ')}`);
  results.push(`INFO: ${user}: RPC ที่ได้ 4xx/5xx = ${JSON.stringify(bad)}`);
  await ctx.close();
}
const tab = async (page, k) => { await page.click(`#btabs [data-bt="${k}"]`); await wait(900); };
const sel = async (page, id, v) => { await page.selectOption('#' + id, String(v)); await wait(900); };
const msg = page => page.textContent('#bmsg');


const dl = async (page, btn, name) => { const [d] = await Promise.all([page.waitForEvent('download', { timeout: 15000 }), page.click(btn)]); await d.saveAs(SHOT + '/' + name + '.xlsx'); return d.suggestedFilename(); };
(async () => {
  const browser = await chromium.launch();
  await session(browser, 'p2ma', async page => {
    await page.click('#ptabs [data-pt="list"]'); await wait(800);
    ok((await page.textContent('#exp')) === 'Export Excel', 'Prospect: ปุ่มเป็น Export Excel');
    await page.click('#add'); await page.waitForSelector('#fm');
    await page.$$eval('#fm details', x => x.forEach(d => { d.open = true; }));
    const f = { company: 'บริษัท ทดสอบส่งออก <&"> จำกัด', tel: '02-123-4567', mobile: '0812345678', taxId: '0105551234567', estPremium: '1234567.89', commPct: '12.5', members: '1500', effDate: '2027-03-09', remark: '=1+1\nบรรทัดสอง, "คำพูด"', nextAction: '+66 โทรกลับ' };
    for (const [k, v] of Object.entries(f)) await page.fill(`#fm [name=${k}]`, v);
    await page.selectOption('#probSel', '0.75');
    await page.click('#save'); await wait(1500);
    ok(!(await page.locator('#fm').count()), 'Prospect: บันทึกดีลทดสอบได้');
    ok(/^prospects-\d\d-\d\d-\d{4}\.xlsx$/.test(await dl(page, '#exp', 'prospects')), 'Prospect: ได้ไฟล์ .xlsx');
    // ตัวนำเข้าของระบบเองอ่านไฟล์นี้กลับได้
    const back = await page.evaluate(async b64 => { const u = Uint8Array.from(atob(b64), c => c.charCodeAt(0)); const w = await SFXlsx.open(u.buffer), sh = await SFXlsx.readSheet(w, w.sheets[0].path), hr = SFXlsx.guessHeaderRow(sh, 'prospect'); return { hr, map: SFXlsx.suggestMap(sh, hr, 'prospect'), rows: sh.rows.size }; }, require('fs').readFileSync(SHOT + '/prospects.xlsx').toString('base64'));
    ok(back.hr === 1 && back.rows > 2 && back.map.estPremium === 'R' && back.map.commPct === 'S', 'Prospect: เมนูนำเข้าอ่านไฟล์นี้กลับได้ ' + JSON.stringify(back.map));
    await page.fill('[data-f="q"]', 'ไม่มีแน่นอน'); await wait(1500);
    await dl(page, '#exp', 'empty');
  }, { go: 'prospect' });
  await session(browser, 'p3ma', async page => {
    await sel(page, 'fYear', 2030); await sel(page, 'fPeriod', 'month'); await sel(page, 'fMonth', 1);
    await tab(page, 'perf');
    ok(/^performance-.*\.xlsx$/.test(await dl(page, '#pExp', 'performance')), 'ผลงาน: ได้ไฟล์ .xlsx');
    await tab(page, 'target'); ok((await dl(page, '#tExp', 'target-team')) === 'target-team-2030.xlsx', 'เป้าทีม: ได้ไฟล์ .xlsx');
    await page.click('#tM [data-m="ind"]'); await wait(1200); await dl(page, '#tExp', 'target-ind');
    await tab(page, 'entry'); await page.waitForSelector('#eBody tr[data-row]');
    ok(/^actual-T3A-2030-\d\d\.xlsx$/.test(await dl(page, '#eExp', 'actual')), 'ยอดจริง: ได้ไฟล์ .xlsx');
  });
  await browser.close();
  console.log(results.join('\n'));
})().catch(e => { console.log(results.join('\n')); console.log('FAIL: crash ' + e.stack); process.exit(1); });
