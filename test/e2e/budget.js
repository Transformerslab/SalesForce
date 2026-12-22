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
  await page.waitForSelector('#nav [data-go="budget"]', { timeout: 10000 });
  await page.click('#nav [data-go="budget"]');
  await page.waitForSelector('#btabs button', { timeout: 10000 });
  await wait(800);
  await fn(page, bad);
  ok(errs.length === 0, `${user}: ไม่มี JavaScript error ${errs.join(' | ')}`);
  results.push(`INFO: ${user}: RPC ที่ได้ 4xx/5xx = ${JSON.stringify(bad)}`);
  await ctx.close();
}
const tab = async (page, k) => { await page.click(`#btabs [data-bt="${k}"]`); await wait(900); };
const sel = async (page, id, v) => { await page.selectOption('#' + id, String(v)); await wait(900); };
const msg = page => page.textContent('#bmsg');

(async () => {
  const browser = await chromium.launch();
  // ---- Manager ทีม T3A ----
  await session(browser, 'p3ma', async (page, bad) => {
    const tabs = await page.$$eval('#btabs button', b => b.map(x => x.dataset.bt));
    ok(tabs.join(',') === 'dash,perf,rank,entry,target', 'Manager: เห็นแท็บครบ 5 แท็บ (' + tabs + ')');
    ok((await page.textContent('#scopeBadge')).includes('ทีม T3A'), 'Manager: ป้ายขอบเขต = ทีม T3A');
    await sel(page, 'fYear', 2030); await sel(page, 'fMonth', 2);
    const t = await page.textContent('#bres');
    ok(t.includes('540') && t.includes('620') && t.includes('87.10%'), 'Manager: ภาพรวม YTD ก.พ. 2030 = 540 / 620 (87.10%)');
    await page.screenshot({ path: SHOT + '/b-mgr-dash.png', fullPage: true });
    await tab(page, 'perf');
    ok(await page.locator('#ptb tr').count() === 3 && (await page.textContent('#ptb')).includes('P3 Sale A1'), 'Manager: ผลงานรายบุคคล 3 คน');
    await page.screenshot({ path: SHOT + '/b-mgr-perf.png', fullPage: true });
    await tab(page, 'rank');
    ok((await page.textContent('.tgt-podium')).includes('P3 Sale A1'), 'Manager: อันดับ (podium) มี P3 Sale A1');
    await page.screenshot({ path: SHOT + '/b-mgr-rank.png', fullPage: true });

    // ตั้งเป้า: แก้แถวเดิม (ทดสอบการแก้ l.Id -> l.id)
    await tab(page, 'target');
    await page.waitForSelector('#tBody tr[data-row]');
    ok(await page.locator('#tBody tr[data-row]').count() === 4, 'Manager: ตั้งเป้าปี 2030 แสดง 2 แถว × (Premium + Commission)');
    const cell = page.locator('#tBody tr[data-row] .tgt-in.ed[data-k="prem"][data-m="0"]').first();
    await cell.fill('125'); await cell.press('Tab');
    await page.click('#tSave'); await wait(1200);
    ok((await msg(page)).includes('บันทึกแล้ว (1'), 'Manager: แก้เป้าแถวเดิมแล้วบันทึกได้ (' + (await msg(page)) + ')');
    await page.click('#tSave'); await wait(1200);
    ok((await msg(page)).includes('บันทึกแล้ว (0'), 'Manager: บันทึกซ้ำไม่มีการเปลี่ยนแปลง');
    // เพิ่มแถว + ลบแถว
    await page.selectOption('#aProd', 'IL'); await page.selectOption('#aBiz', 'NB'); await page.click('#aBtn'); await wait(300);
    const nr = page.locator('#tBody tr[data-row]').filter({ hasText: 'T3A (IL)' }).first();
    await nr.locator('.tgt-in.ed[data-m="0"]').fill('10');
    await page.click('#tSave'); await wait(1200);
    ok((await msg(page)).includes('บันทึกแล้ว (1'), 'Manager: เพิ่มแถวเป้าใหม่');
    await page.locator('#tBody tr[data-row]').filter({ hasText: 'T3A (IL)' }).first().locator('[data-del]').click(); await wait(300);
    await page.click('#tSave'); await wait(1200);
    ok((await msg(page)).includes('ลบ 1'), 'Manager: ลบแถวเป้า (' + (await msg(page)) + ')');
    await page.screenshot({ path: SHOT + '/b-mgr-target.png', fullPage: true });
    await page.click('#tCopy'); await wait(1200);
    ok((await msg(page)).includes('ไม่มีเป้าปี 2029'), 'Manager: คัดลอกเป้าเมื่อปีก่อนไม่มีเป้า แจ้งเตือน');
    // เป้ารายบุคคล
    await page.click('#tM [data-m="ind"]'); await wait(1200);
    ok(await page.locator('#tBody tr[data-row]').count() === 6, 'Manager: เป้ารายบุคคล 3 คน × 2 ตาราง');
    ok((await page.textContent('#tBody')).includes('ยังไม่ได้จัดสรร'), 'Manager: แสดงส่วนต่างจากเป้าทีม');
    const ic = page.locator('#tBody tr[data-row]').filter({ hasText: 'P3 Sale A2' }).first().locator('.tgt-in.ed[data-m="0"]');
    await ic.fill('40');
    await page.click('#tSave'); await wait(1200);
    ok((await msg(page)).includes('บันทึกแล้ว (1'), 'Manager: บันทึกเป้ารายบุคคล');
    await page.screenshot({ path: SHOT + '/b-mgr-ind.png', fullPage: true });

    // กรอกยอดจริง
    await tab(page, 'entry');
    await page.waitForSelector('#eBody tr[data-row]');
    ok(await page.locator('#eBody tr[data-row]').count() === 3, 'Manager: กรอกยอดจริง ก.พ. 2030 แสดง 3 คน');
    const row = page.locator('#eBody tr[data-row]').filter({ hasText: 'P3 No Budget' });
    await row.locator('.tgt-in[data-m="0"]').fill('-5');
    await page.click('#eSave'); await wait(800);
    ok((await msg(page)).includes('ยอดติดลบที่ยังไม่ได้ใส่เหตุผล'), 'Manager: ยอดติดลบไม่มีเหตุผล ถูกกันที่หน้าเว็บ');
    await row.locator('.tgt-in[data-m="0"]').fill('50'); await row.locator('.tgt-in[data-m="3"]').fill('5');
    await page.click('#eSave'); await wait(1500);
    ok((await msg(page)).includes('บันทึกแล้ว (1'), 'Manager: บันทึกยอดจริง (' + (await msg(page)) + ')');
    ok((await page.textContent('#eBody tfoot')).includes('350'), 'Manager: รวมทีมอัตโนมัติ (320 - 20 + 50 = 350)');
    await page.screenshot({ path: SHOT + '/b-mgr-entry.png', fullPage: true });
  });

  // ---- สมาชิก ----
  await session(browser, 'p3a1', async page => {
    const tabs = await page.$$eval('#btabs button', b => b.map(x => x.dataset.bt));
    ok(tabs.join(',') === 'dash,perf', 'Member: เห็นเฉพาะ ภาพรวม/ผลงาน (' + tabs + ')');
    await sel(page, 'fYear', 2030); await sel(page, 'fPeriod', 'month'); await sel(page, 'fMonth', 1);
    const t = await page.textContent('#bres');
    ok(t.includes('210') && t.includes('250') && t.includes('84.00%'), 'Member: เทียบเป้ารายบุคคล 210 / 250 (84.00%)');
    ok(!(await page.locator('#fTeam').count()), 'Member: ไม่มีตัวเลือกทีม');
    await page.screenshot({ path: SHOT + '/b-mem-dash.png', fullPage: true });
    await tab(page, 'perf');
    ok(await page.locator('#ptb tr').count() === 1 && !(await page.locator('#pExp').count()), 'Member: ผลงานเห็นเฉพาะตัวเอง ไม่มีปุ่ม Export');
  });

  // ---- CEO ----
  await session(browser, 'p3ceo', async page => {
    await sel(page, 'fYear', 2030); await sel(page, 'fPeriod', 'month'); await sel(page, 'fMonth', 1);
    const t = await page.textContent('#bres');
    ok(t.includes('Premium — NB') && t.includes('T3B'), 'CEO: ภาพรวมมีตารางผู้บริหาร (Division/NB-RW) และทุกทีม');
    await page.screenshot({ path: SHOT + '/b-ceo-dash.png', fullPage: true });
    await sel(page, 'fTeam', 'T3B');
    ok((await page.textContent('#bres')).includes('33.33%'), 'CEO: เลือกทีม T3B = 33.33%');
    await tab(page, 'entry');
    await page.selectOption('#eT', 'T3B'); await wait(1200);
    ok((await page.textContent('#eBody')).includes('P3 Sale B1') && !(await page.locator('#eClr').count()), 'CEO: กรอกยอดเลือกทีม T3B ได้ ไม่มีปุ่มล้างตัวอย่างเมื่อไม่มีข้อมูลตัวอย่าง');
    await tab(page, 'target');
    ok((await page.textContent('#tBody')).includes('T3B (IL)'), 'CEO: ตั้งเป้าเห็นทุกทีม');
  });

  // ---- มือถือ ----
  await session(browser, 'p3ma', async page => {
    await sel(page, 'fYear', 2030);
    ok((await page.textContent('#bres')).length > 50, 'Mobile: ภาพรวมแสดงผล');
    await page.screenshot({ path: SHOT + '/b-mobile.png', fullPage: true });
  }, { device: devices['iPhone 13'] });

  await browser.close();
  console.log(results.join('\n'));
})().catch(e => { console.log(results.join('\n')); console.error('CRASH', e); process.exit(1); });
