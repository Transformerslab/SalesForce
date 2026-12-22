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
  page.on('console', m => { if (m.type() === 'error' && !/status of 4(00|03|09)/.test(m.text())) errs.push('console ' + m.text()); });
  page.on('response', r => { if (r.url().includes('/rest/v1/') && r.status() >= 400) bad.push(r.status() + ' ' + r.url().split('/rest/v1/')[1]); });
  page.on('dialog', d => d.accept());
  await page.goto(BASE);
  await page.fill('#userTxt', user).catch(async () => { await page.selectOption('#userSel', '__other'); await page.fill('#userTxt', user); });
  await page.fill('#pw', 'Passw0rd!x');
  await page.click('#loginBtn');
  const go = opts.go || 'budget';
  await page.waitForSelector(`#nav [data-go="${go}"]`, { state: 'attached', timeout: 10000 });
  await page.evaluate(g => document.querySelector(`#nav [data-go="${g}"]`).click(), go);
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
const down = async (page, btn) => { const w = page.waitForEvent('download', { timeout: 2500 }).then(d => d.suggestedFilename()).catch(() => null); await page.click(btn); return await w; };
const { execFileSync } = require('child_process');
const db = q => execFileSync('psql', [process.env.SF_DB_URL, '-tAc', q]).toString().trim();
const openExports = async page => { await page.evaluate(() => document.querySelector('#adminLink').click()); await page.waitForSelector('[data-t="exports"]', { timeout: 10000 }); await page.click('[data-t="exports"]'); await page.waitForSelector('#xCnt'); };
const box = (page, id) => page.locator('#adm tr', { has: page.locator(`.hint:text-is("${id}")`) }).locator('[data-x]');
(async () => {
  const browser = await chromium.launch();
  await session(browser, 'xm', async page => {
    await page.click('#ptabs [data-pt="list"]'); await wait(800);
    ok(!(await page.locator('#exp').count()), 'M ที่ไม่ได้สิทธิ์: ไม่มีปุ่ม Export ใน Prospect');
    await page.click('#nav [data-go="budget"]'); await page.waitForSelector('#btabs button'); await wait(900);
    for (const [k, b] of [['perf', '#pExp'], ['target', '#tExp'], ['entry', '#eExp']]) { await tab(page, k); ok(!(await page.locator(b).count()), 'M ที่ไม่ได้สิทธิ์: ไม่มีปุ่ม Export ในแท็บ ' + k); }
    ok(await page.locator('#eSave').count() === 1, 'M: ปุ่มบันทึกยอดจริงยังใช้ได้');
    await page.evaluate(() => document.querySelector('#adminLink').click()); await wait(1200);
    ok(await page.locator('[data-t="users"]').count() === 1 && !(await page.locator('[data-t="exports"]').count()), 'M ที่มีเมนูจัดการสิทธิ์: ไม่เห็นแท็บสิทธิ์ Export');
  }, { go: 'prospect' });
  await session(browser, 'xadmin', async page => {
    await openExports(page);
    ok(await box(page, 'xadmin').isDisabled() && await box(page, 'xadmin').isChecked(), 'Admin: ติ๊กไว้เสมอและแก้ไม่ได้');
    ok(!(await box(page, 'xm').isChecked()), 'xm: เริ่มต้นไม่ติ๊ก');
    const n = +(await page.textContent('#xCnt'));
    await box(page, 'xm').check(); await wait(800);
    ok(+(await page.textContent('#xCnt')) === n + 1 && db("select can_export from profiles where username='xm'") === 't', 'Admin: ติ๊กแล้วบันทึกทันที');
    await box(page, 'xs').check(); await wait(800);
    await page.screenshot({ path: SHOT + '/exports.png', fullPage: false });
    await openExports(page); ok(await box(page, 'xm').isChecked(), 'เปิดแท็บใหม่แล้วยังติ๊กอยู่');
  }, { go: 'prospect' });
  await session(browser, 'xm', async page => {
    await page.click('#ptabs [data-pt="list"]'); await wait(800);
    ok(/^prospects-/.test(await down(page, '#exp')), 'M ที่ได้สิทธิ์: Export Prospect ได้ไฟล์');
    await page.click('#nav [data-go="budget"]'); await page.waitForSelector('#btabs button'); await wait(900);
    await tab(page, 'perf'); ok(/^performance-/.test(await down(page, '#pExp')), 'M ที่ได้สิทธิ์: Export ผลงานได้');
    await tab(page, 'target'); ok(/^target-/.test(await down(page, '#tExp')), 'M ที่ได้สิทธิ์: Export เป้าได้');
    await tab(page, 'entry'); await page.waitForSelector('#eExp'); ok(/^actual-/.test(await down(page, '#eExp')), 'M ที่ได้สิทธิ์: Export ยอดจริงได้');
    // ถูกถอนสิทธิ์ขณะเปิดหน้าค้างไว้
    db("update profiles set can_export=false where username='xm'");
    ok(await down(page, '#eExp') === null, 'ถอนสิทธิ์ขณะเปิดหน้าค้าง: ไม่ได้ไฟล์ยอดจริง');
    ok((await page.textContent('body')).includes('ไม่มีสิทธิ์ Export ข้อมูล'), 'ถอนสิทธิ์ขณะเปิดหน้าค้าง: แจ้งเหตุผล');
    await tab(page, 'target'); ok(await down(page, '#tExp') === null, 'ถอนสิทธิ์ขณะเปิดหน้าค้าง: ไม่ได้ไฟล์เป้า');
    await tab(page, 'perf'); ok(await down(page, '#pExp') === null, 'ถอนสิทธิ์ขณะเปิดหน้าค้าง: ไม่ได้ไฟล์ผลงาน');
  }, { go: 'prospect' });
  await session(browser, 'xs', async page => {
    await page.click('#ptabs [data-pt="list"]'); await wait(800);
    ok(/^prospects-/.test(await down(page, '#exp')), 'Sale Rep. ที่ได้สิทธิ์: Export ดีลของตัวเองได้');
  }, { go: 'prospect' });
  await session(browser, 'xadmin', async page => {
    await openExports(page);
    ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1), 'มือถือ: หน้าไม่ล้นจอ');
    await page.screenshot({ path: SHOT + '/exports-mobile.png' });
  }, { go: 'prospect', device: devices['iPhone 13'] });
  await browser.close();
  console.log(results.join('\n'));
})().catch(e => { console.log(results.join('\n')); console.log('CRASH ' + e.message); process.exit(1); });
