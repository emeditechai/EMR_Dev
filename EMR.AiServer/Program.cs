using EMR.AiServer;
using EMR.Api.Services.DoctorAi;
using Microsoft.AspNetCore.Server.IIS;

// eCare360 AI server (DOCTOR_AI_VOICE_PLAN.md): one per server, an MCP server (Streamable HTTP) at /mcp with speech
// (Whisper) and the language model (GGUF), shared by every EMR instance on the machine.
// Windows Server: an IIS site like EMR.Api, bound to http://127.0.0.1:5290 (Tools/AiModels/setup-ai-models.ps1 creates
// it). A developer's machine: dotnet run --project EMR.AiServer (listens on http://127.0.0.1:5290).
// Same machine only; to serve EMR.Api on other machines bind it to the network and set AiServer:Key on both sides.
var builder = WebApplication.CreateBuilder(new WebApplicationOptions
{
    Args = args,
    ContentRootPath = AppContext.BaseDirectory
});
builder.WebHost.UseUrls(builder.Configuration["Urls"] is { Length: > 0 } urls ? urls : "http://127.0.0.1:5290");   // ignored under IIS (its binding counts)
builder.WebHost.ConfigureKestrel(k => k.Limits.MaxRequestBodySize = 8_000_000);
builder.Services.Configure<IISServerOptions>(o => o.MaxRequestBodySize = 8_000_000);
if (OperatingSystem.IsWindows()) builder.Logging.AddEventLog(s => s.SourceName = "EMR.AiServer");   // the setup script registers the source

builder.Services.AddHttpClient("AiModels");
builder.Services.AddSingleton<AiModelStore>();
builder.Services.AddSingleton<SpeechService>();
builder.Services.AddSingleton<LlmService>();
builder.Services
    .AddMcpServer(o => o.ServerInfo = new() { Name = "ecare360-ai", Version = AiTools.Version })
    .WithHttpTransport(o => o.Stateless = true)      // no sessions: any EMR.Api instance, any request
    .WithTools<AiTools>();

var app = builder.Build();
var key = app.Configuration["AiServer:Key"];
if (!string.IsNullOrEmpty(key))
    app.Use(async (ctx, next) =>
    {
        if (ctx.Request.Path.StartsWithSegments("/mcp") && ctx.Request.Headers[AiServerDefaults.KeyHeader] != key)
        {
            ctx.Response.StatusCode = StatusCodes.Status401Unauthorized;
            return;
        }
        await next();
    });

app.MapGet("/", (SpeechService speech, LlmService llm) => Results.Ok(AiTools.Status(speech, llm)));     // a quick look from a browser on the server
app.MapMcp("/mcp");

var store = app.Services.GetRequiredService<AiModelStore>();
app.Logger.LogInformation("eCare360 AI Server {Version}: models in {Root}, speech {Speech}, language model {Llm}{Problem}", AiTools.Version, store.Root,
    store.Active(AiModelStore.Speech)?.Label ?? "(not installed)", store.Active(AiModelStore.Llm)?.Label ?? "(not installed)",
    AiRuntime.Problem() is { } p ? " - " + p : "");
app.Run();
