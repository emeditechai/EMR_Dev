<#
.SYNOPSIS
    Sets up voice dictation and the Doctor AI assistant on a Windows Server that hosts EMR (IIS). Run once per server,
    as administrator, in Windows PowerShell 5.1 or PowerShell 7. Safe to run again (updates what is there).

.DESCRIPTION
    DOCTOR_AI_VOICE_PLAN.md. One server, any number of EMR instances (Dev, SIT, Nova ...):
      * ONE common model folder (default C:\eCare360\AiModels) used by every instance - never inside a publish folder,
        so publishing never touches the models.
      * ONE AI server, the "eCare360 AI Server" IIS site (EMR.AiServer, an MCP server at http://127.0.0.1:5290/mcp),
        holds the Whisper speech model and the Doctor AI language model in memory once and serves every EMR.Api.

    Steps:
      1. checks 64-bit Windows
      2. installs the Microsoft Visual C++ 2015-2022 Redistributable (x64) if missing - the native AI libraries need it
      3. creates the model folder; IIS_IUSRS may modify it (downloads from Hospital Settings)
      4. downloads the chosen models (resumable; skip with -SkipDownload, e.g. when you copy the files by hand)
      5. creates / updates the "eCare360 AI Server" IIS site and its app pool from -AiServerPath and starts it
         (and removes the "eCare360 AI Server" Windows Service of earlier versions)
      6. warns about IIS app pools that run 32-bit (the AI needs 64-bit)

.PARAMETER ModelsPath
    The common model folder. Default C:\eCare360\AiModels (the default every EMR.Api and EMR.AiServer uses).

.PARAMETER AiServerPath
    The AI server's folder, the IIS site's physical path. Default C:\eCare360\AiServer.
    Put the published EMR.AiServer (dotnet publish EMR.AiServer -c Release -r win-x64 --self-contained false) there, or
    keep its "aiserver" folder next to this script (the publish folder layout): the script then copies it here, also
    when updating. Without EMR.AiServer.dll and web.config the site is not created and the script says so.

.PARAMETER Models
    Catalogue keys to download. Default: whisper-small, whisper-turbo (Hindi / Bengali), qwen3-4b.
    Others: whisper-medium, medgemma-4b, qwen3-1.7b.

.PARAMETER Port
    The AI server site's port, bound to 127.0.0.1 only. Default 5290, which every EMR.Api uses; another port (when 5290
    is taken) also needs "AiServer": { "Url": "http://127.0.0.1:<port>/mcp" } in each EMR.Api's appsettings.json.

.PARAMETER SkipAiServer
    Only the runtime, the model folder and the models; leave the IIS site alone (old name: -SkipService).

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\setup-ai-models.ps1
.EXAMPLE
    .\setup-ai-models.ps1 -Models whisper-small,qwen3-1.7b -AiServerPath D:\Apps\AiServer
#>
[CmdletBinding()]
param(
    [string]   $ModelsPath   = 'C:\eCare360\AiModels',
    [string]   $AiServerPath = 'C:\eCare360\AiServer',
    [string[]] $Models       = @('whisper-small', 'whisper-turbo', 'qwen3-4b'),
    [int]      $Port         = 5290,
    [switch]   $SkipDownload,
    [Alias('SkipService')]
    [switch]   $SkipAiServer
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

# keep in step with AiModelStore.Catalogue (EMR.Api/Services/DoctorAi/AiModelStore.cs)
$Catalogue = @{
    'whisper-small'  = @{ Kind = 'whisper'; File = 'ggml-small-q5_1.bin';                  Url = 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_1.bin' }
    'whisper-turbo'  = @{ Kind = 'whisper'; File = 'ggml-large-v3-turbo-q5_0.bin';         Url = 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin' }
    'whisper-medium' = @{ Kind = 'whisper'; File = 'ggml-medium-q5_0.bin';                 Url = 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-medium-q5_0.bin' }
    'qwen3-4b'       = @{ Kind = 'llm';     File = 'Qwen3-4B-Instruct-2507-Q4_K_M.gguf';   Url = 'https://huggingface.co/unsloth/Qwen3-4B-Instruct-2507-GGUF/resolve/main/Qwen3-4B-Instruct-2507-Q4_K_M.gguf' }
    'medgemma-4b'    = @{ Kind = 'llm';     File = 'medgemma-4b-it-Q4_K_M.gguf';           Url = 'https://huggingface.co/unsloth/medgemma-4b-it-GGUF/resolve/main/medgemma-4b-it-Q4_K_M.gguf' }
    'qwen3-1.7b'     = @{ Kind = 'llm';     File = 'Qwen3-1.7B-Q4_K_M.gguf';               Url = 'https://huggingface.co/unsloth/Qwen3-1.7B-GGUF/resolve/main/Qwen3-1.7B-Q4_K_M.gguf' }
}
$SiteName = 'eCare360 AI Server'
$PoolName = 'eCare360AiServer'
$OldServiceName = 'eCare360AiServer'      # the Windows Service of earlier versions

function Step($text) { Write-Host ''; Write-Host "== $text" -ForegroundColor Cyan }
function Ok($text)   { Write-Host "   OK  $text" -ForegroundColor Green }
function Warn($text) { Write-Host "   !!  $text" -ForegroundColor Yellow }
# what is not done: listed at the end instead of "Done", so a skipped step cannot scroll away unnoticed
$Problems = New-Object System.Collections.Generic.List[string]

# ── 0. administrator ─────────────────────────────────────────────────────────────────────────────────────────
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this script as administrator (right-click PowerShell > Run as administrator).'
}

# ── 1. 64-bit ────────────────────────────────────────────────────────────────────────────────────────────────
Step 'Windows'
if (-not [Environment]::Is64BitOperatingSystem) { throw 'The AI needs 64-bit Windows.' }
Ok ("{0} ({1} logical processors)" -f (Get-CimInstance Win32_OperatingSystem).Caption, [Environment]::ProcessorCount)

# ── 2. Visual C++ runtime ────────────────────────────────────────────────────────────────────────────────────
Step 'Microsoft Visual C++ 2015-2022 Redistributable (x64)'
$sys = [Environment]::SystemDirectory
$vcFiles = 'vcruntime140.dll', 'vcruntime140_1.dll', 'msvcp140.dll', 'vcomp140.dll'
$vcMissing = @($vcFiles | Where-Object { -not (Test-Path (Join-Path $sys $_)) })
if ($vcMissing.Count -eq 0) {
    Ok 'installed'
} else {
    Warn ("missing: {0} - installing" -f ($vcMissing -join ', '))
    $vcExe = Join-Path $env:TEMP 'vc_redist.x64.exe'
    Invoke-WebRequest -UseBasicParsing -Uri 'https://aka.ms/vs/17/release/vc_redist.x64.exe' -OutFile $vcExe
    $p = Start-Process -FilePath $vcExe -ArgumentList '/install', '/quiet', '/norestart' -Wait -PassThru
    if ($p.ExitCode -notin 0, 1638, 3010) { throw "The Visual C++ runtime did not install (exit code $($p.ExitCode))." }
    Ok 'installed - recycle the EMR.Api app pools (or run iisreset) so they load it'
}

# ── 3. the common model folder ───────────────────────────────────────────────────────────────────────────────
Step "Model folder $ModelsPath"
foreach ($sub in '', 'whisper', 'llm') { New-Item -ItemType Directory -Force -Path (Join-Path $ModelsPath $sub) | Out-Null }
& icacls $ModelsPath /grant 'IIS_IUSRS:(OI)(CI)M' /T /C /Q | Out-Null        # every app pool: read; EMR.Api downloads from Hospital Settings
Ok 'IIS_IUSRS (the app pools) may modify'
if ($ModelsPath -ne 'C:\eCare360\AiModels') {
    [Environment]::SetEnvironmentVariable('EMR_AI_MODELS_PATH', $ModelsPath, 'Machine')
    Warn "EMR_AI_MODELS_PATH set to $ModelsPath for the machine - run iisreset at a quiet time so EMR.Api sees it"
}

# ── 4. models ────────────────────────────────────────────────────────────────────────────────────────────────
if (-not $SkipDownload) {
    Step 'Models'
    $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
    foreach ($key in $Models) {
        $m = $Catalogue[$key]
        if (-not $m) { Warn "unknown model '$key' - skipped"; continue }
        $target = Join-Path (Join-Path $ModelsPath $m.Kind) $m.File
        if (Test-Path $target) { Ok "$key already there"; continue }
        $part = "$target.part"
        Write-Host "   ..  $key  ($($m.File))"
        if ($curl) {
            & $curl.Source -L --fail --retry 5 -C - -o $part $m.Url
            if ($LASTEXITCODE -ne 0) {
                Warn "$key did not download (curl exit $LASTEXITCODE) - run the script again to resume"
                $Problems.Add("$key did not download completely - run the script again, it continues where it stopped.")
                continue
            }
        } else {
            Start-BitsTransfer -Source $m.Url -Destination $part
        }
        Move-Item -Force $part $target
        & icacls $target /inheritance:e /C /Q | Out-Null
        Ok "$key downloaded"
    }
    $active = Join-Path $ModelsPath 'models.json'
    if (-not (Test-Path $active)) {
        $map = @{}
        if (Test-Path (Join-Path $ModelsPath 'whisper\ggml-small-q5_1.bin')) { $map.speech = 'whisper-small' }
        if (Test-Path (Join-Path $ModelsPath 'llm\Qwen3-4B-Instruct-2507-Q4_K_M.gguf')) { $map.llm = 'qwen3-4b' }
        ($map | ConvertTo-Json) | Set-Content -Encoding UTF8 $active
        Ok 'models.json written (change the model in use from Hospital Settings > OPD > AI models)'
    }
}

# ── 5. the AI server (IIS site) ──────────────────────────────────────────────────────────────────────────────
if (-not $SkipAiServer) {
    Step "AI server ($SiteName, IIS site on 127.0.0.1:$Port)"
    Import-Module WebAdministration -ErrorAction Stop

    # earlier versions ran it as a Windows Service on the same port: the IIS site replaces it
    $oldService = Get-Service -Name $OldServiceName -ErrorAction SilentlyContinue
    if ($oldService) {
        if ($oldService.Status -ne 'Stopped') { Stop-Service $OldServiceName -Force; $oldService.WaitForStatus('Stopped', '00:00:30') }
        & sc.exe delete $OldServiceName | Out-Null
        Ok 'removed the old "eCare360 AI Server" Windows Service (the IIS site replaces it)'
    }
    $poolPath = "IIS:\AppPools\$PoolName"

    # the published files: an "aiserver" folder next to this script (the publish folder layout) or one copied a level
    # too deep (AiServer\aiserver) is copied into -AiServerPath, so the site always runs from there
    $target = [IO.Path]::GetFullPath($AiServerPath).TrimEnd('\')
    $candidates = @()
    if ($PSScriptRoot) { $candidates += Join-Path $PSScriptRoot 'aiserver' }
    $candidates += Join-Path $AiServerPath 'aiserver'
    $source = $null
    foreach ($dir in $candidates) {
        $found = (Test-Path (Join-Path $dir 'EMR.AiServer.exe')) -or (Test-Path (Join-Path $dir 'EMR.AiServer.dll'))
        if ($found -and [IO.Path]::GetFullPath($dir).TrimEnd('\') -ne $target) { $source = $dir; break }
    }
    if ($source) {
        # the running site holds its files: stop its app pool first
        if ((Test-Path $poolPath) -and (Get-WebAppPoolState -Name $PoolName).Value -ne 'Stopped') {
            Stop-WebAppPool -Name $PoolName
            for ($i = 0; $i -lt 30 -and (Get-WebAppPoolState -Name $PoolName).Value -ne 'Stopped'; $i++) { Start-Sleep -Seconds 1 }
        }
        New-Item -ItemType Directory -Force -Path $AiServerPath | Out-Null
        $keep = @()
        if (Test-Path (Join-Path $AiServerPath 'appsettings.json')) { $keep = @('/XF', 'appsettings.json') }   # the server's own settings stay
        # no trailing backslash: Windows PowerShell would pass "D:\my dir\" and robocopy reads \" as a quote
        & robocopy ([IO.Path]::GetFullPath($source).TrimEnd('\')) $target /E /R:2 /W:2 /NFL /NDL /NJH /NJS /NP @keep | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "Could not copy the AI server from $source to $AiServerPath (robocopy exit code $LASTEXITCODE)." }
        Ok "copied from $source to $AiServerPath"
    }

    $hasProgram = (Test-Path (Join-Path $AiServerPath 'EMR.AiServer.exe')) -or (Test-Path (Join-Path $AiServerPath 'EMR.AiServer.dll'))
    $others = @(Get-ChildItem IIS:\Sites | Where-Object { $_.Name -ne $SiteName -and @($_.Bindings.Collection | Where-Object { $_.bindingInformation -match ":${Port}:" }).Count -gt 0 })
    if (-not $hasProgram -or -not (Test-Path (Join-Path $AiServerPath 'web.config'))) {
        Warn "no EMR.AiServer in $AiServerPath - the site is NOT created"
        $Problems.Add("The AI server is NOT set up: EMR.AiServer.dll and web.config are not in $AiServerPath. Copy the files of the published " +
            "'aiserver' folder into $AiServerPath (or put the 'aiserver' folder next to this script), then run the script again.")
    } elseif ($others.Count) {
        Warn "port $Port is used by the IIS site '$($others[0].Name)'"
        $Problems.Add("Port $Port is taken by the IIS site '$($others[0].Name)'. Run the script with -Port <a free port> and add " +
            """AiServer"": { ""Url"": ""http://127.0.0.1:<port>/mcp"" } to the appsettings.json of every EMR.Api on this server.")
    } else {
        if (-not [Diagnostics.EventLog]::SourceExists('EMR.AiServer')) { [Diagnostics.EventLog]::CreateEventSource('EMR.AiServer', 'Application') }
        if (-not (Test-Path $poolPath)) { New-WebAppPool -Name $PoolName | Out-Null; Ok "app pool $PoolName created" }
        Set-ItemProperty $poolPath -Name managedRuntimeVersion -Value ''
        Set-ItemProperty $poolPath -Name enable32BitAppOnWin64 -Value $false
        Set-ItemProperty $poolPath -Name startMode -Value 'AlwaysRunning'
        Set-ItemProperty $poolPath -Name processModel.idleTimeout -Value ([TimeSpan]::Zero)
        Set-ItemProperty $poolPath -Name recycling.periodicRestart.time -Value ([TimeSpan]::Zero)
        Ok 'app pool: No Managed Code, 64-bit, always running, no idle time-out, no timed recycle (the models stay loaded)'
        & icacls $AiServerPath /grant "IIS AppPool\${PoolName}:(OI)(CI)RX" /T /C /Q | Out-Null
        & icacls $ModelsPath /grant "IIS AppPool\${PoolName}:(OI)(CI)RX" /T /C /Q | Out-Null
        if ($ModelsPath -ne 'C:\eCare360\AiModels') {
            # the site's own settings (kept on updates) say where the models are
            $settingsFile = Join-Path $AiServerPath 'appsettings.json'
            $settings = Get-Content $settingsFile -Raw | ConvertFrom-Json
            $settings.AiModels.Path = $ModelsPath
            $settings | ConvertTo-Json -Depth 10 | Set-Content -Encoding UTF8 $settingsFile
            Ok "models folder $ModelsPath written to the AI server's appsettings.json"
        }
        # only this machine can reach it: bound to 127.0.0.1
        Get-ChildItem IIS:\Sites | Where-Object { $_.Name -eq $SiteName } | ForEach-Object { Remove-Website -Name $SiteName }
        New-Website -Name $SiteName -PhysicalPath $AiServerPath -ApplicationPool $PoolName -IPAddress '127.0.0.1' -Port $Port | Out-Null
        Set-ItemProperty "IIS:\Sites\$SiteName" -Name applicationDefaults.preloadEnabled -Value $true
        if ((Get-WebAppPoolState -Name $PoolName).Value -ne 'Started') { Start-WebAppPool -Name $PoolName }
        if ((Get-WebsiteState -Name $SiteName).Value -ne 'Started') { Start-Website -Name $SiteName }
        Ok "site created: http://127.0.0.1:$Port/ from $AiServerPath"
        try {
            $state = Invoke-RestMethod -UseBasicParsing -Uri "http://127.0.0.1:$Port/" -TimeoutSec 90
            Ok ("running - speech: {0}; language model: {1}{2}" -f $state.activeModel, $state.llmModel, $(if ($state.problem) { " - $($state.problem)" } else { '' }))
        } catch {
            Warn "the site does not answer on port $Port - see Event Viewer > Application (source EMR.AiServer or IIS AspNetCore Module V2)"
            $Problems.Add("The AI server does not answer on http://127.0.0.1:$Port/ - see Event Viewer > Windows Logs > Application " +
                "(source EMR.AiServer or 'IIS AspNetCore Module V2'); 'dotnet --list-runtimes' must list Microsoft.AspNetCore.App 9.x.")
        }
    }
}

# ── 6. IIS app pools must be 64-bit ──────────────────────────────────────────────────────────────────────────
Step 'IIS app pools'
try {
    Import-Module WebAdministration -ErrorAction Stop
    $pools32 = @(Get-ChildItem IIS:\AppPools | Where-Object { $_.enable32BitAppOnWin64 })
    if ($pools32.Count) { $pools32 | ForEach-Object { Warn "$($_.Name) runs 32-bit - set 'Enable 32-Bit Applications' to False for EMR.Api" } }
    else { Ok 'all 64-bit' }
} catch { Warn 'IIS module not available - check by hand that the EMR.Api app pools are 64-bit' }

Write-Host ''
if ($Problems.Count) {
    Write-Host 'NOT finished:' -ForegroundColor Red
    foreach ($p in $Problems) { Write-Host "   - $p" -ForegroundColor Red }
    exit 1
}
Write-Host 'Done. In EMR: Hospital Settings > OPD > AI Assist - switch on the Doctor AI assistant per branch and check "AI models on this server".' -ForegroundColor Cyan
Write-Host 'Voice: EMR Templates - switch Voice on for the fields doctors should dictate.' -ForegroundColor Cyan
