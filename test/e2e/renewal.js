// E2E ระยะที่ 14: ต่ออายุ / ไม่ต่ออายุ, Pop up เมื่อแก้ปี, งานตามกลับ, สรุปการต่ออายุ (ข้อมูลสมมติ ผู้ใช้จาก phase14_test.sql)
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
const fits = p => p.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1);
const F = n => `#fm [name=${n}]`, D = n => `#fm [data-dt=${n}]`, L = n => `#lf [name=${n}]`, LD = n => `#lf [data-dt=${n}]`;
const row = id => db(`select md5(p::text) from public.prospects p where id='${id}'`), kid = id => db(`select id from public.prospects where renewed_from='${id}'`);
const closed = async p => { await p.waitForSelector('.modalbg', { state: 'detached' }); await wait(900); };
let seq = 991000;
const mk = (co, un, prob, eff, x = '') => { const id = 'E' + (++seq);
  db(`insert into public.prospects(id,seq,team,company,company_en,tel,products,status,sales,owner_id,probability,est_premium,comm_pct,eff_date,insurer,booking_date,remark,month) select '${id}',${seq},'T14A','${co}','${co} EN','02-000-0000','Group EB','Renew Business',name,id,${prob},5000,0.1,'${eff}',${prob === 1 ? "'AIA','2032-01-01'" : 'null,null'},'บันทึกเดิม','5' from public.profiles where username='${un}'`);
  if (x) db(`update public.prospects set ${x} where id='${id}'`); return id; };
(async () => {
  const browser = await chromium.launch();
  try {
    for (const [un, dev] of [['p14am', null], ['p14rep', devices['iPhone 13']]]) {
      const tag = un + (dev ? ' (มือถือ)' : ''), box = dev ? '#pcards' : '#tbl';
      const A = mk('E14 ต่อ ' + un, un, 1, '2032-05-10'), B = mk('E14 หลุด ' + un, un, 1, '2032-06-20'), C = mk('E14 แก้ปี ' + un, un, 0.5, '2032-07-01'), N = mk('E14 ไม่มีวัน ' + un, un, 0.5, '2032-01-01', 'eff_date=null');
      const p = await open(browser, un, dev); await go(p, 'prospect'); await ptab(p, 'list');
      const find = async co => { if (!(await p.isVisible('[data-f="q"]'))) { await p.click('#ftoggle'); await wait(200); } await p.fill('[data-f="q"]', co); await wait(1100); };
      // ---------- ต่ออายุ ----------
      await find('E14 ไม่มีวัน ' + un); ok(!(await p.locator(`${box} [data-renew]`).count()), tag + ': เคสที่ไม่มี Eff. Date ไม่มีปุ่มต่ออายุ');
      await find('E14 ต่อ ' + un); ok(await fits(p), tag + ': รายการพร้อมปุ่มใหม่ไม่ล้นจอ'); await p.screenshot({ path: `${SHOT}/list-${un}.png` });
      let h = row(A); await p.click(`${box} [data-renew="${A}"]`); await p.waitForSelector('#fm');
      ok(await p.inputValue(D('effDate')) === '10/05/2033' && await p.inputValue(F('company')) === 'E14 ต่อ ' + un && await p.inputValue(F('estPremium')) === '5000' && await p.inputValue(F('probability')) === '0.25' && await p.inputValue(F('remark')) === '', tag + ': ฟอร์มต่ออายุเติมข้อมูลเดิม เลื่อน Eff. Date ไปอีกปี');
      ok((await p.textContent('.modal h2')).includes('เป็นเคสปี 2033') && !(await p.locator('#openNote').count()) && !(await p.locator('#rcal').count()), tag + ': หัวฟอร์มบอกว่าเป็นเคสใหม่'); await p.screenshot({ path: `${SHOT}/renew-form-${un}.png` });
      await p.fill(D('effDate'), '10/05/2032'); await p.click('#save'); await wait(700); ok((await p.textContent('#fe')).includes('ต้องอยู่หลังปี 2032') && !kid(A), tag + ': ใส่ปีเดิม บันทึกไม่ได้');
      await p.fill(D('effDate'), '10/05/2033'); await p.fill(F('estPremium'), '5500'); await p.click('#save'); await closed(p);
      const A2 = kid(A); ok(db(`select est_premium||'|'||eff_date||'|'||probability from public.prospects where id='${A2}'`) === '5500|2033-05-10|0.25' && row(A) === h, tag + ': ได้เคสใหม่ เคสเดิมไม่เปลี่ยน ไม่ถามเรื่องบริษัทซ้ำ');
      const t = await p.textContent(box); ok(t.includes('เคสปีถัดไป: ' + A2) && t.includes('ต่อจากเคส ' + A) && !(await p.locator(`${box} [data-renew="${A}"]`).count()), tag + ': รายการบอกเคสที่เชื่อมกัน และไม่มีปุ่มต่อซ้ำ');
      await p.click(`${box} [data-edit="${A}"]`); await p.waitForSelector('.rnbar'); ok((await p.textContent('.rnbar')).includes(A2), tag + ': ฟอร์มเคสเดิมบอกเคสปีถัดไป'); await p.click('#cancel');
      // ---------- ไม่ต่ออายุ ----------
      await find('E14 หลุด ' + un); h = row(B); await p.click(`${box} [data-norenew="${B}"]`); await p.waitForSelector('#lf');
      await p.click('#lfOk'); ok((await p.textContent('#alertBg')).includes('เลือกเหตุผล'), tag + ': ไม่เลือกเหตุผล มี Pop up'); await p.click('#alertOk');
      await p.selectOption(L('reason'), 'อื่นๆ'); await p.click('#lfOk'); ok((await p.textContent('#alertBg')).includes('ต้องระบุด้วย'), tag + ': อื่นๆ ต้องระบุ'); await p.click('#alertOk');
      await p.selectOption(L('reason'), 'เลือก Broker/เจ้าอื่น'); ok(!(await p.isVisible('#lfNote')), tag + ': เปลี่ยนเหตุผลแล้วช่องระบุหายไป');
      await p.fill(L('lostTo'), 'Broker <b>สมมติ</b>'); const wb = await p.evaluate(() => { const [y, m, d] = addDays(3).split('-'); return d + '/' + m + '/' + y; }); await p.fill(LD('winbackDate'), wb);
      await p.screenshot({ path: `${SHOT}/lost-form-${un}.png` }); ok(await fits(p), tag + ': หน้าต่างไม่ต่ออายุไม่ล้นจอ'); await p.click('#lfOk'); await closed(p);
      const B2 = kid(B); ok(db(`select probability||'|'||reason||'|'||lost_to||'|'||eff_date from public.prospects where id='${B2}'`) === '0|เลือก Broker/เจ้าอื่น|Broker <b>สมมติ</b>|2033-06-20' && row(B) === h, tag + ': เคสปีใหม่เป็น Lose เคสเดิมยัง Won');
      ok((await p.textContent(box)).includes('ย้ายไป: Broker <b>สมมติ</b>') && (await p.textContent(box)).includes('ตามกลับ ' + wb), tag + ': รายการแสดง Broker และวันตามกลับ');
      // ---------- แก้ปีในเคสเดิม ----------
      await find('E14 แก้ปี ' + un); h = row(C); await p.click(`${box} [data-norenew="${C}"]`); await p.waitForSelector('#lf');
      ok((await p.textContent('#openNote')).includes('ให้กดยกเลิก แล้วเปลี่ยนเคสนั้นเป็น 0% (Lose)'), tag + ': เคสยังไม่ปิด มีคำเตือนก่อนกดไม่ต่ออายุ'); await p.screenshot({ path: `${SHOT}/open-note-${un}.png` }); await p.click('#lfNo');
 const ed = async (d, prem) => { await p.click(`${box} [data-edit="${C}"]`); await p.waitForSelector('#fm'); await p.fill(D('effDate'), d); if (prem) await p.fill(F('estPremium'), prem); await p.click('#save'); await wait(700); };
      await ed('01/07/2033', '7777'); ok((await p.textContent('#yearBg')).includes('จาก 2032 เป็น 2033') && row(C) === h, tag + ': แก้ปีแล้วมี Pop up ถาม ยังไม่บันทึก'); await p.screenshot({ path: `${SHOT}/year-popup-${un}.png` });
      await p.click('#yrNo'); ok(await p.isVisible('#fm') && await p.inputValue(F('estPremium')) === '7777', tag + ': ยกเลิก กลับมาที่ฟอร์มข้อมูลไม่หาย');
      await p.click('#save'); await p.click('#yrNew'); await wait(400); ok((await p.textContent('.modal h2')).includes('ต่อจากเคส ' + C) && await p.inputValue(F('estPremium')) === '7777' && await p.inputValue(D('effDate')) === '01/07/2033', tag + ': เลือกต่ออายุ ได้ฟอร์มเคสใหม่พร้อมค่าที่แก้ไว้');
      await p.click('#save'); await closed(p); ok(row(C) === h && db(`select est_premium from public.prospects where renewed_from='${C}'`) === '7777', tag + ': เคสปีเดิมและยอดเดิมไม่เปลี่ยน');
      await ed('01/07/2034'); ok(!(await p.locator('#yrNew').count()) && (await p.textContent('#yearBg')).includes(kid(C)), tag + ': มีเคสปีถัดไปแล้ว ไม่ให้ต่อซ้ำ'); await p.click('#yrFix'); await closed(p);
      ok(db(`select eff_date from public.prospects where id='${C}'`) === '2034-07-01', tag + ': เลือกใส่ปีผิด แก้ในเคสเดิมได้');
      await ed('15/08/2034'); await closed(p); ok(db(`select eff_date from public.prospects where id='${C}'`) === '2034-08-15', tag + ': แก้วันในปีเดิม ไม่มี Pop up');
      // ---------- งานวันนี้ ----------
      await ptab(p, 'today'); const wbc = `.tk.wb:has([data-edit="${B2}"])`; ok((await p.textContent(wbc)).includes('Broker <b>สมมติ</b>') && (await p.textContent('.tkh.wb')).includes('ถึงเวลาตามลูกค้ากลับ'), tag + ': ขึ้นในงานวันนี้'); ok(await fits(p), tag + ': งานวันนี้ไม่ล้นจอ');
      await p.locator(wbc).scrollIntoViewIfNeeded(); await p.screenshot({ path: `${SHOT}/today-${un}.png` });
      if (dev) { await p.click(wbc + ' [data-wbz="30"]'); await wait(1200); ok(!(await p.locator(wbc).count()) && db(`select winback_date - public._today() from public.prospects where id='${B2}'`) === '30' && db(`select lost_to from public.prospects where id='${B2}'`) !== '', tag + ': เลื่อนวันตามกลับ +30 ข้อมูลอื่นไม่หาย'); }
      else { await p.click(wbc + ' [data-renew]'); await p.waitForSelector('#fm'); ok(await p.inputValue(F('status')) === 'New Business' && await p.inputValue(D('effDate')) === '20/06/2034', tag + ': เสนอใหม่ปีถัดไป เป็น New Business'); await p.click('#save'); await closed(p); ok(kid(B2) !== '' && !(await p.locator(wbc).count()), tag + ': เสนอใหม่แล้วหายจากงานตามกลับ'); }
      // ---------- ภาพรวม ----------
      await ptab(p, 'dash'); await p.selectOption('#dYear', '2033'); await wait(900); ok((await p.textContent('#renewBox')).includes('อัตราต่ออายุ') && (await p.textContent('#lostWhy')).includes('เลือก Broker/เจ้าอื่น') && (await p.textContent('#lostTo')).includes('Broker <b>สมมติ</b>'), tag + ': ภาพรวมมีสรุปการต่ออายุ เหตุผล และ Broker');
      ok(await fits(p), tag + ': ภาพรวมไม่ล้นจอ'); await p.screenshot({ path: `${SHOT}/dash-${un}.png`, fullPage: true }); await p.context().close();
    }
    for (const un of ['p14vp', 'p14m', 'p14admin']) {
      const v = await open(browser, un); await go(v, 'prospect'); await ptab(v, 'dash'); if (un !== 'p14m') { await v.selectOption('#dTeam', 'T14A'); await wait(900); } await v.selectOption('#dYear', '2033'); await wait(900);
      const c = await v.$$eval('#renewBox tr', e => e.slice(1).map(x => [...x.cells].map(y => y.textContent.replace(/,/g, '')))), tot = c.pop();
      ok(c.length >= 2 && [1, 2, 3, 5, 6].every(i => c.reduce((a, x) => a + +x[i], 0) === +tot[i]) && await v.textContent('#pview').then(x => x.includes('แยกตามเซลส์')), un + ': แยกตามเซลส์ ผลรวมตรงกับแถวรวม และตารางเดิมยังอยู่'); await v.screenshot({ path: `${SHOT}/dash-${un}.png`, fullPage: true }); await v.context().close();
    }
    const x = await open(browser, 'p14mb'); await go(x, 'prospect'); await ptab(x, 'dash'); ok(!(await x.locator('#renewBox').count()), 'ไม่มีเคส Renew: ไม่แสดงกล่องเปล่า');
    ok(errs.length === 0, 'ไม่มี error ใน console ' + errs.slice(0, 3).join(' | '));
  } catch (e) { results.push('CRASH: ' + e.message.split('\n').slice(0, 3).join(' ')); }
  console.log(results.join('\n')); await browser.close();
})();
