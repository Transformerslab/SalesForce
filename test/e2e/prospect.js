// E2E ทดสอบหน้า Prospect กับ fake-supabase (ในเครื่องเท่านั้น)
const { chromium } = require('playwright');
const fs = require('fs');
const BASE = process.env.SF_BASE; // ตั้งโดย run-e2e.sh
const SHOT = process.argv[2] || '.';
const results = [];
const ok = (c, m) => { results.push((c ? 'PASS: ' : 'FAIL: ') + m); };

async function session(browser, user, fn, opts = {}) {
  const ctx = await browser.newContext({ acceptDownloads: true, viewport: opts.viewport || { width: 1400, height: 900 }, ...(opts.device || {}) });
  const page = await ctx.newPage();
  const errs = [], bad = [];
  page.on('pageerror', e => errs.push('pageerror ' + e.message));
  page.on('console', m => { if (m.type() === 'error') errs.push('console ' + m.text()); });
  page.on('response', r => { if (r.url().includes('/rest/v1/') && r.status() >= 400) bad.push(r.status() + ' ' + r.url().split('/rest/v1/')[1]); });
  page.on('dialog', d => d.accept());
  await page.goto(BASE);
  await page.fill('#userTxt', user).catch(async () => { await page.selectOption('#userSel', '__other'); await page.fill('#userTxt', user); });
  await page.fill('#pw', 'Passw0rd!x');
  await page.click('#loginBtn');
  await page.waitForSelector('#nav [data-go="prospect"]', { timeout: 10000 });
  await page.click('#nav [data-go="prospect"]');
  await page.waitForSelector('#ptabs', { timeout: 10000 });
  await page.waitForTimeout(800);
  await fn(page);
  ok(errs.length === 0, `${user}: ไม่มี JavaScript error ${errs.join(' | ')}`);
  results.push(`INFO: ${user}: RPC ที่ได้ 4xx/5xx = ${JSON.stringify(bad)}`);
  await ctx.close();
}
const tab = async (page, k) => { await page.click(`#ptabs [data-pt="${k}"]`); await page.waitForTimeout(800); };

(async () => {
  const browser = await chromium.launch();
  // ---- Manager ทีม T2A ----
  await session(browser, 'p2ma', async page => {
    ok(await page.locator('#pview .sumcards').count() > 0, 'Manager: แท็บภาพรวมแสดง KPI');
    ok((await page.textContent('#pview')).includes('แยกตามเซลส์'), 'Manager: ภาพรวมแยกตามเซลส์');
    await page.screenshot({ path: SHOT + '/mgr-dash.png', fullPage: true });
    await tab(page, 'today');
    ok((await page.textContent('#pview')).includes('เลยกำหนด'), 'Manager: งานวันนี้แสดงกลุ่มเลยกำหนด');
    await page.screenshot({ path: SHOT + '/mgr-today.png', fullPage: true });
    await tab(page, 'list');
    const rows = await page.locator('#tbl tr').count();
    ok(rows > 2, 'Manager: ตารางรายการมีข้อมูล (' + (rows - 1) + ' แถว)');
    ok((await page.textContent('#scope')).startsWith('พบ'), 'Manager: แสดงจำนวนรายการ');
    // Export CSV
    const [dl] = await Promise.all([page.waitForEvent('download', { timeout: 10000 }), page.click('#exp')]);
    const p = await dl.path(); const buf = fs.readFileSync(p);
    ok(buf[0] === 0x50 && buf[1] === 0x4B && /^prospects-\d\d-\d\d-\d{4}\.xlsx$/.test(dl.suggestedFilename()), 'Manager: Export Excel ดาวน์โหลดได้ (.xlsx)');
    // เพิ่ม Prospect ที่ซ้ำกับทีมอื่น -> popup บล็อก
    await page.click('#add');
    await page.waitForSelector('#fm');
    await page.fill('#fm [name=company]', 'บริษัท ใหม่จริง จำกัด');
    await page.click('#save');
    await page.waitForSelector('#dupBg', { timeout: 5000 });
    ok((await page.textContent('#dupBg')).includes('บันทึกไม่ได้') && (await page.textContent('#dupBg')).includes('T2B'), 'Manager: บริษัทซ้ำกับทีมอื่น -> popup บล็อก แสดงทีมที่ดูแล');
    await page.screenshot({ path: SHOT + '/dup-block.png' });
    await page.click('#dupNo');
    await page.fill('#fm [name=company]', 'บริษัท ทดสอบหน้าเว็บ จำกัด');
    await page.fill('#fm [name=companyEn]', 'Web Test Co., Ltd.');
    await page.fill('#fm [name=estPremium]', '123456');
    await page.click('#save');
    await page.waitForFunction(() => !document.querySelector('#fm'), null, { timeout: 5000 });
    await page.waitForTimeout(800);
    ok((await page.textContent('#tbl')).includes('บริษัท ทดสอบหน้าเว็บ จำกัด'), 'Manager: เพิ่ม Prospect ใหม่ได้ และแสดงในตาราง');
    // แก้ไข: เปลี่ยนสถานะผ่าน dropdown ในตาราง
    const id = await page.evaluate(() => Object.values(window._items).find(p => p.company === 'บริษัท ทดสอบหน้าเว็บ จำกัด').id);
    await page.selectOption(`#tbl select[data-prob="${id}"]`, '0.75');
    await page.waitForTimeout(1000);
    ok(await page.evaluate(i => window._items[i].probability === 0.75, id), 'Manager: เปลี่ยน % Probability จากตารางได้');
    // แก้ไขผ่านฟอร์ม + ประวัติ
    await page.click(`#tbl [data-edit="${id}"]`);
    await page.waitForSelector('#fm');
    ok((await page.textContent('.hist')).includes('สถานะ 25% → 75%'), 'Manager: ฟอร์มแก้ไขแสดงประวัติการเปลี่ยนแปลง');
    await page.fill('#fm [name=remark]', 'แก้จากหน้าเว็บ');
    await page.click('#save');
    await page.waitForFunction(() => !document.querySelector('#fm'), null, { timeout: 5000 });
    await page.waitForTimeout(800);
    ok(await page.evaluate(i => window._items[i].remark === 'แก้จากหน้าเว็บ', id), 'Manager: บันทึกฟอร์มแก้ไขได้');
    await page.screenshot({ path: SHOT + '/mgr-list.png', fullPage: false });
    // ลบ
    await page.click(`#tbl [data-del="${id}"]`);
    await page.waitForTimeout(1000);
    ok(!(await page.textContent('#tbl')).includes('บริษัท ทดสอบหน้าเว็บ จำกัด'), 'Manager: ลบรายการได้');
    // ตัวกรอง
    await page.selectOption('[data-f="sales"]', 'P2 Sale A2');
    await page.waitForTimeout(800);
    ok((await page.textContent('#scope')) === 'พบ 1 รายการตามตัวกรอง', 'Manager: ตัวกรอง Sales ทำงาน');
  });
  // ---- Member ----
  await session(browser, 'p2a1', async page => {
    ok(await page.locator('#ptabs [data-pt="today"].on').count() === 1, 'Member: เปิดมาที่แท็บงานวันนี้');
    await tab(page, 'list');
    ok(await page.locator('#exp').count() === 0 && await page.locator('#tbl [data-del]').count() === 0, 'Member: ไม่มีปุ่ม Export และปุ่มลบ');
    ok(await page.evaluate(() => Object.values(window._items).every(p => p.sales === 'P2 Sale A1')), 'Member: เห็นเฉพาะดีลของตัวเอง');
    // snooze +3 วัน ในงานวันนี้
    await tab(page, 'today');
    const before = await page.evaluate(() => document.querySelectorAll('.tk').length);
    await page.click('.snz[data-snz="3"]');
    await page.waitForTimeout(1000);
    ok(!(await page.textContent('#tkErr')), 'Member: เลื่อนวันติดตาม +3 วัน ได้ (' + before + ' การ์ด)');
    await page.screenshot({ path: SHOT + '/member-today.png', fullPage: true });
  });
  // ---- CEO ----
  await session(browser, 'p2ceo', async page => {
    ok(await page.locator('#dTeam').count() === 1 && (await page.textContent('#pview')).includes('แยกตามทีม'), 'CEO: ภาพรวมมีตัวเลือกทีม และแยกตามทีม');
    await page.selectOption('#dTeam', 'T2A');
    await page.waitForTimeout(800);
    ok((await page.textContent('#pview')).includes('แยกตามเซลส์'), 'CEO: เลือกทีมแล้วแยกตามเซลส์');
  });
  // ---- มือถือ ----
  await session(browser, 'p2ma', async page => {
    await tab(page, 'list');
    ok(await page.locator('#pcards .pc').count() > 0, 'มือถือ: แสดงรายการเป็นการ์ด');
    await page.screenshot({ path: SHOT + '/mobile-list.png', fullPage: false });
  }, { device: require('playwright').devices['iPhone 13'] });
  await browser.close();
  console.log(results.join('\n'));
})().catch(e => { console.log(results.join('\n')); console.error('E2E crashed:', e.message); process.exit(1); });
