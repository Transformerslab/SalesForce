#:sdk Microsoft.NET.Sdk.Web
#:package Npgsql@9.0.3
#:property PublishAot=false
#:property EnableRequestDelegateGenerator=false
#:property NoWarn=IL2026;IL3050
// ตัวจำลอง Supabase สำหรับทดสอบในเครื่องเท่านั้น (ไม่ใช่ของจริง ห้ามใช้ในการใช้งานจริง)
//   /rest/v1/*  -> ส่งต่อไป PostgREST (ของจริง) ที่ http://127.0.0.1:3000
//   /auth/v1/*  -> จำลอง GoTrue ขั้นต่ำ (login / signup / refresh / logout) ตรวจรหัสผ่านกับตาราง auth.users ในฐานข้อมูลทดสอบ
//   /           -> เสิร์ฟโฟลเดอร์ web/ และสร้าง config.js ให้ชี้มาที่ตัวจำลองนี้
// ใช้: dotnet run fake-supabase.cs -- <โฟลเดอร์ web> <jwt-secret> <พอร์ต>
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Npgsql;

var webDir = args.Length > 0 ? args[0] : "web";
var secret = args.Length > 1 ? args[1] : "test-secret-test-secret-test-secret-1234";
var port = args.Length > 2 ? args[2] : "54400";
var cs = $"Host=127.0.0.1;Port=54329;Username=postgres;Database={Environment.GetEnvironmentVariable("SF_DB") ?? "sf"}";
var rest = Environment.GetEnvironmentVariable("SF_REST") ?? "http://127.0.0.1:3000";
var http = new HttpClient();
var builder = WebApplication.CreateBuilder();
builder.WebHost.UseUrls($"http://127.0.0.1:{port}");
var app = builder.Build();

string B64(byte[] b) => Convert.ToBase64String(b).TrimEnd('=').Replace('+', '-').Replace('/', '_');
string Jwt(object payload)
{
    var h = B64(Encoding.UTF8.GetBytes("{\"alg\":\"HS256\",\"typ\":\"JWT\"}"));
    var p = B64(Encoding.UTF8.GetBytes(JsonSerializer.Serialize(payload)));
    var sig = B64(HMACSHA256.HashData(Encoding.UTF8.GetBytes(secret), Encoding.UTF8.GetBytes(h + "." + p)));
    return h + "." + p + "." + sig;
}
var anon = Jwt(new { role = "anon", iss = "supabase", exp = DateTimeOffset.UtcNow.AddYears(5).ToUnixTimeSeconds() });
JsonObject Session(Guid id, string email, JsonNode? meta)
{
    var exp = DateTimeOffset.UtcNow.AddHours(1).ToUnixTimeSeconds();
    var at = Jwt(new { sub = id, role = "authenticated", aud = "authenticated", email, session_id = Guid.NewGuid(), iat = DateTimeOffset.UtcNow.ToUnixTimeSeconds(), exp });
    return new JsonObject
    {
        ["access_token"] = at, ["token_type"] = "bearer", ["expires_in"] = 3600, ["expires_at"] = exp,
        ["refresh_token"] = B64(Encoding.UTF8.GetBytes(id.ToString())),
        ["user"] = new JsonObject { ["id"] = id.ToString(), ["aud"] = "authenticated", ["role"] = "authenticated", ["email"] = email, ["app_metadata"] = new JsonObject(), ["user_metadata"] = meta?.DeepClone() ?? new JsonObject(), ["created_at"] = DateTime.UtcNow.ToString("o") }
    };
}
IResult AuthErr(int status, string code, string msg) => Results.Json(new { code = status, error_code = code, msg }, statusCode: status);

app.MapGet("/config.js", () => Results.Text($"window.SF_CONFIG={{url:'http://127.0.0.1:{port}',anonKey:'{anon}'}};", "application/javascript"));

app.Map("/rest/v1/{**p}", async (HttpContext c, string p) =>
{
    var req = new HttpRequestMessage(new HttpMethod(c.Request.Method), rest + "/" + p + c.Request.QueryString);
    if (c.Request.ContentLength > 0 || c.Request.Headers.ContainsKey("Transfer-Encoding"))
    {
        var ms = new MemoryStream(); await c.Request.Body.CopyToAsync(ms); req.Content = new ByteArrayContent(ms.ToArray());
        if (c.Request.ContentType != null) req.Content.Headers.TryAddWithoutValidation("Content-Type", c.Request.ContentType);
    }
    foreach (var h in new[] { "Authorization", "Accept", "Prefer", "Content-Profile", "Accept-Profile" }) if (c.Request.Headers.TryGetValue(h, out var v)) req.Headers.TryAddWithoutValidation(h, v.ToString());
    var res = await http.SendAsync(req);
    c.Response.StatusCode = (int)res.StatusCode;
    var bytes = await res.Content.ReadAsByteArrayAsync();
    if (res.Content.Headers.ContentType != null) c.Response.ContentType = res.Content.Headers.ContentType.ToString();
    await c.Response.Body.WriteAsync(bytes);
});

app.MapPost("/auth/v1/token", async (HttpContext c) =>
{
    var grant = c.Request.Query["grant_type"].ToString();
    var body = await JsonNode.ParseAsync(c.Request.Body) as JsonObject ?? new JsonObject();
    await using var db = new NpgsqlConnection(cs); await db.OpenAsync();
    if (grant == "password")
    {
        await using var cmd = new NpgsqlCommand("select id, email, raw_user_meta_data::text from auth.users where email = $1 and encrypted_password = extensions.crypt($2, encrypted_password)", db);
        cmd.Parameters.AddWithValue((string?)body["email"] ?? ""); cmd.Parameters.AddWithValue((string?)body["password"] ?? "");
        await using var r = await cmd.ExecuteReaderAsync();
        if (!await r.ReadAsync()) return AuthErr(400, "invalid_credentials", "Invalid login credentials");
        return Results.Json(Session(r.GetGuid(0), r.GetString(1), JsonNode.Parse(r.GetString(2))));
    }
    if (grant == "refresh_token")
    {
        try
        {
            var tok = (string?)body["refresh_token"] ?? ""; tok = tok.Replace('-', '+').Replace('_', '/'); while (tok.Length % 4 != 0) tok += "=";
            var id = Guid.Parse(Encoding.UTF8.GetString(Convert.FromBase64String(tok)));
            await using var cmd = new NpgsqlCommand("select email, raw_user_meta_data::text from auth.users where id = $1", db); cmd.Parameters.AddWithValue(id);
            await using var r = await cmd.ExecuteReaderAsync();
            if (await r.ReadAsync()) return Results.Json(Session(id, r.GetString(0), JsonNode.Parse(r.GetString(1))));
        }
        catch { }
        return AuthErr(400, "refresh_token_not_found", "Invalid Refresh Token");
    }
    return AuthErr(400, "unsupported_grant_type", "unsupported");
});

app.MapPost("/auth/v1/signup", async (HttpContext c) =>
{
    var body = await JsonNode.ParseAsync(c.Request.Body) as JsonObject ?? new JsonObject();
    await using var db = new NpgsqlConnection(cs); await db.OpenAsync();
    try
    {
        await using var cmd = new NpgsqlCommand("insert into auth.users(email, encrypted_password, raw_user_meta_data) values ($1, extensions.crypt($2, extensions.gen_salt('bf')), $3::jsonb) returning id", db);
        cmd.Parameters.AddWithValue((string?)body["email"] ?? ""); cmd.Parameters.AddWithValue((string?)body["password"] ?? "");
        cmd.Parameters.AddWithValue((body["data"] ?? new JsonObject()).ToJsonString());
        var id = (Guid)(await cmd.ExecuteScalarAsync())!;
        return Results.Json(Session(id, (string)body["email"]!, body["data"]));
    }
    catch (PostgresException) { return AuthErr(500, "unexpected_failure", "Database error saving new user"); }
});
app.MapPost("/auth/v1/logout", () => Results.NoContent());
app.MapGet("/auth/v1/user", () => Results.Json(new { }));

var mime = new Dictionary<string, string> { [".html"] = "text/html; charset=utf-8", [".js"] = "application/javascript; charset=utf-8", [".css"] = "text/css", [".json"] = "application/json" };
app.MapGet("/{**p}", (string? p) =>
{
    var rel = string.IsNullOrEmpty(p) ? "index.html" : p;
    var full = Path.GetFullPath(Path.Combine(webDir, rel));
    if (!full.StartsWith(Path.GetFullPath(webDir)) || !File.Exists(full)) return Results.NotFound();
    return Results.File(full, mime.GetValueOrDefault(Path.GetExtension(full), "application/octet-stream"));
});
app.Run();
