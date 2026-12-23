// E2E ทดสอบแท็บ "ทีมและลูกทีม" + ปุ่มโอนดีล กับ fake-supabase (ในเครื่องเท่านั้น) -- ข้อมูลสมมติจาก test/phase4_test.sql
const { chromium, devices } = require('playwright');
const BASE = process.env.SF_BASE; // ตั้งโดย run-e2e.sh
const SHOT = process.argv[2] || '.';
const results = [];
const ok = (c, m) => { results.push((c ? 'PASS: ' : 'FAIL: ') + m); };
const wait = ms => new Promise(r => setTimeout(r, ms));
const ym = (d) => d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0');

(async () => {
  const browser = await chromium.launch();
  const run = async (opts) => {
    const ctx = await browser.newContext(opts.device || { viewport: { width: 1400, height: 1000 } });
    const page = await ctx.newPage();
    const errs = [], bad = [], prompts = [];
    page.on('pageerror', e => errs.push('pageerror ' + e.message));
    page.on('console', m => { if (m.type() === 'error' && !/status of 4(00|09)/.test(m.text())) errs.push('console ' + m.text()); });
    page.on('response', r => { if (r.url().includes('/rest/v1/') && r.status() >= 400) bad.push(r.status() + ' ' + r.url().split('/rest/v1/')[1]); });
    page.on('dialog', d => { if (d.type() === 'prompt') d.accept(prompts.length ? prompts.shift() : d.defaultValue()); else d.accept(); });
    await page.goto(BASE);
    await page.fill('#userTxt', 'p4ceo').catch(async () => { await page.selectOption('#userSel', '__other'); await page.fill('#userTxt', 'p4ceo'); });
    await page.fill('#pw', 'Passw0rd!x');
    await page.click('#loginBtn');
    await page.waitForSelector('#nav [data-go]', { timeout: 10000 });
    await page.click('#adminLink');
    await page.waitForSelector('#page .tabs [data-t="teams"]');
    await page.click('#page .tabs [data-t="teams"]');
    await page.waitForSelector('#mvUser', { timeout: 10000 });
    await wait(500);
    return { ctx, page, errs, bad, prompts };
  };
  const my = m => m.slice(5) + '/' + m.slice(0, 4); const now = new Date(); const cur = ym(now); const fut = (now.getFullYear() + 2) + '-05';

  const { ctx, page, errs, bad, prompts } = await run({});
  const reload = async () => { await page.waitForSelector('#mvUser'); await wait(900); };
  ok((await page.textContent('#adm')).includes('เดือนปัจจุบัน ' + my(cur)), 'แสดงเดือนปัจจุบัน ' + cur);
  ok((await page.textContent('#adm')).includes('การย้ายล่วงหน้าที่ยังไม่มีผล (0)'), 'เริ่มต้นไม่มีการย้ายที่รอมีผล');
  await page.screenshot({ path: SHOT + '/t-teams.png', fullPage: true });

  // เรียงลำดับ: เลื่อนทีมแรกลง
  const first = await page.getAttribute('#adm table tr[data-t]', 'data-t');
  await page.click('#adm [data-dn="0"]'); await reload();
  const ids = await page.$$eval('#adm table tr[data-t]', r => r.map(x => x.dataset.t));
  ok(ids[1] === first && ids[0] !== first, 'เรียงลำดับ: ทีมแรกเลื่อนลง 1 ตำแหน่ง (' + ids.slice(0, 3) + ')');
  await page.click('#adm [data-up="1"]'); await reload();
  ok((await page.getAttribute('#adm table tr[data-t]', 'data-t')) === first, 'เรียงลำดับ: เลื่อนกลับได้');

  // ย้ายล่วงหน้า (มีดีลเปิด -> ต้องเลือกวิธีจัดการ)
  await page.selectOption('#mvUser', 'p4a2'); await wait(300);
  ok((await page.textContent('#mvDeals')).includes('มีดีลที่ยังเปิดอยู่ 1 รายการ'), 'ย้าย: แสดงตัวเลือกจัดการดีลเปิด');
  await page.check('[name=dm][value=follow]');
  await page.selectOption('#mvTeam', 'T4E');
  await page.selectOption('#mvEff', fut);
  await page.fill('#mvReason', 'ปรับโครงสร้างทีม');
  await page.click('#mvPrev'); await wait(1000);
  const sum = await page.textContent('#mvOut');
  ok(sum.includes('ย้าย P4 Sale A2 จาก T4A → T4E มีผล ' + my(fut)) && sum.includes('ย้ายตามคน') && sum.includes('ตั้งล่วงหน้า'), 'ย้าย: ดูสรุปก่อนยืนยัน (' + sum + ')');
  ok(!(await page.isDisabled('#mvGo')), 'ย้าย: ปุ่มยืนยันเปิดหลังดูสรุป');
  await page.screenshot({ path: SHOT + '/t-move-preview.png', fullPage: true });
  await page.click('#mvGo'); await reload();
  let txt = await page.textContent('#adm');
  ok(txt.includes('การย้ายล่วงหน้าที่ยังไม่มีผล (1)') && txt.includes(my(fut)), 'ย้าย: รายการรอมีผลแสดงในตาราง');
  await page.screenshot({ path: SHOT + '/t-move-pending.png', fullPage: true });
  await page.click('#adm [data-cancel]'); await reload();
  ok((await page.textContent('#adm')).includes('การย้ายล่วงหน้าที่ยังไม่มีผล (0)'), 'ยกเลิกการย้ายล่วงหน้าได้');

  // ย้ายทันที (ไม่มีดีลเปิด)
  await page.selectOption('#mvUser', 'p4a4'); await wait(300);
  ok((await page.textContent('#mvDeals')).includes('ไม่มีดีลที่ยังเปิดอยู่'), 'ย้าย: ไม่มีดีลเปิดไม่ต้องเลือก');
  await page.selectOption('#mvTeam', 'T4F'); await page.selectOption('#mvEff', cur); await page.fill('#mvReason', 'ย้ายด่วน');
  await page.click('#mvPrev'); await wait(1000);
  await page.click('#mvGo'); await reload();
  const rowF = await page.textContent('#adm tr[data-t="P4F"]');
  ok(rowF.includes('P4 Sale A4'), 'ย้ายทันที: P4 Sale A4 อยู่ในทีม T4F แล้ว');
  // ข้อผิดพลาดจากฐานข้อมูลแสดงบนหน้าจอ
  await page.selectOption('#mvUser', 'p4a4'); await wait(300);
  await page.selectOption('#mvTeam', 'T4E'); await page.selectOption('#mvEff', cur); await page.fill('#mvReason', 'กลับ');
  await page.click('#mvPrev'); await wait(1000);
  ok((await page.textContent('#mvOut')).includes('เดือนที่มีผลต้องหลังเดือนที่เริ่มอยู่ทีมปัจจุบัน (' + my(cur) + ')'), 'ย้าย: ข้อความข้อผิดพลาดแสดงบนหน้าจอ');

  // เปลี่ยน Manager
  await page.selectOption('#mgTeam', 'P4F'); await wait(200);
  await page.selectOption('#mgUser', 'p4a4'); await page.fill('#mgReason', 'ทดสอบ');
  await page.click('#mgGo'); await wait(1000);
  ok((await page.textContent('#mgOut')).includes('เดือนที่มีผลต้องหลังเดือนที่ P4 Sale A4 เข้าทีม'), 'Manager: ข้อผิดพลาดแสดงบนหน้าจอ');
  await page.selectOption('#mgTeam', 'P4A'); await wait(200);
  await page.selectOption('#mgUser', 'p4a2'); await page.fill('#mgReason', 'ปรับตำแหน่ง');
  await page.click('#mgGo'); await reload();
  ok((await page.textContent('#adm tr[data-t="P4A"]')).includes('P4 Sale A2'), 'Manager: ทีม T4A แสดง Manager ใหม่ P4 Sale A2');
  await page.click('#adm details summary'); await wait(300);
  txt = await page.textContent('#adm details');
  ok(txt.includes('AM / Sale Rep.') && txt.includes('P4 Sale A2') && txt.includes('ปัจจุบัน'), 'ประวัติสมาชิก/Manager แสดงในตาราง');
  await page.screenshot({ path: SHOT + '/t-after.png', fullPage: true });

  // โอนดีลจากหน้าผู้ใช้
  await page.click('#page .tabs [data-t="users"]');
  await page.waitForSelector('#adm [data-td="p4c1"]', { timeout: 10000 });
  prompts.push('p4b1', 'ลาออก');
  await page.click('#adm [data-td="p4c1"]'); await wait(1500);
  ok((await page.textContent('#admToast')).includes('โอน 2 ดีลแล้ว'), 'โอนดีล: ' + (await page.textContent('#admToast')));
  ok(await page.locator('#adm [data-td="p4c1"]').count() === 0, 'โอนดีล: ปุ่มโอนดีลของ p4c1 หายไป (ไม่มีดีลเปิดแล้ว)');
  // Audit log
  await page.click('#page .tabs [data-t="audit"]'); await wait(1500);
  txt = await page.textContent('#adm');
  ok(['TEAM_TRANSFER', 'TEAM_MOVE_CANCEL', 'TEAM_MANAGER', 'TEAM_REORDER', 'TRANSFER_DEALS'].every(a => txt.includes(a)), 'Audit log มีทุกการกระทำของระยะที่ 4');
  ok(errs.length === 0, 'ไม่มี JavaScript error ' + errs.join(' | '));
  results.push('INFO: RPC ที่ได้ 4xx/5xx = ' + JSON.stringify(bad));
  await ctx.close();

  // มือถือ
  const m = await run({ device: devices['iPhone 13'] });
  await m.page.screenshot({ path: SHOT + '/t-mobile.png', fullPage: true });
  ok(m.errs.length === 0, 'มือถือ: ไม่มี JavaScript error ' + m.errs.join(' | '));
  await m.ctx.close();
  await browser.close();
  console.log(results.join('\n'));
})().catch(e => { console.log(results.join('\n')); console.log('CRASH ' + e.stack); process.exit(1); });
