#:sdk Microsoft.NET.Sdk.Web
#:property PublishAot=false
#:property EnableRequestDelegateGenerator=false
#:property NoWarn=IL2026;IL3050
// SalesForce - Demo: เว็บเดียวรวม Budget + Prospect Detail + จัดการสิทธิ์ผู้ใช้ (ข้อมูลจำลอง)
// Run: dotnet run server.cs  -> http://localhost:5082
using System.Collections.Concurrent;
using System.IO.Compression;
using System.Xml;
using System.Xml.Linq;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

var inv = CultureInfo.InvariantCulture;
var builder = WebApplication.CreateBuilder(args);
builder.WebHost.UseUrls("http://localhost:5082");
builder.Services.ConfigureHttpJsonOptions(o => o.SerializerOptions.PropertyNamingPolicy = JsonNamingPolicy.CamelCase);
var app = builder.Build();
var root = Directory.GetCurrentDirectory();
var jopt = new JsonSerializerOptions(JsonSerializerDefaults.Web);

// ---------- Master lists ----------
string[] AllModules = { "budget", "prospect", "admin" };
string[] Products = { "Group EB", "CO-OP", "IL", "Family Club" };
string[] Statuses = { "New Business", "Renew Business" };
string[] Months = { "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12", "TBA" };
double[] Probs = { 0, 0.25, 0.5, 0.75, 1, -1 };   // -1 = Non-active (พักไว้/ไม่ดำเนินการ: ไม่นับเข้า Forecast)
string[] Insurers = { "MTL", "GEN", "TLI", "AZAY", "OCEAN", "BLA", "MSIG", "SE LIFE", "FALCON", "TIP", "STARR", "PACIFIC CROSS", "CHUBB",
    "TOKIO MARINE", "DHIPAYA", "GT", "LMG", "AIA", "KT-AXA", "RABBIT LIFE", "ALLIANZ", "SAHA LIFE", "PHILLIP LIFE", "THAI HEALTH", "OTHER" };
// Budget = เป้ายอดขาย (Target) เทียบยอดจริง (Actual) ของ Premium/Commission — โครงสร้างตาม Excel "Budget Y2027 - Target Summary (TS + AC)"
// หมายเหตุ: การจับคู่ Team -> Division/Product เป็นสมมติฐานของเดโม (ปรับได้ที่นี่ / ย้ายไปเป็น Master Data ในระบบจริง)
TeamDef[] TeamDefs = { new("SM1", "TS", "Group EB"), new("SM2", "TS", "Group EB"), new("SM3", "TS", "Group EB"), new("SM5", "TS", "IL"), new("PSM2", "TS", "Group EB"), new("PSM3", "TS", "IL"), new("AE", "AC", "Group EB") };
string[] BProducts = { "Group EB", "IL" };
string[] BizTypes = { "NB", "RW" };
string[] Divisions = { "TS", "AC" };
string[] Roles = { "CEO", "Manager", "Member" };
var teamRecs = TeamDefs.Select((d, i) => new TeamRec { Id = $"TM{i + 1:00}", Name = d.Team, Division = d.Division, Product = d.Product, Active = true, Order = i }).ToList();
var insList = new List<string>(Insurers);   // รายชื่อบริษัทประกัน (เพิ่มได้จากตัวนำเข้า)
string Stage(double p) => p switch { 0 => "Lose", 0.25 => "First Interview", 0.5 => "Quotation / Compare", 0.75 => "Revise / Negotiate", 1 => "Won", -1 => "Non-active", _ => "" };
double EffP(double p) => p < 0 ? 0 : p;   // Non-active ไม่ถูกนำมาคิด FC
string PText(double p) => p < 0 ? "Non-active" : $"{p * 100:0}%";
string[] LoseReasons = { "ราคาแพงกว่า", "เลือก Broker/เจ้าอื่น", "ต่ออายุกับเจ้าเดิมโดยตรง", "ลูกค้ายกเลิกโครงการ", "เงื่อนไขความคุ้มครองไม่ตรง", "อื่นๆ" };
string[] PauseReasons = { "ลูกค้าเลื่อนการตัดสินใจ", "รออนุมัติงบ", "รอข้อมูลจากลูกค้า", "รอผู้บริหารลูกค้า", "อื่นๆ" };
string TodayStr() => DateTime.Today.ToString("yyyy-MM-dd", inv);
bool IsTrackedP(double pr) => pr != 0 && pr != 1;   // 25/50/75 และ Non-active ที่ต้องมีวันติดตาม/ทบทวน (Lose/Won ไม่ต้อง)
bool IsTracked(Prospect p) => IsTrackedP(p.Probability);
string NowStr() => DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss", inv);
string GroupOf(string? team) => team == "AE" ? "ae" : "sale";

// ---------- Users ----------
var seed = JsonSerializer.Deserialize<Seed>(File.ReadAllText(Path.Combine(root, "seed.json"), Encoding.UTF8), jopt)!;
var pwHash = Hash("Demo@2027");
string[] DefaultModules(string role, string? team) => role switch
{
    "CEO" => AllModules,
    _ => team == "AE" ? new[] { "budget" } : new[] { "budget", "prospect" }   // AE: Budget อย่างเดียว (ให้สิทธิ์ Prospect เพิ่มได้ในหน้าจัดการสิทธิ์)
};
var users = new List<User>();
void AddUser(string id, string name, string role, string? team)
{
    users.Add(new User { Id = id, Name = name, Role = role, Team = team, Modules = DefaultModules(role, team).ToList(), Active = true, PwHash = pwHash });
}
foreach (var u in seed.Users) AddUser(u.Id, u.Name, u.Role, u.Team);
AddUser("mgr.psm3", "PSM3 Manager", "Manager", "PSM3"); AddUser("psm3.s1", "PSM3 Sales 1", "Member", "PSM3");   // PSM3 มีเป้าใน Excel แต่ยังไม่มีผู้ใช้ในข้อมูลเดิม
AddUser("mgr.ae", "AE Manager", "Manager", "AE");
for (int i = 1; i <= 4; i++) AddUser($"ae.s{i}", $"AE Member {i}", "Member", "AE");
string[] Teams() => teamRecs.Where(x => x.Active).OrderBy(x => x.Order).Select(x => x.Name).ToArray();   // ทีมที่เปิดใช้งาน (ทีมที่ปิดแล้วยังอยู่ในรายงานย้อนหลัง)

// ---------- State ----------
var statePath = Path.Combine(root, "state.json");
List<Prospect> prospects = seed.Rows;
// Budget: เป้าจาก Excel (budget-seed.json) + ยอดจริง/เป้ารายบุคคล "ตัวอย่าง" ที่ล้างออกได้ (Sample = true)
var bseed = JsonSerializer.Deserialize<BSeed>(File.ReadAllText(Path.Combine(root, "budget-seed.json"), Encoding.UTF8), jopt)!;
var tlines = bseed.Lines.Select((l, i) => new TLine { Id = $"T{i + 1:000}", Year = bseed.Year, Team = l.Team, Product = l.Product, Biz = l.Biz, Prem = l.Prem, Comm = l.Comm, UpdatedBy = "Excel Y2027", UpdatedAt = "" }).ToList();
var acts = new List<ActRec>(); var inds = new List<IndT>();
int nextTid = tlines.Count + 1, nextAid = 1, nextIid = 1;
// ---------- ทีม / ประวัติสมาชิก / ย้ายทีม / นำเข้า (state) ----------
var hists = new List<MemberHist>(); var moves = new List<ScheduledMove>(); var batches = new List<ImportBatch>();
var insAlias = new Dictionary<string, string>(); var ownerMap = new Dictionary<string, string>(); int nextMoveId = 1, nextBatchId = 1;
// ---------- ชื่อหัวข้อ/ลำดับเมนูและแท็บ ที่แอดมินแก้ได้ (เปลี่ยนเฉพาะป้ายและลำดับ ไม่เปลี่ยนสิทธิ์) ----------
var uiDefs = new Dictionary<string, (string Title, (string Key, string Label)[] Items)>
{
    ["nav"] = ("เมนูหลัก (แถบด้านซ้าย)", new[] { ("budget", "Budget"), ("prospect", "Prospect") }),
    ["budget"] = ("แท็บในเมนู Budget", new[] { ("dash", "ภาพรวม"), ("perf", "ผลงาน"), ("rank", "อันดับ"), ("entry", "กรอกยอดจริง"), ("target", "ตั้งเป้า") }),
    ["prospect"] = ("แท็บในเมนู Prospect", new[] { ("today", "งานวันนี้"), ("dash", "ภาพรวม"), ("list", "รายการทั้งหมด") }),
};
var uiLabels = new Dictionary<string, string>();                 // "กลุ่ม.คีย์" -> ชื่อที่แอดมินตั้ง (ไม่มี = ใช้ค่าเริ่มต้น)
var uiOrder = new Dictionary<string, List<string>>();             // กลุ่ม -> ลำดับคีย์
string UiSummary() => string.Join(" · ", uiDefs.Select(g => g.Value.Title + ": " + string.Join(" > ",
    (uiOrder.TryGetValue(g.Key, out var o) && o.Count == g.Value.Items.Length && o.Distinct().Count() == o.Count && o.All(k => g.Value.Items.Any(i => i.Key == k)) ? o : g.Value.Items.Select(i => i.Key).ToList())
    .Select(k => uiLabels.TryGetValue(g.Key + "." + k, out var l) && l != "" ? l : g.Value.Items.First(i => i.Key == k).Label))));
object UiView() => new
{
    groups = uiDefs.Select(g => new
    {
        group = g.Key, title = g.Value.Title,
        items = (uiOrder.TryGetValue(g.Key, out var o) && o.Count == g.Value.Items.Length && o.Distinct().Count() == o.Count && o.All(k => g.Value.Items.Any(i => i.Key == k)) ? o : g.Value.Items.Select(i => i.Key).ToList())
            .Select(k => { var d = g.Value.Items.First(i => i.Key == k); return new { key = k, label = uiLabels.TryGetValue(g.Key + "." + k, out var l) && l != "" ? l : d.Label, defaultLabel = d.Label }; }).ToList()
    }).ToList()
};
string NormTeam(string? s) => new string((s ?? "").Where(ch => !char.IsWhiteSpace(ch)).ToArray()).ToUpperInvariant();
TeamRec? TRec(string? name) => name is null ? null : teamRecs.FirstOrDefault(x => x.Name == name);
string YM(DateTime d) => d.ToString("yyyy-MM", inv);
bool ValidYM(string? s) => s is { Length: 7 } && int.TryParse(s[..4], out var yy0) && yy0 >= 2000 && yy0 <= 2100 && s[4] == '-' && int.TryParse(s[5..], out var mm0) && mm0 >= 1 && mm0 <= 12;
string PrevYM(string ym) => YM(DateTime.ParseExact(ym + "-01", "yyyy-MM-dd", inv).AddMonths(-1));
bool Covers(MemberHist h, string ym) => string.CompareOrdinal(h.From, ym) <= 0 && (h.To == null || string.CompareOrdinal(ym, h.To) <= 0);
void CloseHist(string kind, string userId, string lastYm)
{ foreach (var h in hists.Where(x => x.Kind == kind && x.UserId == userId && x.To == null).ToList()) { if (string.CompareOrdinal(h.From, lastYm) > 0) hists.Remove(h); else h.To = lastYm; } }
void Reconcile(User t, string ym)
{   // ให้ประวัติสมาชิก/Manager ตรงกับ Role+Team ปัจจุบันของผู้ใช้ (บัญชีที่เคยมีประวัติแล้วจะเริ่มช่วงใหม่ที่เดือน ym)
    foreach (var (kind, want) in new[] { ("member", t.Role == "Member" && t.Team != null && !t.Pending), ("manager", t.Role == "Manager" && t.Team != null && !t.Pending) })
    {
        var open = hists.FirstOrDefault(x => x.Kind == kind && x.UserId == t.Id && x.To == null);
        if (open != null && (!want || open.Team != t.Team)) { CloseHist(kind, t.Id, PrevYM(ym)); open = null; }
        if (want && open == null) hists.Add(new MemberHist { Kind = kind, UserId = t.Id, Team = t.Team!, From = hists.Any(x => x.Kind == kind && x.UserId == t.Id) ? ym : "2000-01" });
    }
}
List<MemberHist> EffHists()
{   // ประวัติสมาชิก + ผลของการย้ายล่วงหน้าที่ยังไม่ถึงเดือนที่มีผล (เพื่อให้รายงานเดือนอนาคตเห็นสมาชิกตามที่ตั้งไว้)
    var l = hists.Select(h => new MemberHist { Kind = h.Kind, UserId = h.UserId, Team = h.Team, From = h.From, To = h.To }).ToList();
    foreach (var mv in moves.Where(x => x.Status == "pending").OrderBy(x => x.Eff))
    {
        foreach (var h in l.Where(x => x.Kind == "member" && x.UserId == mv.UserId && x.To == null).ToList()) { if (string.CompareOrdinal(h.From, mv.Eff) >= 0) l.Remove(h); else h.To = PrevYM(mv.Eff); }
        l.Add(new MemberHist { Kind = "member", UserId = mv.UserId, Team = mv.ToTeam, From = mv.Eff });
    }
    return l;
}
List<User> MembersOf(string team, int y, int mo)
{
    var ym = $"{y:0000}-{mo:00}";
    var ids = EffHists().Where(h => h.Kind == "member" && h.Team == team && Covers(h, ym)).Select(h => h.UserId).ToHashSet();
    return users.Where(x => ids.Contains(x.Id) && !x.Pending && (x.Active || acts.Any(a => a.MemberId == x.Id && a.Team == team && a.Year == y && a.Month == mo))).OrderBy(x => x.Id).ToList();
}
List<User> MembersInPeriod(string team, int y, int[] ms)
{
    var yms = ms.Select(m => $"{y:0000}-{m:00}").ToList();
    var ids = EffHists().Where(h => h.Kind == "member" && h.Team == team && yms.Any(k => Covers(h, k))).Select(h => h.UserId).ToHashSet();
    foreach (var a in acts.Where(a => a.Year == y && a.Team == team && ms.Contains(a.Month))) ids.Add(a.MemberId);
    return users.Where(x => ids.Contains(x.Id) && !x.Pending && (x.Active || acts.Any(a => a.MemberId == x.Id && a.Team == team && a.Year == y && ms.Contains(a.Month)))).OrderBy(x => x.Id).ToList();
}
{   // ข้อมูลตัวอย่าง: ยอดจริง ม.ค.–มี.ค. + เป้ารายบุคคล (สุ่มจากเป้าทีม) เพื่อให้เห็น Dashboard/Ranking — เป็นข้อมูลจำลอง
    var sr = new Random(2027);
    foreach (var td in TeamDefs)
    {
        var tl = tlines.Where(l => l.Team == td.Team).ToList(); var mem = users.Where(x => x.Role == "Member" && x.Team == td.Team).ToList();
        if (tl.Count == 0 || mem.Count == 0) continue;
        var w = mem.Select(_ => 0.5 + sr.NextDouble()).ToList(); var ws = w.Sum();
        for (int mi = 0; mi < mem.Count; mi++)
        {
            var share = (decimal)(w[mi] / ws);
            if (mem[mi].Id != "sm1.s5")   // sm1.s5 ไม่มีเป้ารายบุคคล เพื่อสาธิตสถานะ "No Target"
                inds.Add(new IndT { Id = $"I{nextIid++:000}", Year = bseed.Year, MemberId = mem[mi].Id, Prem = Enumerable.Range(0, 12).Select(m => Math.Round(tl.Sum(l => l.Prem[m]) * share, 0)).ToArray(),
                    Comm = Enumerable.Range(0, 12).Select(m => Math.Round(tl.Sum(l => l.Comm[m]) * share, 0)).ToArray(), Sample = true, UpdatedBy = "ตัวอย่าง", UpdatedAt = "" });
            for (int m = 1; m <= 3; m++)
            {
                if (mem[mi].Id == "sm1.s4" && m == 3) continue;   // เดือนที่ยังไม่บันทึก -> "No Data"
                foreach (var l in tl)
                {
                    var f = (decimal)(0.35 + sr.NextDouble() * 0.95); var p = Math.Round(l.Prem[m - 1] * share * f, 0);
                    var rate = l.Prem[m - 1] > 0 ? l.Comm[m - 1] / l.Prem[m - 1] : 0.07m;
                    acts.Add(new ActRec { Id = $"A{nextAid++:0000}", Year = bseed.Year, Month = m, Team = td.Team, MemberId = mem[mi].Id, Product = l.Product, Biz = l.Biz, Prem = p, Comm = Math.Round(p * rate, 0),
                        Remark = "", UpdatedBy = "ตัวอย่าง", UpdatedAt = $"{bseed.Year}-{m:00}-28 17:00:00", Sample = true });
                }
            }
        }
    }
}
if (File.Exists(statePath))
{
    var st = JsonSerializer.Deserialize<State>(File.ReadAllText(statePath, Encoding.UTF8), jopt)!;
    prospects = st.Prospects;
    if (st.Lines != null) { tlines = st.Lines; acts = st.Acts ?? new(); inds = st.Inds ?? new(); }
    nextTid = tlines.Count == 0 ? 1 : tlines.Max(x => int.Parse(x.Id[1..], inv)) + 1; nextAid = acts.Count == 0 ? 1 : acts.Max(x => int.Parse(x.Id[1..], inv)) + 1; nextIid = inds.Count == 0 ? 1 : inds.Max(x => int.Parse(x.Id[1..], inv)) + 1;
    foreach (var s in st.Users)
    {
        var u = users.FirstOrDefault(x => x.Id == s.Id);
        if (u == null && s.Registered && s.PwHash != null) { u = new User { Id = s.Id, Name = s.Name ?? s.Id, Registered = true, PwHash = s.PwHash }; users.Add(u); }
        if (u == null) continue;
        u.Role = s.Role; u.Team = s.Team; u.Modules = s.Modules.Where(m => AllModules.Contains(m)).ToList(); u.Active = s.Active;
        u.Pending = s.Pending; u.MustChange = s.MustChange; u.CreatedAt = s.CreatedAt ?? "";
        if (s.PwHash != null) u.PwHash = s.PwHash;
        if (u.Registered && s.Name != null) u.Name = s.Name;
        u.Placeholder = s.Placeholder;
    }
    if (st.TeamList is { Count: > 0 }) teamRecs = st.TeamList;
    if (st.Hists != null) hists = st.Hists;
    if (st.Moves != null) moves = st.Moves;
    if (st.Batches != null) batches = st.Batches;
    if (st.InsAlias != null) insAlias = st.InsAlias;
    if (st.OwnerMap != null) ownerMap = st.OwnerMap;
    if (st.UiLabels != null) uiLabels = st.UiLabels;
    if (st.UiOrder != null) uiOrder = st.UiOrder;
    if (st.ExtraInsurers != null) foreach (var x in st.ExtraInsurers) if (!insList.Contains(x)) insList.Add(x);
    nextMoveId = moves.Count == 0 ? 1 : moves.Max(x => x.Id) + 1; nextBatchId = batches.Count == 0 ? 1 : batches.Max(x => x.Id) + 1;
}
if (hists.Count == 0) foreach (var x in users.Where(x => x.Team != null && !x.Pending)) Reconcile(x, YM(DateTime.Today));
prospects = prospects.Select(p => p with { InsurerQuot = p.InsurerQuot ?? Array.Empty<string>(), NextAction = p.NextAction ?? "", NextDate = p.NextDate ?? "" }).ToList();
// ผูกดีลกับรหัสผู้ใช้ (owner_user_id) แทนชื่อที่แสดง: ข้อมูลเดิมที่ยังไม่มี OwnerId จับคู่จากชื่อเซลส์ครั้งเดียวตอนโหลด
prospects = prospects.Select(p => p.OwnerId != null ? p : p with { OwnerId = (users.FirstOrDefault(x => x.Name == p.Sales && x.Team == p.Team && (x.Role == "Member" || x.Role == "Manager")) ?? users.FirstOrDefault(x => x.Name == p.Sales && (x.Role == "Member" || x.Role == "Manager")))?.Id }).ToList();
if (!File.Exists(statePath))
{   // ข้อมูลตัวอย่าง: สุ่มตั้งวันติดตามให้บางดีลที่ยังเปิดอยู่ เพื่อให้เห็นการทำงานของ "งานที่ต้องติดตาม" (เป็นข้อมูลจำลอง)
    var fr = new Random(7); string[] actTexts = { "โทรติดตามใบเสนอราคา", "นัดนำเสนอ", "ส่งเอกสารเพิ่มเติม", "รอลูกค้าตอบรับ", "ต่อรองเบี้ย" };
    prospects = prospects.Select(p => IsTrackedP(p.Probability) && p.Probability > 0 && fr.NextDouble() < 0.18
        ? p with { NextDate = DateTime.Today.AddDays(fr.Next(-6, 11)).ToString("yyyy-MM-dd", inv), NextAction = actTexts[fr.Next(actTexts.Length)] } : p).ToList();
}
int nextPid = prospects.Count == 0 ? 1 : prospects.Max(r => int.Parse(r.Id[1..], inv)) + 1;
var gate = new object();
void Save() { lock (gate) File.WriteAllText(statePath, JsonSerializer.Serialize(new State(prospects, users.Select(u => new UserSetting(u.Id, u.Role, u.Team, u.Modules, u.Active, u.Registered ? u.Name : null, (u.Registered || u.PwHash != pwHash) ? u.PwHash : null, u.Registered, u.Pending, u.MustChange, u.CreatedAt, u.Placeholder)).ToList(), tlines, acts, inds,
    teamRecs, hists, moves, batches, insAlias, ownerMap, insList.Except(Insurers).ToList(), uiLabels, uiOrder), jopt), Encoding.UTF8); }

var sessions = new ConcurrentDictionary<string, (string UserId, DateTime Expires)>();
var fails = new ConcurrentDictionary<string, (int Count, DateTime Until)>();
var audit = new List<AuditRow>();
void Log(string user, string action, string target, string result, string detail = "")
{ lock (audit) audit.Insert(0, new AuditRow(DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss", inv), user, action, target, result, detail)); }

app.Use(async (ctx, next) =>
{
    ctx.Response.Headers["X-Content-Type-Options"] = "nosniff";
    ctx.Response.Headers["X-Frame-Options"] = "DENY";
    ctx.Response.Headers["Referrer-Policy"] = "no-referrer";
    ctx.Response.Headers["Content-Security-Policy"] = "default-src 'self'; style-src 'self' 'unsafe-inline'; script-src 'self' 'unsafe-inline'";
    await next();
});

User? Current(HttpContext c) =>
    c.Request.Cookies.TryGetValue("sid", out var t) && sessions.TryGetValue(t, out var s) && s.Expires > DateTime.UtcNow
        ? users.FirstOrDefault(u => u.Id == s.UserId && u.Active) : null;
bool Csrf(HttpContext c) => c.Request.Headers["X-Requested-With"] == "salesforce";
bool Has(User u, string module) => u.Modules.Contains(module);
IResult Denied(User u, string module) { Log(u.Id, "ACCESS", module, "DENIED(module)"); return Results.Json(new { error = "ไม่มีสิทธิ์ใช้งานเมนูนี้" }, statusCode: 403); }

// ---------- Prospect rules ----------
bool CanSeeP(User u, Prospect p) => u.Role switch { "CEO" => true, "Manager" => p.Team == u.Team, _ => p.OwnerId != null && p.OwnerId == u.Id };
bool CanDeleteP(User u, Prospect p) => u.Role != "Member" && CanSeeP(u, p);
IEnumerable<string> ProspectTeams(User u) => u.Role == "CEO" ? Teams().Where(t => GroupOf(t) == "sale" || prospects.Any(p => p.Team == t)) : new[] { u.Team! };
IEnumerable<User> ProspectSales(User u) => users.Where(x => (x.Role == "Member" || x.Role == "Manager") && x.Team != null && !x.Pending && x.Active && (u.Role == "CEO" || (u.Role == "Manager" && x.Team == u.Team) || x.Id == u.Id));
User? OwnerFor(string team, string sales) => users.FirstOrDefault(x => x.Team == team && (x.Role == "Member" || x.Role == "Manager") && !x.Pending && x.Active && x.Name == sales);

object PView(Prospect p, User u)
{
    var estComm = Math.Round(p.EstPremium * p.CommPct, 2);
    return new { p.Id, p.Team, p.Month, p.Company, p.CompanyEn, p.AddressTh, p.AddressEn, p.BusinessType, p.ContactTh, p.ContactEn, p.Tel, p.Mobile, p.TaxId, p.Products, p.Status, p.Sales, p.EffDate, p.Members, p.EstPremium, p.CommPct, estComm, p.InsurerQuot, p.Probability,
        stage = Stage(p.Probability), p.Remark, fcPrem = Math.Round(p.EstPremium * EffP(p.Probability), 2), fcComm = Math.Round(estComm * EffP(p.Probability), 2), p.Insurer, p.UpdatedBy, p.UpdatedAt,
        p.NextAction, p.NextDate, p.Reason, history = (p.History ?? new()).TakeLast(10).Reverse().ToList(), tracked = IsTracked(p),
        canEdit = CanSeeP(u, p), canDelete = CanDeleteP(u, p) };
}
IEnumerable<Prospect> FilteredP(User u, IQueryCollection q, bool ignoreMonth = false, bool ignoreDue = false)
{
    string G(string k) => q[k].ToString();
    var team = G("team"); var month = G("month"); var prob = G("prob"); var status = G("status"); var prod = G("products"); var sales = G("sales"); var text = G("q").Trim(); var due = G("due");
    IEnumerable<Prospect> r = prospects.Where(p => CanSeeP(u, p));
    if (!ignoreDue && due is { Length: > 0 } && due != "All")
    {
        var t = TodayStr(); var wk = DateTime.Today.AddDays(7).ToString("yyyy-MM-dd", inv);
        r = due switch
        {
            "overdue" => r.Where(p => IsTracked(p) && p.NextDate != "" && string.CompareOrdinal(p.NextDate, t) < 0),
            "today" => r.Where(p => IsTracked(p) && p.NextDate == t),
            "week" => r.Where(p => IsTracked(p) && p.NextDate != "" && string.CompareOrdinal(p.NextDate, t) > 0 && string.CompareOrdinal(p.NextDate, wk) <= 0),
            "nodate" => r.Where(p => IsTracked(p) && p.Probability > 0 && p.NextDate == ""),
            _ => r
        };
    }
    if (team is { Length: > 0 } && team != "All") r = r.Where(p => p.Team == team);
    if (!ignoreMonth && month is { Length: > 0 } && month != "All") r = r.Where(p => month == "(blank)" ? p.Month == "" : p.Month == month);
    if (prob is { Length: > 0 } && prob != "All" && double.TryParse(prob, NumberStyles.Float, inv, out var pv)) r = r.Where(p => Math.Abs(p.Probability - pv) < 1e-9);
    if (status is { Length: > 0 } && status != "All") r = r.Where(p => p.Status == status);
    if (prod is { Length: > 0 } && prod != "All") r = r.Where(p => p.Products == prod);
    if (sales is { Length: > 0 } && sales != "All") r = r.Where(p => p.Sales == sales);
    if (text.Length > 0) r = r.Where(p => p.Company.Contains(text, StringComparison.OrdinalIgnoreCase) || p.CompanyEn.Contains(text, StringComparison.OrdinalIgnoreCase) || p.ContactTh.Contains(text, StringComparison.OrdinalIgnoreCase) || p.ContactEn.Contains(text, StringComparison.OrdinalIgnoreCase) || p.TaxId.Contains(text, StringComparison.OrdinalIgnoreCase) || p.Remark.Contains(text, StringComparison.OrdinalIgnoreCase));
    return r;
}
KpiOut Kpi(IEnumerable<Prospect> r)
{
    var l = r.ToList();
    return new KpiOut(l.Count, l.Sum(p => p.EstPremium), Math.Round(l.Sum(p => p.EstPremium * EffP(p.Probability)), 2), Math.Round(l.Sum(p => p.EstPremium * p.CommPct * EffP(p.Probability)), 2), l.Count(p => p.Probability < 0));
}
string? ValidateP(ProspectIn b, out string[] quotes)
{
    quotes = (b.InsurerQuot ?? new()).Distinct().ToArray();
    if (string.IsNullOrWhiteSpace(b.Company) || b.Company.Length > 200) return "กรุณากรอกชื่อบริษัท (ไม่เกิน 200 ตัวอักษร)";
    if (!Products.Contains(b.Products)) return "Products ไม่ถูกต้อง";
    if (!Statuses.Contains(b.Status)) return "Status ไม่ถูกต้อง";
    if (!(string.IsNullOrEmpty(b.Month) || Months.Contains(b.Month))) return "Month ไม่ถูกต้อง";
    if (!Probs.Any(p => Math.Abs(p - b.Probability) < 1e-9)) return "% Probability ต้องเป็น 0/25/50/75/100 หรือ Non-active";
    if (b.EstPremium < 0 || b.EstPremium > 1_000_000_000) return "EST Premium ไม่ถูกต้อง";
    if (b.CommPct < 0 || b.CommPct > 1) return "Comm. % ต้องอยู่ระหว่าง 0-100";
    if (b.Members < 0 || b.Members > 1_000_000) return "Member ไม่ถูกต้อง";
    if (!string.IsNullOrEmpty(b.EffDate) && !DateTime.TryParseExact(b.EffDate, "yyyy-MM-dd", inv, DateTimeStyles.None, out _)) return "Eff. Date ไม่ถูกต้อง";
    if (quotes.Any(x => !insList.Contains(x))) return "Insurer-Quotations มีค่าที่ไม่อยู่ในรายการ";
    if (!string.IsNullOrEmpty(b.Insurer) && !insList.Contains(b.Insurer)) return "Insurer ไม่อยู่ในรายการ";
    if (b.Probability == 1 && string.IsNullOrEmpty(b.Insurer)) return "เมื่อเลือก 100% (Won) ต้องเลือก Insurer ที่ปิดการขาย";
    if ((b.Remark ?? "").Length > 1000) return "Remark ยาวเกินไป";
    if ((b.CompanyEn ?? "").Length > 200) return "Company (Eng) ยาวเกินไป (ไม่เกิน 200 ตัวอักษร)";
    if ((b.AddressTh ?? "").Length > 500 || (b.AddressEn ?? "").Length > 500) return "ที่อยู่ยาวเกินไป (ไม่เกิน 500 ตัวอักษร)";
    if ((b.BusinessType ?? "").Length > 200) return "Business Type ยาวเกินไป (ไม่เกิน 200 ตัวอักษร)";
    if ((b.ContactTh ?? "").Length > 200 || (b.ContactEn ?? "").Length > 200) return "Contact Person ยาวเกินไป (ไม่เกิน 200 ตัวอักษร)";
    if ((b.Tel ?? "").Length > 50 || (b.Mobile ?? "").Length > 50) return "เบอร์โทรยาวเกินไป (ไม่เกิน 50 ตัวอักษร)";
    if (!System.Text.RegularExpressions.Regex.IsMatch(b.Tel ?? "", @"^[0-9+\-\s().,#xต่อ]*$") || !System.Text.RegularExpressions.Regex.IsMatch(b.Mobile ?? "", @"^[0-9+\-\s().,#xต่อ]*$")) return "เบอร์โทรใช้ได้เฉพาะตัวเลขและ + - ( ) . , # เว้นวรรค";
    if (!System.Text.RegularExpressions.Regex.IsMatch((b.TaxId ?? "").Trim(), @"^[0-9\- ]{0,20}$")) return "Tax ID ใช้ได้เฉพาะตัวเลข (ตัวเลขล้วน 13 หลักสำหรับนิติบุคคลไทย)";
    if ((b.NextAction ?? "").Length > 200) return "งานที่ต้องทำต่อยาวเกินไป (ไม่เกิน 200 ตัวอักษร)";
    if (!string.IsNullOrEmpty(b.NextDate) && !DateTime.TryParseExact(b.NextDate, "yyyy-MM-dd", inv, DateTimeStyles.None, out _)) return "วันติดตามครั้งถัดไปไม่ถูกต้อง";
    if (b.Probability == 0 && !LoseReasons.Contains(b.Reason ?? "")) return "เมื่อเลือก 0% (Lose) กรุณาเลือกเหตุผล";
    if (b.Probability < 0 && !PauseReasons.Contains(b.Reason ?? "")) return "เมื่อเลือก Non-active กรุณาเลือกเหตุผลที่พักไว้";
    return null;
}


// ---------- Registration / password ----------
object MeView(User u) => new { u.Id, u.Name, u.Role, u.Team, u.Modules, mustChange = u.MustChange, pending = Has(u, "admin") ? users.Count(x => x.Pending) : 0 };
var regLog = new ConcurrentDictionary<string, List<DateTime>>();
const string DemoPw = "Demo@2027";
string? PwProblem(string? pw, string username)
{
    pw ??= "";
    if (pw.Length < 8) return "รหัสผ่านต้องยาวอย่างน้อย 8 ตัวอักษร";
    if (pw.Length > 100) return "รหัสผ่านยาวเกินไป";
    if (string.Equals(pw, username, StringComparison.OrdinalIgnoreCase)) return "รหัสผ่านต้องไม่เหมือนชื่อผู้ใช้";
    if (pw == DemoPw) return "ห้ามใช้รหัสผ่านตัวอย่าง";
    return null;
}
string TempPw() { const string a = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789"; var r = RandomNumberGenerator.GetBytes(12); return new string(r.Select(x => a[x % a.Length]).ToArray()) + "7a"; }
string Cur() => YM(DateTime.Today);
List<Prospect> OpenDealsOf(string uid) => prospects.Where(p => p.OwnerId == uid && IsTracked(p)).ToList();
Prospect AddPH(Prospect p, string by, string text) => p with { History = (p.History ?? new()).Concat(new[] { new HistoryItem(NowStr(), by, text) }).TakeLast(50).ToList() };
string? DoMove(ScheduledMove mv)
{   // ใช้ภายใต้ lock(gate): คืนข้อความ error ถ้าทำไม่ได้
    var m = users.FirstOrDefault(x => x.Id == mv.UserId); if (m is null) return "ไม่พบผู้ใช้";
    if (m.Team != mv.FromTeam || m.Role != "Member") return "ทีม/บทบาทปัจจุบันของผู้ใช้เปลี่ยนไปแล้ว";
    var open = OpenDealsOf(m.Id); User? to = null;
    if (open.Count > 0 && mv.DealMode == "stay")
    {
        to = users.FirstOrDefault(x => x.Id == mv.DealTo && x.Active && !x.Pending && (x.Role == "Member" || x.Role == "Manager") && x.Team == mv.FromTeam && x.Id != m.Id);
        if (to is null) return "ผู้รับโอนดีลไม่อยู่ในทีมเดิมหรือถูกปิดบัญชีแล้ว";
    }
    CloseHist("member", m.Id, PrevYM(mv.Eff)); hists.Add(new MemberHist { Kind = "member", UserId = m.Id, Team = mv.ToTeam, From = mv.Eff });
    // ยอดจริงที่บันทึกไว้ตั้งแต่เดือนที่มีผลเป็นต้นไปย้ายไปนับกับทีมใหม่ (ถ้า Product เท่ากัน); ก่อนเดือนนั้นคงอยู่ทีมเดิม
    if (TDef(mv.FromTeam)?.Product == TDef(mv.ToTeam)?.Product) foreach (var a in acts.Where(a => a.MemberId == m.Id && a.Team == mv.FromTeam && string.CompareOrdinal($"{a.Year:0000}-{a.Month:00}", mv.Eff) >= 0)) a.Team = mv.ToTeam;
    m.Team = mv.ToTeam; mv.Status = "done";
    foreach (var d in open)
    {
        var ix = prospects.FindIndex(x => x.Id == d.Id); var np = prospects[ix];
        np = mv.DealMode == "follow" ? AddPH(np with { Team = mv.ToTeam }, "ระบบ", $"ย้ายตามเซลส์ {m.Name}: {mv.FromTeam} → {mv.ToTeam}")
                                     : AddPH(np with { OwnerId = to!.Id, Sales = to.Name }, "ระบบ", $"โอนดีลจาก {m.Name} ให้ {to.Name} (ย้ายทีม)");
        prospects[ix] = np;
    }
    return null;
}
void ApplyDue()
{
    var cur = Cur(); bool any = false;
    foreach (var mv in moves.Where(x => x.Status == "pending" && string.CompareOrdinal(x.Eff, cur) <= 0).ToList())
    {
        var err = DoMove(mv); any = true;
        if (err != null) { mv.Status = "failed: " + err; Log("system", "TEAM_MOVE_APPLY", mv.UserId, "FAILED", err); }
        else Log("system", "TEAM_MOVE_APPLY", mv.UserId, "OK", $"{mv.FromTeam}->{mv.ToTeam} eff {mv.Eff}");
    }
    if (any) Save();
}
app.Use(async (ctx, next) =>
{   // ย้ายทีมล่วงหน้า: ถึงเดือนที่มีผลแล้วให้ใช้จริง
    if (moves.Any(x => x.Status == "pending" && string.CompareOrdinal(x.Eff, Cur()) <= 0)) lock (gate) ApplyDue();
    // บัญชีที่ถูกรีเซ็ตรหัสผ่านต้องเปลี่ยนรหัสก่อนใช้งานส่วนอื่น (บังคับที่ฝั่งเซิร์ฟเวอร์)
    var p = ctx.Request.Path.Value ?? "";
    if (p.StartsWith("/api/") && !p.StartsWith("/api/login") && !p.StartsWith("/api/logout") && p != "/api/me" && p != "/api/me/password" && Current(ctx) is { MustChange: true })
    { ctx.Response.StatusCode = 403; await ctx.Response.WriteAsJsonAsync(new { error = "กรุณาเปลี่ยนรหัสผ่านก่อนใช้งาน", mustChange = true }); return; }
    await next();
});
app.MapPost("/api/register", async (HttpContext c) =>
{
    if (!Csrf(c)) return Results.StatusCode(403);
    var b = await JsonSerializer.DeserializeAsync<RegisterReq>(c.Request.Body, jopt) ?? new RegisterReq(null, null, null);
    var ip = c.Connection.RemoteIpAddress?.ToString() ?? "?";
    var recent = regLog.GetOrAdd(ip, _ => new());
    lock (recent) { recent.RemoveAll(x => x < DateTime.UtcNow.AddHours(-1)); if (recent.Count >= 5) return Results.Json(new { error = "สมัครบ่อยเกินไป กรุณาลองใหม่ภายหลัง" }, statusCode: 429); }
    var un = (b.Username ?? "").Trim().ToLowerInvariant(); var name = (b.Name ?? "").Trim();
    if (un.Length < 2 || un.Length > 30 || un.Any(ch => char.IsWhiteSpace(ch) || char.IsControl(ch) || "/\\?#%&\"'<>".IndexOf(ch) >= 0)) return Results.BadRequest(new { error = "ชื่อผู้ใช้ยาว 2–30 ตัวอักษร ตั้งเป็นภาษาไทยหรืออังกฤษก็ได้ แต่ห้ามมีเว้นวรรคหรืออักขระ / \\ ? # % & ' \" < >" });
    if (name.Length < 2 || name.Length > 80 || name.Any(char.IsControl) || name.IndexOfAny(new[] { '<', '>' }) >= 0) return Results.BadRequest(new { error = "กรุณากรอกชื่อ-นามสกุลที่แสดง (2–80 ตัวอักษร)" });
    var pp = PwProblem(b.Password, un); if (pp != null) return Results.BadRequest(new { error = pp });
    string hashed = Hash(b.Password!);
    lock (gate)
    {
        if (users.Count(x => x.Pending) >= 50) return Results.Json(new { error = "มีคำขอรออนุมัติมากเกินไป กรุณาติดต่อผู้ดูแลระบบ" }, statusCode: 429);
        if (users.Any(x => x.Id == un)) return Results.Conflict(new { error = "ชื่อผู้ใช้นี้ถูกใช้แล้ว" });
        if (users.Any(x => string.Equals(x.Name, name, StringComparison.OrdinalIgnoreCase))) return Results.Conflict(new { error = "ชื่อที่แสดงนี้ซ้ำกับผู้ใช้อื่น กรุณาเติมให้ต่างกัน (เช่น เพิ่มชื่อเล่น)" });
        users.Add(new User { Id = un, Name = name, Role = "Member", Team = null, Modules = new(), Active = false, Pending = true, Registered = true, PwHash = hashed, CreatedAt = NowStr() });
        Save();
    }
    lock (recent) recent.Add(DateTime.UtcNow);
    Log(un, "REGISTER", un, "OK", "รอผู้ดูแลอนุมัติ");
    return Results.Ok(new { ok = true });
});
app.MapPost("/api/me/password", async (HttpContext c) =>
{
    var u = Current(c); if (u is null) return Results.Unauthorized(); if (!Csrf(c)) return Results.StatusCode(403);
    var b = await JsonSerializer.DeserializeAsync<PwReq>(c.Request.Body, jopt) ?? new PwReq(null, null);
    var key = "pw:" + u.Id;
    if (fails.TryGetValue(key, out var f) && f.Until > DateTime.UtcNow) return Results.Json(new { error = "ลองผิดหลายครั้ง ถูกล็อกชั่วคราว 1 นาที" }, statusCode: 429);
    if (!Verify(b.Current ?? "", u.PwHash)) { fails.AddOrUpdate(key, (1, DateTime.MinValue), (_, o) => (o.Count + 1, o.Count + 1 >= 5 ? DateTime.UtcNow.AddMinutes(1) : DateTime.MinValue)); Log(u.Id, "PASSWORD", u.Id, "FAILED"); return Results.Json(new { error = "รหัสผ่านปัจจุบันไม่ถูกต้อง" }, statusCode: 400); }
    var pp = PwProblem(b.New, u.Id); if (pp != null) return Results.BadRequest(new { error = pp });
    if (b.New == b.Current) return Results.BadRequest(new { error = "รหัสผ่านใหม่ต้องต่างจากรหัสเดิม" });
    fails.TryRemove(key, out _);
    var hashed = Hash(b.New!);
    lock (gate) { u.PwHash = hashed; u.MustChange = false; Save(); }
    c.Request.Cookies.TryGetValue("sid", out var cur);
    foreach (var kv in sessions.Where(kv => kv.Value.UserId == u.Id && kv.Key != cur).ToList()) sessions.TryRemove(kv.Key, out _);
    Log(u.Id, "PASSWORD", u.Id, "OK", "เปลี่ยนรหัสผ่านเอง");
    return Results.Ok(new { ok = true });
});

// ---------- Pages & auth ----------
app.MapGet("/", () => Results.File(Path.Combine(root, "public", "index.html"), "text/html; charset=utf-8"));

app.MapPost("/api/login", async (HttpContext c) =>
{
    if (!Csrf(c)) return Results.StatusCode(403);
    var b = await JsonSerializer.DeserializeAsync<LoginReq>(c.Request.Body, jopt);
    var key = b?.Username ?? "";
    if (fails.TryGetValue(key, out var f) && f.Until > DateTime.UtcNow) return Results.Json(new { error = "ลองผิดหลายครั้ง ถูกล็อกชั่วคราว 1 นาที" }, statusCode: 429);
    var u = users.FirstOrDefault(x => x.Id == b?.Username);
    if (u is null || !Verify(b!.Password ?? "", u.PwHash))
    {
        fails.AddOrUpdate(key, (1, DateTime.MinValue), (_, o) => (o.Count + 1, o.Count + 1 >= 5 ? DateTime.UtcNow.AddMinutes(1) : DateTime.MinValue));
        Log(key, "LOGIN", "-", "FAILED"); return Results.Json(new { error = "ชื่อผู้ใช้หรือรหัสผ่านไม่ถูกต้อง" }, statusCode: 401);
    }
    if (u.Pending) { Log(u.Id, "LOGIN", "-", "DENIED(pending)"); return Results.Json(new { error = "บัญชีของคุณรอผู้ดูแลระบบอนุมัติ — เมื่ออนุมัติแล้วจึงจะเข้าใช้งานได้" }, statusCode: 403); }
    if (!u.Active) { Log(u.Id, "LOGIN", "-", "DENIED(inactive)"); return Results.Json(new { error = "บัญชีนี้ถูกปิดการใช้งาน" }, statusCode: 403); }
    fails.TryRemove(key, out _);
    var token = Convert.ToHexString(RandomNumberGenerator.GetBytes(32));
    sessions[token] = (u.Id, DateTime.UtcNow.AddMinutes(30));
    c.Response.Cookies.Append("sid", token, new CookieOptions { HttpOnly = true, SameSite = SameSiteMode.Strict, MaxAge = TimeSpan.FromMinutes(30) });
    Log(u.Id, "LOGIN", "-", "OK");
    return Results.Ok(MeView(u));
});
app.MapPost("/api/logout", (HttpContext c) =>
{
    if (!Csrf(c)) return Results.StatusCode(403);
    if (c.Request.Cookies.TryGetValue("sid", out var t)) sessions.TryRemove(t, out _);
    c.Response.Cookies.Delete("sid"); return Results.Ok();
});
app.MapGet("/api/me", (HttpContext c) => Current(c) is { } u ? Results.Ok(MeView(u)) : Results.Unauthorized());
app.MapMethods("/budget/reference-2027", new[] { "GET", "HEAD" }, (HttpContext c) =>
{
    var user = Current(c);
    if (user is null) return Results.Unauthorized();
    if (user.Role != "CEO" || !Has(user, "budget")) return Denied(user, "budget-company-reference");
    c.Response.Headers.CacheControl = "private, no-store";
    return Results.File(Path.Combine(root, "budget-reference-2027.html"), "text/html; charset=utf-8");
});
app.MapGet("/api/demo-users", () => users.Where(u => u.Active && !u.Registered).Select(u => new { u.Id, u.Name, u.Role, u.Team }));

// ---------- Prospect API ----------
app.MapGet("/api/prospects/meta", (HttpContext c) =>
{
    var u = Current(c); if (u is null) return Results.Unauthorized(); if (!Has(u, "prospect")) return Denied(u, "prospect");
    return Results.Ok(new { teams = ProspectTeams(u), months = Months, products = Products, statuses = Statuses, insurers = insList,
        probabilities = Probs.Select(p => new { value = p, label = p < 0 ? "N/A" : $"{p * 100:0}%", stage = Stage(p) }),
        loseReasons = LoseReasons, pauseReasons = PauseReasons,
        sales = ProspectSales(u).Select(s => new { name = s.Name, team = s.Team }), canExport = u.Role != "Member" });
});
app.MapGet("/api/prospects", (HttpContext c) =>
{
    var u = Current(c); if (u is null) return Results.Unauthorized(); if (!Has(u, "prospect")) return Denied(u, "prospect");
    var q = c.Request.Query;
    lock (gate)
    {
        var f = FilteredP(u, q).ToList();
        var sort = q["sort"].ToString(); var desc = q["dir"] == "desc";
        Func<Prospect, object> key = sort switch { "estPremium" => p => p.EstPremium, "company" => p => p.Company, "probability" => p => p.Probability, "team" => p => p.Team, "nextDate" => p => p.NextDate == "" ? "9999" : p.NextDate, _ => p => p.Id };
        f = (desc ? f.OrderByDescending(key) : f.OrderBy(key)).ToList();
        int page = Math.Max(1, int.TryParse(q["page"], out var pg) ? pg : 1), size = Math.Clamp(int.TryParse(q["pageSize"], out var ps) ? ps : 50, 10, 200);
        var monthly = Months.Append("").Select(m => { var k = Kpi(FilteredP(u, q, ignoreMonth: true).Where(p => p.Month == m));
            return new { month = m == "" ? "(blank)" : m, deals = k.Deals, estPremium = k.EstPremium, fcPremium = k.FcPremium, fcComm = k.FcComm }; }).ToList();
        var tracked = FilteredP(u, q, ignoreDue: true).Where(IsTracked).ToList(); var t0 = TodayStr(); var wk0 = DateTime.Today.AddDays(7).ToString("yyyy-MM-dd", inv);
        var dueCounts = new
        {
            overdue = tracked.Count(p => p.NextDate != "" && string.CompareOrdinal(p.NextDate, t0) < 0),
            today = tracked.Count(p => p.NextDate == t0),
            week = tracked.Count(p => p.NextDate != "" && string.CompareOrdinal(p.NextDate, t0) > 0 && string.CompareOrdinal(p.NextDate, wk0) <= 0),
            nodate = tracked.Count(p => p.Probability > 0 && p.NextDate == "")
        };
        return Results.Ok(new { total = f.Count, page, pageSize = size, today = t0, due = dueCounts, kpi = Kpi(f), monthly, items = f.Skip((page - 1) * size).Take(size).Select(p => PView(p, u)) });
    }
});
// เตือนบริษัทซ้ำข้ามทีม: ตรวจทุกทีม จากชื่อไทย/อังกฤษ (ตัดคำนำหน้า-ท้ายบริษัท ช่องว่าง เครื่องหมายออกก่อนเทียบ) และ Tax ID
// เปิดเผยให้ผู้ใช้ทีมอื่นเห็นเฉพาะ: ทีม, ผู้ดูแล, สถานะ, ชื่อบริษัท (ไม่เปิดเผยเบี้ย/Remark/ผู้ติดต่อ)
string NormCo(string? s)
{
    var t = System.Text.RegularExpressions.Regex.Replace((s ?? "").ToLowerInvariant(), @"บริษัท|บจก\.?|บมจ\.?|จำกัด|\(?มหาชน\)?|\b(co|ltd|company|limited|public|pcl|inc|corp|corporation)\b\.?", "");
    var sb = new StringBuilder();
    foreach (var ch in t) { var cat = char.GetUnicodeCategory(ch); if (char.IsLetterOrDigit(ch) || cat is UnicodeCategory.NonSpacingMark or UnicodeCategory.SpacingCombiningMark) sb.Append(ch); }
    return sb.ToString();
}
string DigitsOnly(string? s) => new string((s ?? "").Where(char.IsAsciiDigit).ToArray());
List<(Prospect P, List<string> By)> DupFind(string? co, string? en, string? tax, string? exclude)
{
    var tx = DigitsOnly(tax); if (tx.Length < 10) tx = "";
    var res = new List<(Prospect, List<string>)>();
    lock (gate) foreach (var p in prospects)
    {
        if (p.Id == exclude) continue;
        var by = new List<string>();
        // ชื่อใดชื่อหนึ่งตรงก็นับว่าซ้ำ (แม้อีกภาษาจะต่างกัน): ชื่อไทยที่กรอก/ชื่ออังกฤษที่กรอก เทียบกับทั้งสองชื่อของรายการเดิม
        var ex = new HashSet<string>(new[] { NormCo(p.Company), NormCo(p.CompanyEn) }.Where(x => x.Length >= 3));
        if (NormCo(co) is { Length: >= 3 } c1 && ex.Contains(c1)) by.Add("ชื่อไทยตรงกัน");
        if (NormCo(en) is { Length: >= 3 } c2 && ex.Contains(c2)) by.Add("ชื่ออังกฤษตรงกัน");
        if (tx != "" && DigitsOnly(p.TaxId) == tx) by.Add("Tax ID");
        if (by.Count > 0) res.Add((p, by));
    }
    return res;
}
// กฎบล็อก: ถ้าบริษัทเดียวกันอยู่กับ "ทีมอื่น" และดีลนั้นยังไม่ Lose (0%) -> บันทึกไม่ได้ (ทีมเดียวกัน/ดีลที่ Lose แล้ว = เตือนและให้ยืนยัน)
bool DupBlocks(Prospect p, string team) => p.Team != team && p.Probability != 0;
object DupView(User u, List<(Prospect P, List<string> By)> hits, string team) => hits.Take(8).Select(h => new
{
    id = CanSeeP(u, h.P) ? h.P.Id : null, team = h.P.Team, sales = h.P.Sales, stage = Stage(h.P.Probability), company = h.P.Company, companyEn = h.P.CompanyEn, matchBy = h.By, mine = CanSeeP(u, h.P), block = DupBlocks(h.P, team)
}).ToList();
string DupHistText(List<(Prospect P, List<string> By)> hits) => "บันทึกต่อโดยรับทราบว่าบริษัทซ้ำกับรายการที่มีอยู่: " + string.Join("; ", hits.Take(5).Select(h => $"{h.P.Team} ({h.P.Sales})"));
app.MapGet("/api/prospects/check-duplicate", (HttpContext c) =>
{
    var u = Current(c); if (u is null) return Results.Unauthorized(); if (!Has(u, "prospect")) return Denied(u, "prospect");
    var q = c.Request.Query;
    var hits = DupFind(q["company"].ToString(), q["companyEn"].ToString(), q["taxId"].ToString(), q["exclude"].ToString());
    var team = u.Role == "CEO" ? q["team"].ToString() : (u.Team ?? "");
    return Results.Ok(new { block = hits.Any(h => DupBlocks(h.P, team)), matches = DupView(u, hits, team) });
});
// "งานวันนี้": ดีลที่ต้องติดตามของผู้ใช้ (ตามสิทธิ์) แบ่งเป็น เลยกำหนด / วันนี้ / ภายใน 7 วัน / ยังไม่ตั้งวัน
app.MapGet("/api/prospects/today", (HttpContext c) =>
{
    var u = Current(c); if (u is null) return Results.Unauthorized(); if (!Has(u, "prospect")) return Denied(u, "prospect");
    lock (gate)
    {
        var t = TodayStr(); var wk = DateTime.Today.AddDays(7).ToString("yyyy-MM-dd", inv);
        var tr = prospects.Where(p => CanSeeP(u, p) && IsTracked(p)).ToList();
        var overdue = tr.Where(p => p.NextDate != "" && string.CompareOrdinal(p.NextDate, t) < 0).OrderBy(p => p.NextDate).ThenByDescending(p => p.EstPremium).ToList();
        var todayL = tr.Where(p => p.NextDate == t).OrderByDescending(p => p.EstPremium).ToList();
        var week = tr.Where(p => p.NextDate != "" && string.CompareOrdinal(p.NextDate, t) > 0 && string.CompareOrdinal(p.NextDate, wk) <= 0).OrderBy(p => p.NextDate).ThenByDescending(p => p.EstPremium).ToList();
        var nodate = tr.Where(p => p.Probability > 0 && p.NextDate == "").OrderByDescending(p => p.EstPremium).ToList();
        List<object> G(List<Prospect> l, int n) => l.Take(n).Select(p => PView(p, u)).ToList();
        return Results.Ok(new
        {
            today = t,
            counts = new { overdue = overdue.Count, today = todayL.Count, week = week.Count, nodate = nodate.Count },
            groups = new { overdue = G(overdue, 100), today = G(todayL, 100), week = G(week, 100), nodate = G(nodate, 50) }
        });
    }
});
// Dashboard ภาพรวม: คำนวณจากสูตรเดียวกับตาราง (FC = EST x %Probability, Non-active = 0) ไม่ใช้ค่า FC จาก Excel
app.MapGet("/api/prospects/dashboard", (HttpContext c) =>
{
    var u = Current(c); if (u is null) return Results.Unauthorized(); if (!Has(u, "prospect")) return Denied(u, "prospect");
    var team = c.Request.Query["team"].ToString();
    lock (gate)
    {
        var rows = prospects.Where(p => CanSeeP(u, p) && (team.Length == 0 || team == "All" || p.Team == team)).ToList();
        var t = TodayStr();
        object Agg(string name, List<Prospect> l)
        {
            int won = l.Count(p => p.Probability == 1), lose = l.Count(p => p.Probability == 0);
            return new { name, deals = l.Count, estPremium = l.Sum(p => p.EstPremium), fcPremium = Math.Round(l.Sum(p => p.EstPremium * EffP(p.Probability)), 2), fcComm = Math.Round(l.Sum(p => p.EstPremium * p.CommPct * EffP(p.Probability)), 2),
                won, wonPremium = l.Where(p => p.Probability == 1).Sum(p => p.EstPremium), lose, winRate = won + lose > 0 ? (double?)Math.Round(100.0 * won / (won + lose), 1) : null,
                overdue = l.Count(p => IsTracked(p) && p.NextDate != "" && string.CompareOrdinal(p.NextDate, t) < 0) };
        }
        var open = rows.Where(p => p.Probability > 0 && p.Probability < 1).ToList();
        var wonL = rows.Where(p => p.Probability == 1).ToList(); var loseL = rows.Where(p => p.Probability == 0).ToList(); var naL = rows.Where(p => p.Probability < 0).ToList();
        var stages = new[] { 0.25, 0.5, 0.75, 1, 0, -1 }.Select(pr => { var l = rows.Where(p => Math.Abs(p.Probability - pr) < 1e-9).ToList();
            return new { value = pr, label = pr < 0 ? "N/A" : $"{pr * 100:0}%", stage = Stage(pr), deals = l.Count, estPremium = l.Sum(p => p.EstPremium), fcPremium = Math.Round(l.Sum(p => p.EstPremium * EffP(p.Probability)), 2) }; }).ToList();
        var months = Months.Append("").Select(m => { var l = rows.Where(p => p.Month == m).ToList(); var a = Kpi(l);
            return new { month = m == "" ? "(blank)" : m, deals = a.Deals, estPremium = a.EstPremium, fcPremium = a.FcPremium, fcComm = a.FcComm, wonPremium = l.Where(p => p.Probability == 1).Sum(p => p.EstPremium) }; }).Where(m => m.deals > 0).ToList();
        string? by = u.Role == "Member" ? null : (u.Role == "CEO" && (team.Length == 0 || team == "All")) ? "team" : "sales";
        var breakdown = by == "team" ? rows.GroupBy(p => p.Team).OrderBy(g => g.Key).Select(g => Agg(g.Key, g.ToList())).ToList()
            : by == "sales" ? rows.GroupBy(p => p.Sales).OrderBy(g => g.Key).Select(g => Agg(g.Key, g.ToList())).ToList() : new List<object>();
        int won0 = wonL.Count, lose0 = loseL.Count;
        return Results.Ok(new
        {
            scope = u.Role, team = team.Length == 0 ? "All" : team, by,
            kpi = new
            {
                deals = rows.Count, openDeals = open.Count, openEst = open.Sum(p => p.EstPremium), openFcPremium = Math.Round(open.Sum(p => p.EstPremium * p.Probability), 2),
                wonDeals = won0, wonPremium = wonL.Sum(p => p.EstPremium), loseDeals = lose0, nonActive = naL.Count, nonActiveEst = naL.Sum(p => p.EstPremium),
                estPremium = rows.Sum(p => p.EstPremium), fcPremium = Math.Round(rows.Sum(p => p.EstPremium * EffP(p.Probability)), 2), fcComm = Math.Round(rows.Sum(p => p.EstPremium * p.CommPct * EffP(p.Probability)), 2),
                winRate = won0 + lose0 > 0 ? (double?)Math.Round(100.0 * won0 / (won0 + lose0), 1) : null,
                overdue = rows.Count(p => IsTracked(p) && p.NextDate != "" && string.CompareOrdinal(p.NextDate, t) < 0)
            },
            stages, months, breakdown
        });
    }
});
app.MapPost("/api/prospects", async (HttpContext c) =>
{
    var u = Current(c); if (u is null) return Results.Unauthorized(); if (!Has(u, "prospect")) return Denied(u, "prospect");
    if (!Csrf(c)) return Results.StatusCode(403);
    var b = await JsonSerializer.DeserializeAsync<ProspectIn>(c.Request.Body, jopt) ?? new ProspectIn();
    string team = u.Role == "CEO" ? (b.Team ?? "") : u.Team!;
    string sales = u.Role == "Member" ? u.Name : (b.Sales ?? "");
    var owner = OwnerFor(team, sales);
    if (owner is null || TRec(team) is not { Active: true }) { Log(u.Id, "CREATE_PROSPECT", "-", "DENIED", $"team={team} sales={sales}"); return Results.Json(new { error = "ทีมหรือ Sales ไม่ถูกต้อง/ไม่มีสิทธิ์" }, statusCode: 403); }
    var err = ValidateP(b, out var quotes); if (err != null) return Results.BadRequest(new { error = err });
    var dups = DupFind(b.Company, b.CompanyEn, b.TaxId, null);
    if (dups.Any(h => DupBlocks(h.P, team))) { Log(u.Id, "CREATE_PROSPECT", "-", "DUP_BLOCKED", string.Join("; ", dups.Take(5).Select(h => $"{h.P.Id}@{h.P.Team}"))); return Results.Json(new { error = "บริษัทนี้มีทีมอื่นดูแลอยู่แล้ว บันทึกไม่ได้", dup = true, block = true, matches = DupView(u, dups, team) }, statusCode: 409); }
    if (dups.Count > 0 && !b.ConfirmDup) { Log(u.Id, "CREATE_PROSPECT", "-", "DUP_WARNED", string.Join("; ", dups.Take(5).Select(h => $"{h.P.Id}@{h.P.Team}"))); return Results.Json(new { error = "พบบริษัทนี้ในระบบแล้ว", dup = true, matches = DupView(u, dups, team) }, statusCode: 409); }
    Prospect p;
    lock (gate)
    {
        p = new Prospect($"P{nextPid++:0000}", team, b.Month ?? "", b.Company!.Trim(), b.Products!, b.Status!, sales, b.EffDate ?? "", b.Members, b.EstPremium, b.CommPct, quotes, b.Probability,
            (b.Remark ?? "").Trim(), string.IsNullOrEmpty(b.Insurer) ? null : b.Insurer, u.Name, NowStr(),
            NextAction: IsTrackedP(b.Probability) ? (b.NextAction ?? "").Trim() : "", NextDate: IsTrackedP(b.Probability) ? (b.NextDate ?? "") : "",
            Reason: b.Probability == 0 || b.Probability < 0 ? b.Reason : null,
            History: new[] { new HistoryItem(NowStr(), u.Name, $"สร้างรายการ ({PText(b.Probability)})") }.Concat(dups.Count > 0 ? new[] { new HistoryItem(NowStr(), u.Name, DupHistText(dups)) } : Array.Empty<HistoryItem>()).ToList(), OwnerId: owner.Id,
            CompanyEn: (b.CompanyEn ?? "").Trim(), AddressTh: (b.AddressTh ?? "").Trim(), AddressEn: (b.AddressEn ?? "").Trim(), BusinessType: (b.BusinessType ?? "").Trim(),
            ContactTh: (b.ContactTh ?? "").Trim(), ContactEn: (b.ContactEn ?? "").Trim(), Tel: (b.Tel ?? "").Trim(), Mobile: (b.Mobile ?? "").Trim(), TaxId: (b.TaxId ?? "").Trim());
        prospects.Add(p); Save();
    }
    Log(u.Id, "CREATE_PROSPECT", p.Id, dups.Count > 0 ? "OK_DUP_ACK" : "OK", dups.Count > 0 ? p.Company + " | ซ้ำกับ " + string.Join("; ", dups.Take(5).Select(h => $"{h.P.Id}@{h.P.Team}")) : p.Company);
    return Results.Ok(PView(p, u));
});
app.MapPut("/api/prospects/{id}", async (HttpContext c, string id) =>
{
    var u = Current(c); if (u is null) return Results.Unauthorized(); if (!Has(u, "prospect")) return Denied(u, "prospect");
    if (!Csrf(c)) return Results.StatusCode(403);
    var b = await JsonSerializer.DeserializeAsync<ProspectIn>(c.Request.Body, jopt) ?? new ProspectIn();
    Prospect? old; lock (gate) old = prospects.FirstOrDefault(x => x.Id == id);
    if (old is null || !CanSeeP(u, old)) { Log(u.Id, "UPDATE_PROSPECT", id, "DENIED"); return Results.NotFound(new { error = "ไม่พบรายการ หรือไม่มีสิทธิ์เข้าถึง" }); }
    string team = u.Role == "CEO" && !string.IsNullOrEmpty(b.Team) ? b.Team! : old.Team;
    string sales = u.Role == "Member" || string.IsNullOrEmpty(b.Sales) ? old.Sales : b.Sales!;
    var ownerId = old.OwnerId;
    if (sales != old.Sales || team != old.Team) { var ow = OwnerFor(team, sales); if (ow is null) return Results.Json(new { error = "ทีมหรือ Sales ไม่ถูกต้อง/ไม่มีสิทธิ์" }, statusCode: 403); ownerId = ow.Id; }
    var err = ValidateP(b, out var quotes); if (err != null) return Results.BadRequest(new { error = err });
    // กันข้อมูลชนกัน: ถ้าหน้าจอที่ส่งมาเป็นเวอร์ชันเก่ากว่าที่บันทึกล่าสุด ให้ปฏิเสธ
    if (b.UpdatedAt is not null && b.UpdatedAt != (old.UpdatedAt ?? "")) { Log(u.Id, "UPDATE_PROSPECT", id, "CONFLICT"); return Results.Json(new { error = $"รายการนี้ถูกแก้ไขโดย {old.UpdatedBy} ไปก่อนหน้า กรุณารีเฟรชหน้าแล้วลองใหม่" }, statusCode: 409); }
    var idChanged = NormCo(b.Company) != NormCo(old.Company) || NormCo(b.CompanyEn) != NormCo(old.CompanyEn) || DigitsOnly(b.TaxId) != DigitsOnly(old.TaxId);
    var dups = idChanged ? DupFind(b.Company, b.CompanyEn, b.TaxId, id) : new List<(Prospect P, List<string> By)>();
    if (dups.Any(h => DupBlocks(h.P, team))) { Log(u.Id, "UPDATE_PROSPECT", id, "DUP_BLOCKED", string.Join("; ", dups.Take(5).Select(h => $"{h.P.Id}@{h.P.Team}"))); return Results.Json(new { error = "บริษัทนี้มีทีมอื่นดูแลอยู่แล้ว บันทึกไม่ได้", dup = true, block = true, matches = DupView(u, dups, team) }, statusCode: 409); }
    if (dups.Count > 0 && !b.ConfirmDup) { Log(u.Id, "UPDATE_PROSPECT", id, "DUP_WARNED", string.Join("; ", dups.Take(5).Select(h => $"{h.P.Id}@{h.P.Team}"))); return Results.Json(new { error = "พบบริษัทนี้ในระบบแล้ว", dup = true, matches = DupView(u, dups, team) }, statusCode: 409); }
    var np = old with { Team = team, Sales = sales, OwnerId = ownerId, Month = b.Month ?? "", Company = b.Company!.Trim(), Products = b.Products!, Status = b.Status!, EffDate = b.EffDate ?? "", Members = b.Members,
        EstPremium = b.EstPremium, CommPct = b.CommPct, InsurerQuot = quotes, Probability = b.Probability, Remark = (b.Remark ?? "").Trim(),
        Insurer = string.IsNullOrEmpty(b.Insurer) ? null : b.Insurer, UpdatedBy = u.Name, UpdatedAt = NowStr(),
        NextAction = IsTrackedP(b.Probability) ? (b.NextAction ?? "").Trim() : "", NextDate = IsTrackedP(b.Probability) ? (b.NextDate ?? "") : "",
        Reason = b.Probability == 0 || b.Probability < 0 ? b.Reason : null,
        CompanyEn = (b.CompanyEn ?? "").Trim(), AddressTh = (b.AddressTh ?? "").Trim(), AddressEn = (b.AddressEn ?? "").Trim(), BusinessType = (b.BusinessType ?? "").Trim(),
        ContactTh = (b.ContactTh ?? "").Trim(), ContactEn = (b.ContactEn ?? "").Trim(), Tel = (b.Tel ?? "").Trim(), Mobile = (b.Mobile ?? "").Trim(), TaxId = (b.TaxId ?? "").Trim() };
    var changed = new List<string>(); var hist = new List<string>();
    if (old.Probability != np.Probability) { changed.Add($"prob {PText(old.Probability)}->{PText(np.Probability)}"); hist.Add($"สถานะ {PText(old.Probability)} → {PText(np.Probability)} ({Stage(np.Probability)})"); }
    if (old.EstPremium != np.EstPremium) { changed.Add($"prem {old.EstPremium:N0}->{np.EstPremium:N0}"); hist.Add($"EST Premium {old.EstPremium:N0} → {np.EstPremium:N0}"); }
    if (old.Sales != np.Sales) { changed.Add($"sales {old.Sales}->{np.Sales}"); hist.Add($"เปลี่ยนผู้รับผิดชอบ {old.Sales} → {np.Sales}"); }
    if (old.NextDate != np.NextDate && np.NextDate != "") hist.Add($"ตั้งวันติดตาม {np.NextDate}" + (np.NextAction != "" ? $" · {np.NextAction}" : ""));
    if (old.Reason != np.Reason && np.Reason != null) hist.Add($"เหตุผล: {np.Reason}");
    if (dups.Count > 0) { hist.Add(DupHistText(dups)); changed.Add("dup-ack " + string.Join(",", dups.Take(5).Select(h => $"{h.P.Id}@{h.P.Team}"))); }
    if (hist.Count > 0) np = np with { History = (old.History ?? new()).Concat(hist.Select(h => new HistoryItem(NowStr(), u.Name, h))).TakeLast(50).ToList() };
    lock (gate) { prospects[prospects.FindIndex(x => x.Id == id)] = np; Save(); }
    Log(u.Id, "UPDATE_PROSPECT", id, "OK", string.Join("; ", changed));
    return Results.Ok(PView(np, u));
});
app.MapDelete("/api/prospects/{id}", (HttpContext c, string id) =>
{
    var u = Current(c); if (u is null) return Results.Unauthorized(); if (!Has(u, "prospect")) return Denied(u, "prospect");
    if (!Csrf(c)) return Results.StatusCode(403);
    Prospect? p; lock (gate) p = prospects.FirstOrDefault(x => x.Id == id);
    if (p is null || !CanSeeP(u, p)) { Log(u.Id, "DELETE_PROSPECT", id, "DENIED"); return Results.NotFound(new { error = "ไม่พบรายการ หรือไม่มีสิทธิ์เข้าถึง" }); }
    if (!CanDeleteP(u, p)) { Log(u.Id, "DELETE_PROSPECT", id, "DENIED"); return Results.Json(new { error = "สมาชิกลบรายการไม่ได้ ให้ติดต่อ Manager" }, statusCode: 403); }
    lock (gate) { prospects.Remove(p); Save(); }
    Log(u.Id, "DELETE_PROSPECT", id, "OK", p.Company); return Results.Ok();
});
app.MapGet("/api/prospects/export.csv", (HttpContext c) =>
{
    var u = Current(c); if (u is null) return Results.Unauthorized(); if (!Has(u, "prospect")) return Denied(u, "prospect");
    if (u.Role == "Member") { Log(u.Id, "EXPORT", "prospect", "DENIED"); return Results.Json(new { error = "สมาชิกไม่มีสิทธิ์ Export" }, statusCode: 403); }
    string Cell(object? v) { var s = Convert.ToString(v, inv) ?? ""; if (s.Length > 0 && "=+-@\t\r".Contains(s[0])) s = "'" + s; return "\"" + s.Replace("\"", "\"\"") + "\""; }
    var sb = new StringBuilder("﻿");
    sb.AppendLine("Team,Month,Company (TH),Company (Eng),Address (TH),Address (Eng),Business Type,Contact Person (TH),Contact Person (Eng),Tel,Mobile,Tax ID,Products,Status,Sales,Eff. Date,Member,EST Premium,Comm. %,EST Comm.,Insurer - Quotations,% Probability,Stage,Remark / Action,Next Action,Next Date,Reason,FC Prem,FC Comm.,Insurer");
    int n = 0;
    lock (gate) foreach (var p in FilteredP(u, c.Request.Query).OrderBy(x => x.Id))
    {
        var ec = p.EstPremium * p.CommPct; n++;
        sb.AppendLine(string.Join(",", new object?[] { p.Team, p.Month, p.Company, p.CompanyEn, p.AddressTh, p.AddressEn, p.BusinessType, p.ContactTh, p.ContactEn, p.Tel, p.Mobile, p.TaxId, p.Products, p.Status, p.Sales, p.EffDate, p.Members, p.EstPremium, p.CommPct, ec,
            string.Join("/", p.InsurerQuot), p.Probability < 0 ? "Non-active" : p.Probability, Stage(p.Probability), p.Remark, p.NextAction, p.NextDate, p.Reason, p.EstPremium * EffP(p.Probability), ec * EffP(p.Probability), p.Insurer }.Select(Cell)));
    }
    Log(u.Id, "EXPORT", "prospect", "OK", $"{n} rows");
    return Results.File(Encoding.UTF8.GetBytes(sb.ToString()), "text/csv; charset=utf-8", "prospects.csv");
});

// ---------- Budget API: Target / Actual / Performance ----------
string NowMs() => DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff", inv);
bool YearOk(int y) => y >= 2024 && y <= 2040;
TeamDef? TDef(string t) { var r = TRec(t); return r == null ? null : new TeamDef(r.Name, r.Division, r.Product); }
string[] BTeams() => teamRecs.OrderBy(x => x.Order).Select(x => x.Name).ToArray();
string[] ViewTeams(User u) => u.Role == "CEO" ? BTeams() : u.Team is null ? Array.Empty<string>() : new[] { u.Team };
bool CanManageTeam(User u, string team) => (u.Role == "CEO" || (u.Role == "Manager" && u.Team == team)) && TRec(team) is { Active: true };
List<User> TeamMembers(string team) => users.Where(x => x.Role == "Member" && x.Team == team && x.Active).OrderBy(x => x.Id).ToList();
decimal R2(decimal v) => Math.Round(v, 2, MidpointRounding.AwayFromZero);
decimal? Ach(decimal actual, decimal target) => target > 0 ? R2(actual / target * 100) : null;
int[] Months12 = Enumerable.Range(1, 12).ToArray();
(int[], string) PeriodOf(string period, int m) => period switch
{
    "quarter" => (Enumerable.Range((m - 1) / 3 * 3 + 1, 3).ToArray(), "Q" + ((m - 1) / 3 + 1)),
    "ytd" => (Enumerable.Range(1, m).ToArray(), "YTD"),
    "year" => (Months12, "FY"),
    _ => (new[] { m }, "M" + m)
};
// สถานะ Achievement: ไม่มีเป้า -> No Target, ไม่มีการบันทึกยอด -> No Data (ไม่จัดเป็น Critical)
string StatusOf(decimal? ach, bool hasTarget, bool hasData) => !hasTarget ? "No Target" : !hasData ? "No Data" : ach < 50 ? "Critical" : ach < 80 ? "Below Target" : ach < 100 ? "Near Target" : ach < 120 ? "Achieved" : "Outstanding";
bool BadNum(decimal? v, bool allowNeg) => v is null ? false : (v.Value > 100_000_000_000m || v.Value < (allowNeg ? -100_000_000_000m : 0m));
object TView(TLine l, User u) => new { l.Id, l.Year, l.Team, division = TDef(l.Team)?.Division, l.Product, l.Biz, l.Prem, l.Comm, l.UpdatedBy, l.UpdatedAt, canEdit = CanManageTeam(u, l.Team) };
bool ParseYear(HttpContext c, out int y) => int.TryParse(c.Request.Query["year"], out y) && YearOk(y);
IResult? BudgetGate(HttpContext c, out User? u, bool write = false, bool notMember = false)
{
    u = Current(c); if (u is null) return Results.Unauthorized();
    if (write && !Csrf(c)) return Results.StatusCode(403);
    if (!Has(u, "budget")) return Denied(u, "budget");
    if (notMember && u.Role == "Member") { Log(u.Id, "BUDGET", c.Request.Path, "DENIED(member)"); return Results.Json(new { error = "สมาชิกไม่มีสิทธิ์ใช้งานส่วนนี้" }, statusCode: 403); }
    return null;
}

app.MapGet("/api/bgt/meta", (HttpContext c) =>
{
    var gate0 = BudgetGate(c, out var u); if (gate0 != null) return gate0; u = u!;
    lock (gate)
    {
        int year = bseed.Year;
        var lastM = acts.Where(a => a.Year == year).Select(a => a.Month).DefaultIfEmpty(1).Max();
        var years = tlines.Select(x => x.Year).Concat(acts.Select(x => x.Year)).Concat(new[] { year - 1, year, year + 1 }).Where(YearOk).Distinct().OrderBy(x => x).ToList();
        var mgr = u.Role != "Member";
        return Results.Ok(new
        {
            role = u.Role, team = u.Team, year, month = lastM, years, divisions = Divisions, products = BProducts, bizTypes = BizTypes,
            teams = ViewTeams(u).Select(t => new { team = t, division = TDef(t)?.Division, product = TDef(t)?.Product }),
            manageTeams = BTeams().Where(t => CanManageTeam(u, t)),
            canTarget = mgr, canEntry = mgr, canRank = mgr,
            thresholds = new[] { new { min = 0, label = "Critical" }, new { min = 50, label = "Below Target" }, new { min = 80, label = "Near Target" }, new { min = 100, label = "Achieved" }, new { min = 120, label = "Outstanding" } },
            sampleCount = acts.Count(a => a.Sample) + inds.Count(i => i.Sample)
        });
    }
});

// ---- เป้า (Target) รายทีม / Product / NB-RW × 12 เดือน ----
app.MapGet("/api/bgt/targets", (HttpContext c) =>
{
    var g = BudgetGate(c, out var u, notMember: true); if (g != null) return g; u = u!;
    if (!ParseYear(c, out var y)) return Results.BadRequest(new { error = "ปีไม่ถูกต้อง" });
    lock (gate)
    {
        var vt = ViewTeams(u);
        var ls = tlines.Where(l => l.Year == y && vt.Contains(l.Team)).OrderBy(l => l.Biz == "RW" ? 0 : 1).ThenBy(l => TRec(l.Team)?.Order ?? 999).ThenBy(l => l.Product).Select(l => TView(l, u)).ToList();
        return Results.Ok(new { year = y, lines = ls });
    }
});
app.MapPut("/api/bgt/targets", async (HttpContext c) =>
{
    var g = BudgetGate(c, out var u, write: true, notMember: true); if (g != null) return g; u = u!;
    if (!ParseYear(c, out var y)) return Results.BadRequest(new { error = "ปีไม่ถูกต้อง" });
    var b = await JsonSerializer.DeserializeAsync<TargetsIn>(c.Request.Body, jopt) ?? new TargetsIn();
    lock (gate)
    {
        var seen = new HashSet<string>(); var plan = new List<(TLine? old, TLineIn inn)>();
        foreach (var inn in b.Lines ?? new())
        {
            var td = TDef(inn.Team ?? "");
            if (td is null || !CanManageTeam(u, td.Team)) { Log(u.Id, "SAVE_TARGET", inn.Team ?? "-", "DENIED"); return Results.Json(new { error = $"ไม่มีสิทธิ์แก้เป้าของทีม {inn.Team}" }, statusCode: 403); }
            if (!BProducts.Contains(inn.Product ?? "")) return Results.BadRequest(new { error = "Product ไม่ถูกต้อง" });
            if (!BizTypes.Contains(inn.Biz ?? "")) return Results.BadRequest(new { error = "Business Type ต้องเป็น NB หรือ RW" });
            if (inn.Prem is not { Length: 12 } || inn.Comm is not { Length: 12 }) return Results.BadRequest(new { error = "ต้องมีข้อมูลครบ 12 เดือน" });
            if (inn.Prem.Concat(inn.Comm).Any(v => BadNum(v, false))) return Results.BadRequest(new { error = $"ตัวเลขเป้าของ {td.Team} ({inn.Product}/{inn.Biz}) ไม่ถูกต้อง (ต้องไม่ติดลบ และไม่เกิน 100,000 ล้าน)" });
            if (!seen.Add($"{td.Team}|{inn.Product}|{inn.Biz}")) return Results.BadRequest(new { error = $"แถวซ้ำ: {td.Team} ({inn.Product}/{inn.Biz})" });
            var old = !string.IsNullOrEmpty(inn.Id) ? tlines.FirstOrDefault(x => x.Id == inn.Id && x.Year == y) : null;
            if (!string.IsNullOrEmpty(inn.Id) && old is null) return Results.NotFound(new { error = "ไม่พบแถวเป้าที่ต้องการแก้ (อาจถูกลบแล้ว) กรุณารีเฟรช" });
            if (old is null && tlines.Any(x => x.Year == y && x.Team == td.Team && x.Product == inn.Product && x.Biz == inn.Biz)) return Results.Json(new { error = $"มีแถว {td.Team} ({inn.Product}/{inn.Biz}) อยู่แล้ว กรุณารีเฟรช" }, statusCode: 409);
            if (old != null)
            {
                if (!CanManageTeam(u, old.Team)) return Results.Json(new { error = "ไม่มีสิทธิ์แก้แถวนี้" }, statusCode: 403);
                if (old.Team != td.Team || old.Product != inn.Product || old.Biz != inn.Biz) return Results.BadRequest(new { error = "แก้ Team/Product/Type ของแถวเดิมไม่ได้ ให้ลบแล้วเพิ่มใหม่" });
                if ((inn.UpdatedAt ?? "") != (old.UpdatedAt ?? "")) return Results.Json(new { error = $"แถว {old.Team} ({old.Product}/{old.Biz}) ถูกแก้โดยผู้อื่นแล้ว กรุณารีเฟรชก่อนบันทึก" }, statusCode: 409);
            }
            plan.Add((old, inn));
        }
        var dels = new List<TLine>();
        foreach (var id in b.DeleteIds ?? new())
        {
            var d = tlines.FirstOrDefault(x => x.Id == id && x.Year == y);
            if (d is null) continue;
            if (!CanManageTeam(u, d.Team)) return Results.Json(new { error = "ไม่มีสิทธิ์ลบแถวนี้" }, statusCode: 403);
            dels.Add(d);
        }
        var notes = new List<string>(); int changed = 0;
        foreach (var (old, inn) in plan)
        {
            if (old is null)
            { tlines.Add(new TLine { Id = $"T{nextTid++:000}", Year = y, Team = inn.Team!, Product = inn.Product!, Biz = inn.Biz!, Prem = inn.Prem!, Comm = inn.Comm!, UpdatedBy = u.Name, UpdatedAt = NowMs() }); changed++; notes.Add($"+{inn.Team}/{inn.Product}/{inn.Biz}"); }
            else if (!old.Prem.SequenceEqual(inn.Prem!) || !old.Comm.SequenceEqual(inn.Comm!))
            { notes.Add($"{old.Team}/{old.Product}/{old.Biz} prem {old.Prem.Sum():N0}->{inn.Prem!.Sum():N0}, comm {old.Comm.Sum():N0}->{inn.Comm!.Sum():N0}"); old.Prem = inn.Prem!; old.Comm = inn.Comm!; old.UpdatedBy = u.Name; old.UpdatedAt = NowMs(); changed++; }
        }
        foreach (var d in dels) { tlines.Remove(d); notes.Add($"-{d.Team}/{d.Product}/{d.Biz}"); }
        if (changed > 0 || dels.Count > 0) { Save(); Log(u.Id, "SAVE_TARGET", y.ToString(), "OK", string.Join("; ", notes)); }
        return Results.Ok(new { saved = changed, deleted = dels.Count });
    }
});
app.MapPost("/api/bgt/targets/copy-prev", (HttpContext c) =>
{
    var g = BudgetGate(c, out var u, write: true, notMember: true); if (g != null) return g; u = u!;
    if (!ParseYear(c, out var y)) return Results.BadRequest(new { error = "ปีไม่ถูกต้อง" });
    lock (gate)
    {
        var src = tlines.Where(l => l.Year == y - 1 && CanManageTeam(u, l.Team)).ToList();
        if (src.Count == 0) return Results.BadRequest(new { error = $"ไม่มีเป้าปี {y - 1} ที่คัดลอกได้ในขอบเขตของคุณ" });
        int n = 0;
        foreach (var l in src.Where(l => !tlines.Any(x => x.Year == y && x.Team == l.Team && x.Product == l.Product && x.Biz == l.Biz)))
        { tlines.Add(new TLine { Id = $"T{nextTid++:000}", Year = y, Team = l.Team, Product = l.Product, Biz = l.Biz, Prem = (decimal[])l.Prem.Clone(), Comm = (decimal[])l.Comm.Clone(), UpdatedBy = u.Name, UpdatedAt = NowMs() }); n++; }
        if (n > 0) { Save(); Log(u.Id, "COPY_TARGET", $"{y - 1}->{y}", "OK", $"{n} lines"); }
        return Results.Ok(new { copied = n, skipped = src.Count - n });
    }
});

// ---- เป้ารายบุคคล (Optional) ----
app.MapGet("/api/bgt/ind-targets", (HttpContext c) =>
{
    var g = BudgetGate(c, out var u, notMember: true); if (g != null) return g; u = u!;
    if (!ParseYear(c, out var y)) return Results.BadRequest(new { error = "ปีไม่ถูกต้อง" });
    var team = u.Role == "Manager" ? u.Team! : c.Request.Query["team"].ToString();
    if (TDef(team) is null || !CanManageTeam(u, team)) return Results.Json(new { error = "ไม่มีสิทธิ์ หรือไม่ระบุทีม" }, statusCode: 403);
    lock (gate)
        return Results.Ok(new { year = y, team, rows = TeamMembers(team).Select(m =>
        { var i = inds.FirstOrDefault(x => x.Year == y && x.MemberId == m.Id); return new { memberId = m.Id, name = m.Name, prem = i?.Prem ?? new decimal[12], comm = i?.Comm ?? new decimal[12], has = i != null, updatedAt = i?.UpdatedAt ?? "" }; }).ToList() });
});
app.MapPut("/api/bgt/ind-targets", async (HttpContext c) =>
{
    var g = BudgetGate(c, out var u, write: true, notMember: true); if (g != null) return g; u = u!;
    if (!ParseYear(c, out var y)) return Results.BadRequest(new { error = "ปีไม่ถูกต้อง" });
    var team = u.Role == "Manager" ? u.Team! : c.Request.Query["team"].ToString();
    if (TDef(team) is null || !CanManageTeam(u, team)) return Results.Json(new { error = "ไม่มีสิทธิ์ หรือไม่ระบุทีม" }, statusCode: 403);
    var b = await JsonSerializer.DeserializeAsync<IndIn>(c.Request.Body, jopt) ?? new IndIn();
    lock (gate)
    {
        var mem = TeamMembers(team); var notes = new List<string>(); var plan = new List<(User m, IndT? old, IndRowIn r)>();
        foreach (var r in b.Rows ?? new())
        {
            var m = mem.FirstOrDefault(x => x.Id == r.MemberId); if (m is null) return Results.BadRequest(new { error = "มีรายชื่อที่ไม่ใช่สมาชิกของทีมนี้" });
            if (r.Prem is not { Length: 12 } || r.Comm is not { Length: 12 } || r.Prem.Concat(r.Comm).Any(v => BadNum(v, false))) return Results.BadRequest(new { error = $"ตัวเลขเป้าของ {m.Name} ไม่ถูกต้อง" });
            var old = inds.FirstOrDefault(x => x.Year == y && x.MemberId == m.Id);
            if (old != null && (r.UpdatedAt ?? "") != (old.UpdatedAt ?? "")) return Results.Json(new { error = $"เป้าของ {m.Name} ถูกแก้โดยผู้อื่นแล้ว กรุณารีเฟรช" }, statusCode: 409);
            plan.Add((m, old, r));
        }
        int n = 0;
        foreach (var (m, old, r) in plan)
        {
            if (old is null) { if (r.Prem!.All(v => v == 0) && r.Comm!.All(v => v == 0)) continue; inds.Add(new IndT { Id = $"I{nextIid++:000}", Year = y, MemberId = m.Id, Prem = r.Prem!, Comm = r.Comm!, UpdatedBy = u.Name, UpdatedAt = NowMs() }); n++; notes.Add($"+{m.Name}"); }
            else if (!old.Prem.SequenceEqual(r.Prem!) || !old.Comm.SequenceEqual(r.Comm!)) { notes.Add($"{m.Name} prem {old.Prem.Sum():N0}->{r.Prem!.Sum():N0}"); old.Prem = r.Prem!; old.Comm = r.Comm!; old.UpdatedBy = u.Name; old.UpdatedAt = NowMs(); old.Sample = false; n++; }
        }
        if (n > 0) { Save(); Log(u.Id, "SAVE_IND_TARGET", $"{team} {y}", "OK", string.Join("; ", notes)); }
        return Results.Ok(new { saved = n });
    }
});

// ---- ยอดจริง (Actual) รายสมาชิก/เดือน: NB/RW × Premium/Commission ----
object ActRow(User m, int y, int mo, string team)
{
    var rs = acts.Where(a => a.Year == y && a.Month == mo && a.Team == team && a.MemberId == m.Id).ToList();
    var nb = rs.FirstOrDefault(a => a.Biz == "NB"); var rw = rs.FirstOrDefault(a => a.Biz == "RW");
    return new { memberId = m.Id, name = m.Name, nbPrem = nb?.Prem, rwPrem = rw?.Prem, nbComm = nb?.Comm, rwComm = rw?.Comm, remark = rs.Select(a => a.Remark).FirstOrDefault(x => !string.IsNullOrEmpty(x)) ?? "",
        updatedBy = rs.OrderByDescending(a => a.UpdatedAt).FirstOrDefault()?.UpdatedBy, updatedAt = rs.Select(a => a.UpdatedAt).DefaultIfEmpty("").Max(), has = rs.Count > 0, sample = rs.Any(a => a.Sample) };
}
app.MapGet("/api/bgt/actuals", (HttpContext c) =>
{
    var g = BudgetGate(c, out var u); if (g != null) return g; u = u!;
    if (!ParseYear(c, out var y) || !int.TryParse(c.Request.Query["month"], out var mo) || mo < 1 || mo > 12) return Results.BadRequest(new { error = "ปี/เดือนไม่ถูกต้อง" });
    var team = u.Role == "CEO" ? c.Request.Query["team"].ToString() : u.Team ?? "";
    if (TDef(team) is null) return Results.BadRequest(new { error = "กรุณาเลือกทีม" });
    lock (gate)
    {
        var mem = MembersOf(team, y, mo); if (u.Role == "Member") mem = mem.Where(x => x.Id == u.Id).ToList();
        return Results.Ok(new { year = y, month = mo, team, product = TDef(team)!.Product, canEdit = CanManageTeam(u, team), rows = mem.Select(m => ActRow(m, y, mo, team)).ToList() });
    }
});
app.MapPut("/api/bgt/actuals", async (HttpContext c) =>
{
    var g = BudgetGate(c, out var u, write: true, notMember: true); if (g != null) return g; u = u!;
    var b = await JsonSerializer.DeserializeAsync<ActIn>(c.Request.Body, jopt) ?? new ActIn();
    if (!YearOk(b.Year) || b.Month < 1 || b.Month > 12) return Results.BadRequest(new { error = "ปี/เดือนไม่ถูกต้อง" });
    var td = TDef(b.Team ?? "");
    if (td is null || !CanManageTeam(u, td.Team)) { Log(u.Id, "SAVE_ACTUAL", b.Team ?? "-", "DENIED"); return Results.Json(new { error = "ไม่มีสิทธิ์บันทึกยอดของทีมนี้" }, statusCode: 403); }
    lock (gate)
    {
        var mem = MembersOf(td.Team, b.Year, b.Month); var work = new List<(User m, ActRowIn r)>();
        foreach (var r in b.Rows ?? new())
        {
            var m = mem.FirstOrDefault(x => x.Id == r.MemberId); if (m is null) return Results.BadRequest(new { error = "มีรายชื่อที่ไม่ใช่สมาชิกของทีมนี้" });
            if (new[] { r.NbPrem, r.RwPrem, r.NbComm, r.RwComm }.Any(v => BadNum(v, true))) return Results.BadRequest(new { error = $"ตัวเลขของ {m.Name} ไม่ถูกต้อง" });
            if (new[] { r.NbPrem, r.RwPrem, r.NbComm, r.RwComm }.Any(v => v < 0) && string.IsNullOrWhiteSpace(r.Remark)) return Results.BadRequest(new { error = $"ยอดติดลบของ {m.Name} ต้องระบุเหตุผลในช่อง Remark" });
            if ((r.Remark ?? "").Length > 500) return Results.BadRequest(new { error = "Remark ยาวเกินไป (ไม่เกิน 500 ตัวอักษร)" });
            var cur = acts.Where(a => a.Year == b.Year && a.Month == b.Month && a.Team == td.Team && a.MemberId == m.Id).ToList();
            var curAt = cur.Select(a => a.UpdatedAt).DefaultIfEmpty("").Max();
            if (cur.Count > 0 && (r.UpdatedAt ?? "") != curAt) return Results.Json(new { error = $"ยอดของ {m.Name} ถูกแก้โดยผู้อื่นแล้ว กรุณารีเฟรชก่อนบันทึก" }, statusCode: 409);
            work.Add((m, r));
        }
        var notes = new List<string>(); int n = 0;
        foreach (var (m, r) in work)
            foreach (var (biz, p, cm) in new[] { ("NB", r.NbPrem, r.NbComm), ("RW", r.RwPrem, r.RwComm) })
            {
                var old = acts.FirstOrDefault(a => a.Year == b.Year && a.Month == b.Month && a.Team == td.Team && a.MemberId == m.Id && a.Product == td.Product && a.Biz == biz);
                var remark = (r.Remark ?? "").Trim();
                if (p is null && cm is null) { if (old != null) { acts.Remove(old); n++; notes.Add($"{m.Name} {biz} ลบ"); } continue; }
                if (old is null) { acts.Add(new ActRec { Id = $"A{nextAid++:0000}", Year = b.Year, Month = b.Month, Team = td.Team, MemberId = m.Id, Product = td.Product, Biz = biz, Prem = p, Comm = cm, Remark = remark, UpdatedBy = u.Name, UpdatedAt = NowMs() }); n++; notes.Add($"{m.Name} {biz} +{p:N0}/{cm:N0}"); }
                else if (old.Prem != p || old.Comm != cm || old.Remark != remark) { notes.Add($"{m.Name} {biz} {old.Prem:N0}/{old.Comm:N0}->{p:N0}/{cm:N0}"); old.Prem = p; old.Comm = cm; old.Remark = remark; old.UpdatedBy = u.Name; old.UpdatedAt = NowMs(); old.Sample = false; n++; }
            }
        if (n > 0) { Save(); Log(u.Id, "SAVE_ACTUAL", $"{td.Team} {b.Year}-{b.Month:00}", "OK", string.Join("; ", notes)); }
        return Results.Ok(new { saved = n });
    }
});
app.MapPost("/api/bgt/clear-sample", (HttpContext c) =>
{
    var g = BudgetGate(c, out var u, write: true); if (g != null) return g; u = u!;
    if (u.Role != "CEO") return Results.Json(new { error = "เฉพาะ CEO" }, statusCode: 403);
    lock (gate) { int a = acts.RemoveAll(x => x.Sample), i = inds.RemoveAll(x => x.Sample); Save(); Log(u.Id, "CLEAR_SAMPLE", "budget", "OK", $"actual {a}, individual target {i}"); return Results.Ok(new { actuals = a, individualTargets = i }); }
});

// ---- ผลงาน: คำนวณกลาง (ใช้ร่วม Dashboard / ตาราง / Leaderboard / Export) ----
object BuildPerf(User u, int y, int m, string period, string team, string product, string biz, string division)
{
    var (ms, label) = PeriodOf(period, m);
    var isMember = u.Role == "Member"; var selfId = isMember ? u.Id : null;
    var vt = ViewTeams(u).Where(t => (team == "" || t == team) && (division == "" || TDef(t)?.Division == division)).ToArray();
    bool PB(string p, string b) => (product == "" || p == product) && (biz == "" || b == biz);
    List<ActRec> A(int yy) => acts.Where(a => a.Year == yy && (selfId != null || vt.Contains(a.Team)) && PB(a.Product, a.Biz) && (selfId == null || a.MemberId == selfId)).ToList();
    List<TLine> L(string[] ts, int yy) => tlines.Where(l => l.Year == yy && ts.Contains(l.Team) && PB(l.Product, l.Biz)).ToList();
    decimal SumL(List<TLine> ls, bool prem, int[] mm) => ls.Sum(l => mm.Sum(k => (prem ? l.Prem : l.Comm)[k - 1]));
    decimal SumA(IEnumerable<ActRec> rs, bool prem, int[] mm) => rs.Where(a => mm.Contains(a.Month)).Sum(a => (prem ? a.Prem : a.Comm) ?? 0m);
    decimal SumI(string mid, int yy, bool prem, int[] mm) { var i = inds.FirstOrDefault(x => x.Year == yy && x.MemberId == mid); return i == null ? 0 : mm.Sum(k => (prem ? i.Prem : i.Comm)[k - 1]); }
    decimal Tgt(int yy, bool prem, int[] mm) => isMember ? SumI(u.Id, yy, prem, mm) : SumL(L(vt, yy), prem, mm);
    var cur = A(y);
    object Summ(bool prem)
    {
        var tb = Tgt(y, prem, ms); var ac = SumA(cur, prem, ms); var ytd = Enumerable.Range(1, m).ToArray();
        var tY = Tgt(y, prem, ytd); var aY = SumA(cur, prem, ytd);
        var prevRecs = A(y - 1); decimal? prev = prevRecs.Count > 0 ? SumA(prevRecs, prem, ms) : null;
        decimal? yoy = prev is > 0 && cur.Any(a => ms.Contains(a.Month)) ? R2((ac - prev.Value) / prev.Value * 100) : null;   // ไม่มียอดปีนี้ในช่วงนั้น = ยังไม่มีข้อมูล ไม่คำนวณ YoY
        return new { budget = tb, actual = ac, ach = Ach(ac, tb), remaining = Math.Max(tb - ac, 0), surplus = Math.Max(ac - tb, 0), ytdBudget = tY, ytdActual = aY, ytdAch = Ach(aY, tY),
            annualBudget = Tgt(y, prem, Months12), monthBudget = Tgt(y, prem, new[] { m }), monthActual = SumA(cur, prem, new[] { m }), prevActual = prev, yoy };
    }
    var monthly = Months12.Select(k => new { m = k, budgetPrem = Tgt(y, true, new[] { k }), actualPrem = SumA(cur, true, new[] { k }), budgetComm = Tgt(y, false, new[] { k }), actualComm = SumA(cur, false, new[] { k }), hasData = cur.Any(a => a.Month == k) }).ToList();
    var split = isMember ? new List<object>() : BizTypes.Select(bz =>
    {
        var ls = tlines.Where(l => l.Year == y && vt.Contains(l.Team) && l.Biz == bz && (product == "" || l.Product == product)).ToList();
        var rs = cur.Where(a => a.Biz == bz).ToList();
        return (object)new { biz = bz, budgetPrem = SumL(ls, true, ms), actualPrem = SumA(rs, true, ms), budgetComm = SumL(ls, false, ms), actualComm = SumA(rs, false, ms) };
    }).ToList();
    var teamRows = isMember ? new List<object>() : vt.Select(t =>
    {
        var ls = L(new[] { t }, y); var rs = cur.Where(a => a.Team == t).ToList();
        decimal bp = SumL(ls, true, ms), ap = SumA(rs, true, ms), bc = SumL(ls, false, ms), ac2 = SumA(rs, false, ms); var has = rs.Any(a => ms.Contains(a.Month));
        return (object)new { team = t, division = TDef(t)?.Division, product = TDef(t)?.Product, members = MembersInPeriod(t, y, ms).Count(x => x.Active), budgetPrem = bp, actualPrem = ap, achPrem = Ach(ap, bp), remainingPrem = Math.Max(bp - ap, 0),
            budgetComm = bc, actualComm = ac2, achComm = Ach(ac2, bc), status = StatusOf(Ach(ap, bp), bp > 0, has), hasData = has, lastUpdated = rs.Select(a => a.UpdatedAt).DefaultIfEmpty("").Max() };
    }).ToList();
    var memberRows = (isMember ? new List<(User, string)> { (u, u.Team!) } : vt.SelectMany(vtt => MembersInPeriod(vtt, y, ms).Select(x => (x, vtt))).ToList()).Select(pr =>
    {
        var (mm, t) = pr; var rs = cur.Where(a => a.MemberId == mm.Id && a.Team == t).ToList(); var has = rs.Any(a => ms.Contains(a.Month));
        decimal ip = SumI(mm.Id, y, true, ms), ic = SumI(mm.Id, y, false, ms), ap = SumA(rs, true, ms), ac2 = SumA(rs, false, ms);
        decimal tb = SumL(L(new[] { t }, y), true, ms);
        decimal ta = acts.Where(a => a.Year == y && a.Team == t && PB(a.Product, a.Biz) && ms.Contains(a.Month)).Sum(a => a.Prem ?? 0m);
        decimal tbc = SumL(L(new[] { t }, y), false, ms), tac = acts.Where(a => a.Year == y && a.Team == t && PB(a.Product, a.Biz) && ms.Contains(a.Month)).Sum(a => a.Comm ?? 0m);
        var hasInd = ip > 0;
        return (object)new { memberId = mm.Id, name = mm.Name, team = t, indTargetPrem = ip, indTargetComm = ic, actualPrem = ap, actualComm = ac2, achPrem = Ach(ap, ip), achComm = Ach(ac2, ic),
            teamContribution = Ach(ap, tb), salesContribution = Ach(ap, ta), teamContributionComm = Ach(ac2, tbc), salesContributionComm = Ach(ac2, tac), remaining = hasInd ? Math.Max(ip - ap, 0) : (decimal?)null, status = StatusOf(Ach(ap, ip), hasInd, has), hasData = has, hasTarget = hasInd, lastUpdated = rs.Select(a => a.UpdatedAt).DefaultIfEmpty("").Max() };
    }).ToList();
    object? Top(IEnumerable<object> rows, string nameProp)
    {
        var best = rows.Select(r => (r, ap: (decimal)r.GetType().GetProperty("actualPrem")!.GetValue(r)!, has: (bool)r.GetType().GetProperty("hasData")!.GetValue(r)!)).Where(x => x.has).OrderByDescending(x => x.ap).FirstOrDefault();
        return best.r is null ? null : new { name = best.r.GetType().GetProperty(nameProp)!.GetValue(best.r), actualPrem = best.ap };
    }
    return new
    {
        year = y, month = m, period, label, scope = isMember ? "self" : u.Role == "CEO" ? "company" : "team", months = ms, hasData = cur.Any(a => ms.Contains(a.Month)),
        prem = Summ(true), comm = Summ(false), monthly, split, teams = teamRows, members = memberRows, topTeam = Top(teamRows, "team"), topMember = isMember ? null : Top(memberRows, "name"),
        lastUpdated = cur.Select(a => a.UpdatedAt).DefaultIfEmpty("").Max(), exec = u.Role == "CEO" ? ExecBlock(y) : null
    };
}
object ExecBlock(int y)
{
    var ls = tlines.Where(l => l.Year == y).ToList(); var pls = tlines.Where(l => l.Year == y - 1).ToList();
    decimal S(IEnumerable<TLine> q, bool prem) => q.Sum(l => (prem ? l.Prem : l.Comm).Sum());
    object Row(string label, Func<TLine, bool> sel, bool prem, decimal grand)
    {
        var per = Divisions.Select(d => S(ls.Where(l => sel(l) && TDef(l.Team)?.Division == d), prem)).ToArray(); var tot = per.Sum();
        decimal? prev = pls.Count > 0 ? S(pls.Where(sel), prem) : null;
        return new { label, per, total = tot, pct = grand > 0 ? R2(tot / grand * 100) : (decimal?)null, prev, vsPrev = prev is > 0 ? R2((tot - prev.Value) / prev.Value * 100) : (decimal?)null };
    }
    decimal gp = S(ls, true), gc = S(ls, false);
    return new
    {
        divisions = Divisions,
        nbrw = new[] { Row("Premium — NB", l => l.Biz == "NB", true, gp), Row("Premium — RW", l => l.Biz == "RW", true, gp), Row("Premium — Total", l => true, true, gp),
            Row("Commission — NB", l => l.Biz == "NB", false, gc), Row("Commission — RW", l => l.Biz == "RW", false, gc), Row("Commission — Total", l => true, false, gc) },
        products = BProducts.SelectMany(p => new[] { Row($"{p} — Premium", l => l.Product == p, true, gp), Row($"{p} — Commission", l => l.Product == p, false, gc) }).ToArray()
    };
}
app.MapGet("/api/bgt/performance", (HttpContext c) =>
{
    var g = BudgetGate(c, out var u); if (g != null) return g; u = u!;
    if (!ParseYear(c, out var y) || !int.TryParse(c.Request.Query["month"], out var m) || m < 1 || m > 12) return Results.BadRequest(new { error = "ปี/เดือนไม่ถูกต้อง" });
    string Q(string k) => c.Request.Query[k].ToString(); var period = Q("period"); if (!new[] { "month", "quarter", "ytd", "year" }.Contains(period)) period = "month";
    var team = Q("team") == "All" ? "" : Q("team"); var product = Q("product") == "All" ? "" : Q("product"); var biz = Q("biz") == "All" ? "" : Q("biz"); var div = Q("division") == "All" ? "" : Q("division");
    if (team != "" && TDef(team) is null) return Results.BadRequest(new { error = "ทีมไม่ถูกต้อง" });
    if (team != "" && u.Role != "CEO" && team != u.Team) { Log(u.Id, "VIEW_PERF", team, "DENIED"); return Results.Json(new { error = "ไม่มีสิทธิ์ดูข้อมูลทีมนี้" }, statusCode: 403); }
    lock (gate) return Results.Ok(BuildPerf(u, y, m, period, team, product, biz, div));
});



// ---------- Admin API ----------
object UView(User x) => new { x.Id, x.Name, x.Role, x.Team, modules = x.Modules, x.Active, x.Pending, x.Registered, x.MustChange, x.CreatedAt, x.Placeholder, openDeals = OpenDealsOf(x.Id).Count };
app.MapGet("/api/admin/users", (HttpContext c) =>
{
    var u = Current(c); if (u is null) return Results.Unauthorized(); if (!Has(u, "admin")) return Denied(u, "admin");
    return Results.Ok(new { users = users.OrderByDescending(x => x.Pending).ThenBy(x => x.Registered ? 0 : 1).Select(UView), allModules = AllModules, roles = Roles, teams = Teams() });
});
app.MapPut("/api/admin/users/{id}", async (HttpContext c, string id) =>
{
    var u = Current(c); if (u is null) return Results.Unauthorized(); if (!Has(u, "admin")) return Denied(u, "admin");
    if (!Csrf(c)) return Results.StatusCode(403);
    var b = await JsonSerializer.DeserializeAsync<UserIn>(c.Request.Body, jopt) ?? new UserIn();
    var t = users.FirstOrDefault(x => x.Id == id); if (t is null) return Results.NotFound(new { error = "ไม่พบผู้ใช้" });
    var mods = (b.Modules ?? new()).Distinct().ToList();
    if (mods.Any(m => !AllModules.Contains(m))) return Results.BadRequest(new { error = "โมดูลไม่ถูกต้อง" });
    if (!Roles.Contains(b.Role)) return Results.BadRequest(new { error = "Role ไม่ถูกต้อง" });
    var team = b.Role == "CEO" ? null : b.Team;
    if (b.Role != "CEO" && (team is null || !Teams().Contains(team))) return Results.BadRequest(new { error = "Team ไม่ถูกต้อง" });
    if (t.Pending && !b.Active) return Results.BadRequest(new { error = "บัญชีที่รออนุมัติ: ใช้ปุ่ม อนุมัติ หรือ ปฏิเสธ" });
    if (!t.Pending && t.Team != null && b.Role != "CEO" && team != t.Team) return Bad("การย้ายทีมต้องทำในแท็บ \"ทีมและลูกทีม\" (ระบุเดือนที่มีผลและวิธีจัดการดีลที่ยังเปิดอยู่เพื่อเก็บประวัติ) — หน้านี้เปลี่ยนทีมของบัญชีที่ใช้งานแล้วไม่ได้");
    if (b.Role == "Manager" && users.Any(x => x.Id != t.Id && x.Role == "Manager" && x.Team == team && !x.Pending && x.Active)) return Bad("ทีมนี้มี Manager อยู่แล้ว (1 ทีมต่อ 1 Manager) — ใช้ \"เปลี่ยน Manager\" ในแท็บ ทีมและลูกทีม", 409);
    if (t.Active && !b.Active && OpenDealsOf(t.Id) is { Count: > 0 } od) { Log(u.Id, "ADMIN_USER", id, "DENIED(open deals)", $"ปิดบัญชีไม่ได้: ดีลเปิด {od.Count}"); return Results.Json(new { error = $"ปิดบัญชีไม่ได้: ยังมีดีลที่เปิดอยู่ {od.Count} รายการ — โอนดีลให้คนอื่นก่อน (ปุ่ม \"โอนดีลทั้งหมดให้…\")", openDeals = od.Count }, statusCode: 409); }
    var newName = t.Name;
    if (t.Registered && !string.IsNullOrWhiteSpace(b.Name) && b.Name.Trim() != t.Name)
    {
        newName = b.Name.Trim();
        if (newName.Length < 2 || newName.Length > 80 || newName.Any(char.IsControl) || newName.IndexOfAny(new[] { '<', '>' }) >= 0) return Results.BadRequest(new { error = "ชื่อที่แสดงไม่ถูกต้อง (2–80 ตัวอักษร)" });
        if (users.Any(x => x.Id != t.Id && string.Equals(x.Name, newName, StringComparison.OrdinalIgnoreCase))) return Results.Conflict(new { error = "ชื่อที่แสดงซ้ำกับผู้ใช้อื่น" });
    }
    if (t.Id == u.Id && (!b.Active || b.Role != t.Role || !mods.Contains("admin"))) { Log(u.Id, "ADMIN_USER", id, "DENIED(self-lockout)"); return Results.Json(new { error = "แก้สิทธิ์ admin/Role/สถานะของตัวเองไม่ได้ (กันล็อกตัวเองออก)" }, statusCode: 403); }
    var changes = new List<string>();
    if (t.Pending) changes.Add("อนุมัติบัญชี");
    if (t.Name != newName) changes.Add($"name {t.Name}->{newName}");
    if (t.Role != b.Role) changes.Add($"role {t.Role}->{b.Role}");
    if (t.Team != team) changes.Add($"team {t.Team}->{team}");
    if (t.Active != b.Active) changes.Add($"active {t.Active}->{b.Active}");
    var added = mods.Except(t.Modules).ToList(); var removed = t.Modules.Except(mods).ToList();
    if (added.Count > 0) changes.Add("+" + string.Join(",", added)); if (removed.Count > 0) changes.Add("-" + string.Join(",", removed));
    lock (gate) { t.Role = b.Role!; t.Team = team; t.Active = b.Active; t.Modules = mods; t.Name = newName; t.Pending = false; if (b.Active) t.Placeholder = false; Reconcile(t, Cur()); Save(); }
    if (!b.Active) foreach (var kv in sessions.Where(kv => kv.Value.UserId == t.Id).ToList()) sessions.TryRemove(kv.Key, out _);
    Log(u.Id, "ADMIN_USER", id, "OK", string.Join("; ", changes));
    return Results.Ok(UView(t));
});
app.MapPost("/api/admin/users/{id}/reject", (HttpContext c, string id) =>
{
    var u = Current(c); if (u is null) return Results.Unauthorized(); if (!Has(u, "admin")) return Denied(u, "admin"); if (!Csrf(c)) return Results.StatusCode(403);
    lock (gate)
    {
        var t = users.FirstOrDefault(x => x.Id == id); if (t is null) return Results.NotFound(new { error = "ไม่พบผู้ใช้" });
        if (!t.Pending) return Results.BadRequest(new { error = "ปฏิเสธได้เฉพาะบัญชีที่รออนุมัติ (บัญชีที่ใช้งานแล้วให้ปิดการใช้งานแทน)" });
        users.Remove(t); Save();
    }
    Log(u.Id, "ADMIN_REJECT", id, "OK", "ปฏิเสธคำขอสมัคร"); return Results.Ok(new { ok = true });
});
app.MapPost("/api/admin/users/{id}/reset-password", (HttpContext c, string id) =>
{
    var u = Current(c); if (u is null) return Results.Unauthorized(); if (!Has(u, "admin")) return Denied(u, "admin"); if (!Csrf(c)) return Results.StatusCode(403);
    var t = users.FirstOrDefault(x => x.Id == id); if (t is null) return Results.NotFound(new { error = "ไม่พบผู้ใช้" });
    if (t.Id == u.Id) return Results.BadRequest(new { error = "รีเซ็ตรหัสผ่านตัวเองไม่ได้ — ใช้ เปลี่ยนรหัสผ่าน แทน" });
    if (t.Pending) return Results.BadRequest(new { error = "บัญชีนี้ยังรออนุมัติ" });
    var temp = TempPw(); var hashed = Hash(temp);
    lock (gate) { t.PwHash = hashed; t.MustChange = true; Save(); }
    foreach (var kv in sessions.Where(kv => kv.Value.UserId == t.Id).ToList()) sessions.TryRemove(kv.Key, out _);
    fails.TryRemove(t.Id, out _);
    Log(u.Id, "ADMIN_RESET_PW", id, "OK", "ออกรหัสชั่วคราว (ผู้ใช้ต้องเปลี่ยนเมื่อเข้าครั้งแรก)");
    c.Response.Headers.CacheControl = "no-store";
    return Results.Ok(new { tempPassword = temp });
});
// ================= ก. จัดการทีมและลูกทีม (เฉพาะผู้ดูแลสิทธิ์) =================
IResult? AdminGate(HttpContext c, out User? u, bool write = false)
{
    u = Current(c); if (u is null) return Results.Unauthorized();
    if (!Has(u, "admin")) return Denied(u, "admin");
    if (write && !Csrf(c)) return Results.StatusCode(403);
    return null;
}
IResult Bad(string msg, int code = 400) => Results.Json(new { error = msg }, statusCode: code);
string? ValidTeamName(string? n)
{
    n = (n ?? "").Trim();
    if (n.Length < 1 || n.Length > 20 || n.Any(char.IsControl) || n.IndexOfAny(new[] { '<', '>', '"', '\'', '&', '/', '\\', '%', '?', '#' }) >= 0) return "ชื่อทีมไม่ถูกต้อง (1–20 ตัวอักษร ห้ามอักขระพิเศษ)";
    return null;
}
object TeamRefs(TeamRec t) => new { deals = prospects.Count(p => p.Team == t.Name), openDeals = prospects.Count(p => p.Team == t.Name && IsTracked(p)), targets = tlines.Count(l => l.Team == t.Name), actuals = acts.Count(a => a.Team == t.Name), history = hists.Count(h => h.Team == t.Name), users = users.Count(x => x.Team == t.Name && !x.Pending) };
int RefTotal(TeamRec t) => prospects.Count(p => p.Team == t.Name) + tlines.Count(l => l.Team == t.Name) + acts.Count(a => a.Team == t.Name) + hists.Count(h => h.Team == t.Name) + users.Count(x => x.Team == t.Name && !x.Pending);
string UName(string id) => users.FirstOrDefault(x => x.Id == id)?.Name ?? id;
object MoveView(ScheduledMove m) => new { m.Id, m.UserId, userName = UName(m.UserId), m.FromTeam, m.ToTeam, m.Eff, m.Reason, m.DealMode, m.DealTo, dealToName = m.DealTo == null ? null : UName(m.DealTo), m.By, m.At, m.Status };

app.MapGet("/api/admin/teams", (HttpContext c) =>
{
    var g = AdminGate(c, out var u); if (g != null) return g;
    lock (gate) return Results.Ok(new
    {
        divisions = Divisions, products = BProducts, month = Cur(),
        teams = teamRecs.OrderBy(x => x.Order).Select(t => new
        {
            t.Id, t.Name, t.Division, t.Product, t.Active, t.Order,
            manager = users.Where(x => x.Role == "Manager" && x.Team == t.Name && !x.Pending && x.Active).Select(x => new { x.Id, x.Name }).FirstOrDefault(),
            members = users.Where(x => x.Role == "Member" && x.Team == t.Name && !x.Pending).OrderBy(x => x.Id).Select(x => new { x.Id, x.Name, x.Active, x.Placeholder, openDeals = OpenDealsOf(x.Id).Count }).ToList(),
            refs = TeamRefs(t), canDelete = RefTotal(t) == 0
        }).ToList(),
        moves = moves.OrderByDescending(x => x.Id).Take(100).Select(MoveView).ToList(),
        history = hists.OrderBy(h => h.UserId).ThenBy(h => h.From).Select(h => new { h.Kind, h.UserId, userName = UName(h.UserId), h.Team, h.From, h.To }).ToList(),
        candidates = users.Where(x => x.Role != "CEO" && !x.Pending && x.Active && x.Team != null).OrderBy(x => x.Id).Select(x => new { x.Id, x.Name, x.Role, x.Team }).ToList()
    });
});
app.MapPost("/api/admin/teams", async (HttpContext c) =>
{
    var g = AdminGate(c, out var u, true); if (g != null) return g; u = u!;
    var b = await JsonSerializer.DeserializeAsync<TeamIn>(c.Request.Body, jopt) ?? new TeamIn();
    var err = ValidTeamName(b.Name); if (err != null) return Bad(err);
    var name = b.Name!.Trim(); var division = b.Division ?? "TS"; var product = b.Product ?? "Group EB";
    if (!Divisions.Contains(division) || !BProducts.Contains(product)) return Bad("Division/Product ไม่ถูกต้อง");
    lock (gate)
    {
        if (teamRecs.Any(x => NormTeam(x.Name) == NormTeam(name))) { Log(u.Id, "TEAM_CREATE", name, "DENIED(duplicate)"); return Bad($"ชื่อทีมซ้ำกับ \"{teamRecs.First(x => NormTeam(x.Name) == NormTeam(name)).Name}\" (ไม่สนตัวพิมพ์และช่องว่าง)", 409); }
        var id = $"TM{teamRecs.Count + 1:00}"; while (teamRecs.Any(x => x.Id == id)) id += "x";
        var t = new TeamRec { Id = id, Name = name, Division = division, Product = product, Active = true, Order = teamRecs.Count == 0 ? 0 : teamRecs.Max(x => x.Order) + 1 };
        teamRecs.Add(t); Save(); Log(u.Id, "TEAM_CREATE", name, "OK", $"division={division} product={product}");
        return Results.Ok(new { t.Id, t.Name });
    }
});
app.MapPut("/api/admin/teams/{id}", async (HttpContext c, string id) =>
{
    var g = AdminGate(c, out var u, true); if (g != null) return g; u = u!;
    var b = await JsonSerializer.DeserializeAsync<TeamIn>(c.Request.Body, jopt) ?? new TeamIn();
    lock (gate)
    {
        var t = teamRecs.FirstOrDefault(x => x.Id == id); if (t is null) return Bad("ไม่พบทีม", 404);
        var ch = new List<string>(); var name = b.Name?.Trim() ?? t.Name;
        if (name != t.Name)
        {
            var err = ValidTeamName(name); if (err != null) return Bad(err);
            if (teamRecs.Any(x => x.Id != t.Id && NormTeam(x.Name) == NormTeam(name))) { Log(u.Id, "TEAM_RENAME", t.Name, "DENIED(duplicate)", name); return Bad("ชื่อทีมซ้ำกับทีมอื่น (ไม่สนตัวพิมพ์และช่องว่าง)", 409); }
        }
        var division = b.Division ?? t.Division; var product = b.Product ?? t.Product; var active = b.Active ?? t.Active;
        if (!Divisions.Contains(division) || !BProducts.Contains(product)) return Bad("Division/Product ไม่ถูกต้อง");
        if (t.Active && !active)
        {
            var mem = users.Count(x => x.Team == t.Name && !x.Pending && x.Active); var od = prospects.Count(p => p.Team == t.Name && IsTracked(p));
            if (mem > 0 || od > 0) { Log(u.Id, "TEAM_DEACTIVATE", t.Name, "DENIED", $"members={mem} openDeals={od}"); return Bad($"ปิดทีมไม่ได้: ยังมีสมาชิก/Manager {mem} คน และดีลที่เปิดอยู่ {od} รายการ — ย้ายออกก่อน", 409); }
        }
        var old = t.Name;
        if (name != old)
        {
            for (int i = 0; i < prospects.Count; i++) if (prospects[i].Team == old) prospects[i] = prospects[i] with { Team = name };
            foreach (var l in tlines.Where(l => l.Team == old)) l.Team = name; foreach (var a in acts.Where(a => a.Team == old)) a.Team = name;
            foreach (var x in users.Where(x => x.Team == old)) x.Team = name; foreach (var h in hists.Where(h => h.Team == old)) h.Team = name;
            foreach (var mv in moves) { if (mv.FromTeam == old) mv.FromTeam = name; if (mv.ToTeam == old) mv.ToTeam = name; }
            t.Name = name; ch.Add($"name {old}->{name}");
        }
        if (t.Division != division) { ch.Add($"division {t.Division}->{division}"); t.Division = division; }
        if (t.Product != product) { ch.Add($"product {t.Product}->{product}"); t.Product = product; }
        if (t.Active != active) { ch.Add($"active {t.Active}->{active}"); t.Active = active; }
        if (ch.Count > 0) { Save(); Log(u.Id, active == t.Active && ch.Any(x => x.StartsWith("active")) ? (active ? "TEAM_ACTIVATE" : "TEAM_DEACTIVATE") : "TEAM_UPDATE", t.Name, "OK", string.Join("; ", ch)); }
        return Results.Ok(new { t.Id, t.Name, t.Active });
    }
});
app.MapDelete("/api/admin/teams/{id}", (HttpContext c, string id) =>
{
    var g = AdminGate(c, out var u, true); if (g != null) return g; u = u!;
    lock (gate)
    {
        var t = teamRecs.FirstOrDefault(x => x.Id == id); if (t is null) return Bad("ไม่พบทีม", 404);
        if (RefTotal(t) > 0) { Log(u.Id, "TEAM_DELETE", t.Name, "DENIED(has data)", JsonSerializer.Serialize(TeamRefs(t), jopt)); return Bad("ลบทีมที่มีข้อมูลอ้างอิง (ดีล/เป้า/ยอดจริง/ประวัติสมาชิก/ผู้ใช้) ไม่ได้ — ใช้ \"ปิดใช้งาน\" แทน", 409); }
        teamRecs.Remove(t); Save(); Log(u.Id, "TEAM_DELETE", t.Name, "OK"); return Results.Ok(new { ok = true });
    }
});
// ----- ชื่อหัวข้อและลำดับเมนู/แท็บ: ทุกคนที่ login อ่านได้ (ใช้แสดงผล), แก้ได้เฉพาะผู้ดูแลสิทธิ์ -----
app.MapGet("/api/ui-config", (HttpContext c) => Current(c) is null ? Results.Unauthorized() : Results.Ok(UiView()));
app.MapPut("/api/admin/ui-config", async (HttpContext c) =>
{
    var g = AdminGate(c, out var u, true); if (g != null) return g; u = u!;
    var b = await JsonSerializer.DeserializeAsync<UiCfgIn>(c.Request.Body, jopt) ?? new UiCfgIn();
    var newLabels = new Dictionary<string, string>(); var newOrder = new Dictionary<string, List<string>>();
    foreach (var (k, v) in b.Labels ?? new())
    {
        var parts = k.Split('.'); if (parts.Length != 2 || !uiDefs.TryGetValue(parts[0], out var def) || def.Items.All(i => i.Key != parts[1])) return Bad("ไม่รู้จักหัวข้อ: " + k);
        var t = (v ?? "").Trim(); if (t == "") continue;   // ว่าง = กลับไปใช้ชื่อเริ่มต้น
        if (t.Length > 24 || t.Any(char.IsControl) || t.IndexOfAny(new[] { '<', '>' }) >= 0) return Bad("ชื่อหัวข้อต้องยาว 1–24 ตัวอักษร และห้ามมี < >");
        newLabels[k] = t;
    }
    foreach (var (grp, def) in uiDefs)
    {   // ชื่อซ้ำกันในกลุ่มเดียวกันไม่ได้ (กันสับสน)
        var names = def.Items.Select(i => newLabels.TryGetValue(grp + "." + i.Key, out var l) ? l : i.Label).Select(x => x.ToLowerInvariant()).ToList();
        if (names.Distinct().Count() != names.Count) return Bad($"ชื่อหัวข้อซ้ำกันในกลุ่ม \"{def.Title}\"");
    }
    foreach (var (grp, ord) in b.Order ?? new())
    {
        if (!uiDefs.TryGetValue(grp, out var def)) return Bad("ไม่รู้จักกลุ่ม: " + grp);
        if (ord.Count != def.Items.Length || ord.Distinct().Count() != ord.Count || ord.Any(k => def.Items.All(i => i.Key != k))) return Bad($"ลำดับของ \"{def.Title}\" ไม่ครบ/ไม่ถูกต้อง");
        newOrder[grp] = ord;
    }
    lock (gate)
    {
        var before = JsonSerializer.Serialize(UiView(), jopt);
        // ส่งมาเฉพาะส่วนที่แก้: ส่วนที่ไม่ได้ส่ง คงค่าเดิม
        if (b.Labels != null) uiLabels = newLabels;
        foreach (var kv in newOrder) uiOrder[kv.Key] = kv.Value;
        var after = JsonSerializer.Serialize(UiView(), jopt);
        Save(); Log(u.Id, "UI_CONFIG", "ui", "OK", before == after ? "ไม่มีการเปลี่ยนแปลง" : "แก้ชื่อ/ลำดับหัวข้อ: " + UiSummary());
        return Results.Ok(UiView());
    }
});
app.MapPost("/api/admin/teams/reorder", async (HttpContext c) =>
{
    var g = AdminGate(c, out var u, true); if (g != null) return g; u = u!;
    var b = await JsonSerializer.DeserializeAsync<TeamIn>(c.Request.Body, jopt) ?? new TeamIn();
    lock (gate)
    {
        var ids = b.Ids ?? new(); if (ids.Count != teamRecs.Count || ids.Distinct().Count() != ids.Count || ids.Any(i => teamRecs.All(t => t.Id != i))) return Bad("รายการเรียงลำดับไม่ครบ/ไม่ถูกต้อง");
        var before = string.Join(",", teamRecs.OrderBy(x => x.Order).Select(x => x.Name));
        for (int i = 0; i < ids.Count; i++) teamRecs.First(t => t.Id == ids[i]).Order = i;
        Save(); Log(u.Id, "TEAM_REORDER", "teams", "OK", $"{before} -> {string.Join(",", teamRecs.OrderBy(x => x.Order).Select(x => x.Name))}");
        return Results.Ok(new { ok = true });
    }
});
// ย้ายลูกทีม: ?preview=1 = ดูสรุปอย่างเดียว (ไม่เขียนข้อมูล)
app.MapPost("/api/admin/teams/transfer", async (HttpContext c) =>
{
    var g = AdminGate(c, out var u, true); if (g != null) return g; u = u!;
    var b = await JsonSerializer.DeserializeAsync<TransferIn>(c.Request.Body, jopt) ?? new TransferIn();
    bool preview = c.Request.Query["preview"] == "1";
    lock (gate)
    {
        var m = users.FirstOrDefault(x => x.Id == b.UserId); if (m is null) return Bad("ไม่พบผู้ใช้", 404);
        if (m.Role != "Member" || m.Pending || !m.Active || m.Team is null) return Bad("ย้ายได้เฉพาะสมาชิก (Member) ที่เปิดใช้งานและมีทีมอยู่แล้ว — Manager ให้ใช้ \"เปลี่ยน Manager\"");
        var to = teamRecs.FirstOrDefault(x => x.Id == b.ToTeamId || x.Name == b.ToTeam); if (to is null || !to.Active) return Bad("ทีมปลายทางไม่ถูกต้อง/ถูกปิดใช้งาน");
        if (to.Name == m.Team) return Bad("อยู่ทีมนี้อยู่แล้ว");
        if (!ValidYM(b.Eff)) return Bad("เดือนที่มีผลต้องอยู่ในรูปแบบ yyyy-MM");
        var reason = (b.Reason ?? "").Trim(); if (reason.Length < 2 || reason.Length > 200) return Bad("ต้องระบุเหตุผล (2–200 ตัวอักษร)");
        var openHist = hists.FirstOrDefault(h => h.Kind == "member" && h.UserId == m.Id && h.To == null);
        if (openHist != null && string.CompareOrdinal(b.Eff!, openHist.From) <= 0 && openHist.From != "2000-01") return Bad($"เดือนที่มีผลต้องหลังเดือนที่เริ่มอยู่ทีมปัจจุบัน ({openHist.From})");
        if (moves.Any(x => x.UserId == m.Id && x.Status == "pending")) return Bad("มีการย้ายล่วงหน้าที่ยังไม่ถึงเวลาของคนนี้อยู่แล้ว — ยกเลิกก่อน", 409);
        var late = acts.Count(a => a.MemberId == m.Id && a.Team == m.Team && string.CompareOrdinal($"{a.Year:0000}-{a.Month:00}", b.Eff!) >= 0);
        if (late > 0 && TDef(m.Team)?.Product != to.Product) return Bad($"มียอดจริงของทีมเดิมตั้งแต่เดือนที่มีผล {late} รายการ และทีมใหม่เป็นคนละ Product — เลือกเดือนที่มีผลให้หลังเดือนที่บันทึกยอดล่าสุด", 409);
        var open = OpenDealsOf(m.Id); User? dealTo = null;
        if (open.Count > 0)
        {
            if (b.DealMode != "follow" && b.DealMode != "stay") return Bad($"มีดีลที่ยังเปิดอยู่ {open.Count} รายการ — ต้องเลือกว่า \"ย้ายดีลตามคน\" หรือ \"ดีลอยู่ทีมเดิมและโอนให้คนที่เลือก\"");
            if (b.DealMode == "stay")
            {
                dealTo = users.FirstOrDefault(x => x.Id == b.DealTo && x.Active && !x.Pending && (x.Role == "Member" || x.Role == "Manager") && x.Team == m.Team && x.Id != m.Id);
                if (dealTo is null) return Bad("ต้องเลือกผู้รับโอนดีลที่อยู่ในทีมเดิมและยังใช้งานอยู่");
            }
        }
        var future = string.CompareOrdinal(b.Eff!, Cur()) > 0;
        var summary = (late > 0 ? $"[ยอดจริง {late} รายการตั้งแต่เดือนที่มีผลจะนับให้ทีมใหม่ · ก่อนหน้านั้นยังเป็นของ {m.Team}] " : "") + $"ย้าย {m.Name} จาก {m.Team} → {to.Name} มีผล {b.Eff}" + (open.Count > 0 ? $" · ดีลเปิด {open.Count} รายการ → " + (b.DealMode == "follow" ? "ย้ายตามคน" : $"โอนให้ {dealTo!.Name}") : " · ไม่มีดีลเปิด") + (future ? " (ตั้งล่วงหน้า ระบบใช้จริงเมื่อถึงเดือนนั้น)" : "");
        if (preview) return Results.Ok(new { preview = true, summary, openDeals = open.Count, future });
        var mv = new ScheduledMove { Id = nextMoveId++, UserId = m.Id, FromTeam = m.Team!, ToTeam = to.Name, Eff = b.Eff!, Reason = reason, DealMode = open.Count > 0 ? b.DealMode! : "none", DealTo = dealTo?.Id, By = u.Id, At = NowStr() };
        moves.Add(mv);
        if (!future)
        {
            var err = DoMove(mv); if (err != null) { moves.Remove(mv); nextMoveId--; return Bad(err, 409); }
            foreach (var kv in sessions.Where(kv => kv.Value.UserId == m.Id).ToList()) { /* คงเซสชันไว้ */ }
        }
        Save(); Log(u.Id, "TEAM_TRANSFER", m.Id, "OK", $"{summary}; เหตุผล: {reason}");
        return Results.Ok(new { summary, applied = !future, move = MoveView(mv) });
    }
});
app.MapDelete("/api/admin/teams/moves/{mid:int}", (HttpContext c, int mid) =>
{
    var g = AdminGate(c, out var u, true); if (g != null) return g; u = u!;
    lock (gate)
    {
        var mv = moves.FirstOrDefault(x => x.Id == mid); if (mv is null) return Bad("ไม่พบรายการ", 404);
        if (mv.Status != "pending") return Bad("ยกเลิกได้เฉพาะรายการที่ยังไม่มีผล", 409);
        mv.Status = "cancelled"; Save(); Log(u.Id, "TEAM_MOVE_CANCEL", mv.UserId, "OK", $"{mv.FromTeam}->{mv.ToTeam} eff {mv.Eff}"); return Results.Ok(new { ok = true });
    }
});
app.MapPost("/api/admin/teams/{id}/manager", async (HttpContext c, string id) =>
{
    var g = AdminGate(c, out var u, true); if (g != null) return g; u = u!;
    var b = await JsonSerializer.DeserializeAsync<ManagerIn>(c.Request.Body, jopt) ?? new ManagerIn();
    lock (gate)
    {
        var t = teamRecs.FirstOrDefault(x => x.Id == id); if (t is null) return Bad("ไม่พบทีม", 404);
        if (!t.Active) return Bad("ทีมถูกปิดใช้งาน");
        var nm = users.FirstOrDefault(x => x.Id == b.UserId && !x.Pending && x.Active); if (nm is null || nm.Role == "CEO") return Bad("ผู้ใช้ที่เลือกไม่ถูกต้อง");
        if (!ValidYM(b.Eff)) return Bad("เดือนที่มีผลต้องอยู่ในรูปแบบ yyyy-MM");
        if (string.CompareOrdinal(b.Eff!, Cur()) > 0) return Bad("เปลี่ยน Manager มีผลได้ไม่เกินเดือนปัจจุบัน (ยังไม่รองรับตั้งล่วงหน้า)");
        var reason = (b.Reason ?? "").Trim(); if (reason.Length < 2 || reason.Length > 200) return Bad("ต้องระบุเหตุผล (2–200 ตัวอักษร)");
        if (moves.Any(x => x.UserId == nm.Id && x.Status == "pending")) return Bad($"{nm.Name} มีการย้ายทีมล่วงหน้าที่ยังไม่มีผลอยู่ — ยกเลิกก่อน", 409);
        if (nm.Team != null && nm.Team != t.Name) return Bad($"{nm.Name} อยู่ทีม {nm.Team} — ย้ายเข้าทีมนี้ก่อน (ระบบรองรับ Manager ทีมเดียว)", 409);
        var oldM = users.FirstOrDefault(x => x.Role == "Manager" && x.Team == t.Name && !x.Pending && x.Id != nm.Id);
        if (nm.Role == "Manager" && oldM is null) return Bad($"{nm.Name} เป็น Manager ของทีมนี้อยู่แล้ว");
        var open = hists.FirstOrDefault(h => h.Kind == "member" && h.UserId == nm.Id && h.To == null);
        if (open != null && string.CompareOrdinal(b.Eff!, open.From) <= 0 && open.From != "2000-01") return Bad($"เดือนที่มีผลต้องหลังเดือนที่ {nm.Name} เข้าทีม ({open.From})");
        var oh = hists.FirstOrDefault(h => h.Kind == "manager" && h.Team == t.Name && h.To == null);
        if (oh != null && string.CompareOrdinal(b.Eff!, oh.From) <= 0 && oh.From != "2000-01") return Bad($"เดือนที่มีผลต้องหลังเดือนที่ Manager คนเดิมเริ่ม ({oh.From})");
        var ym = b.Eff!; var oldRole = nm.Role;
        if (oldM != null) { oldM.Role = "Member"; Reconcile(oldM, ym); }
        nm.Role = "Manager"; nm.Team = t.Name; Reconcile(nm, ym);
        if (!nm.Modules.Contains("budget")) nm.Modules.Add("budget");
        Save(); Log(u.Id, "TEAM_MANAGER", t.Name, "OK", $"Manager {oldM?.Name ?? "(ไม่มี)"} -> {nm.Name} มีผล {ym}" + (oldM != null ? $" ({oldM.Name} เป็นสมาชิกทีม)" : "") + $"; เหตุผล: {reason}");
        return Results.Ok(new { ok = true, manager = nm.Name, previous = oldM?.Name });
    }
});
app.MapPost("/api/admin/users/{id}/transfer-deals", async (HttpContext c, string id) =>
{
    var g = AdminGate(c, out var u, true); if (g != null) return g; u = u!;
    var b = await JsonSerializer.DeserializeAsync<TransferDealsIn>(c.Request.Body, jopt) ?? new TransferDealsIn();
    lock (gate)
    {
        var from = users.FirstOrDefault(x => x.Id == id); if (from is null) return Bad("ไม่พบผู้ใช้", 404);
        var to = users.FirstOrDefault(x => x.Id == b.ToUserId && x.Active && !x.Pending && (x.Role == "Member" || x.Role == "Manager") && x.Team != null); if (to is null || to.Id == from.Id) return Bad("ผู้รับโอนไม่ถูกต้อง (ต้องเป็น Member/Manager ที่ใช้งานอยู่)");
        var reason = (b.Reason ?? "").Trim(); if (reason.Length < 2 || reason.Length > 200) return Bad("ต้องระบุเหตุผล (2–200 ตัวอักษร)");
        var open = OpenDealsOf(from.Id); int n = 0;
        foreach (var d in open)
        {
            var ix = prospects.FindIndex(x => x.Id == d.Id);
            prospects[ix] = AddPH(prospects[ix] with { OwnerId = to.Id, Sales = to.Name, Team = to.Team! }, u.Name, $"โอนดีลจาก {from.Name} ให้ {to.Name} ({reason})"); n++;
        }
        if (n > 0) Save();
        Log(u.Id, "TRANSFER_DEALS", from.Id, "OK", $"{n} ดีลเปิด: {from.Name} ({from.Team}) -> {to.Name} ({to.Team}); เหตุผล: {reason}");
        return Results.Ok(new { transferred = n });
    }
});
// ================= ข. นำเข้าข้อมูลจาก Excel (Import Wizard) =================
// ไฟล์ถูกประมวลผลในหน่วยความจำของเซิร์ฟเวอร์เครื่องนี้เท่านั้น: ไม่เขียนลงดิสก์ ไม่ส่งออกภายนอก และทิ้งทันทีเมื่อนำเข้าเสร็จ/ยกเลิก/หมดเวลา (30 นาที)
var impSessions = new ConcurrentDictionary<string, ImpSession>();
string NormWs(string? s) => string.Join(" ", (s ?? "").Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
string NormKey(string? s) => NormWs(s).ToUpperInvariant();
string NormName(string? s) => NormWs(s).ToLowerInvariant();
string HdrKey(string? s) => new string((s ?? "").Where(char.IsLetterOrDigit).ToArray()).ToLowerInvariant();
int ColNum(string? letters) { int n = 0; foreach (var ch in (letters ?? "").Trim().ToUpperInvariant()) { if (ch < 'A' || ch > 'Z') return 0; n = n * 26 + (ch - 'A' + 1); } return n; }
string ColName(int n) { var s = ""; while (n > 0) { n--; s = (char)('A' + n % 26) + s; n /= 26; } return s; }
string CellTxt(XCell? c) => c is null ? "" : c.S != null ? c.S.Trim() : c.N != null ? c.N.Value.ToString("0.##########", inv) : "";
XCell? CellAt(XSheet sh, int row, string? col) { var ci = ColNum(col); return ci > 0 && sh.Rows.TryGetValue(row, out var r) && r.TryGetValue(ci, out var c) ? c : null; }
double? CellNum(XCell? c)
{
    if (c is null) return null; if (c.N != null) return c.N;
    var s = (c.S ?? "").Replace(",", "").Replace(" ", "").Trim(); if (s == "" || s == "-") return null;
    return double.TryParse(s, NumberStyles.Float, inv, out var d) ? d : null;
}
void ImpGc() { foreach (var kv in impSessions.Where(kv => kv.Value.Created < DateTime.UtcNow.AddMinutes(-30)).ToList()) impSessions.TryRemove(kv.Key, out _); }
XSheet ImpSheet(ImpSession s, string name)
{
    lock (s) { if (s.Cache.TryGetValue(name, out var c)) return c; var sh = XlsxReader.ReadSheet(s.Bytes, s.Sheets.First(x => x.Name == name).Path, s.Shared); sh.Name = name; s.Cache[name] = sh; return sh; }
}
int MonthIdx(string key)
{
    var n = new[] { "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec" };
    if (key.Length < 3) return 0;
    for (int i = 0; i < 12; i++) if (key == n[i] || (key.StartsWith(n[i]) && key.Length <= 12 && key.Skip(3).All(ch => char.IsLetter(ch)))) return i + 1;
    return 0;
}
int GuessHeaderRow(XSheet sh, string kind)
{
    int best = 0, bestScore = 0;
    foreach (var rn in sh.Rows.Keys.Where(k => k <= 40).OrderBy(k => k))
    {
        var keys = sh.Rows[rn].Values.Select(c => HdrKey(CellTxt(c))).ToList();
        int score = kind == "prospect" ? keys.Count(k => k is "team" or "company" or "companyth" or "products" or "status" or "sales" or "effdate" or "estpremium" or "probability" or "insurer")
            : keys.Count(k => MonthIdx(k) > 0) + keys.Count(k => k is "team" or "product" or "products" or "biz" or "businesstype" or "type" or "annual" or "member" or "sales");
        if (score > bestScore) { bestScore = score; best = rn; }
    }
    return bestScore >= (kind == "prospect" ? 4 : 6) ? best : 0;
}
Dictionary<string, string> SuggestMap(XSheet sh, int hr, string kind)
{
    var res = new Dictionary<string, string>(); if (hr <= 0 || !sh.Rows.TryGetValue(hr, out var hdr)) return res;
    var syn = kind == "prospect" ? new Dictionary<string, string[]> {
        ["team"] = new[] { "team" }, ["month"] = new[] { "month" }, ["company"] = new[] { "company", "companyth", "บริษัท" }, ["products"] = new[] { "products", "product" }, ["status"] = new[] { "status" },
        ["sales"] = new[] { "sales", "salesname" }, ["effDate"] = new[] { "effdate", "effectivedate" }, ["members"] = new[] { "member" }, ["estPremium"] = new[] { "estpremium", "estimatepremium" },
        ["commPct"] = new[] { "comm", "commpercent" }, ["insurerQuot"] = new[] { "insurerquotations", "insurerquotation" }, ["probability"] = new[] { "probability" }, ["remark"] = new[] { "remarkaction", "remark" }, ["insurer"] = new[] { "insurer" } }
        : new Dictionary<string, string[]> { ["team"] = new[] { "team" }, ["member"] = new[] { "member", "sales", "salesmember", "salesname" }, ["product"] = new[] { "product", "products" }, ["biz"] = new[] { "biz", "businesstype", "type", "nbrw" }, ["annual"] = new[] { "annual", "fy", "year", "yearly" } };
    foreach (var (f, names) in syn) foreach (var (ci, c) in hdr.OrderBy(x => x.Key)) if (names.Contains(HdrKey(CellTxt(c)))) { res[f] = ColName(ci); break; }
    if (kind != "prospect") foreach (var (ci, c) in hdr.OrderBy(x => x.Key)) { var mi = MonthIdx(HdrKey(CellTxt(c))); if (mi > 0 && !res.ContainsKey("m" + mi)) res["m" + mi] = ColName(ci); }
    return res;
}
bool ParseXDate(XCell? c, out string iso, out string? err, out bool buddhist)
{
    iso = ""; err = null; buddhist = false; if (c is null) return true;
    DateTime? dt = null;
    if (c.N != null) { var n = c.N.Value; if (n >= 1 && n < 2958466) { try { dt = DateTime.FromOADate(n); } catch { } } if (dt is null) { err = $"เลขวันที่ \"{n}\" ไม่ถูกต้อง"; return false; } }
    else
    {
        var s = (c.S ?? "").Trim(); if (s == "" || s.Equals("TBA", StringComparison.OrdinalIgnoreCase) || s == "-") return true;
        if (DateTime.TryParseExact(s, new[] { "dd/MM/yyyy", "d/M/yyyy", "dd-MM-yyyy", "d-M-yyyy", "yyyy-MM-dd", "dd.MM.yyyy", "d/M/yy", "yyyy/MM/dd", "yyyy-MM-dd HH:mm:ss", "dd/MM/yyyy HH:mm:ss" }, inv, DateTimeStyles.None, out var d)) dt = d;
        else if (double.TryParse(s, NumberStyles.Float, inv, out var n2) && n2 >= 1 && n2 < 2958466) dt = DateTime.FromOADate(n2);
        else { err = $"วันที่ \"{s}\" อ่านไม่ได้ (ใช้ dd/mm/yyyy หรือเลขวันที่ Excel)"; return false; }
    }
    var v = dt!.Value; if (v.Year > 2400 && v.Year < 2700) { v = v.AddYears(-543); buddhist = true; }
    if (v.Year < 1990 || v.Year > 2100) { err = $"ปี {v.Year} ผิดปกติ"; return false; }
    iso = v.ToString("yyyy-MM-dd", inv); return true;
}
string? CanonList(string? raw, string[] list) { var k = NormKey(raw); return list.FirstOrDefault(x => NormKey(x) == k) ?? list.FirstOrDefault(x => NormKey(x).Replace(" ", "") == k.Replace(" ", "")); }
User? ActiveInTeam(string id, string team) => users.FirstOrDefault(x => x.Id == id && !x.Pending && (x.Role == "Member" || x.Role == "Manager") && x.Team == team);

ImpCtx AnalyzeImport(ImpSession s, ImpReq r)
{
    var cx = new ImpCtx { Kind = r.Kind ?? "" };
    if (r.Kind is not ("prospect" or "target" or "actual")) { cx.Blocking.Add("ชนิดข้อมูลที่นำเข้าไม่ถูกต้อง"); return cx; }
    var shMeta = s.Sheets.FirstOrDefault(x => x.Name == r.Sheet); if (shMeta.Name == null) { cx.Blocking.Add("ไม่พบ Sheet ที่เลือก"); return cx; }
    XSheet sh; try { sh = ImpSheet(s, shMeta.Name); } catch (Exception) { cx.Blocking.Add("อ่าน Sheet นี้ไม่ได้ (โครงสร้างไฟล์ผิดปกติ)"); return cx; }
    var hr = r.HeaderRow; if (hr < 1 || hr > 1000 || !sh.Rows.ContainsKey(hr)) { cx.Blocking.Add("ระบุแถวหัวตารางไม่ถูกต้อง (แถวนั้นว่าง/ไม่มี)"); return cx; }
    var map = r.Mapping ?? new(); string? Col(string f) => map.TryGetValue(f, out var c) && ColNum(c) > 0 ? c.Trim().ToUpperInvariant() : null;
    var rows = sh.Rows.Keys.Where(k => k > hr).OrderBy(k => k).ToList();
    var dupMode = r.DupMode is "update" or "reject" ? r.DupMode : "skip"; cx.DupMode = dupMode;
    void Err(int row, string msg) { cx.ErrTotal++; if (cx.Errors.Count < 300) cx.Errors.Add(new { row, message = msg }); }
    // ---- ผู้ใช้/เจ้าของ ----
    var ownerMissing = new Dictionary<string, (string name, int count, HashSet<string> teams)>();
    var newOwners = new Dictionary<string, (string name, string team)>();
    (User? u, string? newKey) ResolveOwner(string raw, string? team)
    {
        var key = NormName(raw); string? dec = null; r.OwnerMap?.TryGetValue(key, out dec);
        if (dec == "__manager__") { var mg = users.FirstOrDefault(x => x.Role == "Manager" && x.Team == team && !x.Pending && x.Active); if (mg != null) return (mg, null); }
        else if (dec == "__new__" && team != null && raw != "") { var pk = $"{key}|{NormTeam(team)}"; newOwners[pk] = (raw, team); return (null, pk); }
        else if (!string.IsNullOrEmpty(dec)) { var x = team != null ? ActiveInTeam(dec, team) : users.FirstOrDefault(z => z.Id == dec && !z.Pending && (z.Role == "Member" || z.Role == "Manager")); if (x != null) return (x, null); }
        if (string.IsNullOrEmpty(dec))
        {
            string? sv = null; if (team != null && ownerMap.TryGetValue($"{key}|{NormTeam(team)}", out var a1)) sv = a1; else if (ownerMap.TryGetValue(key, out var a2)) sv = a2;
            if (sv == "__manager__") { var mg = users.FirstOrDefault(x => x.Role == "Manager" && x.Team == team && !x.Pending && x.Active); if (mg != null) return (mg, null); }
            else if (sv != null) { var x = team != null ? ActiveInTeam(sv, team) : users.FirstOrDefault(z => z.Id == sv && !z.Pending); if (x != null) return (x, null); }
            var cands = users.Where(x => !x.Pending && (x.Role == "Member" || x.Role == "Manager") && x.Team != null && NormName(x.Name) == key && (team == null || x.Team == team)).ToList();
            if (cands.Count == 1) return (cands[0], null);
        }
        var cur = ownerMissing.TryGetValue(key, out var o) ? o : (raw, 0, new HashSet<string>());
        cur.Item2++; if (team != null) cur.Item3.Add(team); ownerMissing[key] = cur; return (null, null);
    }
    // ---- ตารางชื่อบริษัทประกัน (Prospect) ----
    var insGroups = new Dictionary<string, Dictionary<string, int>>();
    void SeeIns(string raw) { var k = NormKey(raw); if (k == "") return; if (!insGroups.TryGetValue(k, out var g)) insGroups[k] = g = new(); var t = NormWs(raw); g[t] = g.GetValueOrDefault(t) + 1; }
    string? ResolveIns(string key, out bool unresolved)
    {   // คืน canonical; "" = ไม่ระบุ; unresolved = ต้องให้ผู้ใช้ยืนยัน
        unresolved = false; string? v = null;
        if (r.InsurerMap != null && r.InsurerMap.TryGetValue(key, out var d) && d != null) v = d;
        else if (insAlias.TryGetValue(key, out var sv)) v = sv;
        else { var hit = insList.FirstOrDefault(x => NormKey(x) == key); if (hit != null) return hit; }
        if (v == null) { unresolved = true; return null; }
        if (v == "__none__") return "";
        v = NormWs(v); if (v.Length == 0 || v.Length > 40 || v.Any(char.IsControl) || v.IndexOfAny(new[] { '<', '>', '"' }) >= 0) { unresolved = true; return null; }
        return insList.FirstOrDefault(x => NormKey(x) == NormKey(v)) ?? v;
    }
    var year = r.Year; var batchYearOk = YearOk(year);
    if (r.Kind == "prospect")
    {
        foreach (var (f, label) in new[] { ("team", "Team"), ("company", "Company"), ("products", "Products"), ("status", "Status"), ("sales", "Sales"), ("probability", "% Probability") })
            if (Col(f) == null) cx.Blocking.Add($"ยังไม่ได้แมปคอลัมน์ \"{label}\"");
        if (cx.Blocking.Count > 0) return cx;
        int fileYear = 0;
        foreach (var rn in sh.Rows.Keys.Where(k => k < hr)) foreach (var c in sh.Rows[rn].Values) { var m0 = System.Text.RegularExpressions.Regex.Match(CellTxt(c), @"(?<!\d)(20[2-3]\d)(?!\d)"); if (fileYear == 0 && m0.Success) fileYear = int.Parse(m0.Groups[1].Value, inv); }
        var tmp = new List<PTmp>();
        foreach (var rn in rows)
        {
            var teamRaw = CellTxt(CellAt(sh, rn, Col("team"))); var companyRaw = NormWs(CellTxt(CellAt(sh, rn, Col("company"))));
            if (teamRaw == "") { if (companyRaw != "") { cx.Read++; Err(rn, "ไม่มีค่าในคอลัมน์ Team (ข้ามแถว)"); } continue; }
            cx.Read++;
            var tr = teamRecs.FirstOrDefault(x => NormTeam(x.Name) == NormTeam(teamRaw));
            if (tr is null) { Err(rn, $"ไม่รู้จักทีม \"{teamRaw}\""); continue; }
            if (!tr.Active) { Err(rn, $"ทีม {tr.Name} ถูกปิดใช้งาน"); continue; }
            if (teamRaw != tr.Name) cx.W("team_norm|" + teamRaw, $"ทีม \"{teamRaw}\" ถูกรวมเข้าเป็น {tr.Name}", rn);
            if (companyRaw == "" || companyRaw.Length > 200) { Err(rn, "ชื่อบริษัทว่าง/ยาวเกิน 200 ตัวอักษร"); continue; }
            var prod = CanonList(CellTxt(CellAt(sh, rn, Col("products"))), Products); if (prod is null) { Err(rn, $"Products \"{CellTxt(CellAt(sh, rn, Col("products")))}\" ไม่อยู่ในรายการ (Group EB / CO-OP / IL / Family Club)"); continue; }
            var stt = CanonList(CellTxt(CellAt(sh, rn, Col("status"))), Statuses); if (stt is null) { Err(rn, $"Status \"{CellTxt(CellAt(sh, rn, Col("status")))}\" ต้องเป็น New Business หรือ Renew Business"); continue; }
            var salesRaw = NormWs(CellTxt(CellAt(sh, rn, Col("sales"))));
            if (!ParseXDate(CellAt(sh, rn, Col("effDate")), out var iso, out var derr, out var bud)) { Err(rn, derr!); continue; }
            if (bud) cx.W("buddhist", "พบปี พ.ศ. ในวันที่ → แปลงเป็น ค.ศ. (ลบ 543)", rn);
            if (iso != "" && fileYear > 0 && int.Parse(iso[..4], inv) != fileYear) cx.YearMis[int.Parse(iso[..4], inv)] = cx.YearMis.GetValueOrDefault(int.Parse(iso[..4], inv)) + 1;
            var monthCol = Col("month"); var monthTxt = monthCol == null ? "" : CellTxt(CellAt(sh, rn, monthCol));
            if (monthCol != null && monthTxt == "") cx.W("month_blank", "คอลัมน์ Month ว่าง (ระบบคำนวณจาก Eff. Date แทน — ไม่ใช้ค่าในคอลัมน์นี้)", rn);
            else if (monthTxt.Equals("TBA", StringComparison.OrdinalIgnoreCase)) cx.W("month_tba", "Month = TBA", rn);
            var month = iso != "" ? int.Parse(iso[5..7], inv).ToString(inv) : "TBA";
            if (iso == "") cx.W("no_date", "ไม่มี Eff. Date → Month = TBA", rn);
            int members = 0; var mc = Col("members");
            if (mc != null) { var mv = CellNum(CellAt(sh, rn, mc)); if (mv != null) { if (mv < 0 || mv > 1_000_000 || mv != Math.Floor(mv.Value)) { Err(rn, "Member ต้องเป็นจำนวนเต็ม ≥ 0"); continue; } members = (int)mv; } else if (CellTxt(CellAt(sh, rn, mc)) != "") { Err(rn, "Member ไม่ใช่ตัวเลข"); continue; } }
            double est = 0; var ec = Col("estPremium");
            if (ec != null) { var ev = CellNum(CellAt(sh, rn, ec)); if (ev is null) { if (CellTxt(CellAt(sh, rn, ec)) != "") { Err(rn, "EST Premium ไม่ใช่ตัวเลข"); continue; } cx.W("prem_blank", "EST Premium ว่าง → 0", rn); } else if (ev < 0 || ev > 1_000_000_000) { Err(rn, "EST Premium ต้องอยู่ระหว่าง 0 – 1,000,000,000"); continue; } else est = ev.Value; }
            double cp = 0; var cc = Col("commPct");
            if (cc != null) { var cv = CellNum(CellAt(sh, rn, cc)); if (cv is null) { if (CellTxt(CellAt(sh, rn, cc)) != "") { Err(rn, "Comm. % ไม่ใช่ตัวเลข"); continue; } } else { cp = cv.Value; if (cp > 1) { cp /= 100; cx.W("comm_gt1", "Comm. % มีค่า > 1 → หาร 100 (ตีความว่าเป็นเปอร์เซ็นต์)", rn); } if (cp < 0 || cp > 1) { Err(rn, "Comm. % ต้องอยู่ระหว่าง 0–100%"); continue; } } }
            var pc = CellAt(sh, rn, Col("probability")); double prob; var ptxt = CellTxt(pc);
            if (ptxt == "") { Err(rn, "% Probability ว่าง"); continue; }
            if (pc!.N != null) prob = pc.N.Value > 1 ? pc.N.Value / 100 : pc.N.Value;
            else if (double.TryParse(ptxt.TrimEnd('%').Trim(), NumberStyles.Float, inv, out var pv)) prob = ptxt.Contains('%') || pv > 1 ? pv / 100 : pv;
            else { Err(rn, $"% Probability \"{ptxt}\" อ่านไม่ได้"); continue; }
            prob = Math.Round(prob, 4); if (!new[] { 0.0, 0.25, 0.5, 0.75, 1.0 }.Any(x => Math.Abs(x - prob) < 1e-6)) { Err(rn, $"% Probability {prob * 100:0.##}% ต้องเป็น 0/25/50/75/100"); continue; }
            var qs = new List<string>(); var qc = Col("insurerQuot");
            if (qc != null) { var qt = CellTxt(CellAt(sh, rn, qc)); if (qt.Contains('/')) cx.W("quote_split", "Insurer-Quotations มีหลายบริษัทคั่นด้วย \"/\" → แยกเป็นหลายบริษัท", rn); foreach (var q in qt.Split(new[] { ',', ';', '\n', '\r', '/' }, StringSplitOptions.RemoveEmptyEntries)) { if (NormWs(q) != "") { qs.Add(NormWs(q)); SeeIns(q); } } }
            string insRaw = ""; var ic = Col("insurer"); if (ic != null) { insRaw = NormWs(CellTxt(CellAt(sh, rn, ic))); if (insRaw != "") SeeIns(insRaw); }
            var remark = Col("remark") != null ? CellTxt(CellAt(sh, rn, Col("remark"))) : ""; if (remark.Length > 1000) { remark = remark[..1000]; cx.W("remark_cut", "Remark ยาวเกิน 1,000 ตัวอักษร → ตัดเหลือ 1,000", rn); }
            var (owner, newKey) = ResolveOwner(salesRaw, tr.Name);
            if (owner is null && newKey is null && salesRaw.Equals("Special", StringComparison.OrdinalIgnoreCase)) cx.W("special", "Sales = \"Special\" ไม่ใช่ชื่อคน — ต้องเลือกเจ้าของดีล", rn);
            tmp.Add(new PTmp { Row = rn, Team = tr.Name, Company = companyRaw, Product = prod, Status = stt, SalesRaw = salesRaw, Eff = iso, Month = month, Members = members, Est = est, Comm = cp, Prob = prob, Remark = remark, QRaw = qs, InsRaw = insRaw, Owner = owner, NewOwnerKey = newKey });
        }
        cx.Valid = tmp.Count;
        foreach (var t in tmp) { cx.Inc(cx.ByTeam, t.Team); cx.Inc(cx.ByProduct, t.Product); cx.Inc(cx.ByStatus, t.Status); cx.Inc(cx.ByProb, $"{t.Prob * 100:0}%"); }
        if (cx.YearMis.Count > 0) cx.Warnings.Add(new { code = "year_mismatch", message = $"ไฟล์ระบุปี {fileYear} แต่ Eff. Date ของ {cx.YearMis.Values.Sum()} แถวเป็นปี {string.Join(", ", cx.YearMis.Keys.OrderBy(x => x))} — ตรวจดูว่าตั้งใจหรือไม่ (เตือนครั้งเดียว ไม่บล็อก)", count = cx.YearMis.Values.Sum(), rows = new int[0] });
        var insFinal = new Dictionary<string, string>();
        foreach (var (key, g) in insGroups.OrderByDescending(x => x.Value.Values.Sum()))
        {
            var cn = ResolveIns(key, out var un);
            if (!un) { insFinal[key] = cn!; if (cn != "" && !insList.Contains(cn!)) cx.NewInsurers.Add(cn!); if (cn != "" && g.Keys.Any(k => k != cn)) cx.InsAuto++; continue; }
            var top = g.OrderByDescending(x => x.Value).First().Key;
            var sug = insList.FirstOrDefault(x => x != "OTHER" && key.Length >= 3 && (NormKey(x).Contains(key) || key.Contains(NormKey(x))));
            cx.UnresIns.Add(new { key, count = g.Values.Sum(), variants = g.OrderByDescending(x => x.Value).Select(x => new { raw = x.Key, count = x.Value }).ToList(), suggest = sug, useFile = top });
        }
        if (cx.UnresIns.Count > 0) cx.Blocking.Add($"มีชื่อบริษัทประกันที่ต้องยืนยัน {cx.UnresIns.Count} ชื่อ (ขั้นตรวจข้อมูล)");
        foreach (var (key, v) in ownerMissing.OrderByDescending(x => x.Value.count))
            cx.UnresOwn.Add(new { key, name = v.name, count = v.count, teams = v.teams.OrderBy(x => x).ToList(), suggestions = users.Where(x => !x.Pending && (x.Role == "Member" || x.Role == "Manager") && x.Team != null && v.teams.Contains(x.Team)).OrderBy(x => x.Team).ThenBy(x => x.Id).Select(x => new { x.Id, x.Name, x.Team, x.Role, x.Active }).ToList() });
        if (cx.UnresOwn.Count > 0) cx.Blocking.Add($"มีชื่อเซลส์ที่ยังจับคู่ไม่ได้ {ownerMissing.Values.Sum(x => x.count)} แถว ({cx.UnresOwn.Count} ชื่อ) — ต้องเลือกเจ้าของก่อนยืนยัน (ห้ามนำเข้าดีลที่ไม่มีเจ้าของ)");
        cx.NewOwners = newOwners.Values.ToList();
        string DK(string company, string team, string prod, string st, string eff) => $"{NormName(company)}|{team}|{prod}|{st}|{eff}";
        var existing = new Dictionary<string, Prospect>(); foreach (var p in prospects) existing.TryAdd(DK(p.Company, p.Team, p.Products, p.Status, p.EffDate), p);
        var seenInFile = new Dictionary<string, int>();
        foreach (var t in tmp)
        {
            string MapIns(string raw) => insFinal.TryGetValue(NormKey(raw), out var v) ? v : "";
            var quotes = t.QRaw.Select(MapIns).Where(x => x != "").Distinct().ToArray(); var ins = t.InsRaw == "" ? null : MapIns(t.InsRaw); if (ins == "") ins = null;
            if (t.Prob == 1 && ins == null) cx.W("won_no_insurer", "ดีล Won (100%) ที่ไม่มี Insurer ที่ปิดการขาย — นำเข้าได้ แต่ควรเติมภายหลัง", t.Row);
            var key = DK(t.Company, t.Team, t.Product, t.Status, t.Eff);
            seenInFile[key] = seenInFile.GetValueOrDefault(key) + 1; if (seenInFile[key] == 2) cx.InFileDup++;
            var np = new Prospect("", t.Team, t.Month, t.Company, t.Product, t.Status, t.Owner?.Name ?? t.SalesRaw, t.Eff, t.Members, t.Est, t.Comm, quotes, t.Prob, t.Remark, ins, OwnerId: t.Owner?.Id);
            if (existing.TryGetValue(key, out var old))
            {
                cx.DupExisting++;
                if (dupMode == "skip") { cx.DupSkipped++; continue; }
                if (dupMode == "reject") { cx.DupRejected++; Err(t.Row, "ซ้ำกับดีลที่มีอยู่แล้ว (โหมดปฏิเสธ)"); continue; }
                var merged = old with { Month = np.Month, Members = np.Members, EstPremium = np.EstPremium, CommPct = np.CommPct, InsurerQuot = np.InsurerQuot, Probability = np.Probability, Remark = np.Remark, Insurer = np.Insurer, Sales = t.Owner?.Name ?? old.Sales, OwnerId = np.OwnerId ?? old.OwnerId };
                bool same = merged.Month == old.Month && merged.Members == old.Members && merged.EstPremium == old.EstPremium && merged.CommPct == old.CommPct && merged.InsurerQuot.SequenceEqual(old.InsurerQuot) && merged.Probability == old.Probability && merged.Remark == old.Remark && merged.Insurer == old.Insurer && merged.OwnerId == old.OwnerId;
                if (same) { cx.DupSkipped++; continue; }
                cx.UpdP.Add((old, merged)); continue;
            }
            cx.NewP.Add(np); if (t.NewOwnerKey != null) cx.OwnerRefs[cx.NewP.Count - 1] = t.NewOwnerKey;
        }
        if (cx.DupRejected > 0) cx.Blocking.Add($"โหมด \"ปฏิเสธ\": พบดีลซ้ำ {cx.DupRejected} แถว — เปลี่ยนเป็น ข้าม/อัปเดต หรือแก้ไฟล์ก่อน");
        if (cx.InFileDup > 0) cx.Warnings.Add(new { code = "dup_in_file", message = $"พบ {cx.InFileDup} กลุ่มดีลที่ซ้ำกันภายในไฟล์เอง (บริษัท+ทีม+Product+Status+Eff. Date เหมือนกัน) — นำเข้าตามที่มีในไฟล์", count = cx.InFileDup, rows = new int[0] });
    }
    else
    {   // Budget: Target / Actual
        bool actual = r.Kind == "actual"; var metric = r.Metric is "comm" ? "comm" : "prem"; cx.Metric = metric; cx.Year = year;
        if (!batchYearOk) cx.Blocking.Add("ต้องระบุปี (2024–2040)");
        if (r.Metric is not ("prem" or "comm")) cx.Blocking.Add("ต้องเลือกว่าไฟล์นี้เป็น Premium หรือ Commission");
        if (actual ? Col("member") == null : Col("team") == null) cx.Blocking.Add(actual ? "ยังไม่ได้แมปคอลัมน์ ชื่อเซลส์/สมาชิก" : "ยังไม่ได้แมปคอลัมน์ Team");
        if (Col("product") == null) cx.Blocking.Add("ยังไม่ได้แมปคอลัมน์ Product");
        if (Col("biz") == null) cx.Blocking.Add("ยังไม่ได้แมปคอลัมน์ Business Type (NB/RW)");
        for (int mi = 1; mi <= 12; mi++) if (Col("m" + mi) == null) { cx.Blocking.Add($"ยังไม่ได้แมปคอลัมน์เดือนที่ {mi} (Jan–Dec ต้องครบ 12 เดือน)"); break; }
        if (cx.Blocking.Count > 0) return cx;
        string lastTeam = "", lastProd = "", lastMember = "";
        var seenKeys = new HashSet<string>(); var ops = new List<BOp>();
        foreach (var rn in rows)
        {
            string L(string f) => Col(f) == null ? "" : CellTxt(CellAt(sh, rn, Col(f)));
            var labels = new[] { L("team"), L("member"), L("product"), L("biz") };
            var vals = Enumerable.Range(1, 12).Select(mi => CellAt(sh, rn, Col("m" + mi))).ToList();
            if (labels.All(x => x == "") && vals.All(v => CellTxt(v) == "")) continue;
            if (labels.Any(x => { var k = x.ToLowerInvariant(); return k.Contains("total") || k.Contains("รวม") || k.Contains("grand"); })) { cx.TotalsSkipped++; continue; }
            var team = L("team"); if (team == "") team = lastTeam; else lastTeam = team;
            var prodT = L("product"); if (prodT == "") prodT = lastProd; else lastProd = prodT;
            var memT = L("member"); if (memT == "") memT = lastMember; else lastMember = memT;
            cx.Read++;
            var bizRaw = NormKey(L("biz")); var biz = bizRaw is "NB" or "NEW" or "NEW BUSINESS" ? "NB" : bizRaw is "RW" or "RENEW" or "RENEWAL" or "RENEW BUSINESS" ? "RW" : null;
            if (biz is null) { Err(rn, $"Business Type \"{L("biz")}\" ต้องเป็น NB หรือ RW"); continue; }
            var prod = CanonList(prodT, Products); if (prod is null || !BProducts.Contains(prod)) { Err(rn, $"Product \"{prodT}\" ไม่อยู่ในรายการ (Group EB / IL)"); continue; }
            TeamRec? tr = team == "" ? null : teamRecs.FirstOrDefault(x => NormTeam(x.Name) == NormTeam(team));
            if (team != "" && tr is null) { Err(rn, $"ไม่รู้จักทีม \"{team}\""); continue; }
            if (!actual && tr is null) { Err(rn, "ไม่มีชื่อทีม"); continue; }
            if (tr != null && team != tr.Name) cx.W("team_norm|" + team, $"ทีม \"{team}\" ถูกรวมเข้าเป็น {tr.Name}", rn);
            if (tr != null && tr.Product != prod) { Err(rn, $"Product {prod} ไม่ตรงกับ Product ของทีม {tr.Name} ({tr.Product})"); continue; }
            var nums = new decimal?[12]; bool bad = false;
            for (int i = 0; i < 12; i++)
            {
                var c = vals[i]; var t = CellTxt(c); if (t == "") { nums[i] = null; continue; }
                var d = CellNum(c); if (d is null) { Err(rn, $"ค่าเดือนที่ {i + 1} (\"{t}\") ไม่ใช่ตัวเลข"); bad = true; break; }
                var dv = (decimal)d.Value; if (BadNum(dv, actual)) { Err(rn, $"ค่าเดือนที่ {i + 1} อยู่นอกช่วงที่รับได้"); bad = true; break; }
                nums[i] = dv;
            }
            if (bad) continue;
            if (!actual)
            {
                var kk = $"{tr!.Name}|{prod}|{biz}"; if (!seenKeys.Add(kk)) { Err(rn, $"ซ้ำกับแถวก่อนหน้าในไฟล์ ({tr.Name} / {prod} / {biz})"); continue; }
                var arr = nums.Select(x => x ?? 0m).ToArray();
                var ac = Col("annual");
                if (ac != null) { var av = CellNum(CellAt(sh, rn, ac)); if (av != null) { var diff = (decimal)av.Value - arr.Sum(); if (Math.Abs(diff) > 0.5m) { cx.W("annual_mismatch", "Annual ≠ ผลรวม 12 เดือน (ค่าเริ่มต้น: ยึดตัวเลขรายเดือน — เลือกยึด Annual ได้ที่ตัวเลือก)", rn); cx.Mismatch.Add($"{tr.Name}/{prod}/{biz}: รวมเดือน {arr.Sum():N0} vs Annual {av:N0} (ต่าง {diff:N0})"); if (r.AnnualMode == "annual") arr[11] += diff; } } }
                ops.Add(new BOp { Row = rn, Team = tr.Name, Product = prod, Biz = biz, Vals = arr });
            }
            else
            {
                if (memT == "") { Err(rn, "ไม่มีชื่อเซลส์"); continue; }
                var (u0, _) = ResolveOwner(memT, tr?.Name); if (u0 is null) continue;
                var tm = tr ?? teamRecs.FirstOrDefault(x => x.Name == u0.Team); if (tm is null) { Err(rn, "ไม่พบทีมของเซลส์"); continue; }
                if (tm.Product != prod) { Err(rn, $"Product {prod} ไม่ตรงกับทีม {tm.Name} ({tm.Product})"); continue; }
                for (int i = 0; i < 12; i++)
                {
                    if (nums[i] is null) continue; var mm = i + 1;
                    if (!MembersOf(tm.Name, year, mm).Any(x => x.Id == u0.Id)) cx.W("not_member", $"มีเซลส์ที่ไม่ได้เป็นสมาชิกทีมนั้นในเดือนที่นำเข้า (ยังนำเข้าให้)", rn);
                    ops.Add(new BOp { Row = rn, Team = tm.Name, Product = prod, Biz = biz, UserId = u0.Id, Month = mm, Val = nums[i] });
                }
            }
        }
        foreach (var (key, v) in ownerMissing.OrderByDescending(x => x.Value.count))
            cx.UnresOwn.Add(new { key, name = v.name, count = v.count, teams = v.teams.OrderBy(x => x).ToList(), suggestions = users.Where(x => !x.Pending && x.Role == "Member" && x.Team != null).OrderBy(x => x.Team).ThenBy(x => x.Id).Select(x => new { x.Id, x.Name, x.Team, x.Role, x.Active }).ToList() });
        if (cx.UnresOwn.Count > 0) cx.Blocking.Add($"มีชื่อเซลส์ที่ยังจับคู่ไม่ได้ {cx.UnresOwn.Count} ชื่อ — เลือกบัญชีก่อนยืนยัน");
        cx.Valid = actual ? ops.Select(o => o.Row).Distinct().Count() : ops.Count;
        foreach (var o in ops) { cx.Inc(cx.ByTeam, o.Team); cx.Inc(cx.ByProduct, o.Product); cx.Inc(cx.ByStatus, o.Biz); }
        foreach (var o in ops)
        {
            decimal[]? curArr = null; decimal? curVal = null; bool exists = false;
            if (!actual) { var ex = tlines.FirstOrDefault(l => l.Year == year && l.Team == o.Team && l.Product == o.Product && l.Biz == o.Biz); exists = ex != null; curArr = ex == null ? null : (metric == "prem" ? ex.Prem : ex.Comm); }
            else { var ex = acts.FirstOrDefault(a => a.Year == year && a.Month == o.Month && a.Team == o.Team && a.MemberId == o.UserId && a.Product == o.Product && a.Biz == o.Biz); exists = ex != null; curVal = ex == null ? null : (metric == "prem" ? ex.Prem : ex.Comm); }
            bool hasData = !actual ? curArr != null && curArr.Any(v => v != 0) : curVal != null;
            if (hasData)
            {
                cx.DupExisting++;
                if (dupMode == "skip") { cx.DupSkipped++; continue; }
                if (dupMode == "reject") { cx.DupRejected++; Err(o.Row, actual ? $"มียอดจริงเดือน {o.Month} อยู่แล้ว (โหมดปฏิเสธ)" : $"มีเป้าปี {year} ของ {o.Team}/{o.Product}/{o.Biz} อยู่แล้ว (โหมดปฏิเสธ)"); continue; }
                if (!actual ? curArr!.SequenceEqual(o.Vals!) : curVal == o.Val) { cx.DupSkipped++; continue; }
                o.IsUpdate = true;
            }
            else o.IsUpdate = exists && false;
            cx.Ops.Add(o);
        }
        if (cx.DupRejected > 0) cx.Blocking.Add($"โหมด \"ปฏิเสธ\": พบข้อมูลซ้ำ {cx.DupRejected} รายการ");
        if (cx.TotalsSkipped > 0) cx.Warnings.Add(new { code = "totals", message = $"ข้ามแถว Total/Subtotal/Grand Total {cx.TotalsSkipped} แถว", count = cx.TotalsSkipped, rows = new int[0] });
    }
    if (cx.Blocking.Count == 0 || true)
    {
        if (cx.Read == 0 || cx.Valid == 0) cx.Blocking.Add(cx.Read == 0 ? "ไม่พบแถวข้อมูลใต้หัวตาราง — ตรวจ Sheet / แถวหัวตาราง / การแมปคอลัมน์" : "ไม่มีแถวใดอ่านผ่านเลย — น่าจะเลือก Sheet หรือแมปคอลัมน์ผิด (ไม่มีข้อมูลถูกเปลี่ยน)");
        else if (cx.ErrTotal > 0 && r.SkipErrors != true) cx.Blocking.Add($"มี {cx.ErrTotal} แถวที่อ่านไม่ผ่าน — แก้ไฟล์แล้วอัปโหลดใหม่ หรือเลือก \"ข้ามแถวที่ผิดและนำเข้าที่เหลือ\"");
    }
    return cx;
}
object ImpReport(ImpCtx cx) => new
{
    kind = cx.Kind, canCommit = cx.Blocking.Count == 0, blocking = cx.Blocking, dupMode = cx.DupMode,
    counts = new { read = cx.Read, valid = cx.Valid, rejected = cx.ErrTotal, toAdd = cx.Kind == "prospect" ? cx.NewP.Count : cx.Ops.Count(o => !o.IsUpdate), toUpdate = cx.Kind == "prospect" ? cx.UpdP.Count : cx.Ops.Count(o => o.IsUpdate), duplicates = cx.DupExisting, skippedDuplicates = cx.DupSkipped, inFileDuplicates = cx.InFileDup },
    fileSummary = new { team = cx.ByTeam, product = cx.ByProduct, status = cx.ByStatus, probability = cx.ByProb },
    warnings = cx.Warnings.Concat(cx.WarnDict.Select(kv => (object)new { code = kv.Key.Split('|')[0], message = kv.Value.msg, count = kv.Value.count, rows = kv.Value.rows })).ToList(),
    mismatches = cx.Mismatch.Take(50).ToList(),
    errors = new { total = cx.ErrTotal, items = cx.Errors },
    insurers = new { unresolved = cx.UnresIns, autoMerged = cx.InsAuto, newNames = cx.NewInsurers.Distinct().ToList() },
    owners = new { unresolved = cx.UnresOwn, willCreate = cx.NewOwners.Select(x => new { x.name, x.team }).ToList() }
};
IResult? ImpAccess(HttpContext c, out User? u, bool write, string? sid, out ImpSession? s)
{
    s = null; var g = AdminGate(c, out u, write); if (g != null) return g;
    if (sid != null) { ImpGc(); if (!impSessions.TryGetValue(sid, out s) || s.UserId != u!.Id) return Bad("เซสชันนำเข้าหมดอายุหรือไม่พบ — อัปโหลดไฟล์ใหม่", 404); }
    return null;
}
app.MapPost("/api/admin/import/upload", async (HttpContext c) =>
{
    var g = ImpAccess(c, out var u, true, null, out _); if (g != null) return g; u = u!;
    ImpGc();
    if (impSessions.Count(x => x.Value.UserId == u.Id) >= 3) foreach (var old in impSessions.Where(x => x.Value.UserId == u.Id).OrderBy(x => x.Value.Created).Take(1).ToList()) impSessions.TryRemove(old.Key, out _);
    var fname = "file.xlsx"; try { fname = Uri.UnescapeDataString(c.Request.Headers["X-File-Name"].ToString()); } catch { }
    fname = new string(fname.Where(ch => !char.IsControl(ch)).ToArray()); if (fname.Length > 120) fname = fname[^120..];
    if (!fname.EndsWith(".xlsx", StringComparison.OrdinalIgnoreCase)) return Bad("รองรับเฉพาะไฟล์ .xlsx");
    if (c.Request.ContentLength is > 15_000_000) return Bad("ไฟล์ใหญ่เกิน 15 MB", 413);
    using var ms = new MemoryStream(); var buf = new byte[81920]; int rd; long tot = 0;
    while ((rd = await c.Request.Body.ReadAsync(buf)) > 0) { tot += rd; if (tot > 15_000_000) return Bad("ไฟล์ใหญ่เกิน 15 MB", 413); ms.Write(buf, 0, rd); }
    var bytes = ms.ToArray();
    ImpSession sess;
    try { var (sheets, shared) = XlsxReader.Open(bytes); sess = new ImpSession { Id = Guid.NewGuid().ToString("N"), UserId = u.Id, FileName = fname, Bytes = bytes, Sheets = sheets, Shared = shared, Created = DateTime.UtcNow }; }
    catch (Exception ex) { Log(u.Id, "IMPORT_UPLOAD", fname, "REJECTED", "ไฟล์อ่านไม่ได้: " + ex.Message); return Bad("อ่านไฟล์ไม่ได้: ไม่ใช่ไฟล์ Excel (.xlsx) ที่ถูกต้อง — ไม่มีข้อมูลถูกเปลี่ยน"); }
    impSessions[sess.Id] = sess;
    var info = sess.Sheets.Select(x =>
    {
        try { var sh = ImpSheet(sess, x.Name); var kg = GuessHeaderRow(sh, "prospect") > 0 ? "prospect" : GuessHeaderRow(sh, "budget") > 0 ? "budget" : null; return new { name = x.Name, rows = sh.MaxRow, cols = sh.MaxCol, kindGuess = kg, error = (string?)null }; }
        catch (Exception) { return new { name = x.Name, rows = 0, cols = 0, kindGuess = (string?)null, error = (string?)"อ่าน Sheet นี้ไม่ได้" }; }
    }).ToList();
    Log(u.Id, "IMPORT_UPLOAD", fname, "OK", $"{sess.Sheets.Count} sheets, {bytes.Length / 1024} KB (ประมวลผลในเครื่องเท่านั้น)");
    return Results.Ok(new { sessionId = sess.Id, fileName = fname, sheets = info });
});
app.MapGet("/api/admin/import/{sid}/sheet", (HttpContext c, string sid) =>
{
    var g = ImpAccess(c, out var u, false, sid, out var s); if (g != null) return g;
    var name = c.Request.Query["name"].ToString(); var kind = c.Request.Query["kind"].ToString() == "budget" ? "budget" : "prospect";
    if (s!.Sheets.All(x => x.Name != name)) return Bad("ไม่พบ Sheet");
    XSheet sh; try { sh = ImpSheet(s, name); } catch (Exception) { return Bad("อ่าน Sheet นี้ไม่ได้"); }
    int hr = int.TryParse(c.Request.Query["headerRow"], out var h0) && h0 > 0 ? h0 : GuessHeaderRow(sh, kind);
    var maxCol = Math.Min(sh.MaxCol, 40); int from = Math.Max(1, hr > 0 ? hr - 2 : 1);
    var preview = Enumerable.Range(from, 18).Where(rn => rn <= sh.MaxRow).Select(rn => new { row = rn, cells = Enumerable.Range(1, maxCol).Select(ci => { var cc = sh.Rows.TryGetValue(rn, out var rr) && rr.TryGetValue(ci, out var x) ? x : null; var t = CellTxt(cc); return t.Length > 60 ? t[..60] + "…" : t; }).ToList() }).ToList();
    var cols = hr > 0 && sh.Rows.TryGetValue(hr, out var hrow) ? Enumerable.Range(1, maxCol).Select(ci => new { col = ColName(ci), header = hrow.TryGetValue(ci, out var x) ? CellTxt(x) : "" }).ToList() : Enumerable.Range(1, maxCol).Select(ci => new { col = ColName(ci), header = "" }).ToList();
    return Results.Ok(new { name, headerRow = hr, guessed = !int.TryParse(c.Request.Query["headerRow"], out _), totalRows = sh.MaxRow, columns = cols, preview, suggest = SuggestMap(sh, hr, kind) });
});
app.MapPost("/api/admin/import/{sid}/analyze", async (HttpContext c, string sid) =>
{
    var g = ImpAccess(c, out var u, true, sid, out var s); if (g != null) return g; u = u!;
    var r = await JsonSerializer.DeserializeAsync<ImpReq>(c.Request.Body, jopt) ?? new ImpReq();
    ImpCtx cx; lock (gate) cx = AnalyzeImport(s!, r);   // dry run: ไม่เขียนข้อมูลใดๆ
    return Results.Ok(ImpReport(cx));
});
app.MapPost("/api/admin/import/{sid}/commit", async (HttpContext c, string sid) =>
{
    var g = ImpAccess(c, out var u, true, sid, out var s); if (g != null) return g; u = u!;
    var r = await JsonSerializer.DeserializeAsync<ImpReq>(c.Request.Body, jopt) ?? new ImpReq();
    if (r.Confirm != true) return Bad("ต้องกดยืนยันก่อนนำเข้า");
    lock (gate)
    {
        var cx = AnalyzeImport(s!, r);
        if (cx.Blocking.Count > 0) { Log(u.Id, "IMPORT_COMMIT", s!.FileName, "BLOCKED", string.Join("; ", cx.Blocking)); return Results.Json(new { error = "ยังนำเข้าไม่ได้: " + string.Join(" / ", cx.Blocking), report = ImpReport(cx) }, statusCode: 409); }
        // สำรองสถานะทั้งหมดก่อน เพื่อให้ "ทั้งหมดหรือไม่เลย"
        var bkProspects = prospects.ToList(); var bkUsers = users.ToList(); var bkHists = hists.Select(h => new MemberHist { Kind = h.Kind, UserId = h.UserId, Team = h.Team, From = h.From, To = h.To }).ToList();
        var bkIns = insList.ToList(); var bkAlias = new Dictionary<string, string>(insAlias); var bkOwner = new Dictionary<string, string>(ownerMap); var bkPid = nextPid; var bkBatches = batches.ToList(); var bkNb = nextBatchId; var bkAid = nextAid; var bkTid = nextTid;
        var bkActs = JsonSerializer.Deserialize<List<ActRec>>(JsonSerializer.Serialize(acts, jopt), jopt)!; var bkLines = JsonSerializer.Deserialize<List<TLine>>(JsonSerializer.Serialize(tlines, jopt), jopt)!;
        try
        {
            var bid = nextBatchId++; var stampP = NowStr(); var stampB = NowMs();
            var b = new ImportBatch { Id = bid, Kind = cx.Kind, At = NowStr(), Stamp = cx.Kind == "prospect" ? stampP : stampB, By = u.Id, FileName = s!.FileName };
            if (r.InsurerMap != null) foreach (var (k, v) in r.InsurerMap) if (v != null && v != "") insAlias[k] = v;
            if (cx.Kind == "prospect")
            {
                foreach (var nm in cx.NewInsurers.Distinct()) { if (!insList.Contains(nm)) { insList.Add(nm); b.NewInsurers.Add(nm); } }
                foreach (var (name, team) in cx.NewOwners.Distinct())
                {
                    var slug = new string(name.ToLowerInvariant().Select(ch => char.IsLetterOrDigit(ch) ? ch : '-').ToArray()).Trim('-'); if (slug == "") slug = "x";
                    var okey = $"{NormName(name)}|{NormTeam(team)}";
                    var id = $"imp.{slug}.{team.ToLowerInvariant()}"; int k = 2; while (users.Any(x => x.Id == id)) id = $"imp.{slug}.{team.ToLowerInvariant()}{k++}";
                    var nu = new User { Id = id, Name = name.Length > 80 ? name[..80] : name, Role = "Member", Team = team, Modules = DefaultModules("Member", team).ToList(), Active = false, Pending = false, Registered = true, Placeholder = true, PwHash = Hash(Guid.NewGuid().ToString("N")), CreatedAt = NowStr() };
                    users.Add(nu); Reconcile(nu, Cur()); b.NewUsers.Add(id); ownerMap[okey] = id;
                    foreach (var kv in cx.OwnerRefs.Where(x => x.Value == okey).ToList()) cx.NewP[kv.Key] = cx.NewP[kv.Key] with { OwnerId = id, Sales = nu.Name };
                }
                if (r.OwnerMap != null) foreach (var (k, v) in r.OwnerMap) if (!string.IsNullOrEmpty(v) && v != "__new__") ownerMap[k] = v;
                foreach (var np in cx.NewP)
                {
                    if (np.OwnerId is null) throw new InvalidOperationException("พบดีลที่ไม่มีเจ้าของ");
                    var p = np with { Id = $"P{nextPid++:0000}", UpdatedBy = $"นำเข้า #{bid}", UpdatedAt = stampP, Batch = bid, History = new() { new HistoryItem(stampP, u.Name, $"นำเข้าจาก Excel (batch #{bid})") } };
                    prospects.Add(p); b.AddedIds.Add(p.Id);
                }
                b.OldRows = new();
                foreach (var (old, nw) in cx.UpdP) { var ix = prospects.FindIndex(x => x.Id == old.Id); b.OldRows.Add(old); prospects[ix] = nw with { UpdatedBy = $"นำเข้า #{bid}", UpdatedAt = stampP, Batch = bid, History = (old.History ?? new()).Concat(new[] { new HistoryItem(stampP, u.Name, $"อัปเดตจากการนำเข้า Excel (batch #{bid})") }).TakeLast(50).ToList() }; }
                b.Added = cx.NewP.Count; b.Updated = cx.UpdP.Count; b.Skipped = cx.DupSkipped;
            }
            else if (cx.Kind == "target")
            {
                b.OldLines = new();
                foreach (var o in cx.Ops)
                {
                    var ex = tlines.FirstOrDefault(l => l.Year == cx.Year && l.Team == o.Team && l.Product == o.Product && l.Biz == o.Biz);
                    if (ex == null) { ex = new TLine { Id = $"T{nextTid++:000}", Year = cx.Year, Team = o.Team, Product = o.Product, Biz = o.Biz }; tlines.Add(ex); b.AddedIds.Add(ex.Id); b.Added++; }
                    else { b.OldLines.Add(JsonSerializer.Deserialize<TLine>(JsonSerializer.Serialize(ex, jopt), jopt)!); b.Updated++; }
                    if (cx.Metric == "prem") ex.Prem = o.Vals!; else ex.Comm = o.Vals!;
                    ex.UpdatedBy = $"นำเข้า #{bid}"; ex.UpdatedAt = stampB;
                }
                b.Skipped = cx.DupSkipped; b.Year = cx.Year;
            }
            else
            {
                b.OldActs = new();
                foreach (var o in cx.Ops)
                {
                    var ex = acts.FirstOrDefault(a => a.Year == cx.Year && a.Month == o.Month && a.Team == o.Team && a.MemberId == o.UserId && a.Product == o.Product && a.Biz == o.Biz);
                    if (ex == null) { ex = new ActRec { Id = $"A{nextAid++:0000}", Year = cx.Year, Month = o.Month, Team = o.Team, MemberId = o.UserId!, Product = o.Product, Biz = o.Biz }; acts.Add(ex); b.AddedIds.Add(ex.Id); b.Added++; }
                    else { b.OldActs.Add(JsonSerializer.Deserialize<ActRec>(JsonSerializer.Serialize(ex, jopt), jopt)!); b.Updated++; }
                    if (cx.Metric == "prem") ex.Prem = o.Val; else ex.Comm = o.Val;
                    ex.UpdatedBy = $"นำเข้า #{bid}"; ex.UpdatedAt = stampB; ex.Sample = false;
                }
                b.Skipped = cx.DupSkipped; b.Year = cx.Year;
            }
            b.Info = JsonSerializer.Serialize(new { team = cx.ByTeam, product = cx.ByProduct, status = cx.ByStatus, prob = cx.ByProb }, jopt);
            bool changed = b.Added + b.Updated > 0;
            if (changed) batches.Add(b); else nextBatchId = bkNb;
            if (changed || b.NewUsers.Count > 0 || r.InsurerMap != null) Save();
            impSessions.TryRemove(sid, out _);   // ทิ้งไฟล์ต้นฉบับ (อยู่ในหน่วยความจำเท่านั้น)
            Log(u.Id, "IMPORT_COMMIT", s!.FileName, "OK", $"batch #{bid} {cx.Kind}: เพิ่ม {b.Added} อัปเดต {b.Updated} ข้าม {b.Skipped}; ผู้ใช้ใหม่ {b.NewUsers.Count}; บริษัทประกันใหม่ {b.NewInsurers.Count}");
            return Results.Ok(new { batchId = changed ? bid : (int?)null, added = b.Added, updated = b.Updated, skipped = b.Skipped, rejected = cx.ErrTotal, newUsers = b.NewUsers.Count, newInsurers = b.NewInsurers, fileSummary = new { team = cx.ByTeam, product = cx.ByProduct, status = cx.ByStatus, probability = cx.ByProb } });
        }
        catch (Exception ex)
        {
            prospects = bkProspects; users.Clear(); users.AddRange(bkUsers); hists.Clear(); hists.AddRange(bkHists); insList.Clear(); insList.AddRange(bkIns);
            insAlias.Clear(); foreach (var kv in bkAlias) insAlias[kv.Key] = kv.Value; ownerMap.Clear(); foreach (var kv in bkOwner) ownerMap[kv.Key] = kv.Value;
            nextPid = bkPid; batches.Clear(); batches.AddRange(bkBatches); nextBatchId = bkNb; nextAid = bkAid; nextTid = bkTid; acts.Clear(); acts.AddRange(bkActs); tlines.Clear(); tlines.AddRange(bkLines);
            Log(u.Id, "IMPORT_COMMIT", s!.FileName, "FAILED(rolled back)", ex.Message);
            return Bad("นำเข้าไม่สำเร็จ — ไม่มีข้อมูลถูกเปลี่ยน: " + ex.Message, 500);
        }
    }
});
app.MapDelete("/api/admin/import/{sid}", (HttpContext c, string sid) =>
{
    var g = ImpAccess(c, out var u, true, sid, out var s); if (g != null) return g;
    impSessions.TryRemove(sid, out _); Log(u!.Id, "IMPORT_CANCEL", s!.FileName, "OK", "ยกเลิก/ทิ้งไฟล์"); return Results.Ok(new { ok = true });
});
app.MapGet("/api/admin/import/batches", (HttpContext c) =>
{
    var g = AdminGate(c, out var u); if (g != null) return g;
    lock (gate) return Results.Ok(new { sampleProspects = prospects.Count(p => p.UpdatedBy == null && p.Batch == null), batches = batches.OrderByDescending(x => x.Id).Select(b => new { b.Id, b.Kind, b.At, by = UName(b.By), b.FileName, b.Added, b.Updated, b.Skipped, b.RolledBack, b.RolledBackAt, b.Year, newUsers = b.NewUsers.Count, newInsurers = b.NewInsurers }).ToList() });
});
app.MapPost("/api/admin/import/clear-sample-prospects", (HttpContext c) =>
{   // ล้างดีลตัวอย่าง (ข้อมูลจำลองที่มากับเดโม: ไม่เคยถูกแก้ไขและไม่ได้มาจากการนำเข้า) — ไม่แตะดีลที่นำเข้า/สร้าง/แก้ไขโดยผู้ใช้
    var g = AdminGate(c, out var u, true); if (g != null) return g; u = u!;
    lock (gate) { var n = prospects.RemoveAll(p => p.UpdatedBy == null && p.Batch == null); if (n > 0) Save(); Log(u.Id, "CLEAR_SAMPLE_PROSPECTS", "prospects", "OK", $"ลบดีลตัวอย่าง {n} รายการ"); return Results.Ok(new { removed = n }); }
});
app.MapPost("/api/admin/import/batches/{id:int}/rollback", (HttpContext c, int id) =>
{
    var g = AdminGate(c, out var u, true); if (g != null) return g; u = u!;
    lock (gate)
    {
        var b = batches.FirstOrDefault(x => x.Id == id); if (b is null) return Bad("ไม่พบการนำเข้านี้", 404);
        if (b.RolledBack) return Bad("การนำเข้านี้ถูกย้อนไปแล้ว", 409);
        int edited = 0;
        if (b.Kind == "prospect")
        {
            foreach (var pid in b.AddedIds) { var p = prospects.FirstOrDefault(x => x.Id == pid); if (p == null || p.UpdatedAt != b.Stamp || p.Batch != b.Id) edited++; }
            foreach (var o in b.OldRows ?? new()) { var p = prospects.FirstOrDefault(x => x.Id == o.Id); if (p == null || p.UpdatedAt != b.Stamp || p.Batch != b.Id) edited++; }
        }
        else if (b.Kind == "target") { foreach (var l in tlines.Where(x => b.AddedIds.Contains(x.Id) || (b.OldLines ?? new()).Any(o => o.Id == x.Id))) if (l.UpdatedAt != b.Stamp) edited++; }
        else { foreach (var a in acts.Where(x => b.AddedIds.Contains(x.Id) || (b.OldActs ?? new()).Any(o => o.Id == x.Id))) if (a.UpdatedAt != b.Stamp) edited++; }
        if (edited > 0) { Log(u.Id, "IMPORT_ROLLBACK", $"#{id}", "BLOCKED", $"{edited} แถวถูกแก้ไข/ลบหลังนำเข้า"); return Bad($"ย้อนไม่ได้: มี {edited} รายการถูกแก้ไขหรือลบหลังการนำเข้า (ย้อนได้เฉพาะเมื่อยังไม่ถูกแก้ต่อ)", 409); }
        int removed = 0, restored = 0;
        if (b.Kind == "prospect")
        {
            removed = prospects.RemoveAll(p => b.AddedIds.Contains(p.Id));
            foreach (var o in b.OldRows ?? new()) { var ix = prospects.FindIndex(x => x.Id == o.Id); if (ix >= 0) { prospects[ix] = o; restored++; } }
            foreach (var uid in b.NewUsers.ToList()) if (!prospects.Any(p => p.OwnerId == uid)) { var nu = users.FirstOrDefault(x => x.Id == uid); if (nu != null && nu.Placeholder) { users.Remove(nu); hists.RemoveAll(h => h.UserId == uid); foreach (var k in ownerMap.Where(kv => kv.Value == uid).Select(kv => kv.Key).ToList()) ownerMap.Remove(k); } }
            foreach (var nm in b.NewInsurers) if (!prospects.Any(p => p.Insurer == nm || p.InsurerQuot.Contains(nm))) { insList.Remove(nm); foreach (var k in insAlias.Where(kv => kv.Value == nm).Select(kv => kv.Key).ToList()) insAlias.Remove(k); }
        }
        else if (b.Kind == "target") { removed = tlines.RemoveAll(l => b.AddedIds.Contains(l.Id)); foreach (var o in b.OldLines ?? new()) { var l = tlines.FirstOrDefault(x => x.Id == o.Id); if (l != null) { l.Prem = o.Prem; l.Comm = o.Comm; l.UpdatedBy = o.UpdatedBy; l.UpdatedAt = o.UpdatedAt; restored++; } } }
        else { removed = acts.RemoveAll(a => b.AddedIds.Contains(a.Id)); foreach (var o in b.OldActs ?? new()) { var a = acts.FirstOrDefault(x => x.Id == o.Id); if (a != null) { a.Prem = o.Prem; a.Comm = o.Comm; a.UpdatedBy = o.UpdatedBy; a.UpdatedAt = o.UpdatedAt; a.Sample = o.Sample; restored++; } } }
        b.RolledBack = true; b.RolledBackAt = NowStr(); Save();
        Log(u.Id, "IMPORT_ROLLBACK", $"#{id}", "OK", $"{b.Kind}: ลบ {removed} แถว, คืนค่าเดิม {restored} แถว");
        return Results.Ok(new { removed, restored });
    }
});

app.MapGet("/api/admin/audit", (HttpContext c) =>
{
    var u = Current(c); if (u is null) return Results.Unauthorized(); if (!Has(u, "admin")) return Denied(u, "admin");
    lock (audit) return Results.Ok(audit.Take(300).ToList());
});

// ตัวช่วยสำหรับหน้า "ทดสอบสิทธิ์" (สำหรับ IT)
app.MapGet("/api/demo/forbidden-sample", (HttpContext c) =>
{
    var u = Current(c); if (u is null) return Results.Unauthorized();
    lock (gate)
    {
        var p = prospects.FirstOrDefault(x => !CanSeeP(u, x));
        return Results.Ok(new { prospectId = p?.Id, prospectTeam = p?.Team });
    }
});

app.Run();

static string Hash(string pw)
{
    var salt = RandomNumberGenerator.GetBytes(16);
    return Convert.ToBase64String(salt) + ":" + Convert.ToBase64String(Rfc2898DeriveBytes.Pbkdf2(pw, salt, 100_000, HashAlgorithmName.SHA256, 32));
}
static bool Verify(string pw, string stored)
{
    var p = stored.Split(':');
    return CryptographicOperations.FixedTimeEquals(Rfc2898DeriveBytes.Pbkdf2(pw, Convert.FromBase64String(p[0]), 100_000, HashAlgorithmName.SHA256, 32), Convert.FromBase64String(p[1]));
}

class TeamRec { public string Id { get; set; } = ""; public string Name { get; set; } = ""; public string Division { get; set; } = "TS"; public string Product { get; set; } = "Group EB"; public bool Active { get; set; } = true; public int Order { get; set; } }
class MemberHist { public string Kind { get; set; } = "member"; public string UserId { get; set; } = ""; public string Team { get; set; } = ""; public string From { get; set; } = ""; public string? To { get; set; } }
class ScheduledMove { public int Id { get; set; } public string UserId { get; set; } = ""; public string FromTeam { get; set; } = ""; public string ToTeam { get; set; } = ""; public string Eff { get; set; } = ""; public string Reason { get; set; } = ""; public string DealMode { get; set; } = "stay"; public string? DealTo { get; set; } public string By { get; set; } = ""; public string At { get; set; } = ""; public string Status { get; set; } = "pending"; }
class ImportBatch { public int Id { get; set; } public string Kind { get; set; } = ""; public string At { get; set; } = ""; public string By { get; set; } = ""; public string FileName { get; set; } = ""; public int Added { get; set; } public int Updated { get; set; } public int Skipped { get; set; } public string Stamp { get; set; } = ""; public string Info { get; set; } = ""; public int? Year { get; set; } public bool RolledBack { get; set; } public string? RolledBackAt { get; set; } public List<Prospect>? OldRows { get; set; } public List<string> AddedIds { get; set; } = new(); public List<string> NewUsers { get; set; } = new(); public List<string> NewInsurers { get; set; } = new(); public List<ActRec>? OldActs { get; set; } public List<TLine>? OldLines { get; set; } }
class User
{
    public string Id { get; set; } = ""; public string Name { get; set; } = ""; public string Role { get; set; } = ""; public string? Team { get; set; }
    public List<string> Modules { get; set; } = new(); public bool Active { get; set; } = true; public string PwHash { get; set; } = "";
    public bool Registered { get; set; } public bool Pending { get; set; } public bool MustChange { get; set; } public string CreatedAt { get; set; } = ""; public bool Placeholder { get; set; }
}
record TeamDef(string Team, string Division, string Product);
record BSeedLine(string Team, string Product, string Biz, decimal[] Prem, decimal[] Comm);
record BSeed(int Year, List<BSeedLine> Lines);
class TLine { public string Id { get; set; } = ""; public int Year { get; set; } public string Team { get; set; } = ""; public string Product { get; set; } = ""; public string Biz { get; set; } = ""; public decimal[] Prem { get; set; } = new decimal[12]; public decimal[] Comm { get; set; } = new decimal[12]; public string? UpdatedBy { get; set; } public string? UpdatedAt { get; set; } }
class ActRec { public string Id { get; set; } = ""; public int Year { get; set; } public int Month { get; set; } public string Team { get; set; } = ""; public string MemberId { get; set; } = ""; public string Product { get; set; } = ""; public string Biz { get; set; } = ""; public decimal? Prem { get; set; } public decimal? Comm { get; set; } public string Remark { get; set; } = ""; public string UpdatedBy { get; set; } = ""; public string UpdatedAt { get; set; } = ""; public bool Sample { get; set; } }
class IndT { public string Id { get; set; } = ""; public int Year { get; set; } public string MemberId { get; set; } = ""; public decimal[] Prem { get; set; } = new decimal[12]; public decimal[] Comm { get; set; } = new decimal[12]; public bool Sample { get; set; } public string? UpdatedBy { get; set; } public string? UpdatedAt { get; set; } }
class TLineIn { public string? Id { get; set; } public string? Team { get; set; } public string? Product { get; set; } public string? Biz { get; set; } public decimal[]? Prem { get; set; } public decimal[]? Comm { get; set; } public string? UpdatedAt { get; set; } }
class TargetsIn { public List<TLineIn>? Lines { get; set; } public List<string>? DeleteIds { get; set; } }
class IndRowIn { public string? MemberId { get; set; } public decimal[]? Prem { get; set; } public decimal[]? Comm { get; set; } public string? UpdatedAt { get; set; } }
class IndIn { public List<IndRowIn>? Rows { get; set; } }
class ActRowIn { public string? MemberId { get; set; } public decimal? NbPrem { get; set; } public decimal? RwPrem { get; set; } public decimal? NbComm { get; set; } public decimal? RwComm { get; set; } public string? Remark { get; set; } public string? UpdatedAt { get; set; } }
class ActIn { public string? Team { get; set; } public int Year { get; set; } public int Month { get; set; } public List<ActRowIn>? Rows { get; set; } }
record SeedUser(string Id, string Name, string Role, string? Team);
record Seed(List<SeedUser> Users, List<Prospect> Rows);
record UserSetting(string Id, string Role, string? Team, List<string> Modules, bool Active, string? Name = null, string? PwHash = null, bool Registered = false, bool Pending = false, bool MustChange = false, string? CreatedAt = null, bool Placeholder = false);
record State(List<Prospect> Prospects, List<UserSetting> Users, List<TLine>? Lines = null, List<ActRec>? Acts = null, List<IndT>? Inds = null,
    List<TeamRec>? TeamList = null, List<MemberHist>? Hists = null, List<ScheduledMove>? Moves = null, List<ImportBatch>? Batches = null, Dictionary<string, string>? InsAlias = null, Dictionary<string, string>? OwnerMap = null, List<string>? ExtraInsurers = null, Dictionary<string, string>? UiLabels = null, Dictionary<string, List<string>>? UiOrder = null);
class UiCfgIn { public Dictionary<string, string>? Labels { get; set; } public Dictionary<string, List<string>>? Order { get; set; } }
record Prospect(string Id, string Team, string Month, string Company, string Products, string Status, string Sales, string EffDate, int Members, double EstPremium,
    double CommPct, string[] InsurerQuot, double Probability, string Remark, string? Insurer, string? UpdatedBy = null, string? UpdatedAt = null,
    string NextAction = "", string NextDate = "", string? Reason = null, List<HistoryItem>? History = null, string? OwnerId = null, int? Batch = null,
    string CompanyEn = "", string AddressTh = "", string AddressEn = "", string BusinessType = "", string ContactTh = "", string ContactEn = "", string Tel = "", string Mobile = "", string TaxId = "");
record HistoryItem(string Time, string User, string Text);
class ProspectIn
{
    public string? Team { get; set; } public string? Month { get; set; } public string? Company { get; set; } public string? Products { get; set; } public string? Status { get; set; }
    public string? Sales { get; set; } public string? EffDate { get; set; } public int Members { get; set; } public double EstPremium { get; set; } public double CommPct { get; set; }
    public List<string>? InsurerQuot { get; set; } public double Probability { get; set; } public string? Remark { get; set; } public string? Insurer { get; set; }
    public string? NextAction { get; set; } public string? NextDate { get; set; } public string? Reason { get; set; } public string? UpdatedAt { get; set; }
    public bool ConfirmDup { get; set; }
    public string? CompanyEn { get; set; } public string? AddressTh { get; set; } public string? AddressEn { get; set; } public string? BusinessType { get; set; }
    public string? ContactTh { get; set; } public string? ContactEn { get; set; } public string? Tel { get; set; } public string? Mobile { get; set; } public string? TaxId { get; set; }
}
class UserIn { public string? Name { get; set; } public string? Role { get; set; } public string? Team { get; set; } public bool Active { get; set; } public List<string>? Modules { get; set; } }
record KpiOut(int Deals, double EstPremium, double FcPremium, double FcComm, int NonActive);
record AuditRow(string Time, string User, string Action, string Target, string Result, string Detail);
class TeamIn { public string? Name { get; set; } public string? Division { get; set; } public string? Product { get; set; } public bool? Active { get; set; } public List<string>? Ids { get; set; } }
class TransferIn { public string? UserId { get; set; } public string? ToTeamId { get; set; } public string? ToTeam { get; set; } public string? Eff { get; set; } public string? Reason { get; set; } public string? DealMode { get; set; } public string? DealTo { get; set; } }
class ManagerIn { public string? UserId { get; set; } public string? Eff { get; set; } public string? Reason { get; set; } }
class TransferDealsIn { public string? ToUserId { get; set; } public string? Reason { get; set; } }
record LoginReq(string? Username, string? Password);
record RegisterReq(string? Username, string? Name, string? Password);
record PwReq(string? Current, string? New);
class XCell { public string? S; public double? N; }
class XSheet { public string Name = ""; public Dictionary<int, Dictionary<int, XCell>> Rows = new(); public int MaxRow, MaxCol; }
class ImpSession
{
    public string Id = "", UserId = "", FileName = ""; public byte[] Bytes = Array.Empty<byte>(); public List<(string Name, string Path)> Sheets = new(); public List<string> Shared = new();
    public Dictionary<string, XSheet> Cache = new(); public DateTime Created;
}
class ImpReq
{
    public string? Kind { get; set; } public string? Sheet { get; set; } public int HeaderRow { get; set; } public Dictionary<string, string>? Mapping { get; set; }
    public Dictionary<string, string>? InsurerMap { get; set; } public Dictionary<string, string>? OwnerMap { get; set; } public string? DupMode { get; set; }
    public int Year { get; set; } public string? Metric { get; set; } public string? AnnualMode { get; set; } public bool? Confirm { get; set; } public bool? SkipErrors { get; set; }
}
class PTmp { public int Row; public string Team = "", Company = "", Product = "", Status = "", SalesRaw = "", Eff = "", Month = "", Remark = "", InsRaw = ""; public int Members; public double Est, Comm, Prob; public List<string> QRaw = new(); public User? Owner; public string? NewOwnerKey; }
class BOp { public int Row, Month; public string Team = "", Product = "", Biz = ""; public string? UserId; public decimal[]? Vals; public decimal? Val; public bool IsUpdate; }
class ImpCtx
{
    public string Kind = "", DupMode = "skip", Metric = ""; public int Year;
    public List<string> Blocking = new(); public List<object> Warnings = new(), Errors = new(), UnresIns = new(), UnresOwn = new();
    public Dictionary<string, (string msg, int count, List<int> rows)> WarnDict = new();
    public Dictionary<int, int> YearMis = new(); public List<string> NewInsurers = new(), Mismatch = new(); public List<(string name, string team)> NewOwners = new();
    public List<Prospect> NewP = new(); public List<(Prospect Old, Prospect New)> UpdP = new(); public Dictionary<int, string> OwnerRefs = new(); public List<BOp> Ops = new();
    public Dictionary<string, int> ByTeam = new(), ByProduct = new(), ByStatus = new(), ByProb = new();
    public int Read, Valid, ErrTotal, DupExisting, DupSkipped, DupRejected, InFileDup, InsAuto, TotalsSkipped;
    public void W(string code, string msg, int row) { if (!WarnDict.TryGetValue(code, out var v)) v = (msg, 0, new List<int>()); v.count++; if (v.rows.Count < 10) v.rows.Add(row); WarnDict[code] = v; }
    public void Inc(Dictionary<string, int> d, string k) => d[k] = d.GetValueOrDefault(k) + 1;
}
static class XlsxReader
{
    static readonly XNamespace M = "http://schemas.openxmlformats.org/spreadsheetml/2006/main";
    static readonly XNamespace R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
    static XmlReaderSettings Safe => new() { DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null };
    static XDocument LoadXml(ZipArchive z, string path)
    {
        var e = z.GetEntry(path) ?? throw new InvalidDataException("ไม่พบ " + path);
        if (e.Length > 150_000_000) throw new InvalidDataException("ไฟล์ภายในใหญ่ผิดปกติ");
        using var s = e.Open(); using var xr = XmlReader.Create(s, Safe); return XDocument.Load(xr);
    }
    static string Txt(XElement si) => string.Concat(si.Descendants(M + "t").Where(t => t.Parent?.Name != M + "rPh").Select(t => t.Value));
    public static (List<(string Name, string Path)>, List<string>) Open(byte[] data)
    {
        if (data.Length < 4 || data[0] != 0x50 || data[1] != 0x4B) throw new InvalidDataException("ไม่ใช่ไฟล์ .xlsx");
        using var z = new ZipArchive(new MemoryStream(data), ZipArchiveMode.Read);
        long total = 0; foreach (var e in z.Entries) total += e.Length; if (total > 400_000_000) throw new InvalidDataException("ไฟล์ขยายแล้วใหญ่ผิดปกติ");
        var wb = LoadXml(z, "xl/workbook.xml"); var rels = LoadXml(z, "xl/_rels/workbook.xml.rels");
        var targets = rels.Descendants().Where(x => x.Name.LocalName == "Relationship").ToDictionary(x => (string)x.Attribute("Id")!, x => (string)x.Attribute("Target")!);
        var sheets = new List<(string, string)>();
        foreach (var sh in wb.Descendants(M + "sheet"))
        {
            var rid = (string?)sh.Attribute(R + "id"); if (rid == null || !targets.TryGetValue(rid, out var tg)) continue;
            var path = tg.StartsWith("/") ? tg.TrimStart('/') : "xl/" + tg; if (z.GetEntry(path) != null) sheets.Add(((string)sh.Attribute("name")!, path));
        }
        if (sheets.Count == 0) throw new InvalidDataException("ไม่พบ Sheet");
        var shared = new List<string>();
        if (z.GetEntry("xl/sharedStrings.xml") != null) shared = LoadXml(z, "xl/sharedStrings.xml").Descendants(M + "si").Select(Txt).ToList();
        return (sheets, shared);
    }
    public static XSheet ReadSheet(byte[] data, string path, List<string> shared)
    {
        using var z = new ZipArchive(new MemoryStream(data), ZipArchiveMode.Read);
        var e = z.GetEntry(path) ?? throw new InvalidDataException("ไม่พบ Sheet"); if (e.Length > 150_000_000) throw new InvalidDataException("Sheet ใหญ่ผิดปกติ");
        var sh = new XSheet(); int cells = 0;
        using var s = e.Open(); using var xr = XmlReader.Create(s, Safe); xr.MoveToContent();
        while (!xr.EOF)
        {
            if (xr.NodeType == XmlNodeType.Element && xr.LocalName == "c")
            {
                var el = (XElement)XNode.ReadFrom(xr); var r = (string?)el.Attribute("r"); if (r == null) continue;
                int i = 0, col = 0; while (i < r.Length && char.IsLetter(r[i])) { col = col * 26 + (char.ToUpperInvariant(r[i]) - 'A' + 1); i++; }
                if (col < 1 || col > 16384 || !int.TryParse(r[i..], out var row) || row < 1 || row > 1_048_576) continue;
                if (++cells > 3_000_000) throw new InvalidDataException("จำนวนเซลล์มากเกินไป");
                var t = (string?)el.Attribute("t"); var v = el.Element(M + "v")?.Value; XCell? cell = null;
                if (t == "s") { if (int.TryParse(v, out var ix) && ix >= 0 && ix < shared.Count) cell = new XCell { S = shared[ix] }; }
                else if (t == "inlineStr") { var isEl = el.Element(M + "is"); if (isEl != null) cell = new XCell { S = Txt(isEl) }; }
                else if (t == "str") { if (v != null) cell = new XCell { S = v }; }
                else if (t == "b") { if (v != null) cell = new XCell { S = v == "1" ? "TRUE" : "FALSE" }; }
                else if (t == "e") { cell = null; }
                else if (v != null && double.TryParse(v, NumberStyles.Float, CultureInfo.InvariantCulture, out var d)) cell = new XCell { N = d };
                else if (v != null && v != "") cell = new XCell { S = v };
                if (cell == null || (cell.S != null && cell.S.Trim() == "" )) continue;
                if (!sh.Rows.TryGetValue(row, out var rr)) sh.Rows[row] = rr = new();
                rr[col] = cell; if (row > sh.MaxRow) sh.MaxRow = row; if (col > sh.MaxCol) sh.MaxCol = col;
            }
            else xr.Read();
        }
        return sh;
    }
}
