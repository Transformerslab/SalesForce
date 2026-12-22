// E2E ระยะที่ 8: ตำแหน่งใหม่ / Type / สิทธิ์ดูรายทีม / ปฏิทิน Remark / ลบผู้ใช้ (ในเครื่องเท่านั้น ข้อมูลสมมติ)
const { chromium, devices } = require('playwright');
const BASE = process.env.SF_BASE; // ตั้งโดย run-e2e.sh
const SHOT = process.argv[2] || '.';
const results = [];
const ok = (c, m) => results.push((c ? 'PASS: ' : 'FAIL: ') + m);
const wait = ms => new Promise(r => setTimeout(r, ms));
const allErrs = [], allBad = [];

async function login(browser, user, device) {
  const ctx = await browser.newContext(device || { viewport: { width: 1400, height: 1000 } });
  const page = await ctx.newPage();
  page.on('pageerror', e => allErrs.push(user + ' pageerror ' + e.message));
  page.on('console', m => { if (m.type() === 'error' && !/status of 4(00|03|04|09)/.test(m.text())) allErrs.push(user + ' console ' + m.text()); });
  page.on('response', r => { if (r.status() >= 500) allBad.push(user + ' ' + r.status() + ' ' + r.url().replace(BASE, '')); });
  page.on('dialog', d => { const a = page._ans; page._ans = undefined; page._dlg = d.message(); d.type() === 'prompt' ? (a === null ? d.dismiss() : d.accept(a ?? d.defaultValue())) : d.accept(); });
  await page.goto(BASE);
  await page.fill('#userTxt', user).catch(async () => { await page.selectOption('#userSel', '__other'); await page.fill('#userTxt', user); });
  await page.fill('#pw', 'Passw0rd!x');
  await page.click('#loginBtn');
  await page.waitForSelector('#nav [data-go]', { timeout: 15000 });
  await wait(800);
  return { ctx, page };
}
const go = async (page, n) => { await page.evaluate(n => n === 'admin' ? document.querySelector('#adminLink').click() : document.querySelector(`#nav [data-go="${n}"]`).click(), n); await wait(1500); };
const atab = async (page, t) => { await page.click(`#page .tabs [data-t="${t}"]`); await wait(1500); };
const ptab = async (page, t) => { await page.click(`#ptabs [data-pt="${t}"]`); await wait(1500); };
const btab = async (page, t) => { await page.click(`#btabs [data-bt="${t}"]`); await wait(1500); };

(async () => {
  const browser = await chromium.launch();
  // สมัครใหม่ 1 คน
  {
    const ctx = await browser.newContext(); const page = await ctx.newPage(); await page.goto(BASE);
    const st = await page.evaluate(async () => (await fetch('/api/register', { method: 'POST', headers: { 'X-Requested-With': 'salesforce', 'Content-Type': 'application/json' }, body: JSON.stringify({ username: 'e8vp', name: 'E8 VP', password: 'Passw0rd!x' }) })).status);
    ok(st === 200, 'สมัครบัญชีใหม่'); await ctx.close();
  }
  {
    const { ctx, page } = await login(browser, 'p8admin');
    await go(page, 'admin');
    const P = '#adm tr[data-u="e8vp"]', msg = () => page.textContent(P + ' [data-msg]');
    ok((await page.$$eval('#adm th', t => t.map(x => x.textContent))).includes('Type'), 'มีคอลัมน์ Type');
    await page.click(P + ' [data-ok]'); await wait(300);
    ok((await msg()).includes('กรุณาเลือกทีม'), 'อนุมัติโดยไม่เลือกทีม: แจ้งเตือน');
    await page.selectOption(P + ' [name=team]', 'T8A'); await page.click(P + ' [data-ok]'); await wait(300);
    ok((await msg()).includes('กรุณาเลือก Type'), 'อนุมัติโดยไม่เลือก Type: แจ้งเตือน');
    ok(!(await page.isVisible(P + ' [data-view]')), 'Sale Rep.: ไม่แสดงช่องทีมที่ดูได้');
    await page.selectOption(P + ' [name=role]', 'VP'); await wait(200);
    ok(await page.isVisible(P + ' [data-view]') && !(await page.isVisible(P + ' [name=team]')) && !(await page.isVisible(P + ' [name=type]')), 'VP: แสดงช่องติ๊กทีมที่ดูได้ แทนช่องทีมและ Type');
    await page.click(P + ' [data-ok]'); await wait(300);
    ok((await msg()).includes('ติ๊กทีมที่ดูได้อย่างน้อย 1 ทีม'), 'VP ไม่ติ๊กทีม: แจ้งเตือน');
    await page.check(P + ' [name=vt][value=T8A]'); await page.screenshot({ path: SHOT + '/users-vp.png' });
    await page.click(P + ' [data-ok]'); await wait(2000);
    ok(await page.isChecked(P + ' [name=vt][value=T8A]') && !(await page.isChecked(P + ' [name=vt][value=T8B]')) && await page.$eval(P + ' [name=role]', e => e.value) === 'VP', 'อนุมัติเป็น VP ดูทีม T8A แล้ว');
    // Type ของ Sale Rep.
    const B = '#adm tr[data-u="p8b"]';
    ok((await page.textContent(B)).includes('ยังไม่ระบุ'), 'บัญชีที่ยังไม่มี Type แสดง ยังไม่ระบุ');
    await page.selectOption(B + ' [name=role]', 'AM'); await page.selectOption(B + ' [name=type]', 'AE'); await page.click(B + ' [data-save]'); await wait(1500);
    ok((await page.textContent(B + ' [data-msg]')).includes('บันทึกแล้ว'), 'บันทึก AM / Type AE');
    ok(await page.evaluate(() => { const b = document.querySelector('#adm tr[data-u="p8b"] [data-deluser]').getBoundingClientRect(), t = document.querySelector('#adm tr[data-u="p8b"]').closest('.tbl').getBoundingClientRect(); return b.right <= t.right; }), 'ปุ่มลบอยู่ในกรอบ ไม่ต้องเลื่อนขวา (จอ 1400)');
    await page.$eval('#adm tr[data-u="p8b"]', e => e.scrollIntoView({ block: 'center' }));
    await page.screenshot({ path: SHOT + '/users.png' });
    // ลบผู้ใช้
    await page.click('#adm tr[data-u="p8rep"] [data-deluser]'); await wait(500);
    ok((await page.textContent('#adm tr[data-u="p8rep"] [data-msg]')).includes('โอนดีลให้คนอื่นก่อน'), 'ลบคนที่มีดีลเปิด: แจ้งให้โอนก่อน');
    const X = '#adm tr[data-u="p8vpadm"]';
    page._ans = 'ผิด'; await page.click(X + ' [data-deluser]'); await wait(500);
    ok((await page.textContent(X + ' [data-msg]')).includes('ยังไม่ได้ลบ'), 'พิมพ์ชื่อยืนยันผิด: ไม่ลบ');
    page._ans = null; await page.click(X + ' [data-deluser]'); await wait(500);
    ok(await page.$(X) !== null, 'กดยกเลิก: ไม่ลบ');
    page._ans = 'p8vpadm'; await page.click(X + ' [data-deluser]'); await wait(2000);
    ok(await page.$(X) === null, 'พิมพ์ชื่อถูก: ลบออกจากรายการ');
    ok(await page.$('#adm tr[data-u="p8admin"] [data-deluser]') === null, 'ไม่มีปุ่มลบตัวเอง');
    await atab(page, 'teams');
    let t = await page.textContent('#adm tr[data-t="P8A"]'); ok(t.includes('E8 VP') && t.includes('P8 M'), 'หน้าทีม: แสดง VP และ M ของทีม');
    t = await page.textContent('#adm tr[data-t="P8B"]'); ok(t.includes('AM · AE'), 'หน้าทีม: แสดงตำแหน่งและ Type');
    await page.screenshot({ path: SHOT + '/teams.png', fullPage: true });
    await ctx.close();
  }
  // คนที่ถูกลบล็อกอินไม่ได้
  {
    const ctx = await browser.newContext(); const page = await ctx.newPage(); await page.goto(BASE);
    const st = await page.evaluate(async () => (await fetch('/api/login', { method: 'POST', headers: { 'X-Requested-With': 'salesforce', 'Content-Type': 'application/json' }, body: JSON.stringify({ username: 'p8vpadm', password: 'Passw0rd!x' }) })).status);
    ok(st === 401, 'คนที่ถูกลบล็อกอินไม่ได้ (' + st + ')'); await ctx.close();
  }
  // ปฏิทิน Remark: เดสก์ท็อป (VP) และมือถือ (Sale Rep.)
  for (const [u, dev, nm] of [['e8vp', null, 'VP'], ['p8rep', devices['Pixel 5'], 'มือถือ']]) {
    const { ctx, page } = await login(browser, u, dev);
    await go(page, 'prospect'); await ptab(page, 'list');
    ok((await page.textContent('#scope')).includes('พบ 1 รายการ'), nm + ': เห็นเฉพาะดีลในสิทธิ์');
    await page.click('[data-edit]:visible'); await wait(1500);
    let b = await page.textContent('#rcal .rc-b');
    ok(b.includes('Remark ล่าสุด'), nm + ': ไม่เลือกวันที่ แสดง Remark ล่าสุด');
    await page.fill('textarea[name=remark]', 'บันทึกจาก ' + nm); await page.click('#save'); await wait(2000);
    await page.click('[data-edit]:visible'); await wait(1500);
    b = await page.textContent('#rcal .rc-b'); ok(b.includes('บันทึกจาก ' + nm), nm + ': Remark ใหม่ขึ้นเป็นล่าสุด');
    for (let i = 0; i < 24 && !(await page.$('[data-rd="2026-03-05"]')); i++) await page.click('#rcal [data-rm="-1"]');
    ok(await page.$eval('[data-rd="2026-03-05"]', e => e.classList.contains('has')), nm + ': วันที่มี Remark ถูกทำเครื่องหมาย');
    await page.click('[data-rd="2026-03-05"]');
    b = await page.textContent('#rcal .rc-b'); ok(b.includes('โทรครั้งที่ 1') && b.includes('5 มี.ค. 2026') && !b.includes('บันทึกจาก'), nm + ': เลือกวันที่ แสดงข้อความของวันนั้น');
    await (await page.$('#rcal')).scrollIntoViewIfNeeded(); await page.screenshot({ path: SHOT + '/remark-' + u + '.png' });
    await page.click('[data-rd="2026-03-06"]'); ok((await page.textContent('#rcal .rc-b')).includes('ไม่มี Remark'), nm + ': วันที่ไม่มีข้อความ แจ้งว่าไม่มี');
    await page.click('[data-rclear]'); ok((await page.textContent('#rcal .rc-b')).includes('Remark ล่าสุด'), nm + ': กลับไปดูล่าสุดได้');
    ok(await page.evaluate(() => { const m = document.querySelector('.modal'); return m.scrollWidth <= m.clientWidth + 1; }), nm + ': ฟอร์มไม่ล้นจอ');
    await ctx.close();
  }
  // เปลี่ยนเป็น VP ที่ไม่มีทีม
  {
    const a = await login(browser, 'p8admin');
    const st = await a.page.evaluate(async () => (await fetch('/api/admin/users/e8vp', { method: 'PUT', headers: { 'X-Requested-With': 'salesforce', 'Content-Type': 'application/json' }, body: JSON.stringify({ role: 'VP', active: true, modules: ['budget', 'prospect'], viewTeams: [] }) })).status);
    await a.ctx.close();
    const { ctx, page } = await login(browser, 'e8vp');
    await go(page, 'prospect'); const p1 = await page.textContent('#page'); await go(page, 'budget'); const p2 = await page.textContent('#page');
    ok(st === 200 && p1.includes('ยังไม่ได้รับสิทธิ์ดูทีมใด') && p2.includes('ยังไม่ได้รับสิทธิ์ดูทีมใด'), 'VP ที่ไม่มีทีม: หน้าจอบอกให้ติดต่อ Admin');
    await ctx.close();
  }
  ok(allErrs.length === 0, 'ไม่มี JavaScript error ' + allErrs.slice(0, 3).join(' | '));
  ok(allBad.length === 0, 'ไม่มีคำขอที่ได้ 5xx ' + allBad.slice(0, 3).join(' | '));
  await browser.close();
  console.log(results.join('\n'));
})().catch(e => { console.log('CRASH ' + e.stack); console.log(results.join('\n')); });
