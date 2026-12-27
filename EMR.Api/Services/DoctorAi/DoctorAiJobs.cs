using System.Collections.Concurrent;

namespace EMR.Api.Services.DoctorAi;

/// <summary>What the popup sees when it checks on a suggestion: running (with the diagnoses once written), done or failed.</summary>
public sealed class DoctorAiJobState
{
    public string Status { get; set; } = "running";        // running | done | failed
    public DoctorAiSuggestion? Suggestion { get; set; }    // running: the diagnoses so far (or null); done: everything
    public string? Message { get; set; }                   // failed: for the doctor
    public bool Busy { get; set; }
    public long Seconds { get; set; }
}

/// <summary>
/// Doctor AI suggestions as short jobs (DOCTOR_AI_VOICE_PLAN.md §4). On a small server a 4B model needs 30-90 s, longer
/// than proxies and HttpClient time-outs allow for one request, so the popup starts a job and checks on it every second;
/// no request is held open. The diagnoses show as soon as the model has written them. A job nobody checks on for 30 s
/// (the popup closed) is cancelled, so the model is free for the next doctor; finished jobs are kept 5 minutes.
/// </summary>
public sealed class DoctorAiJobs : IDisposable
{
    private sealed class Job(string id, DoctorAiCaller caller)
    {
        public string Id { get; } = id;
        public DoctorAiCaller Caller { get; } = caller;
        public DateTime Started { get; } = DateTime.UtcNow;
        public DateTime LastSeen { get; set; } = DateTime.UtcNow;
        public DateTime? Ended { get; set; }
        public CancellationTokenSource Cts { get; } = new();
        public volatile DoctorAiSuggestion? Partial;
        public volatile DoctorAiSuggestion? Result;
        public volatile string? Error;
        public bool Busy;
    }

    private readonly ConcurrentDictionary<string, Job> jobs = new();
    private readonly IServiceScopeFactory scopes;
    private readonly ILogger<DoctorAiJobs> log;
    private readonly Timer timer;

    public DoctorAiJobs(IServiceScopeFactory scopes, ILogger<DoctorAiJobs> log)
    {
        this.scopes = scopes;
        this.log = log;
        timer = new Timer(_ => Sweep(), null, 10_000, 10_000);
    }

    /// <summary>Starts a suggestion for this visit; the caller's previous unfinished one is cancelled.</summary>
    public string Start(DoctorAiCaller c, DoctorAiVisit visit)
    {
        foreach (var old in jobs.Values.Where(j => j.Caller == c && j.Ended == null)) old.Cts.Cancel();
        var job = new Job(Guid.NewGuid().ToString("N"), c);
        jobs[job.Id] = job;
        _ = Task.Run(async () =>
        {
            try
            {
                using var scope = scopes.CreateScope();
                var ai = scope.ServiceProvider.GetRequiredService<IDoctorAiService>();
                job.Result = await ai.SuggestAsync(c, visit, job.Cts.Token, partial => job.Partial = partial);
            }
            catch (OperationCanceledException) { job.Error = "Stopped."; }
            catch (AiBusyException ex) { job.Error = ex.Message; job.Busy = true; }
            catch (AiUnavailableException ex) { job.Error = ex.Message; }
            catch (Exception ex)
            {
                log.LogError(ex, "Doctor AI: suggestion job failed");
                job.Error = "The assistant could not prepare suggestions this time. Try again.";
            }
            finally { job.Ended = DateTime.UtcNow; }
        });
        return job.Id;
    }

    /// <summary>The job's state for its own caller (same company, branch and user), or null.</summary>
    public DoctorAiJobState? Get(DoctorAiCaller c, string id)
    {
        if (!jobs.TryGetValue(id, out var job) || job.Caller != c) return null;
        job.LastSeen = DateTime.UtcNow;
        var seconds = (long)((job.Ended ?? DateTime.UtcNow) - job.Started).TotalSeconds;
        if (job.Result is { } done) return new DoctorAiJobState { Status = "done", Suggestion = done, Seconds = seconds };
        if (job.Error is { } error) return new DoctorAiJobState { Status = "failed", Message = error, Busy = job.Busy, Seconds = seconds };
        return new DoctorAiJobState { Suggestion = job.Partial, Seconds = seconds };
    }

    private void Sweep()
    {
        var now = DateTime.UtcNow;
        foreach (var job in jobs.Values)
        {
            if (job.Ended == null && now - job.LastSeen > TimeSpan.FromSeconds(30)) job.Cts.Cancel();      // the popup is gone
            if (job.Ended is { } ended && now - ended > TimeSpan.FromMinutes(5) && jobs.TryRemove(job.Id, out _)) job.Cts.Dispose();
        }
    }

    public void Dispose()
    {
        timer.Dispose();
        foreach (var job in jobs.Values) job.Cts.Cancel();
    }
}
