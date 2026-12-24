// E2E ระยะที่ 7: บทบาท Admin / Senior Manager, ดีลที่ถูกลบ + กู้คืน, Audit ก่อน/หลัง, รวมยอดตาม SM (ในเครื่องเท่านั้น ข้อมูลสมมติจาก test/*_test.sql)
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
  page.on('console', m => { if (m.type() === 'error' && !/status of 4(00|03|09)/.test(m.text())) allErrs.push(user + ' console ' + m.text()); });
  page.on('response', r => { if (r.status() >= 500) allBad.push(user + ' ' + r.status() + ' ' + r.url().replace(BASE, '')); });
  page.on('dialog', d => d.accept());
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

  // ===== Admin =====
  {
    const { ctx, page } = await login(browser, 'p7admin');
    ok((await page.textContent('#meRole')).includes('Admin'), 'Admin: หัวหน้าแสดงบทบาท Admin');
    await go(page, 'admin');
    const tabs = await page.$$eval('#page .tabs [data-t]', b => b.map(x => x.dataset.t));
    ok(tabs.includes('trash'), 'Admin: มีแท็บ ดีลที่ถูกลบ');
    // ผู้ใช้: เลือกบทบาทได้ครบ / บทบาทไม่สังกัดทีมปิดช่องทีม
    const roles = await page.$$eval('#adm tr[data-u="p7ma"] [name=role] option', o => o.map(x => x.value));
    ok(JSON.stringify(roles) === JSON.stringify(['Admin', 'VP', 'AVP', 'M', 'AM', 'Sale Rep.']), 'Admin: ตัวเลือกบทบาทครบ 6 แบบ ' + roles.join(','));
    ok(await page.$eval('#adm tr[data-u="p7sm"] [name=team]', e => e.disabled), 'Admin: Senior Manager ไม่มีช่องทีม');
    ok(!(await page.$eval('#adm tr[data-u="p7ma"] [name=m][value=admin]', e => e.disabled)), 'Admin: ให้สิทธิ์ admin ได้');
    await page.screenshot({ path: SHOT + '/admin-users.png', fullPage: true });

    await atab(page, 'teams');
    ok((await page.textContent('#adm tr[data-t="P7A"]')).includes('P7 SM AVP'), 'ทีม: T7A แสดงผู้ดูแล P7 SM (AVP)');
    await page.screenshot({ path: SHOT + '/admin-teams.png', fullPage: true });

    // ลบดีลจากหน้า Prospect แล้วกู้คืน
    await go(page, 'prospect'); await ptab(page, 'list');
    await page.fill('[data-f="q"]', 'แอดมินเพิ่ม'); await wait(1500);
    const del = await page.$('#page [data-del]');
    const pid = del ? await del.getAttribute('data-del') : null;
    ok(!!pid, 'Admin: เห็นปุ่มลบดีลทีมอื่น');
    if (del) { await del.click(); await wait(1500); }
    ok((await page.textContent('#scope')).includes('พบ 0 รายการ'), 'Admin: ลบแล้วดีลหายจากรายการ');
    await go(page, 'admin'); await atab(page, 'trash');
    let txt = await page.textContent('#adm');
    ok(txt.includes('บริษัท แอดมินเพิ่ม จำกัด') && txt.includes('P7 Admin'), 'ดีลที่ถูกลบ: แสดงดีลและผู้ลบ');
    await page.screenshot({ path: SHOT + '/admin-trash.png', fullPage: true });
    for (const w of [1024, 390]) { await page.setViewportSize({ width: w, height: 800 }); const x = await page.locator('#adm [data-restore]').first().boundingBox(); ok(x && x.x >= 0 && x.x + x.width <= w, `ดีลที่ถูกลบ: จอกว้าง ${w} เห็นปุ่มกู้คืนโดยไม่ต้องเลื่อนตาราง`); }
    await page.screenshot({ path: SHOT + '/trash-390.png' }); await page.setViewportSize({ width: 1400, height: 900 });
    await page.click(`#adm [data-restore="${pid}"]`); await wait(2000);
    txt = await page.textContent('#adm');
    ok(!txt.includes('บริษัท แอดมินเพิ่ม จำกัด'), 'กู้คืนแล้วหายจากรายการดีลที่ถูกลบ');
    // กู้คืนไม่ได้ (บริษัทซ้ำข้ามทีม) แสดงข้อความ
    const blocked = await page.$('#adm [data-restore]');
    if (blocked) { await blocked.click(); await wait(1500); }
    ok((await page.textContent('#trmsg')).includes('บริษัทนี้มีทีมอื่นดูแลอยู่แล้ว'), 'กู้คืนไม่ได้: แสดงเหตุผลบนหน้าจอ');
    await go(page, 'prospect'); await ptab(page, 'list');
    await page.fill('[data-f="q"]', 'แอดมินเพิ่ม'); await wait(1500);
    ok((await page.textContent('#scope')).includes('พบ 1 รายการ'), 'กู้คืนแล้วดีลกลับมาในรายการ');

    // Audit: ข้อมูลก่อน/หลัง
    await go(page, 'admin'); await atab(page, 'audit');
    const sums = await page.$$eval('#adm details.aud summary', s => s.map(x => x.textContent));
    ok(sums.some(s => s.includes('ก่อน → หลัง')) && sums.some(s => s.includes('ข้อมูลก่อนลบ')) && sums.some(s => s.includes('ข้อมูลที่สร้าง')), 'Audit: มีข้อมูลก่อน/หลัง, ก่อนลบ, ที่สร้าง');
    const det = await page.$$('#adm details.aud');
    let found = false;
    for (const d of det) { const t = await d.textContent(); if (t.includes('ก่อน → หลัง') && t.includes('est_premium') && t.includes('500') && t.includes('900')) { await d.click(); found = true; break; } }
    ok(found, 'Audit: แก้ EST Premium แสดง 500 → 900');
    ok(await page.$('#bkDl') !== null, 'Admin: มีปุ่มสำรองข้อมูล');
    await page.screenshot({ path: SHOT + '/admin-audit.png', fullPage: false });
    await page.locator('#adm tr', { hasText: 'DELETE_PROSPECT' }).locator('[data-t="trash"]').first().click(); await page.waitForSelector('#trmsg', { state: 'attached' });
    ok(await page.locator('.tabs [data-t="trash"].on').count() === 1, 'Audit: ปุ่ม "ไปหน้ากู้คืน" พาไปแท็บดีลที่ถูกลบ');

    // Budget: เห็นทุกทีม แก้ไม่ได้ + รวมยอดตาม SM
    await go(page, 'budget');
    const bt = await page.$$eval('#btabs [data-bt]', b => b.map(x => x.dataset.bt));
    ok(!bt.includes('target') && !bt.includes('entry'), 'Admin Budget: ไม่มีแท็บตั้งเป้า/บันทึกยอด (' + bt.join(',') + ')');
    ok((await page.textContent('#scopeBadge')).includes('ดูอย่างเดียว'), 'Admin Budget: แจ้งว่าดูอย่างเดียว');
    await page.selectOption('#fYear', '2033'); await wait(1500);
    await page.selectOption('#fPeriod', 'month'); await wait(1500);
    await page.selectOption('#fMonth', '1'); await wait(2000);
    txt = await page.textContent('#bres');
    ok(txt.includes('รวมยอดตาม VP / AVP') && txt.includes('P7 SM AVP') && txt.includes('T7A, T7B'), 'Admin Budget: ตารางรวมยอดตาม Senior Manager');
    ok(txt.includes('M: P7 Mgr A'), 'Admin Budget: แถวทีมแสดง Manager');
    await page.screenshot({ path: SHOT + '/admin-budget.png', fullPage: true });
    await ctx.close();
  }

  // ===== ผู้มีสิทธิ์ admin ที่ไม่ใช่ Admin =====
  {
    const { ctx, page } = await login(browser, 'p7mc');
    await go(page, 'admin');
    const tabs = await page.$$eval('#page .tabs [data-t]', b => b.map(x => x.dataset.t));
    ok(!tabs.includes('trash'), 'ไม่ใช่ Admin: ไม่มีแท็บ ดีลที่ถูกลบ');
    ok(await page.$eval('#adm tr[data-u="p7admin"] [name=role]', e => e.disabled) && (await page.textContent('#adm tr[data-u="p7admin"]')).includes('แก้ได้เฉพาะ Admin')
       && !(await page.$('#adm tr[data-u="p7admin"] [data-save]')), 'ไม่ใช่ Admin: บัญชี Admin แก้ไม่ได้');
    const roles = await page.$$eval('#adm tr[data-u="p7a1"] [name=role] option', o => o.map(x => x.value));
    ok(JSON.stringify(roles) === JSON.stringify(['M', 'AM', 'Sale Rep.']), 'ไม่ใช่ Admin: บทบาทที่เลือกได้ = Manager/Member');
    ok(await page.$eval('#adm tr[data-u="p7a1"] [name=m][value=admin]', e => e.disabled), 'ไม่ใช่ Admin: ให้สิทธิ์ admin ไม่ได้');
    await atab(page, 'audit');
    ok(await page.$('#bkDl') === null, 'Manager: ไม่มีปุ่มสำรองข้อมูล');
    await page.screenshot({ path: SHOT + '/mgr-admin-users.png', fullPage: true });
    await ctx.close();
  }

  // ===== Senior Manager (มือถือ) =====
  {
    const { ctx, page } = await login(browser, 'p7sm', devices['Pixel 5']);
    ok((await page.textContent('#meRole')).includes('AVP'), 'SM: หัวหน้าแสดงบทบาท');
    await go(page, 'prospect'); await ptab(page, 'dash');
    ok((await page.textContent('#scopeBadge')).includes('T7A, T7B'), 'SM Prospect: ขอบเขต = T7A, T7B');
    const dt = await page.$$eval('#dTeam option', o => o.map(x => x.value));
    ok(dt.includes('T7A') && dt.includes('T7B') && !dt.includes('T7C'), 'SM Prospect: เลือกทีมได้เฉพาะในความรับผิดชอบ');
    await go(page, 'budget');
    const bt = await page.$$eval('#btabs [data-bt]', b => b.map(x => x.dataset.bt));
    ok(bt.includes('target') && bt.includes('entry'), 'SM Budget: มีแท็บตั้งเป้า/บันทึกยอด');
    await page.selectOption('#fYear', '2033'); await wait(1500);
    await page.selectOption('#fPeriod', 'month'); await wait(1500);
    await page.selectOption('#fMonth', '1'); await wait(2000);
    const tt = await page.$$eval('#bres [data-drill]', r => r.map(x => x.dataset.drill));
    ok(JSON.stringify(tt) === '["T7A","T7B"]', 'SM Budget: ตารางทีม = T7A, T7B (กดดูรายคนได้)');
    await btab(page, 'entry');
    const et = await page.$$eval('#eT option', o => o.map(x => x.value));
    ok(JSON.stringify(et) === '["T7A","T7B"]', 'SM Budget: บันทึกยอดเลือกทีม T7A/T7B');
    const ov = await page.evaluate(() => document.documentElement.scrollWidth <= document.documentElement.clientWidth + 1);
    ok(ov, 'SM มือถือ: หน้าบันทึกยอดไม่ล้นจอ');
    await page.screenshot({ path: SHOT + '/sm-entry-mobile.png', fullPage: true });
    await ctx.close();
  }

  ok(allErrs.length === 0, 'ไม่มี JavaScript error ' + allErrs.slice(0, 3).join(' | '));
  ok(allBad.length === 0, 'ไม่มีคำขอที่ได้ 5xx ' + allBad.slice(0, 3).join(' | '));
  await browser.close();
  console.log(results.join('\n'));
})().catch(e => { console.log('CRASH ' + e.stack); console.log(results.join('\n')); });
