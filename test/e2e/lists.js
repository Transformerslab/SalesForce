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
  try {
  const { page, ctx } = await login(browser, 'p9admin');
  await go(page, 'admin');
  const tabs = await page.$$eval('#page .tabs [data-t]', b => b.map(x => x.textContent));
  ok(tabs.includes('ข้อมูลตัวเลือก'), 'Admin มีแท็บข้อมูลตัวเลือก');
  await atab(page, 'master');
  const kind = async k => { await page.click(`#adm [data-mk="${k}"]`); await wait(200); };
  const names = () => page.$$eval('#adm tr[data-n] b', b => b.map(x => x.textContent));
  const msg = () => page.textContent('#mMsg');
  const add = async (n, base) => { await page.fill('#mAdd [name=name]', n); if (base) await page.selectOption('#mAdd [name=base]', base); await page.click('#mAdd button.act'); await wait(700); };
  const row = n => page.locator('#adm tr[data-n]', { has: page.locator('b', { hasText: new RegExp('^' + n + '$') }) });
  await add(''); ok((await msg()).includes('กรุณากรอกชื่อ'), 'ชื่อว่าง: แจ้งเตือน');
  await add('BKK'); ok((await names()).includes('BKK') && (await msg()).includes('เพิ่ม BKK แล้ว'), 'เพิ่ม Division BKK');
  await add('bkk'); ok((await msg()).includes('อยู่แล้ว'), 'ชื่อซ้ำ: แจ้งเตือน');
  await page.screenshot({ path: SHOT + '/division.png', fullPage: true });
  await kind('bgt_product'); await add('Health'); ok((await names()).includes('Health'), 'เพิ่ม Product ทีม Health');
  await kind('p_product'); await add('PA Group'); ok((await names()).includes('PA Group'), 'เพิ่ม Products Prospect');
  await kind('type'); await add('Telesale'); ok((await names()).includes('Telesale'), 'เพิ่ม Type');
  await kind('insurer'); await add('E9 LIFE'); ok((await names()).includes('E9 LIFE'), 'เพิ่มบริษัทประกัน');
  await row('E9 LIFE').locator('[data-mmv="-1"]').click(); await wait(700);
  const o = await names(); ok(o.indexOf('E9 LIFE') === o.length - 2 && (await msg()).includes('บันทึกลำดับ'), 'เลื่อนลำดับขึ้น');
  await kind('position');
  await add('Supervisor'); ok((await msg()).includes('ใช้สิทธิ์เหมือน'), 'ตำแหน่งใหม่ไม่เลือกสิทธิ์: แจ้งเตือน');
  await add('Supervisor', 'AM'); await add('E9 Director', 'VP');
  ok((await names()).includes('Supervisor') && (await row('Supervisor').textContent()).includes('เหมือน AM'), 'เพิ่มตำแหน่ง Supervisor สิทธิ์ AM');
  ok(await row('AM').locator('[data-mact]').count() === 0, 'ตำแหน่งหลักไม่มีปุ่มปิด/ลบ');
  await page.screenshot({ path: SHOT + '/position.png', fullPage: true });
  // หน้าผู้ใช้
  await atab(page, 'users');
  const R = '#adm tr[data-u="p9rep"]';
  await page.selectOption(R + ' [name=role]', 'E9 Director'); await wait(200);
  ok(await page.isVisible(R + ' [data-view]') && !(await page.isVisible(R + ' [name=team]')), 'เลือกตำแหน่งสิทธิ์ VP: แสดงช่องติ๊กทีม');
  await page.selectOption(R + ' [name=role]', 'Supervisor'); await wait(200);
  ok(await page.isVisible(R + ' [name=team]') && !(await page.isVisible(R + ' [data-view]')), 'เลือกตำแหน่งสิทธิ์ AM: แสดงช่องทีม');
  await page.selectOption(R + ' [name=type]', 'Telesale'); await page.click(R + ' [data-save]'); await wait(1200);
  ok((await page.textContent(R + ' [data-msg]')).includes('บันทึกแล้ว'), 'บันทึกตำแหน่งและ Type ใหม่');
  await page.click('#adm tr[data-u="p9admin"] [data-save]'); await wait(1200);
  ok((await page.textContent('#adm tr[data-u="p9admin"] [data-msg]')).includes('บันทึกแล้ว'), 'Admin บันทึกแถวของตัวเองได้');
  await page.screenshot({ path: SHOT + '/users.png', fullPage: true });
  // หน้าทีม
  await atab(page, 'teams');
  const dv = await page.$$eval('#newTeam [name=division] option', x => x.map(y => y.value)), pr = await page.$$eval('#newTeam [name=product] option', x => x.map(y => y.value));
  ok(dv.includes('BKK') && pr.includes('Health'), 'เพิ่มทีม: เลือก Division/Product ใหม่ได้');
  await page.fill('#newTeam [name=name]', 'E9T'); await page.selectOption('#newTeam [name=division]', 'BKK'); await page.selectOption('#newTeam [name=product]', 'Health'); await page.click('#newTeam [data-add]'); await wait(1500);
  ok(await page.$$eval('#adm tr[data-t] [name=name]', x => x.some(y => y.value === 'E9T')), 'สร้างทีมใหม่ใน Division ใหม่');
  // ปิดใช้ / ลบ
  await atab(page, 'master'); await kind('division');
  ok(await row('BKK').locator('[data-mdel]').isDisabled(), 'รายการที่ใช้อยู่: ปุ่มลบกดไม่ได้');
  await row('BKK').locator('[data-mact]').click(); await wait(700);
  ok((await row('BKK').textContent()).includes('ปิดใช้') && (await msg()).includes('ปิดใช้ BKK แล้ว'), 'ปิดใช้ Division');
  await atab(page, 'teams');
  ok(await page.$$eval('#adm tr[data-t]', trs => { const t = trs.find(r => r.querySelector('[name=name]').value === 'E9T'); return t.querySelector('[name=division]').value === 'BKK'; }) && !(await page.$$eval('#newTeam [name=division] option', x => x.map(y => y.value))).includes('BKK'), 'ทีมเดิมยังเป็น BKK แต่ทีมใหม่เลือกไม่ได้');
  await atab(page, 'master'); await kind('position'); await row('E9 Director').locator('[data-mdel]').click(); await wait(700);
  ok(!(await names()).includes('E9 Director'), 'ลบตำแหน่งที่ไม่มีคนใช้');
  await atab(page, 'audit'); ok((await page.textContent('#adm')).includes('MASTER_ADD'), 'Audit log แสดงการเพิ่มรายการ');
  await atab(page, 'import'); ok((await page.textContent('#adm')).length > 50, 'แท็บนำเข้ายังเปิดได้');
  // Prospect: ใช้ Product/บริษัทใหม่ แล้วปิดใช้ แล้วแก้ดีลเดิม
  const { page: rp, ctx: rc } = await login(browser, 'p9rep');
  ok((await rp.textContent('#meRole')).includes('Supervisor') && (await rp.textContent('#meRole')).includes('AM'), 'ผู้ใช้เห็นชื่อตำแหน่งใหม่ที่มุมจอ');
  await go(rp, 'prospect'); await ptab(rp, 'list');
  ok(await rp.$$eval('[data-f="products"] option', x => x.some(y => y.value === 'PA Group')), 'ตัวกรองมี Products ใหม่');
  const made = await rp.evaluate(async () => { const r = await fetch('/api/prospects', { method: 'POST', headers: { 'X-Requested-With': 'salesforce', 'Content-Type': 'application/json' }, body: JSON.stringify({ company: 'บริษัท อีเก้า จำกัด', products: 'PA Group', status: 'New Business', probability: 0.5, insurerQuot: ['E9 LIFE'] }) }); return [r.status, await r.json()]; });
  ok(made[0] === 200 || made[0] === 201, 'สร้างดีลด้วยตัวเลือกใหม่ ' + made[0]);
  await atab(page, 'master'); await kind('p_product'); await row('PA Group').locator('[data-mact]').click(); await wait(600);
  await kind('insurer'); await row('E9 LIFE').locator('[data-mact]').click(); await wait(600);
  await rp.reload(); await rp.waitForSelector('#nav [data-go]'); await wait(1000); await go(rp, 'prospect'); await ptab(rp, 'list');
  await rp.locator('#page tr', { hasText: 'อีเก้า' }).locator('[data-edit]').first().click(); await wait(1000);
  ok(await rp.$eval('select[name=products]', s => s.value) === 'PA Group' && await rp.isChecked('[name=iq][value="E9 LIFE"]'), 'ดีลเดิม: ค่าที่ปิดใช้ยังถูกเลือกอยู่ในฟอร์ม');
  await rp.screenshot({ path: SHOT + '/edit.png' });
  await rp.locator('#save').click(); await wait(1500);
  const after = await rp.evaluate(async () => { const r = await fetch('/api/prospects?q=' + encodeURIComponent('อีเก้า'), { headers: { 'X-Requested-With': 'salesforce' } }); return (await r.json()).items[0]; });
  ok(after.products === 'PA Group' && after.insurerQuot.includes('E9 LIFE') && !(await rp.$('select[name=products]')), 'บันทึกดีลเดิมแล้วค่าไม่หาย');
  await rc.close();
  // M ที่มีสิทธิ์จัดการ: ไม่เห็นแท็บ
  const { page: mp, ctx: mc } = await login(browser, 'p9vpadm'); await go(mp, 'admin');
  ok(!(await mp.$('#page .tabs [data-t=master]')), 'ผู้มีสิทธิ์จัดการที่ไม่ใช่ Admin ไม่เห็นแท็บข้อมูลตัวเลือก'); await mc.close();
  // Budget ของ VP
  const { page: vp, ctx: vc } = await login(browser, 'p8vpadm'); await go(vp, 'budget'); ok(!!(await vp.$('#btabs')) || (await vp.textContent('#page')).length > 20, 'หน้า Budget เปิดได้'); await vc.close();
  await ctx.close();
  // มือถือ
  { const { page: m, ctx: c } = await login(browser, 'p9admin', devices['iPhone 13']); await m.evaluate(() => document.querySelector('#adminLink').click()); await wait(1500); await m.evaluate(() => document.querySelector('#page .tabs [data-t=master]').click()); await wait(1200);
    ok(await m.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1), 'มือถือ: หน้าไม่ล้นจอ'); await m.screenshot({ path: SHOT + '/mobile.png' }); await c.close(); }
  } catch (e) { results.push('FAIL: crash ' + e.stack); }
  ok(!allErrs.length, 'ไม่มี error ในเบราว์เซอร์ ' + allErrs.join(' | ').slice(0, 300)); ok(!allBad.length, 'ไม่มี HTTP 500 ' + allBad.join(' | '));
  console.log(results.join('\n')); await browser.close();
})();
