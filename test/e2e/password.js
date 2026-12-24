// E2E ลืมรหัสผ่าน -> Admin รีเซ็ต -> ผู้ใช้ตั้งรหัสใหม่ และเปลี่ยนรหัสเอง (ในเครื่องเท่านั้น) -- ข้อมูลสมมติจาก test/phase12_test.sql
const { chromium, devices } = require('playwright');
const BASE = process.env.SF_BASE, SHOT = process.argv[2] || '.';
const { execFileSync } = require('child_process');
const db = q => execFileSync('psql', [process.env.SF_DB_URL, '-tAc', q]).toString().trim();
const results = [], ok = (c, m) => results.push((c ? 'PASS: ' : 'FAIL: ') + m);
const errs = [];
async function open(browser, opt) {
  const ctx = await browser.newContext(opt || { viewport: { width: 1400, height: 900 } }); const page = await ctx.newPage(); page.setDefaultTimeout(8000);
  page.on('pageerror', e => errs.push(e.message));
  page.on('console', m => { if (m.type() === 'error' && !/status of 4(00|01|03|09)/.test(m.text())) errs.push(m.text()); });
  page.on('dialog', d => { page._dlg = d.message(); d.accept(); });
  await page.goto(BASE); await page.waitForSelector('#loginForm'); return page;
}
const login = async (page, u, p) => { await page.fill('#userTxt', u); await page.fill('#pw', p); await page.click('#loginBtn'); };
const nav = page => page.waitForSelector('#nav [data-go]', { state: 'attached', timeout: 10000 });
const shot = (page, n) => page.screenshot({ path: `${SHOT}/${n}.png` });
const noOverflow = page => page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1);
(async () => {
  const browser = await chromium.launch();
  try {
    db("update public.profiles set reset_requested_at = null");
    // 1) ผู้ใช้ส่งคำขอจากมือถือ
    const u = await open(browser, devices['Pixel 5']);
    await login(u, 'p12s2', 'wrong-one'); await u.waitForFunction(() => document.querySelector('#loginErr').textContent);
    await u.click('#toForgot');
    ok(await u.inputValue('#fgUser') === 'p12s2' && !(await u.isVisible('#loginForm')), 'ลืมรหัสผ่าน: เปิดฟอร์มและเติมชื่อผู้ใช้ให้');
    await shot(u, 'forgot-form');
    await u.fill('#fgUser', ''); await u.click('#fgBtn');
    ok((await u.textContent('#fgErr')).includes('กรุณากรอกชื่อผู้ใช้'), 'ลืมรหัสผ่าน: ไม่กรอกชื่อมีข้อความเตือน');
    await u.fill('#fgUser', 'ไม่มีคนนี้'); await u.click('#fgBtn'); await u.waitForSelector('#fgOk:not(.hide)');
    const msgA = (await u.textContent('#fgOk')).replace('ไม่มีคนนี้', '');
    await u.click('#fgDone'); await u.click('#toForgot'); await u.fill('#fgUser', 'P12S2'); await u.press('#fgUser', 'Enter'); await u.waitForSelector('#fgOk:not(.hide)');
    ok((await u.textContent('#fgOk')).replace('p12s2', '') === msgA, 'ลืมรหัสผ่าน: ข้อความเหมือนกันไม่ว่าจะมีบัญชีหรือไม่');
    ok(await noOverflow(u), 'มือถือ: หน้าลืมรหัสผ่านไม่ล้นจอ'); await shot(u, 'forgot-sent');
    ok(db("select reset_requested_at is not null from public.profiles where username='p12s2'") === 't', 'คำขอถูกบันทึก');
    await u.click('#fgDone'); ok(await u.inputValue('#userTxt') === 'p12s2', 'กลับหน้าเข้าสู่ระบบพร้อมชื่อผู้ใช้');
    db("update public.profiles set reset_requested_at = now() where username = 'p12vp'");
    // 2) Admin เห็นคำขอและรีเซ็ต
    const a = await open(browser); await login(a, 'p12admin', 'Passw0rd!x'); await nav(a);
    ok((await a.textContent('#adminLink')).includes('ขอรีเซ็ตรหัส 2'), 'Admin: เมนูแจ้งจำนวนคำขอ');
    await a.click('#adminLink'); await a.waitForSelector('#fgBox');
    const box = await a.textContent('#fgBox');
    ok(box.includes('p12s2') && box.includes('p12vp') && /\d\d\/\d\d\/\d{4} \d\d:\d\d/.test(box), 'Admin: กล่องคำขอแสดงผู้ใช้และเวลา DD/MM/YYYY');
    await shot(a, 'admin-requests');
    await a.click('#fgBox [data-nofg="p12vp"]'); await a.waitForFunction(() => !document.querySelector('#fgBox [data-nofg="p12vp"]'));
    ok((await a.textContent('#adminLink')).includes('ขอรีเซ็ตรหัส 1'), 'Admin: ปิดคำขอแล้วตัวเลขลดลง');
    await a.click('#fgBox [data-reset="p12s2"]'); await a.waitForSelector('#tmpbox code');
    const temp = (await a.textContent('#tmpbox code')).trim();
    ok(temp.length === 14 && !(await a.locator('#fgBox').count()) && !(await a.textContent('#adminLink')).includes('ขอรีเซ็ต'), 'Admin: ได้รหัสชั่วคราวและคำขอหายไป');
    await shot(a, 'admin-temp');
    ok(await a.locator('#adm tr [data-reset="p12s"]').count() === 1, 'Admin: ปุ่มรีเซ็ตในตารางผู้ใช้ยังอยู่');
    // 3) ผู้ใช้เข้าด้วยรหัสชั่วคราวและตั้งรหัสใหม่
    await login(u, 'p12s2', 'Passw0rd!x'); await u.waitForFunction(() => document.querySelector('#loginErr').textContent);
    ok(await u.isVisible('#loginForm'), 'รหัสเดิมใช้ไม่ได้หลังรีเซ็ต');
    await login(u, 'p12s2', temp); await u.waitForSelector('#cpOld');
    ok((await u.textContent('.modal')).includes('รหัสชั่วคราว') && !(await u.locator('#nav [data-go]').count()), 'ถูกให้ตั้งรหัสใหม่ก่อนใช้งาน');
    await shot(u, 'force-change');
    await u.click('#cpNo'); await u.waitForSelector('#loginForm:visible'); ok(true, 'หน้าบังคับตั้งรหัส: ออกจากระบบได้');
    await login(u, 'p12s2', temp); await u.waitForSelector('#cpOld');
    await u.fill('#cpOld', temp); await u.fill('#cpNew', 'NewOne#2026'); await u.fill('#cpNew2', 'different'); await u.click('#cpOk');
    ok((await u.textContent('#cpErr')).includes('ไม่ตรงกัน'), 'ยืนยันรหัสไม่ตรง: เตือน');
    await u.fill('#cpNew2', 'NewOne#2026'); await u.click('#cpOk'); await nav(u);
    ok(!(await u.locator('#cpOld').count()), 'ตั้งรหัสใหม่แล้วเข้าใช้งานได้');
    // 4) เปลี่ยนรหัสผ่านเองเมื่อเข้าระบบแล้ว
    ok(await u.isVisible('#pwBtn') && await noOverflow(u), 'มือถือ: เห็นปุ่มเปลี่ยนรหัสผ่าน ไม่ล้นจอ'); await shot(u, 'mobile-shell');
    await u.click('#pwBtn'); await u.fill('#cpOld', 'NewOne#2026'); await u.fill('#cpNew', 'Second#2026'); await u.fill('#cpNew2', 'Second#2026'); await u.click('#cpOk');
    await u.waitForFunction(() => !document.querySelector('#cpOld'));
    ok(u._dlg === 'เปลี่ยนรหัสผ่านแล้ว', 'เปลี่ยนรหัสผ่านเองได้');
    const v = await open(browser); await login(v, 'p12s2', 'Second#2026'); await nav(v); ok(true, 'เข้าเครื่องอื่นด้วยรหัสใหม่ได้'); await shot(v, 'desktop-shell');
    ok(!errs.length, 'ไม่มี JavaScript error ' + errs.join(' | '));
  } catch (e) { results.push('FAIL: CRASH ' + e.message); for (const c of browser.contexts()) for (const p of c.pages()) results.push('INFO: ' + (await p.innerText('body')).slice(0, 300)); }
  await browser.close();
  console.log(results.join('\n'));
  console.log(`---- ${results.filter(r => r.startsWith('PASS')).length} pass / ${results.filter(r => r.startsWith('FAIL')).length} fail`);
})();
