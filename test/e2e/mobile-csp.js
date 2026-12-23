// E2E ระยะที่ 6: CSP, กันการฝังในกรอบ, สำรองข้อมูล, ทุกหน้าบนมือถือ (ในเครื่องเท่านั้น ข้อมูลสมมติจาก test/*_test.sql)
const { chromium, devices } = require('playwright');
const fs = require('fs');
const BASE = process.env.SF_BASE; // ตั้งโดย run-e2e.sh
const SHOT = process.argv[2] || '.';
const results = [];
const ok = (c, m) => results.push((c ? 'PASS: ' : 'FAIL: ') + m);
const wait = ms => new Promise(r => setTimeout(r, ms));

async function open(browser, user, device) {
  const ctx = await browser.newContext({ acceptDownloads: true, ...device });
  await ctx.addInitScript(() => { window.__csp = []; document.addEventListener('securitypolicyviolation', e => window.__csp.push(e.violatedDirective + ' ' + e.blockedURI)); });
  const page = await ctx.newPage();
  const errs = [], bad = [], s4 = [];
  page.on('pageerror', e => errs.push('pageerror ' + e.message));
  page.on('console', m => { if (m.type() === 'error' && !m.text().includes('reference-2027')) errs.push('console ' + m.text()); });
  page.on('response', r => { if (r.status() >= 400 && !r.url().endsWith('/x')) (r.status()>=500?bad:s4).push(r.status() + ' ' + r.request().method() + ' ' + r.url().replace(BASE.slice(0, -1),'')); });
  page.on('dialog', d => d.dismiss());
  await page.goto(BASE);
  await page.fill('#userTxt', user).catch(async () => { await page.selectOption('#userSel', '__other'); await page.fill('#userTxt', user); });
  await page.fill('#pw', 'Passw0rd!x');
  await page.click('#loginBtn');
  await page.waitForSelector('#nav [data-go]', { timeout: 15000 });
  await wait(1000);
  page.on('requestfailed', r => errs.push('reqfail ' + r.url())); return { ctx, page, errs, bad, s4 };
}
const overflow = page => page.evaluate(() => {
  const w = document.documentElement.clientWidth, sw = document.documentElement.scrollWidth;
  const wide = [...document.querySelectorAll('#page *')].filter(e => { const r = e.getBoundingClientRect(); if (r.width === 0 || r.right <= w + 1) return false;
    for (let p = e.parentElement; p && p !== document.body; p = p.parentElement) { const ox = getComputedStyle(p).overflowX; if (ox === 'auto' || ox === 'scroll' || ox === 'hidden') return false; } return true; })
    .slice(0, 3).map(e => e.tagName + '.' + e.className + '#' + e.id + ' ' + Math.round(e.getBoundingClientRect().right));
  return { w, sw, wide };
});
async function visitAll(page, tag, dev) {
  const navs = await page.$$eval('#nav [data-go]', b => b.map(x => x.dataset.go));
  const admin = await page.$eval('#adminLink', e => !e.classList.contains('hide')).catch(() => false);
  const visits = [];
  for (const n of [...navs, ...(admin ? ['admin'] : [])]) {
    await page.evaluate(n => n === 'admin' ? document.querySelector('#adminLink').click() : document.querySelector(`#nav [data-go="${n}"]`).click(), n);
    await wait(1500);
    const sel = n === 'budget' ? '#btabs [data-bt]' : n === 'prospect' ? '#ptabs [data-pt]' : '.tabs [data-t]';
    const tabs = await page.$$eval(sel, b => b.map(x => x.dataset.bt || x.dataset.pt || x.dataset.t));
    for (const t of tabs) {
      await page.evaluate(([s, t]) => [...document.querySelectorAll(s)].find(x => (x.dataset.bt || x.dataset.pt || x.dataset.t) === t).click(), [sel, t]);
      await wait(1300);
      const o = await overflow(page);
      visits.push(`${n}/${t}`);
      ok(o.sw <= o.w + 1 && o.wide.length === 0, `${tag} ${dev}: ${n}/${t} ไม่ล้นจอแนวนอน (กว้าง ${o.w}, เนื้อหา ${o.sw}) ${o.wide.join(' | ')}`);
      await page.screenshot({ path: `${SHOT}/${tag}-${dev}-${n}-${t}.png`, fullPage: true });
    }
  }
  return visits;
}

(async () => {
  const browser = await chromium.launch();
  const phones = { iphoneSE: devices['iPhone SE'], pixel5: devices['Pixel 5'] };

  // ---- CSP: หน้าเว็บมีนโยบาย และสคริปต์ที่ถูกฉีดเข้ามาไม่ทำงาน ----
  {
    const s = await open(browser, 'p6ceo', { viewport: { width: 1300, height: 900 } });
    const meta = await s.page.$eval('meta[http-equiv="Content-Security-Policy"]', m => m.content);
    ok(meta.includes("script-src 'self'") && !meta.includes("script-src 'self' 'unsafe-inline'"), 'CSP: ห้ามสคริปต์ inline');
    ok(await s.page.$$eval('script:not([src])', x => x.length) === 0, 'CSP: index.html ไม่มีสคริปต์ inline เหลือ');
    const ran = await s.page.evaluate(async () => { window.__x = 0; const d = document.createElement('div'); d.innerHTML = '<img src="x" onerror="window.__x=1">';
      document.body.appendChild(d); const sc = document.createElement('script'); sc.textContent = 'window.__x=2'; document.body.appendChild(sc); await new Promise(r => setTimeout(r, 500)); return window.__x; });
    ok(ran === 0, 'CSP: สคริปต์/handler ที่ถูกฉีดเข้าหน้าไม่ทำงาน');
    const ext = await s.page.evaluate(async () => { try { await fetch('https://example.com/'); return 'sent'; } catch { return 'blocked'; } });
    ok(ext === 'blocked', 'CSP: ส่งคำขอไปโดเมนอื่น (นอกจาก Supabase) ไม่ได้');
    // สำรองข้อมูล (CEO)
    await s.page.evaluate(() => document.querySelector('#adminLink').click()); await wait(1200);
    await s.page.click('.tabs [data-t="audit"]'); await wait(1200);
    const [dl] = await Promise.all([s.page.waitForEvent('download', { timeout: 15000 }), s.page.click('#bkDl')]);
    const f = SHOT + '/backup-test.json'; await dl.saveAs(f);
    const j = JSON.parse(fs.readFileSync(f, 'utf8'));
    ok(/^salesforce-backup-\d\d-\d\d-\d{4}-\d{4}\.json$/.test(dl.suggestedFilename()), 'สำรองข้อมูล: ดาวน์โหลดไฟล์ ' + dl.suggestedFilename());
    ok(j.format === 'salesforce-backup' && j.tables.prospects.length === j.rows.prospects && j.rows.prospects > 0 && j.tables.profiles.length > 0, `สำรองข้อมูล: ไฟล์มีข้อมูล (ดีล ${j.rows.prospects}, ผู้ใช้ ${j.rows.profiles})`);
    ok(!JSON.stringify(j).includes('encrypted_password'), 'สำรองข้อมูล: ไม่มีรหัสผ่าน');
    await wait(500);
    ok((await s.page.textContent('#bkMsg')).startsWith('ดาวน์โหลดแล้ว'), 'สำรองข้อมูล: ข้อความยืนยัน (' + (await s.page.textContent('#bkMsg')) + ')');
    await s.page.click('.tabs [data-t="audit"]'); await wait(1200);
    ok((await s.page.textContent('#adm')).includes('BACKUP'), 'สำรองข้อมูล: แสดงใน Audit log');
    fs.unlinkSync(f);
    const csp = await s.page.evaluate(() => window.__csp);
    ok(csp.every(v => v.includes('inline') || v.startsWith('connect-src https://example.com')), 'CSP: ใช้งานปกติไม่ถูกบล็อก ' + JSON.stringify(csp));
    ok(s.errs.filter(e => !e.includes('Content Security Policy') && !e.includes('example.com') && !e.includes('404')).length === 0, 'CEO desktop: ไม่มี JavaScript error ' + JSON.stringify(s.errs.map(e=>e.slice(0,90))));
    await s.ctx.close();
  }
  // Manager ไม่เห็นปุ่มสำรองข้อมูล (p5ceo มี admin; ใช้ Manager ที่มี admin ไม่มีในข้อมูลทดสอบ -> ตรวจที่ CEO ไม่มี admin ไม่ได้เข้าเมนูอยู่แล้ว)
  // ---- กันการฝังในกรอบ ----
  {
    const ctx = await browser.newContext(); const page = await ctx.newPage();
    await page.goto(BASE + 'nonexistent-for-frame-test');
    await page.setContent(`<iframe id="f" src="${BASE}" width="800" height="600"></iframe>`);
    await wait(2500);
    const txt = await page.frames()[1]?.evaluate(() => document.body?.innerText || '').catch(e => 'err ' + e.message);
    ok((txt || '').includes('เปิดหน้านี้ในกรอบของเว็บอื่นไม่ได้'), 'กันการฝังในกรอบของเว็บอื่น (' + (txt || '').slice(0, 40) + ')');
    await ctx.close();
  }
  // ---- มือถือทุกหน้า ----
  for (const [user, tag] of [['p3ceo', 'ceo'], ['p3ma', 'mgr'], ['p3a1', 'mem']]) {
    for (const [dev, d] of Object.entries(phones)) {
      const s = await open(browser, user, d);
      const menuVisible = await s.page.$eval('#nav', e => { const r = e.getBoundingClientRect(); return r.width > 0 && r.height > 0; });
      ok(menuVisible, `${tag} ${dev}: เมนูหลักมองเห็นได้`);
      const v = await visitAll(s.page, tag, dev);
      results.push(`INFO: ${tag} ${dev}: 4xx=${JSON.stringify(s.s4)}`); results.push(`INFO: ${tag} ${dev}: เปิด ${v.length} หน้า: ${v.join(', ')}`);
      ok(s.errs.length === 0, `${tag} ${dev}: ไม่มี JavaScript error ${s.errs.join(' | ')}`);
      ok(s.bad.length === 0, `${tag} ${dev}: ไม่มีคำขอที่ได้ 5xx ${s.bad.join(' | ')}`);
      const csp = await s.page.evaluate(() => window.__csp);
      ok(csp.length === 0, `${tag} ${dev}: ไม่มีการบล็อกจาก CSP ${JSON.stringify(csp)}`);
      await s.ctx.close();
    }
  }
  await browser.close();
  console.log(results.join('\n'));
  console.log(`---- PASS ${results.filter(r => r.startsWith('PASS')).length} / FAIL ${results.filter(r => r.startsWith('FAIL')).length} ----`);
})().catch(e => { console.log(results.join('\n')); console.log('CRASH ' + e.stack); });
