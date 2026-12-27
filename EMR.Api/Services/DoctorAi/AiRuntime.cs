using System.Runtime.InteropServices;
using System.Runtime.Intrinsics.X86;

namespace EMR.Api.Services.DoctorAi;

/// <summary>
/// Can the native AI libraries (llama.cpp, whisper.cpp) run in this process (the AI server, EMR.AiServer; EMR.Api shows
/// the same facts in Hospital Settings - it is the same machine)? Checked before the first native call:
/// a failed native load breaks the library for the life of the process (until the IIS app pool recycles), so a missing
/// prerequisite gets a clear message instead.
/// Windows Server needs: a 64-bit app pool ("Enable 32-Bit Applications" = False) and the Microsoft Visual C++
/// 2015-2022 Redistributable (x64) - Tools/AiModels/setup-ai-models.ps1 installs it.
/// </summary>
public static class AiRuntime
{
    public const string SetupHint = "Run Tools/AiModels/setup-ai-models.ps1 on the server as administrator, then recycle the \"eCare360AiServer\" app pool.";

    private static string ProcessName => System.Reflection.Assembly.GetEntryAssembly()?.GetName().Name ?? "This application";

    private static readonly string[] VcRuntimeFiles = ["vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll", "vcomp140.dll"];

    /// <summary>The Visual C++ runtime DLLs the native libraries import (Windows only; true elsewhere).</summary>
    public static bool VcRuntimePresent => !OperatingSystem.IsWindows()
        || VcRuntimeFiles.All(f => File.Exists(Path.Combine(Environment.SystemDirectory, f)) || File.Exists(Path.Combine(AppContext.BaseDirectory, f)));

    public static object Info() => new
    {
        os = RuntimeInformation.OSDescription,
        arch = RuntimeInformation.ProcessArchitecture.ToString(),
        is64Bit = Environment.Is64BitProcess,
        cores = Environment.ProcessorCount,
        avx = Avx.IsSupported,
        avx2 = Avx2.IsSupported,
        avx512 = Avx512F.IsSupported,
        vcRuntime = VcRuntimePresent,
        problem = Problem()
    };

    /// <summary>Why the native libraries cannot run here, or null when they can.</summary>
    public static string? Problem()
    {
        if (!Environment.Is64BitProcess)
            return $"{ProcessName} runs as a 32-bit process. Set \"Enable 32-Bit Applications\" to False on its IIS app pool.";
        if (RuntimeInformation.ProcessArchitecture is not (Architecture.X64 or Architecture.Arm64))
            return $"The AI libraries do not support {RuntimeInformation.ProcessArchitecture} processors.";
        if (!VcRuntimePresent)
            return "The Microsoft Visual C++ 2015-2022 Redistributable (x64) is not installed on this server. " + SetupHint;
        return null;
    }

    public static void EnsureCanRun()
    {
        if (Problem() is { } p) throw new AiUnavailableException(p);
    }

    /// <summary>A native library failed to load: the message for the user (the exception itself goes to the log).</summary>
    public static bool IsNativeLoadFailure(Exception ex) =>
        ex is DllNotFoundException or BadImageFormatException or EntryPointNotFoundException or TypeInitializationException
        || ex.GetType().Name == "RuntimeError" || ex.InnerException is { } inner && IsNativeLoadFailure(inner);

    public static string NativeLoadMessage(string what) =>
        $"The {what} could not start on this server (a native library did not load). "
        + (OperatingSystem.IsWindows() ? SetupHint : $"Check the {ProcessName} log.");
}
