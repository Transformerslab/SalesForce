// E2E ระยะที่ 13: Bookingdate เมื่อ Won, กราฟ EST + กรองเดือน/ปี, เป้ารายบุคคลดึงจาก EST (ข้อมูลสมมติจาก phase13_test.sql)
const { chromium, devices } = require('playwright');
const { execFileSync } = require('child_process');
const BASE = process.env.SF_BASE, SHOT = process.argv[2] || '.';
const db = q => execFileSync('psql', [process.env.SF_DB_URL, '-tAc', q]).toString().trim();
const results = [], ok = (c, m) => results.push((c ? 'PASS: ' : 'FAIL: ') + m), errs = [];
const wait = ms => new Promise(r => setTimeout(r, ms));
async function open(browser, user, opt) {
  const ctx = await browser.newContext(opt || { viewport: { width: 1400, height: 950 } }), page = await ctx.newPage(); page.setDefaultTimeout(8000);
  page.on('pageerror', e => errs.push(user + ' ' + e.message)); page.on('dialog', d => d.accept());
  page.on('console', m => { if (m.type() === 'error' && !/status of 4(00|03|09)/.test(m.text())) errs.push(user + ' ' + m.text()); });
  await page.goto(BASE); await page.fill('#userTxt', user); await page.fill('#pw', 'Passw0rd!x'); await page.click('#loginBtn');
  await page.waitForSelector('#nav [data-go]', { state: 'attached' }); await wait(700); return page;
}
const go = async (p, n) => { await p.evaluate(n => document.querySelector(`#nav [data-go="${n}"]`).click(), n); await wait(1000); };
const ptab = async (p, t) => { await p.click(`#ptabs [data-pt="${t}"]`); await wait(1000); };
const bars = p => p.$$eval('.mchart .mc', e => e.map(x => x.querySelector('.m').textContent + '=' + x.querySelector('.v').textContent).join(','));
const fits = p => p.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1);
const F = n => `#fm [name=${n}]`, D = n => `#fm [data-dt=${n}]`;
(async () => {
  const browser = await chromium.launch();
  try {
    for (const [un, dev] of [['p13am', null], ['p13rep', devices['iPhone 13']]]) {
      const tag = un + (dev ? ' (มือถือ)' : ''), p = await open(browser, un, dev);
      // ---------- Bookingdate ----------
      await go(p, 'prospect'); await ptab(p, 'list'); await p.click(dev ? '#addM' : '#add'); await p.waitForSelector('#fm');
      const co = 'E13 ' + un; await p.fill(F('company'), co); await p.fill(F('estPremium'), '2000'); await p.fill(D('effDate'), '15/05/2031'); await p.press(D('effDate'), 'Tab');
      ok(!(await p.isVisible('#bookBox')), tag + ': ยังไม่ Won ไม่มีช่อง Bookingdate');
      await p.click('#save'); await p.waitForSelector('#fm', { state: 'detached' }); await wait(600);
      const id = db(`select id from public.prospects where company='${co}'`), sel = (dev ? '#pcards' : '#tbl') + ` [data-prob="${id}"]`;
      await p.fill('[data-f="q"]', co).catch(async () => { await p.click('#ftoggle'); await p.fill('[data-f="q"]', co); }); await wait(900);
      await p.selectOption(sel, '1'); await p.waitForSelector('#bookBox', { state: 'visible' });
      ok(await p.isVisible('#insBox') && (await p.textContent('#bookBox label')).includes('Bookingdate'), tag + ': เปลี่ยนเป็น Won จากรายการ เปิดฟอร์มที่มีช่อง Bookingdate');
      await p.click('#save'); ok((await p.textContent('#alertBg')).includes('Insurer'), tag + ': ไม่เลือก Insurer มี Pop up'); await p.click('#alertOk');
      await p.selectOption(F('insurer'), 'AIA'); await p.click('#save');
      ok((await p.textContent('#alertBg')).includes('กรุณาใส่ Bookingdate'), tag + ': ไม่ใส่ Bookingdate มี Pop up'); await p.screenshot({ path: `${SHOT}/booking-popup-${un}.png` });
      await p.click('#alertOk'); ok(await p.evaluate(() => document.activeElement.dataset.dt) === 'bookingDate', tag + ': ปิด Pop up แล้วเคอร์เซอร์อยู่ที่ช่อง Bookingdate');
      ok(db(`select probability from public.prospects where id='${id}'`) === '0.25', tag + ': ยังไม่ถูกบันทึกเป็น Won');
      await p.fill(D('bookingDate'), '31/02/2031'); await p.click('#save'); await wait(200); ok(await p.isVisible('#fm'), tag + ': Bookingdate ที่ไม่มีจริง บันทึกไม่ได้');
      // พิมพ์ผิดค้างไว้แล้วเปลี่ยนใจไม่ Won ต้องบันทึกได้
      await p.selectOption(F('probability'), '0.5'); ok(!(await p.isVisible('#bookBox')) && await p.evaluate(() => document.querySelector('#fm').checkValidity()), tag + ': เปลี่ยนใจไม่ Won วันที่ที่พิมพ์ผิดไม่กันการบันทึก');
      await p.selectOption(F('probability'), '1'); await p.fill(D('bookingDate'), '05/06/2031'); await p.screenshot({ path: `${SHOT}/booking-form-${un}.png` });
      await p.click('#save'); await p.waitForSelector('#fm', { state: 'detached' }); await wait(900);
      ok(db(`select probability || '|' || booking_date from public.prospects where id='${id}'`) === '1|2031-06-05', tag + ': บันทึก Won พร้อม Bookingdate');
      ok((await p.textContent(dev ? '#pcards' : '#tbl')).includes('05/06/2031'), tag + ': รายการแสดง Bookingdate');
      ok(await fits(p), tag + ': รายการไม่ล้นจอ');
      // ---------- กราฟในแท็บรายการทั้งหมด (ใต้สรุปรายเดือน) ----------
      const vis = async sel => { if (!(await p.isVisible(sel))) { await p.click('#ftoggle'); await wait(200); } };
      const pick = async (sel, v) => { await vis(sel); await p.selectOption(sel, v); await wait(900); };
      const pipe = () => p.$$eval('#pcharts .frow .vl b', e => e.reduce((a, x) => a + +x.textContent.replace(/,/g, ''), 0)), total = async () => +(await p.textContent('#scope')).match(/พบ (\d+)/)[1];
      ok(await bars(p) === '05/2031=2K' && await pipe() === 1, tag + ': กราฟเปลี่ยนตามช่องค้นหา และอัปเดตหลังบันทึกเคส');
      await vis('#clr'); await p.click('#clr'); await wait(1200);
      ok(await p.evaluate(() => { const o = [...document.querySelectorAll('#pview > *')], a = o.findIndex(x => x.querySelector('#monBody')), b = o.findIndex(x => x.id === 'pcharts'), c = o.findIndex(x => x.querySelector('#ptblWrap')); return a >= 0 && b === a + 1 && c === b + 1; }), tag + ': กราฟอยู่ต่อจากสรุปรายเดือน ก่อนตารางรายการ');
      ok((await p.textContent('#pcharts')).includes('Pipeline ตามสถานะ') && (await p.textContent('#pcharts')).includes('EST Premium รายเดือน') && (await bars(p)).split(',').length >= 2 && await pipe() === await total(), tag + ': แสดงทั้งสองกราฟ จำนวนดีลตรงกับรายการ');
      ok(await fits(p), tag + ': รายการพร้อมกราฟไม่ล้นจอ'); await p.screenshot({ path: `${SHOT}/list-charts-${un}.png`, fullPage: true });
      await pick('#filters [data-f="prob"]', '1'); ok(await pipe() === await total(), tag + ': กรอง Won กราฟตรงกับรายการ'); await pick('#filters [data-f="prob"]', 'All');
      await pick('#fEffY', '2031'); await pick('#fEffM', '5');
      ok(await bars(p) === '05/2031=2K' && await total() === 1 && await p.inputValue('#fEffY') === '2031' && await p.inputValue('#fEffM') === '5', tag + ': กรองปี 2031 เดือน พ.ค. ทั้งกราฟและรายการ');
      ok((await p.textContent('#scope')).includes('เฉพาะ Eff. Date พ.ค. 2031'), tag + ': บอกช่วงที่กรองอยู่');
      await p.click('#effClr'); await wait(1000); ok(!(await p.textContent('#scope')).includes('Eff. Date') && await p.inputValue('#fEffY') === 'All' && await p.inputValue('#fEffM') === 'All', tag + ': แสดงทุกช่วง ช่องตัวกรองกลับตาม');
      // ---------- ภาพรวม ----------
      await ptab(p, 'dash'); ok(!(await p.textContent('#pview')).includes('Pipeline ตามสถานะ') && !(await p.locator('.mchart').count()), tag + ': หน้าภาพรวมไม่มีกราฟแล้ว');
      await p.selectOption('#dYear', '2031'); await wait(700); await p.selectOption('#dMonth', '5'); await wait(700);
      ok((await p.textContent('.sumcards .card .v')) === '1', tag + ': การ์ดภาพรวมยังกรองปี/เดือนได้'); ok(await fits(p), tag + ': ภาพรวมไม่ล้นจอ');
      await p.screenshot({ path: `${SHOT}/dash-may-${un}.png`, fullPage: true });
      await p.click('[data-gol="overdue"]'); await wait(1200);
      ok((await p.textContent('#scope')).includes('เฉพาะ Eff. Date พ.ค. 2031') && await p.inputValue('#fEffM') === '5' && await pipe() === await total(), tag + ': กดการ์ดงานเลยกำหนด รายการและกราฟใช้ช่วงเดียวกัน');
      await p.click('#effClr'); await wait(900); await ptab(p, 'dash'); await p.click('#dClr'); await wait(700); ok(await p.inputValue('#dYear') === 'All', tag + ': ล้างตัวกรองวันที่');
      // ---------- Budget ของตัวเอง ----------
      db("update public.profiles set modules='{budget,prospect}' where username='" + un + "'");
      await go(p, 'budget'); await p.waitForSelector('#fYear, #bres'); await wait(500);
      const own = await p.evaluate(async () => { const r = await fetch('/api/bgt/performance?year=2031&month=5&period=month', { headers: { 'X-Requested-With': 'salesforce' } }); return (await r.json()).prem.budget; });
      ok(own === 2000, tag + ': Budget เดือน 5 = EST ของตัวเอง'); await p.context().close();
    }
    // ---------- ภาพรวมของคนที่เห็นหลายคน/หลายทีม: ตัวกรอง Team และตารางแยกตามทีม/เซลส์ต้องยังอยู่ ----------
    for (const [un, dev, many] of [['p13vp', null, true], ['p13admin', null, true], ['p13m', devices['iPhone 13'], false]]) {
      const v = await open(browser, un, dev); await go(v, 'prospect'); await ptab(v, 'dash');
      const heads = () => v.$$eval('#pview .box:not(#renewBox):not(#lostTo) table th', e => e.map(x => x.textContent).join('|')), tail = '|Deals|EST Premium|FC Premium|FC Comm.|Won|Win rate|เลยกำหนด';
      if (many) {
        ok((await v.textContent('#pview')).includes('แยกตามทีม') && await heads() === 'Team' + tail, un + ': ภาพรวมทุกทีม มีตารางแยกตามทีมครบทุกคอลัมน์');
        await v.selectOption('#dTeam', 'T13A'); await wait(900); ok(await v.inputValue('#dTeam') === 'T13A', un + ': ตัวกรอง Team ยังอยู่และเลือกได้');
      } else ok(!(await v.locator('#dTeam').count()), un + ': มีทีมเดียว ไม่ต้องมีตัวกรอง Team (เหมือนเดิม)');
      const names = await v.$$eval('#pview .box:not(#renewBox):not(#lostTo) table td:first-child', e => e.map(x => x.textContent).join(','));
      ok((await v.textContent('#pview')).includes('แยกตามเซลส์') && await heads() === 'Sales' + tail && names === 'P13 AM,P13 Rep', un + ': ตารางแยกตามเซลส์ครบทุกคอลัมน์');
      ok(!(await v.locator('.mchart').count()) && await v.locator('#dYear').count() === 1 && await fits(v), un + ': ย้ายออกเฉพาะกราฟ ตัวกรองปี/เดือนยังอยู่');
      await v.screenshot({ path: `${SHOT}/overview-${un}.png`, fullPage: true }); await v.context().close();
    }
    // ---------- หน้าตั้งเป้าของ M ----------
    db("delete from public.budget_ind_targets where year = 2031");
    const m = await open(browser, 'p13m'); await go(m, 'budget'); await m.click('#btabs [data-bt="target"]'); await m.waitForSelector('#tY');
    if (!(await m.$('#tY option[value="2031"], #tY option:text-is("2031")'))) await m.evaluate(() => { TG.year = 2031; return bTarget(); }); else await m.selectOption('#tY', '2031');
    await wait(800); await m.click('#tM [data-m="ind"]'); await wait(1000);
    const cell = (k, mo) => m.locator(`#tBody tr[data-row]:has(td.tgt-lbl:text("P13 AM")) .tgt-in[data-k="${k}"][data-m="${mo}"]`);
    const total = () => m.locator('#tBody table').first().locator('tr[data-row]:has(td.tgt-lbl:text("P13 AM")) .rt').textContent();
    ok(await cell('prem', 4).inputValue() === '' && await cell('prem', 4).getAttribute('placeholder') === '2,000', 'M: ช่องว่างแสดง EST อัตโนมัติ (ไม่ใช่ค่าที่ตั้ง)');
    const t0 = await total(); await m.screenshot({ path: SHOT + '/target-auto.png', fullPage: true });
    await cell('prem', 4).fill('9000'); const num = s => +s.replace(/,/g, '');
    ok(num(await total()) === num(t0) + 7000, 'M: พิมพ์ทับ ยอดรวมใช้ค่าที่ตั้งแทน EST');
    await m.click('#tSave'); await wait(1200);
    ok(db("select prem[5] || '|' || prem[1] from public.budget_ind_targets i join public.profiles p on p.id=i.member_id where p.username='p13am' and year=2031") === '9000|0', 'M: บันทึกเฉพาะเดือนที่ตั้ง EST ไม่ถูกบันทึกเป็นยอดตายตัว');
    ok(await cell('prem', 4).inputValue() === '9,000' && await total() !== t0, 'M: โหลดใหม่แล้วยอดที่ตั้งยังอยู่'); await m.screenshot({ path: SHOT + '/target-manual.png', fullPage: true });
    await cell('prem', 4).fill(''); await m.click('#tSave'); await wait(1200); ok(await total() === t0, 'M: ลบให้ว่างแล้วกลับไปใช้ EST');
    ok(errs.length === 0, 'ไม่มี error ใน console ' + errs.slice(0, 3).join(' | '));
  } catch (e) { results.push('CRASH: ' + e.message.split('\n').slice(0, 3).join(' ')); }
  console.log(results.join('\n')); await browser.close();
})();
