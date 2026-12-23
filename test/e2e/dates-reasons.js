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
  const ISO = /\b(19|20)\d\d-\d\d-\d\d\b/;
  const noIso = async (page, name, sel = '#shell') => { const t = await page.innerText(sel); const m = ISO.exec(t); ok(!m, name + ': ไม่มีวันที่แบบ YYYY-MM-DD บนจอ' + (m ? ' (พบ "' + t.slice(Math.max(0, m.index - 30), m.index + 12).replace(/\s+/g, ' ') + '")' : '')); };
  for (const [un, dev] of [['p11am', null], ['p11m', devices['iPhone 13']]]) {
    const tag = un + (dev ? ' (มือถือ)' : '');
    const { page, ctx } = await login(browser, un, dev);
    await go(page, 'prospect'); await ptab(page, 'list');
    await page.click(dev ? '#addM' : '#add'); await wait(400);
    const co = 'E11 ลูกค้า ' + un, F = n => `#fm [name=${n}]`, D = n => `#fm [data-dt=${n}]`;
    await page.fill(F('company'), co);
    // ---------- วันที่ DD/MM/YYYY ----------
    ok(/^\d\d\/\d\d\/\d{4}$/.test(await page.inputValue(D('nextDate'))), tag + ': วันติดตามเริ่มต้นแสดง DD/MM/YYYY');
    await page.click(D('effDate')); await page.keyboard.type('05032027');
    ok(await page.inputValue(D('effDate')) === '05/03/2027' && await page.inputValue(F('effDate')) === '2027-03-05', tag + ': พิมพ์ 05032027 เป็น 05/03/2027 (5 มีนาคม)');
    await page.press(D('effDate'), 'Tab'); ok(await page.inputValue(F('month')) === '3', tag + ': Month เติมตาม Eff. Date');
    await page.fill(D('effDate'), '31/12/2569'); await page.press(D('effDate'), 'Tab');
    ok(await page.inputValue(D('effDate')) === '31/12/2026', tag + ': ปี พ.ศ. แปลงเป็น ค.ศ.');
    for (const bad of ['31/02/2027', '12/25/2027', '5/3']) { await page.fill(D('effDate'), bad); await page.click('#save'); await wait(200);
      ok(await page.$('#fm') && (await page.$eval(D('effDate'), e => e.validationMessage)).includes('DD/MM/YYYY'), tag + ': วันที่ ' + bad + ' บันทึกไม่ได้'); }
    await page.fill(F('effDate'), '2027-03-09'); ok(await page.inputValue(D('effDate')) === '09/03/2027', tag + ': เลือกจากปฏิทินแล้วช่องแสดง DD/MM/YYYY');
    if (!dev) { const t = await page.evaluate(() => { let n = 0; HTMLInputElement.prototype.showPicker = function () { n++ }; document.querySelector('#fm [name=effDate]').click(); return n; }); ok(t === 1, tag + ': กดปุ่มปฏิทินเปิดตัวเลือกวัน'); }
    // ---------- เหตุผล "อื่นๆ" ----------
    for (const [pr, nm] of [['0', 'Lose'], ['-1', 'Non-active']]) {
      await page.selectOption(F('probability'), pr); await wait(100);
      ok(await page.isVisible('#reasonBox') && !(await page.isVisible('#noteBox')), tag + ' ' + nm + ': ยังไม่เลือกอื่นๆ ไม่มีช่องระบุเหตุผล');
      await page.click('#save'); await wait(200); ok((await page.textContent('#alertBg')).includes('กรุณาเลือกเหตุผล'), tag + ' ' + nm + ': ไม่เลือกเหตุผล มี Pop up'); await page.click('#alertOk');
      await page.selectOption(F('reason'), 'อื่นๆ'); await wait(100); ok(await page.isVisible('#noteBox'), tag + ' ' + nm + ': เลือกอื่นๆ มีช่องให้ใส่เหตุผล');
      await page.fill(F('reasonNote'), '   '); await page.click('#save'); await wait(300);
      ok(await page.isVisible('#alertBg') && (await page.textContent('#alertBg')).includes('กรุณาใส่เหตุผล'), tag + ' ' + nm + ': ไม่ใส่เหตุผล ขึ้น Pop up');
      await page.screenshot({ path: SHOT + `/popup-${un}-${nm}.png` });
      await page.click('#alertOk'); await wait(100);
      ok(await page.$('#fm') && !(await page.$('#alertBg')) && await page.evaluate(() => document.activeElement.name) === 'reasonNote', tag + ' ' + nm + ': ยังไม่บันทึก และพากลับไปที่ช่องเหตุผล');
    }
    await page.fill(F('reasonNote'), 'ลูกค้าควบรวม <b>กิจการ</b>'); await page.fill(F('remark'), 'Remark ครั้งที่ 1 ' + un);
    await page.screenshot({ path: SHOT + '/form-' + un + '.png', fullPage: true });
    await page.click('#save'); await wait(1500);
    ok(!(await page.$('#fm')), tag + ': ใส่เหตุผลแล้วบันทึกได้');
    const host = dev ? '#pcards' : '#tbl', card = page.locator(dev ? '#pcards .pc' : '#tbl tr', { hasText: co }).first();
    ok((await card.innerText()).includes('เหตุผล: อื่นๆ — ลูกค้าควบรวม <b>กิจการ</b>'), tag + ': รายการแสดงเหตุผลที่ระบุ');
    if (!dev) ok((await card.innerText()).includes('09/03/2027'), tag + ': รายการแสดง Eff. Date DD/MM/YYYY');
    await noIso(page, tag + ' รายการทั้งหมด');
    // ---------- History Remark ----------
    for (const n of [2, 3]) { await card.locator('[data-edit]').click(); await page.waitForSelector('#rcal .rc-all'); await page.fill(F('remark'), `Remark ครั้งที่ ${n} ${un}`); await page.click('#save'); await wait(1200); }
    await card.locator('[data-edit]').click(); await page.waitForSelector('#rcal .rc-all');
    ok(await page.isVisible('#noteBox') && await page.inputValue(F('reasonNote')) === 'ลูกค้าควบรวม <b>กิจการ</b>', tag + ': เปิดแก้ไข เหตุผลเดิมยังอยู่');
    const items = await page.$$eval('#rcal .rc-list .rc-i', e => e.map(x => x.innerText.replace(/\s+/g, ' ')));
    ok(items.length === 3 && [3, 2, 1].every((n, i) => items[i].includes(`Remark ครั้งที่ ${n} ${un}`)), tag + ': History Remark ครบ 3 ครั้ง ล่าสุดบนสุด');
    ok(items.every(x => /^\d\d\/\d\d\/\d{4} \d\d:\d\d น\. · /.test(x)), tag + ': ทุกข้อความมีวันที่และเวลา (' + items[0] + ')');
    const day = await page.$eval('#rcal button.has', e => e.dataset.rd); await page.click(`[data-rd="${day}"]`);
    ok((await page.textContent('#rcal .rc-b')).includes('วันที่ ' + day.split('-').reverse().join('/')) && (await page.$$('#rcal .rc-list .rc-i')).length === 3, tag + ': เลือกวันในปฏิทินได้ History ยังแสดงครบ');
    await noIso(page, tag + ' ฟอร์มแก้ไข', '#modalHost');
    ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1), tag + ': หน้าไม่ล้นจอ');
    await (await page.$('#rcal')).scrollIntoViewIfNeeded(); await page.screenshot({ path: SHOT + '/history-' + un + '.png' });
    await page.click('#cancel');
    // เปลี่ยนสถานะจากรายการโดยตรง ต้องผ่านฟอร์มเหตุผลเสมอ
    await card.locator('[data-prob]').selectOption('0'); await wait(400);
    ok(await page.$('#fm') && await page.inputValue(F('reason')) === '', tag + ': เปลี่ยนเป็น Lose จากรายการ เปิดฟอร์มให้เลือกเหตุผลใหม่');
    await page.selectOption(F('reason'), 'อื่นๆ'); await page.click('#save'); await wait(200); ok(await page.isVisible('#alertBg'), tag + ': จากรายการก็ต้องใส่เหตุผล'); await page.click('#alertOk'); await page.click('#cancel');
    // วันที่พิมพ์ค้างในช่องที่ถูกซ่อน ต้องไม่กันการบันทึก
    await card.locator('[data-edit]').click(); await wait(500); await page.fill(D('nextDate'), '1/'); await page.selectOption(F('probability'), '0'); await page.selectOption(F('reason'), 'ราคาแพงกว่า'); await page.click('#save'); await wait(1200);
    ok(!(await page.$('#fm')), tag + ': วันติดตามที่พิมพ์ค้างไม่กันการบันทึกเมื่อช่องถูกซ่อน');
    await ptab(page, 'today'); await noIso(page, tag + ' งานวันนี้');
    await go(page, 'budget'); await noIso(page, tag + ' Budget');
    await ctx.close();
  }
  // ---------- เรียงบริษัทประกัน ----------
  const { page, ctx } = await login(browser, 'p11admin');
  await go(page, 'admin');
  for (const t of await page.$$eval('#page .tabs [data-t]', b => b.map(x => x.dataset.t))) { await atab(page, t); await page.evaluate(() => document.querySelectorAll('#adm details').forEach(d => d.open = true)); await noIso(page, 'จัดการสิทธิ์ > ' + t); }
  await atab(page, 'master'); ok(!(await page.$('#insSort')), 'รายการอื่นไม่มีเมนูเรียงบริษัทประกัน');
  await page.click('#adm [data-mk="insurer"]'); await wait(200);
  const names = () => page.$$eval('#adm tr[data-n] b', b => b.map(x => x.textContent));
  const add = async n => { await page.fill('#mAdd [name=name]', n); await page.click('#mAdd button.act'); await wait(700); };
  ok(await page.inputValue('#insSort') === 'manual', 'เริ่มต้น: จัดลำดับเอง');
  await add('E11 ZEBRA'); await add('E11 ALPHA'); let l = await names(); ok(l.slice(-2).join() === 'E11 ZEBRA,E11 ALPHA', 'จัดเอง: ชื่อใหม่ต่อท้าย');
  await page.selectOption('#insSort', 'alpha'); await wait(900); l = await names();
  const sorted = a => a.every((x, i) => !i || new Intl.Collator('en').compare(a[i - 1], x) <= 0);
  ok(sorted(l.filter(x => /^[\x20-\x7e]+$/.test(x))) && (await page.textContent('#mMsg')).includes('เรียงตามตัวอักษรแล้ว'), 'เลือกเรียงตามตัวอักษร: เรียง A–Z');
  ok(await page.$('#adm [data-mmv]') === null, 'เรียงอัตโนมัติ: ไม่มีปุ่มเลื่อนลำดับ');
  await add('E11 MIDDLE'); l = await names(); const i = l.indexOf('E11 MIDDLE'); ok(l[i - 1] === 'E11 ALPHA' && l[i + 1] === 'E11 ZEBRA', 'เพิ่มบริษัทใหม่: แทรกตามตัวอักษรเอง');
  await page.screenshot({ path: SHOT + '/insurer-sort.png', fullPage: true });
  await go(page, 'prospect'); await ptab(page, 'list'); await page.click('#add'); await wait(400);
  const act = await page.$$eval('#fm [name=insurer] option', o => o.map(x => x.value).filter(Boolean)), chips = await page.$$eval('#fm [name=iq]', o => o.map(x => x.value));
  ok(act.join() === l.filter(x => act.includes(x)).join() && act.includes('E11 MIDDLE') && chips.join() === act.join(), 'Prospect: Insurer และ Insurer - Quotations เรียงตามเดียวกัน');
  await page.click('#fm details.more summary'); await page.screenshot({ path: SHOT + '/prospect-insurer.png', fullPage: true }); await page.click('#cancel');
  await go(page, 'admin'); await atab(page, 'master'); await page.click('#adm [data-mk="insurer"]'); await wait(200);
  await page.selectOption('#insSort', 'manual'); await wait(900); ok((await names()).join() === l.join() && await page.$('#adm [data-mmv]') !== null, 'กลับไปจัดเอง: ลำดับคงเดิม เลื่อนได้');
  await ctx.close();
  } catch (e) { results.push('FAIL: crash ' + e.stack); }
  ok(!allErrs.length, 'ไม่มี error ในเบราว์เซอร์ ' + allErrs.join(' | ').slice(0, 300)); ok(!allBad.length, 'ไม่มี HTTP 500 ' + allBad.join(' | '));
  console.log(results.join('\n')); await browser.close();
})();
