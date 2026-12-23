// E2E ทดสอบตัวนำเข้า Excel กับ fake-supabase (ในเครื่องเท่านั้น) -- ไฟล์ Excel สมมติจาก gen/mkxlsx.py, ผู้ใช้สมมติจาก test/phase5_test.sql
const { chromium, devices } = require('playwright');
const { execFileSync } = require('child_process');
const BASE = process.env.SF_BASE; // ตั้งโดย run-e2e.sh
const SHOT = process.argv[2] || '.';
const XL = process.argv[3];
const results = [];
const ok = (c, m) => { results.push((c ? 'PASS: ' : 'FAIL: ') + m); };
const wait = ms => new Promise(r => setTimeout(r, ms));
const db = q => execFileSync('psql', [process.env.SF_DB_URL, '-tAc', q]).toString().trim();

(async () => {
  const browser = await chromium.launch();
  const open = async (device) => {
    const ctx = await browser.newContext(device || { viewport: { width: 1400, height: 1000 } });
    const page = await ctx.newPage();
    const errs = [], bad = [], reqs = [];
    page.on('pageerror', e => errs.push('pageerror ' + e.message));
    page.on('console', m => { if (m.type() === 'error') errs.push('console ' + m.text()); });
    page.on('request', r => reqs.push({ url: r.url(), method: r.method(), ct: r.headers()['content-type'] || '', body: r.postDataBuffer() }));
    page.on('response', r => { if (r.url().includes('/rest/v1/') && r.status() >= 400) bad.push(r.status() + ' ' + r.url().split('/rest/v1/')[1]); });
    page.on('dialog', d => d.accept());
    await page.goto(BASE);
    await page.fill('#userTxt', 'p5ceo').catch(async () => { await page.selectOption('#userSel', '__other'); await page.fill('#userTxt', 'p5ceo'); });
    await page.fill('#pw', 'Passw0rd!x');
    await page.click('#loginBtn');
    await page.waitForSelector('#nav [data-go]', { timeout: 10000 });
    await page.click('#adminLink');
    await page.waitForSelector('#page .tabs [data-t="import"]');
    await page.click('#page .tabs [data-t="import"]');
    await page.waitForSelector('#iwFile', { timeout: 10000 });
    return { ctx, page, errs, bad, reqs };
  };
  const step = async (page, n) => { await page.waitForFunction(n => { const b = document.querySelector('#adm .tabs button.on'); return b && b.textContent.startsWith(n + '.'); }, n, { timeout: 10000 }); await wait(300); };
  const idle = async page => { await page.waitForFunction(() => !document.querySelector('#adm').textContent.includes('กำลังประมวลผล'), null, { timeout: 15000 }); await wait(300); };
  const next = async page => { await page.click('#adm [data-iw="next"]'); };

  const { ctx, page, errs, bad, reqs } = await open();
  ok((await page.textContent('#adm')).includes('ไฟล์ถูกอ่านในเบราว์เซอร์นี้เท่านั้น'), 'ข้อความ: อ่านไฟล์ในเบราว์เซอร์');

  // ไฟล์เสีย
  await page.setInputFiles('#iwFile', XL + '/broken.xlsx');
  await page.waitForFunction(() => document.querySelector('#iwMsg').textContent.includes('อ่านไฟล์ไม่ได้'), null, { timeout: 10000 });
  ok(true, 'ไฟล์เสีย → "' + (await page.textContent('#iwMsg')) + '"');
  ok(db("select result from audit_log where action='IMPORT_UPLOAD' order by id desc limit 1") === 'REJECTED', 'audit: IMPORT_UPLOAD REJECTED');

  // ===== Prospect =====
  await page.setInputFiles('#iwFile', XL + '/e2e-import.xlsx');
  await step(page, 2);
  const t2 = await page.textContent('#adm');
  ok(t2.includes('e2e-import.xlsx') && /Prospect 2027\s*7\s*14\s*Prospect/.test(t2) && /Budget 2032\s*4\s*16\s*Budget \(Jan–Dec\)/.test(t2), 'ขั้น 2: รายการ Sheet + เดาชนิด');
  ok(db("select detail from audit_log where action='IMPORT_UPLOAD' order by id desc limit 1").startsWith('2 sheets, '), 'audit: IMPORT_UPLOAD OK (2 sheets)');
  await page.screenshot({ path: SHOT + '/i2-sheets.png', fullPage: true });
  await next(page); await step(page, 3);
  ok(await page.inputValue('#iwHdr') === '3', 'ขั้น 3: เดาแถวหัวตาราง = 3');
  const pv = await page.textContent('#adm table');
  ok(pv.includes('E2E Alpha Co'), 'ขั้น 3: ตัวอย่างข้อมูล');
  { const t = await page.textContent('#adm'); ok(t.includes('10/03/2027') && t.includes('01/04/2027') && t.includes('150000') && !t.includes('46456'), 'ตัวอย่างข้อมูล: วันที่จาก Excel แสดง DD/MM/YYYY ตัวเลขอื่นไม่เปลี่ยน'); }
  await page.screenshot({ path: SHOT + '/i3-preview.png', fullPage: true });
  await next(page); await step(page, 4);
  ok(await page.inputValue('select[data-map="company"]') === 'C' && await page.inputValue('select[data-map="probability"]') === 'L' && await page.inputValue('select[data-map="insurerQuot"]') === 'K', 'ขั้น 4: แมปคอลัมน์อัตโนมัติ');
  await next(page); await step(page, 5); await idle(page);
  let t5 = await page.textContent('#adm');
  ok(t5.includes('อ่านแถวข้อมูล 4') && t5.includes('ผ่านการตรวจ 3') && t5.includes('อ่านไม่ผ่าน 1'), 'ขั้น 5: นับแถว');
  ok(t5.includes('มีชื่อเซลส์ที่ยังจับคู่ไม่ได้') && t5.includes('มีชื่อบริษัทประกันที่ต้องยืนยัน 1 ชื่อ') && t5.includes('Zeta Assurance'), 'ขั้น 5: ต้องยืนยันเซลส์ + บริษัทประกัน');
  ok(t5.includes('Products "XYZ" ไม่อยู่ในรายการ'), 'ขั้น 5: แสดงแถวที่อ่านไม่ผ่าน');
  await page.screenshot({ path: SHOT + '/i5-check.png', fullPage: true });
  await page.selectOption('select[data-own="e2e new seller"]', '__new__'); await idle(page);
  await page.click('#adm [data-iw="insfile"]'); await idle(page);
  await page.check('#iwSkipErr'); await idle(page);
  t5 = await page.textContent('#adm');
  ok(t5.includes('✓ ผ่านการตรวจ'), 'ขั้น 5: ผ่านการตรวจหลังยืนยัน');
  await next(page); await step(page, 6); await next(page); await step(page, 7);
  const t7 = await page.textContent('#adm');
  ok(/แถวที่จะเพิ่มใหม่\s*3/.test(t7) && t7.includes('E2E New Seller/T5A') && /ชื่อบริษัทประกันใหม่ที่จะเพิ่มในรายการ\s*1/.test(t7), 'ขั้น 7: สรุป (เพิ่ม 3 / บัญชีใหม่ / บริษัทประกันใหม่)');
  await next(page); await step(page, 8);
  ok(await page.isDisabled('#iwCommit'), 'ขั้น 8: ปุ่มนำเข้าปิดจนกว่าจะติ๊กยืนยัน');
  await page.check('#iwOk');
  await page.screenshot({ path: SHOT + '/i8-confirm.png', fullPage: true });
  await page.click('#iwCommit'); await step(page, 9);
  const t9 = await page.textContent('#adm');
  const bid = (t9.match(/batch #(\d+)/) || [])[1];
  ok(!!bid && /เพิ่มใหม่\s*3/.test(t9) && t9.includes('ไฟล์ต้นฉบับถูกทิ้งจากเบราว์เซอร์แล้ว'), 'ขั้น 9: นำเข้าสำเร็จ batch #' + bid);
  await page.screenshot({ path: SHOT + '/i9-result.png', fullPage: true });
  ok(db("select string_agg(company||':'||team||':'||month||':'||coalesce(to_char(eff_date,'YYYY-MM-DD'),'-')||':'||sales||':'||probability, ',' order by company) from prospects where company like 'E2E %'")
     === 'E2E Alpha Co:T5A:3:2027-03-10:P5 Sale One:0.5,E2E Beta Co:T5A:4:2027-04-01:E2E New Seller:0.25,E2E Gamma Co:T5B:5:2027-05-15:P5 Sale B:1', 'ฐานข้อมูล: ดีลที่นำเข้า (วันที่ Excel/ข้อความ)');
  ok(db("select array_to_string(insurer_quot, '/') from prospects where company='E2E Alpha Co'") === 'MTL/AIA', 'ฐานข้อมูล: Insurer-Quotations แยกตาม "/"');
  ok(db("select placeholder::text||active::text from profiles where name='E2E New Seller'") === 'truefalse', 'ฐานข้อมูล: บัญชีรอเปิดใช้');
  // ไฟล์ไม่ถูกส่งออกไป: ไม่มีคำขอใดเป็นไฟล์ zip/xlsx
  const uploads = reqs.filter(r => r.body && r.body.length >= 2 && r.body[0] === 0x50 && r.body[1] === 0x4B);
  const others = reqs.filter(r => !r.url.startsWith(BASE));
  ok(uploads.length === 0 && others.length === 0, 'ไม่มีการส่งไฟล์ .xlsx ออกจากเบราว์เซอร์ / ไม่มีคำขอไปที่อื่น');
  const big = Math.max(...reqs.filter(r => r.url.includes('import_commit')).map(r => r.body ? r.body.length : 0));
  ok(big > 0 && big < 8000, 'คำขอนำเข้าส่งเฉพาะค่าที่แมป (' + big + ' bytes)');

  // ย้อนการนำเข้าจากหน้าผลลัพธ์
  await page.click(`#adm [data-rb="${bid}"]`);
  await page.waitForSelector('#iwFile', { timeout: 10000 }); await wait(600);
  ok(db("select count(*) from prospects where company like 'E2E %'") === '0' && db("select count(*) from profiles where name='E2E New Seller'") === '0', 'ย้อนการนำเข้า: ลบดีล + บัญชีรอเปิดใช้');
  ok((await page.textContent('#adm')).includes('ย้อนแล้ว'), 'ประวัติการนำเข้าแสดง "ย้อนแล้ว"');

  // ===== Budget Target =====
  await page.setInputFiles('#iwFile', XL + '/e2e-import.xlsx');
  await step(page, 2);
  await page.check('input[name="sh"][value="Budget 2032"]'); await wait(300);
  ok(await page.inputValue('#iwKind') === 'target', 'Budget: เลือก Sheet → ชนิด Target');
  await page.fill('#iwYear', '2033'); await page.dispatchEvent('#iwYear', 'change');
  await next(page); await step(page, 3);
  ok(await page.inputValue('#iwHdr') === '1', 'Budget: แถวหัวตาราง = 1');
  await next(page); await step(page, 4);
  ok(await page.inputValue('select[data-map="m12"]') === 'O' && await page.inputValue('select[data-map="annual"]') === 'P' && await page.inputValue('select[data-map="biz"]') === 'C', 'Budget: แมปเดือน/Annual/ชนิดธุรกิจอัตโนมัติ');
  await next(page); await step(page, 5); await idle(page);
  let tb = await page.textContent('#adm');
  ok(tb.includes('T5A/Group EB/RW: รวมเดือน 6,000 vs Annual 6,500 (ต่าง 500)') && tb.includes('ข้ามแถว Total/Subtotal/Grand Total 1 แถว'), 'Budget: Annual ไม่ตรง + ข้ามแถว Total');
  await page.selectOption('#iwAnn', 'annual'); await idle(page);
  await next(page); await step(page, 6); await next(page); await step(page, 7); await next(page); await step(page, 8);
  await page.check('#iwOk'); await page.click('#iwCommit'); await step(page, 9);
  ok(db("select string_agg(biz||':'||prem[1]||':'||prem[12], ',' order by biz) from budget_targets where year=2033 and team='T5A'") === 'NB:1000:1000,RW:500:1000', 'Budget: นำเข้าเป้า (ยึด Annual → ส่วนต่างไปเดือน ธ.ค.)');
  await page.screenshot({ path: SHOT + '/i9-budget.png', fullPage: true });

  // ยกเลิกระหว่างทาง
  await page.click('#adm [data-iw="again"]'); await page.waitForSelector('#iwFile');
  await page.setInputFiles('#iwFile', XL + '/e2e-import.xlsx'); await step(page, 2);
  await page.click('#adm [data-iw="cancel"]'); await page.waitForSelector('#iwFile'); await wait(500);
  ok(db("select target||' '||result from audit_log where action='IMPORT_CANCEL' order by id desc limit 1") === 'e2e-import.xlsx OK', 'ยกเลิก: audit IMPORT_CANCEL');

  ok(errs.length === 0, 'ไม่มี JavaScript error (' + errs.join(' | ') + ')');
  ok(bad.length === 0, 'ไม่มีคำขอล้มเหลว (' + bad.join(' | ') + ')');
  await ctx.close();

  // มือถือ
  const m = await open(devices['iPhone 13']);
  await m.page.setInputFiles('#iwFile', XL + '/e2e-import.xlsx'); await step(m.page, 2);
  await m.page.screenshot({ path: SHOT + '/i-mobile.png', fullPage: true });
  ok(m.errs.length === 0 && m.bad.length === 0, 'มือถือ: อัปโหลด/ขั้น 2 ไม่มี error (' + m.errs.concat(m.bad).join(' | ') + ')');
  await m.ctx.close();

  await browser.close();
  console.log(results.join('\n'));
  console.log('---- ' + results.filter(x => x.startsWith('PASS')).length + ' pass / ' + results.filter(x => x.startsWith('FAIL')).length + ' fail');
})().catch(e => { console.log(results.join('\n')); console.log('CRASH ' + e.stack); process.exit(1); });
