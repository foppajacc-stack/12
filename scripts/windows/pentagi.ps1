<#
.SYNOPSIS
    End-to-end PentAGI setup and operations for a Windows 11 desktop.

.DESCRIPTION
    Automates docs/wiki/Installation.md on Windows 11 with Docker Desktop (WSL2 backend):
    prerequisites (WSL2, Docker Desktop, Git via winget), repository checkout, .env generation
    with random secrets, LLM/search keys from a keys file or environment, port-conflict handling,
    optional stacks (Graphiti, Langfuse, observability), startup, health checks, provider tests,
    admin password rotation, and day-2 operations (status, logs, update, backup, uninstall).

    Compatible with Windows PowerShell 5.1 (built into Windows 11) and PowerShell 7+.
    Safe to re-run: every step checks current state first and only changes what is missing.

    Designed to be driven by an AI coding agent (Claude Code, Grok Build) as well as by hand.
    Secrets are never printed. Exit codes: 0 ok, 1 error, 2 needs user action, 3010 reboot required.

.EXAMPLE
    .\scripts\windows\pentagi.ps1                      # full install (default action)
.EXAMPLE
    .\scripts\windows\pentagi.ps1 -Action install -WithGraphiti -WithLangfuse -NonInteractive
.EXAMPLE
    .\scripts\windows\pentagi.ps1 -Action status
#>
[CmdletBinding()]
param(
    [ValidateSet('install', 'doctor', 'prereqs', 'configure', 'up', 'verify', 'secure-admin',
                 'status', 'logs', 'start', 'stop', 'update', 'backup', 'uninstall', 'open')]
    [string]$Action = 'install',

    # Where PentAGI lives. Defaults to this repository when the script runs from a clone,
    # otherwise %USERPROFILE%\pentagi (cloned from -RepoUrl).
    [string]$InstallDir,
    [string]$RepoUrl = 'https://github.com/foppajacc-stack/12.git',
    [string]$Branch = 'main',

    # dotenv-style file with provider/search keys (KEY=value per line). Never committed.
    [string]$KeysFile = (Join-Path $env:USERPROFILE '.pentagi\keys.env'),

    [switch]$WithGraphiti,
    [switch]$WithLangfuse,
    [switch]$WithObservability,

    # Expose the web UI on the LAN (binds 0.0.0.0, sets PUBLIC_URL/CORS, opens the firewall).
    [switch]$Lan,

    [switch]$SkipTests,        # skip ctester/etester (they make real, billable LLM calls)
    [switch]$SkipAdminRotate,  # keep the default admin/admin password
    [switch]$NoBrowser,
    [switch]$NonInteractive,   # never prompt; fail with exit code 2 when input is required
    [switch]$RemoveData,       # uninstall: also delete volumes (destroys all flows and data)
    [int]$Tail = 200,          # logs: number of lines
    [string]$Service = ''      # logs: limit to one service, e.g. pentagi
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# ---------------------------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------------------------
$StateDir        = Join-Path $env:USERPROFILE '.pentagi'
$AdminSecretFile = Join-Path $StateDir 'admin-credentials.txt'
$StateFileName   = '.pentagi-windows.json'
$DefaultAdmin    = 'admin@pentagi.com'

# Provider, search and integration keys that may be imported from the keys file or environment.
$ImportableKeys = @(
    'OPEN_AI_KEY', 'OPEN_AI_SERVER_URL', 'ANTHROPIC_API_KEY', 'ANTHROPIC_SERVER_URL',
    'GEMINI_API_KEY', 'GEMINI_SERVER_URL', 'BEDROCK_REGION', 'BEDROCK_DEFAULT_AUTH',
    'BEDROCK_BEARER_TOKEN', 'BEDROCK_ACCESS_KEY_ID', 'BEDROCK_SECRET_ACCESS_KEY',
    'OLLAMA_SERVER_URL', 'OLLAMA_SERVER_API_KEY', 'OLLAMA_SERVER_MODEL',
    'DEEPSEEK_API_KEY', 'GLM_API_KEY', 'KIMI_API_KEY', 'QWEN_API_KEY', 'MINIMAX_API_KEY',
    'LLM_SERVER_URL', 'LLM_SERVER_KEY', 'LLM_SERVER_MODEL', 'LLM_SERVER_CONFIG_PATH',
    'EMBEDDING_PROVIDER', 'EMBEDDING_MODEL', 'EMBEDDING_URL', 'EMBEDDING_KEY',
    'DUCKDUCKGO_ENABLED', 'SPLOITUS_ENABLED', 'GOOGLE_API_KEY', 'GOOGLE_CX_KEY',
    'TAVILY_API_KEY', 'FIRECRAWL_API_KEY', 'FIRECRAWL_API_URL', 'TRAVERSAAL_API_KEY',
    'PERPLEXITY_API_KEY', 'PERPLEXITY_MODEL', 'SEARXNG_URL', 'PROXY_URL',
    'GRAPHITI_LLM_CLIENT_TYPE', 'LICENSE_KEY'
)
# At least one of these must be non-empty for PentAGI to do any work.
# (BEDROCK_REGION ships with a default, so Bedrock counts only when it has credentials.)
$ProviderKeys = @('OPEN_AI_KEY', 'ANTHROPIC_API_KEY', 'GEMINI_API_KEY', 'BEDROCK_BEARER_TOKEN',
                  'BEDROCK_ACCESS_KEY_ID', 'OLLAMA_SERVER_URL', 'DEEPSEEK_API_KEY', 'GLM_API_KEY', 'KIMI_API_KEY',
                  'QWEN_API_KEY', 'MINIMAX_API_KEY', 'LLM_SERVER_URL')

# Placeholder secrets shipped in .env.example. Each is rotated only while it still holds the
# placeholder AND the data volume that would have captured the old value does not exist yet.
$Secrets = @(
    @{ Key = 'COOKIE_SIGNING_SALT';              Placeholder = 'salt';          Kind = 'hex64'; Volume = $null }
    @{ Key = 'PENTAGI_POSTGRES_PASSWORD';        Placeholder = 'postgres';      Kind = 'hex32'; Volume = 'pentagi-postgres-data' }
    @{ Key = 'LOCAL_SCRAPER_PASSWORD';           Placeholder = 'somepass';      Kind = 'hex32'; Volume = $null }
    @{ Key = 'NEO4J_PASSWORD';                   Placeholder = 'devpassword';   Kind = 'hex32'; Volume = 'neo4j_data' }
    @{ Key = 'LANGFUSE_POSTGRES_PASSWORD';       Placeholder = 'postgres';      Kind = 'hex32'; Volume = 'langfuse-postgres-data' }
    @{ Key = 'LANGFUSE_CLICKHOUSE_PASSWORD';     Placeholder = 'clickhouse';    Kind = 'hex32'; Volume = 'langfuse-clickhouse-data' }
    @{ Key = 'LANGFUSE_S3_ACCESS_KEY_ID';        Placeholder = 'accesskey';     Kind = 'hex32'; Volume = 'langfuse-minio-data' }
    @{ Key = 'LANGFUSE_S3_SECRET_ACCESS_KEY';    Placeholder = 'secretkey';     Kind = 'hex32'; Volume = 'langfuse-minio-data' }
    @{ Key = 'LANGFUSE_REDIS_AUTH';              Placeholder = 'redispassword'; Kind = 'hex32'; Volume = $null }
    @{ Key = 'LANGFUSE_SALT';                    Placeholder = 'salt';          Kind = 'hex32'; Volume = 'langfuse-postgres-data' }
    @{ Key = 'LANGFUSE_ENCRYPTION_KEY';          Placeholder = ('0' * 64);      Kind = 'hex64'; Volume = 'langfuse-postgres-data' }
    @{ Key = 'LANGFUSE_NEXTAUTH_SECRET';         Placeholder = 'secret';        Kind = 'hex32'; Volume = $null }
    @{ Key = 'LANGFUSE_INIT_PROJECT_PUBLIC_KEY'; Placeholder = 'pk-lf-00000000-0000-0000-0000-000000000000'; Kind = 'pk'; Volume = 'langfuse-postgres-data' }
    @{ Key = 'LANGFUSE_INIT_PROJECT_SECRET_KEY'; Placeholder = 'sk-lf-00000000-0000-0000-0000-000000000000'; Kind = 'sk'; Volume = 'langfuse-postgres-data' }
    @{ Key = 'LANGFUSE_INIT_USER_PASSWORD';      Placeholder = 'password';      Kind = 'hex32'; Volume = 'langfuse-postgres-data' }
)

# Example provider files that docker-compose.yml bind-mounts. If they are missing, Docker
# creates directories in their place and the pentagi container fails to start.
$ProviderMounts = [ordered]@{
    'example.custom.provider.yml'  = 'examples\configs\custom-openai.provider.yml'
    'example.ollama.provider.yml'  = 'examples\configs\ollama-llama318b.provider.yml'
    'example.bedrock.provider.yml' = 'examples\configs\bedrock-glm-flash.provider.yml'
}

# ---------------------------------------------------------------------------------------------
# Output helpers
# ---------------------------------------------------------------------------------------------
function Write-Step([string]$m) { Write-Host "==> $m" -ForegroundColor Cyan }
function Write-Ok([string]$m)   { Write-Host "  [ok]   $m" -ForegroundColor Green }
function Write-Info([string]$m) { Write-Host "  [info] $m" }
function Write-Warn2([string]$m){ Write-Host "  [warn] $m" -ForegroundColor Yellow }
function Stop-WithCode([int]$code, [string]$m) {
    if ($code -eq 0) { Write-Ok $m } else { Write-Host "  [stop] $m" -ForegroundColor Red }
    exit $code
}

# ---------------------------------------------------------------------------------------------
# Generic helpers
# ---------------------------------------------------------------------------------------------
function Test-IsWindows {
    if ($PSVersionTable.PSVersion.Major -ge 6) { return [bool]$IsWindows }
    return $true
}

function Test-IsAdmin {
    if (-not (Test-IsWindows)) { return $false }
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Update-SessionPath {
    $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $user    = [Environment]::GetEnvironmentVariable('Path', 'User')
    $env:Path = (@($machine, $user, "$env:ProgramFiles\Docker\Docker\resources\bin",
                   "$env:ProgramFiles\Git\cmd") | Where-Object { $_ }) -join ';'
}

function Test-Command([string]$name) { return [bool](Get-Command $name -ErrorAction SilentlyContinue) }

function New-RandomHex([int]$bytes) {
    $buf = New-Object byte[] $bytes
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    $rng.GetBytes($buf); $rng.Dispose()
    return (($buf | ForEach-Object { $_.ToString('x2') }) -join '')
}

function New-SecretValue([string]$kind) {
    switch ($kind) {
        'hex32' { return New-RandomHex 16 }
        'hex64' { return New-RandomHex 32 }
        'pk'    { return 'pk-lf-' + [guid]::NewGuid().ToString() }
        'sk'    { return 'sk-lf-' + [guid]::NewGuid().ToString() }
    }
    throw "Unknown secret kind $kind"
}

function New-AdminPassword {
    # 24 alphanumeric chars: satisfies the 16+ character rule of the password policy.
    $chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'.ToCharArray()
    $buf = New-Object byte[] 24
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    $rng.GetBytes($buf); $rng.Dispose()
    return (($buf | ForEach-Object { $chars[$_ % $chars.Length] }) -join '')
}

function Write-Utf8NoBom([string]$path, [string]$text) {
    [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding($false)))
}

function Protect-UserFile([string]$path) {
    # Restrict a secrets file to the current user only.
    if (-not (Test-IsWindows)) { return }
    try {
        $acl = New-Object Security.AccessControl.FileSecurity
        $acl.SetAccessRuleProtection($true, $false)
        $me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($me, 'FullControl', 'Allow')))
        Set-Acl -Path $path -AclObject $acl
    } catch { Write-Warn2 "Could not tighten permissions on ${path}: $($_.Exception.Message)" }
}

function Read-SecretInput([string]$prompt) {
    $secure = Read-Host -Prompt $prompt -AsSecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}

# ---------------------------------------------------------------------------------------------
# .env handling (line-preserving edits; values are never echoed)
# ---------------------------------------------------------------------------------------------
function Read-DotEnv([string]$path) {
    $map = @{}
    if (-not (Test-Path $path)) { return $map }
    foreach ($line in [IO.File]::ReadAllLines($path)) {
        if ($line -match '^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=(.*)$') {
            $v = $Matches[2]
            $v = ($v -replace '\s+#.*$', '').Trim()
            if ($v.Length -ge 2 -and (($v[0] -eq '"' -and $v[-1] -eq '"') -or ($v[0] -eq "'" -and $v[-1] -eq "'"))) {
                $v = $v.Substring(1, $v.Length - 2)
            }
            $map[$Matches[1]] = $v
        }
    }
    return $map
}

function Get-EnvValue([string]$key) {
    $m = Read-DotEnv $script:EnvPath
    if ($m.ContainsKey($key)) { return $m[$key] }
    return ''
}

function Set-EnvValue([string]$key, [string]$value) {
    $lines = New-Object Collections.Generic.List[string]
    if (Test-Path $script:EnvPath) { $lines.AddRange([string[]][IO.File]::ReadAllLines($script:EnvPath)) }
    $pattern = '^\s*' + [regex]::Escape($key) + '\s*='
    $found = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match $pattern) { $lines[$i] = "$key=$value"; $found = $true; break }
    }
    if (-not $found) { $lines.Add("$key=$value") }
    Write-Utf8NoBom $script:EnvPath (($lines -join "`n") + "`n")
}

# ---------------------------------------------------------------------------------------------
# Docker helpers
# ---------------------------------------------------------------------------------------------
function Invoke-Native {
    # Runs a native command, streams output, throws on non-zero exit.
    param([string]$File, [string[]]$Arguments, [switch]$AllowFail)
    & $File @Arguments | Out-Host
    $code = $LASTEXITCODE
    if ($code -ne 0 -and -not $AllowFail) { throw "$File $($Arguments -join ' ') failed with exit code $code" }
    return $code
}

function Test-DockerReady {
    $ErrorActionPreference = 'Continue'
    if (-not (Test-Command 'docker')) { return $false }
    & docker info --format '{{.ServerVersion}}' *> $null
    return ($LASTEXITCODE -eq 0)
}

function Test-VolumeExists([string]$composeVolumeName) {
    $ErrorActionPreference = 'Continue'
    if (-not (Test-DockerReady)) { return $false }
    $ids = & docker volume ls -q --filter "label=com.docker.compose.volume=$composeVolumeName" 2>$null
    return [bool]($ids)
}

function Test-ContainerRunning([string]$name) {
    $ErrorActionPreference = 'Continue'
    $id = & docker ps -q --filter "name=^/?$name$" 2>$null
    return [bool]($id)
}

function Get-State {
    $p = Join-Path $script:InstallDir $StateFileName
    if (Test-Path $p) { return (Get-Content $p -Raw | ConvertFrom-Json) }
    return [pscustomobject]@{ graphiti = $false; langfuse = $false; observability = $false; lan = $false }
}

function Save-State($state) {
    Write-Utf8NoBom (Join-Path $script:InstallDir $StateFileName) ($state | ConvertTo-Json)
}

function Get-ComposeFiles {
    $s = Get-State
    $files = @('-f', 'docker-compose.yml')
    if ($s.graphiti)      { $files += @('-f', 'docker-compose-graphiti.yml') }
    if ($s.langfuse)      { $files += @('-f', 'docker-compose-langfuse.yml') }
    if ($s.observability) { $files += @('-f', 'docker-compose-observability.yml') }
    return $files
}

function Invoke-Compose([string[]]$Arguments, [switch]$CoreOnly, [switch]$AllowFail) {
    Push-Location $script:InstallDir
    try {
        if ($CoreOnly) { $files = @('-f', 'docker-compose.yml') } else { $files = Get-ComposeFiles }
        return (Invoke-Native -File 'docker' -Arguments (@('compose') + $files + $Arguments) -AllowFail:$AllowFail)
    } finally { Pop-Location }
}

function Get-PublicUrl {
    $u = Get-EnvValue 'PUBLIC_URL'
    if (-not $u) { $u = 'https://localhost:8443' }
    return $u.TrimEnd('/')
}

function Get-LocalUrl {
    $port = Get-EnvValue 'PENTAGI_LISTEN_PORT'
    if (-not $port) { $port = '8443' }
    return "https://localhost:$port"
}

function Invoke-Curl {
    # curl.exe ships with Windows 10 1803+ and handles the self-signed certificate (-k)
    # identically on PowerShell 5.1 and 7.
    param([string[]]$Arguments)
    $ErrorActionPreference = 'Continue'
    $curl = 'curl.exe'
    if (-not (Test-IsWindows)) { $curl = 'curl' }
    $out = & $curl @Arguments 2>$null
    return $out
}

function Get-HttpCode([string]$url) {
    $null_ = 'NUL'
    if (-not (Test-IsWindows)) { $null_ = '/dev/null' }
    return [string](Invoke-Curl @('-k', '-s', '-o', $null_, '-w', '%{http_code}', '--max-time', '5', $url))
}

function Test-WslInstalled {
    $ErrorActionPreference = 'Continue'
    & wsl.exe --status *> $null
    return ($LASTEXITCODE -eq 0)
}

# ---------------------------------------------------------------------------------------------
# Install location
# ---------------------------------------------------------------------------------------------
function Resolve-InstallDir {
    if ($script:InstallDir) { return [IO.Path]::GetFullPath($script:InstallDir) }
    $repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
    if (Test-Path (Join-Path $repoRoot 'docker-compose.yml')) { return $repoRoot }
    return (Join-Path $env:USERPROFILE 'pentagi')
}

$script:InstallDir = Resolve-InstallDir
$script:EnvPath    = Join-Path $script:InstallDir '.env'

# ---------------------------------------------------------------------------------------------
# Actions
# ---------------------------------------------------------------------------------------------
function Invoke-Doctor {
    Write-Step 'Checking this machine'
    $problems = 0

    if (Test-IsWindows) {
        $build = [Environment]::OSVersion.Version.Build
        if ($build -ge 22000) { Write-Ok "Windows 11 (build $build)" }
        elseif ($build -ge 19045) { Write-Warn2 "Windows 10 (build $build): supported by Docker Desktop, but this script targets Windows 11" }
        else { Write-Warn2 "Windows build $build is older than Docker Desktop supports"; $problems++ }

        $cs = Get-CimInstance Win32_ComputerSystem
        $ramGb = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
        if ($ramGb -ge 8) { Write-Ok "$ramGb GB RAM" }
        elseif ($ramGb -ge 4) { Write-Warn2 "$ramGb GB RAM: meets the 4 GB minimum, but Docker Desktop and Windows share it" }
        else { Write-Warn2 "$ramGb GB RAM is below the 4 GB minimum"; $problems++ }

        $cpu = (Get-CimInstance Win32_Processor | Measure-Object -Property NumberOfLogicalProcessors -Sum).Sum
        if ($cpu -ge 2) { Write-Ok "$cpu logical CPUs" } else { Write-Warn2 "$cpu CPU is below the 2 vCPU minimum"; $problems++ }

        $virt = (Get-CimInstance Win32_Processor | Select-Object -First 1).VirtualizationFirmwareEnabled
        $hv = (Get-CimInstance Win32_ComputerSystem).HypervisorPresent
        if ($virt -or $hv) { Write-Ok 'Hardware virtualization available' }
        else { Write-Warn2 'Virtualization looks disabled in firmware (BIOS/UEFI). WSL2 and Docker Desktop need it.'; $problems++ }

        $driveRoot = [IO.Path]::GetPathRoot($script:InstallDir)
        $drive = Get-PSDrive -Name $driveRoot.Substring(0, 1) -ErrorAction SilentlyContinue
        if ($drive) {
            $freeGb = [math]::Round($drive.Free / 1GB, 1)
            if ($freeGb -ge 20) { Write-Ok "$freeGb GB free on $driveRoot" } else { Write-Warn2 "Only $freeGb GB free on $driveRoot (20 GB recommended)"; $problems++ }
        }

        if (Test-WslInstalled) { Write-Ok 'WSL is installed' } else { Write-Warn2 'WSL is not installed (prereqs installs it)' }
    } else {
        Write-Warn2 'Not running on Windows: hardware checks skipped'
    }

    if (Test-Command 'winget') { Write-Ok 'winget available' } else { Write-Warn2 'winget missing: install "App Installer" from the Microsoft Store' }
    if (Test-Command 'git')    { Write-Ok 'Git available' }    else { Write-Warn2 'Git missing (prereqs installs it)' }
    if (Test-Command 'docker') {
        if (Test-DockerReady) { Write-Ok 'Docker engine is running' } else { Write-Warn2 'Docker CLI found, but the engine is not running' }
    } else { Write-Warn2 'Docker Desktop missing (prereqs installs it)' }

    if (Test-Path $script:EnvPath) { Write-Ok ".env present at $script:EnvPath" } else { Write-Info ".env not created yet (configure creates it)" }
    if (Test-Path $KeysFile) { Write-Ok "Keys file present at $KeysFile" } else { Write-Info "No keys file at $KeysFile" }

    if ($problems -gt 0) { Write-Warn2 "$problems blocking issue(s) found" } else { Write-Ok 'No blocking issues found' }
    return $problems
}

function Invoke-Elevated([string]$innerAction) {
    # Re-runs this script elevated for one action. The user must approve the UAC prompt.
    $exe = (Get-Process -Id $PID).Path
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-Action', $innerAction,
                 '-InstallDir', "`"$script:InstallDir`"")
    if ($NonInteractive) { $argList += '-NonInteractive' }
    Write-Info 'Requesting administrator rights (approve the Windows UAC prompt)...'
    $p = Start-Process -FilePath $exe -ArgumentList $argList -Verb RunAs -Wait -PassThru
    return $p.ExitCode
}

function Install-WingetPackage([string]$id, [string]$label) {
    if (-not (Test-Command 'winget')) { Stop-WithCode 2 'winget is not available. Install "App Installer" from the Microsoft Store, then re-run.' }
    Write-Info "Installing $label with winget..."
    & winget install -e --id $id --accept-package-agreements --accept-source-agreements --silent --disable-interactivity
    # -1978335189 / -1978335135: no applicable update / package already installed
    if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne -1978335189 -and $LASTEXITCODE -ne -1978335135) {
        throw "winget install $id failed with exit code $LASTEXITCODE"
    }
    Update-SessionPath
}

function Invoke-Prereqs {
    Write-Step 'Installing prerequisites (WSL2, Git, Docker Desktop)'
    if (-not (Test-IsWindows)) { Write-Warn2 'Not Windows: skipping prerequisite installation'; return }
    Update-SessionPath

    $needWsl = -not (Test-WslInstalled)
    $needGit = -not (Test-Command 'git')
    $dockerExe = Join-Path $env:ProgramFiles 'Docker\Docker\Docker Desktop.exe'
    $needDocker = -not (Test-Path $dockerExe)

    if (-not ($needWsl -or $needGit -or $needDocker)) {
        Write-Ok 'WSL, Git and Docker Desktop already installed'
    } elseif (-not (Test-IsAdmin)) {
        $code = Invoke-Elevated 'prereqs'
        Update-SessionPath
        if ($code -eq 3010) { Stop-WithCode 3010 'WSL was installed. Restart Windows, then run this script again to continue.' }
        if ($code -ne 0) { Stop-WithCode 1 "Elevated prerequisite step failed (exit code $code)" }
    } else {
        $rebootNeeded = $false
        if ($needWsl) {
            Write-Info 'Installing WSL2 (no Linux distribution needed for Docker Desktop)...'
            & wsl.exe --install --no-distribution
            if ($LASTEXITCODE -ne 0) { throw "wsl --install failed with exit code $LASTEXITCODE" }
            $rebootNeeded = $true
        } else {
            Invoke-Native -File 'wsl.exe' -Arguments @('--update') -AllowFail | Out-Null
        }
        if ($needGit)    { Install-WingetPackage 'Git.Git' 'Git' }
        if ($needDocker) { Install-WingetPackage 'Docker.DockerDesktop' 'Docker Desktop' }
        if ($rebootNeeded) { exit 3010 }
        return
    }
    Start-DockerDesktop
}

function Start-DockerDesktop {
    if (Test-DockerReady) { Write-Ok 'Docker engine is running'; return }
    if (-not (Test-IsWindows)) { Stop-WithCode 2 'Docker engine is not running.' }
    $dockerExe = Join-Path $env:ProgramFiles 'Docker\Docker\Docker Desktop.exe'
    if (-not (Test-Path $dockerExe)) { Stop-WithCode 2 'Docker Desktop is not installed. Run -Action prereqs.' }
    Write-Info 'Starting Docker Desktop (on first launch, accept the Docker Subscription Service Agreement in its window)...'
    Start-Process -FilePath $dockerExe | Out-Null
    $deadline = (Get-Date).AddMinutes(6)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 5
        Update-SessionPath
        if (Test-DockerReady) { Write-Ok 'Docker engine is running'; return }
    }
    Stop-WithCode 2 'Docker Desktop did not become ready within 6 minutes. Open Docker Desktop, finish its first-run prompts (license, sign-in is optional), then re-run.'
}

function Invoke-Checkout {
    Write-Step "Preparing PentAGI files in $script:InstallDir"
    if (Test-Path (Join-Path $script:InstallDir 'docker-compose.yml')) {
        Write-Ok 'Compose files present'
        return
    }
    if (-not (Test-Command 'git')) { Stop-WithCode 2 'Git is required to fetch PentAGI. Run -Action prereqs.' }
    if ((Test-Path $script:InstallDir) -and (Get-ChildItem $script:InstallDir -Force | Select-Object -First 1)) {
        Stop-WithCode 1 "$script:InstallDir exists and is not a PentAGI checkout. Choose another -InstallDir."
    }
    Invoke-Native -File 'git' -Arguments @('clone', '--depth', '1', '--branch', $Branch, $RepoUrl, $script:InstallDir) | Out-Null
    Write-Ok "Cloned $RepoUrl ($Branch)"
}

function Get-LanIPv4 {
    if (-not (Test-IsWindows)) { return $null }
    $cfg = Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up' } | Select-Object -First 1
    if ($cfg) { return ($cfg.IPv4Address | Select-Object -First 1).IPAddress }
    return $null
}

function Test-PortBusy([int]$port) {
    if (-not (Test-IsWindows)) { return $false }
    return [bool](Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue)
}

function Resolve-PortConflicts {
    # Only meaningful before our own containers hold the ports.
    if ((Test-DockerReady) -and ((Test-ContainerRunning 'pentagi') -or (Test-ContainerRunning 'pgvector') -or (Test-ContainerRunning 'scraper'))) { return }
    $ports = @(
        @{ Key = 'PENTAGI_LISTEN_PORT';           Default = 8443 }
        @{ Key = 'PGVECTOR_LISTEN_PORT';          Default = 5432 }
        @{ Key = 'SCRAPER_LISTEN_PORT';           Default = 9443 }
        @{ Key = 'POSTGRES_EXPORTER_LISTEN_PORT'; Default = 9187 }
    )
    foreach ($p in $ports) {
        $current = Get-EnvValue $p.Key
        $port = $p.Default
        if ($current) { $port = [int]$current }
        if (-not (Test-PortBusy $port)) { continue }
        $candidate = $port + 10000
        while (Test-PortBusy $candidate) { $candidate++ }
        Set-EnvValue $p.Key "$candidate"
        Write-Warn2 "Port $port is already in use on this PC; $($p.Key) moved to $candidate"
        if ($p.Key -eq 'PENTAGI_LISTEN_PORT') {
            $pub = Get-EnvValue 'PUBLIC_URL'
            if ($pub -match '^https://localhost(:\d+)?/?$') {
                Set-EnvValue 'PUBLIC_URL' "https://localhost:$candidate"
                Set-EnvValue 'CORS_ORIGINS' "https://localhost:$candidate"
            }
        }
    }
}

function Import-Keys {
    $imported = New-Object Collections.Generic.List[string]
    $fileKeys = Read-DotEnv $KeysFile
    foreach ($k in $ImportableKeys) {
        $v = $null
        if ($fileKeys.ContainsKey($k) -and $fileKeys[$k]) { $v = $fileKeys[$k] }
        else {
            $ev = [Environment]::GetEnvironmentVariable($k)
            if ($ev) { $v = $ev }
        }
        if ($v -and ((Get-EnvValue $k) -ne $v)) { Set-EnvValue $k $v; $imported.Add($k) }
    }
    if ($imported.Count -gt 0) { Write-Ok ("Imported " + ($imported -join ', ')) }
}

function Test-ProviderConfigured {
    $m = Read-DotEnv $script:EnvPath
    foreach ($k in $ProviderKeys) { if ($m.ContainsKey($k) -and $m[$k]) { return $true } }
    if ($m.ContainsKey('BEDROCK_DEFAULT_AUTH') -and $m['BEDROCK_DEFAULT_AUTH'] -eq 'true') { return $true }
    return $false
}

function Request-ProviderKey {
    if (Test-ProviderConfigured) { Write-Ok 'LLM provider configured'; return }
    if ($NonInteractive) {
        New-Item -ItemType Directory -Force -Path (Split-Path $KeysFile) | Out-Null
        if (-not (Test-Path $KeysFile)) {
            Write-Utf8NoBom $KeysFile ("# PentAGI keys. Fill in at least one LLM provider, save, then re-run the installer.`n" +
                "# This file is read by scripts/windows/pentagi.ps1 and is never committed.`n" +
                "OPEN_AI_KEY=`nANTHROPIC_API_KEY=`nGEMINI_API_KEY=`n# OLLAMA_SERVER_URL=http://host.docker.internal:11434`n" +
                "# DEEPSEEK_API_KEY=`n# TAVILY_API_KEY=`n# PERPLEXITY_API_KEY=`n")
            Protect-UserFile $KeysFile
        }
        Stop-WithCode 2 "No LLM provider key found. Add one to $KeysFile (for example: notepad `"$KeysFile`"), then re-run."
    }
    Write-Host ''
    Write-Host 'PentAGI needs at least one LLM provider. Choose one:'
    Write-Host '  1) OpenAI   2) Anthropic   3) Google Gemini   4) DeepSeek   5) Local Ollama on this PC'
    $choice = Read-Host 'Number'
    switch ($choice) {
        '1' { Set-EnvValue 'OPEN_AI_KEY'       (Read-SecretInput 'OpenAI API key') }
        '2' { Set-EnvValue 'ANTHROPIC_API_KEY' (Read-SecretInput 'Anthropic API key') }
        '3' { Set-EnvValue 'GEMINI_API_KEY'    (Read-SecretInput 'Gemini API key') }
        '4' { Set-EnvValue 'DEEPSEEK_API_KEY'  (Read-SecretInput 'DeepSeek API key') }
        '5' {
            Set-EnvValue 'OLLAMA_SERVER_URL' 'http://host.docker.internal:11434'
            $model = Read-Host 'Ollama model name (for example llama3.1:8b)'
            if ($model) { Set-EnvValue 'OLLAMA_SERVER_MODEL' $model }
        }
        default { Stop-WithCode 2 'No provider selected.' }
    }
    if (-not (Test-ProviderConfigured)) { Stop-WithCode 2 'No provider key was entered.' }
    Write-Ok 'LLM provider saved to .env'
}

function Invoke-Configure {
    Invoke-Checkout
    if ((Test-IsWindows) -and -not (Test-DockerReady)) { Start-DockerDesktop }
    Write-Step 'Configuring .env'

    if (-not (Test-Path $script:EnvPath)) {
        Copy-Item (Join-Path $script:InstallDir '.env.example') $script:EnvPath
        Write-Ok 'Created .env from .env.example'
    } else {
        Write-Ok '.env already exists (only placeholders and missing values are changed)'
    }

    # Random secrets for any value still holding its shipped placeholder.
    $rotated = New-Object Collections.Generic.List[string]
    foreach ($s in $Secrets) {
        if ((Get-EnvValue $s.Key) -ne $s.Placeholder) { continue }
        if ($s.Volume -and (Test-VolumeExists $s.Volume)) {
            Write-Warn2 "$($s.Key) is still the default, but volume '$($s.Volume)' already exists with it; leaving it unchanged to avoid breaking existing data"
            continue
        }
        Set-EnvValue $s.Key (New-SecretValue $s.Kind)
        $rotated.Add($s.Key)
    }
    # The scraper URL embeds its credentials, so keep it in sync with the generated password.
    $scraperUser = Get-EnvValue 'LOCAL_SCRAPER_USERNAME'; if (-not $scraperUser) { $scraperUser = 'someuser' }
    $scraperPass = Get-EnvValue 'LOCAL_SCRAPER_PASSWORD'; if (-not $scraperPass) { $scraperPass = 'somepass' }
    $priv = Get-EnvValue 'SCRAPER_PRIVATE_URL'
    if (-not $priv -or $priv -match '^https://[^@]*@scraper/?$') {
        Set-EnvValue 'SCRAPER_PRIVATE_URL' "https://${scraperUser}:${scraperPass}@scraper/"
    }
    if ($rotated.Count -gt 0) { Write-Ok ("Generated random values for " + ($rotated -join ', ')) }

    # Provider files bind-mounted by docker-compose.yml.
    foreach ($name in $ProviderMounts.Keys) {
        $dst = Join-Path $script:InstallDir $name
        if (Test-Path $dst -PathType Container) {
            if (-not (Get-ChildItem $dst -Force | Select-Object -First 1)) { Remove-Item $dst -Force }  # empty dir left by Docker
        }
        if (-not (Test-Path $dst)) {
            $src = Join-Path $script:InstallDir $ProviderMounts[$name]
            if (Test-Path $src) { Copy-Item $src $dst } else { Write-Utf8NoBom $dst "# placeholder`n" }
            Write-Ok "Created $name"
        }
    }
    # In a repository checkout the Graphiti presets live in examples/graphiti, not ./graphiti.
    if ((Get-EnvValue 'GRAPHITI_CONFIG_PATH') -eq './graphiti' -and -not (Test-Path (Join-Path $script:InstallDir 'graphiti')) -and
        (Test-Path (Join-Path $script:InstallDir 'examples/graphiti'))) {
        Set-EnvValue 'GRAPHITI_CONFIG_PATH' './examples/graphiti'
    }
    $sslDir = Join-Path $script:InstallDir 'docker-ssl'
    if (-not (Test-Path $sslDir)) { New-Item -ItemType Directory -Path $sslDir | Out-Null }

    Import-Keys
    Request-ProviderKey

    # Optional stacks: remember selections so later actions use the same compose files.
    $state = Get-State
    if ($WithGraphiti)      { $state.graphiti = $true }
    if ($WithLangfuse)      { $state.langfuse = $true }
    if ($WithObservability) { $state.observability = $true }
    if ($Lan)               { $state.lan = $true }
    Save-State $state

    if ($state.graphiti) {
        Set-EnvValue 'GRAPHITI_ENABLED' 'true'
        Set-EnvValue 'GRAPHITI_URL' 'http://graphiti:8000'
        Write-Ok 'Graphiti enabled'
    }
    if ($state.langfuse) {
        Set-EnvValue 'LANGFUSE_BASE_URL' 'http://langfuse-web:3000'
        Set-EnvValue 'LANGFUSE_PROJECT_ID' (Get-EnvValue 'LANGFUSE_INIT_PROJECT_ID')
        Set-EnvValue 'LANGFUSE_PUBLIC_KEY' (Get-EnvValue 'LANGFUSE_INIT_PROJECT_PUBLIC_KEY')
        Set-EnvValue 'LANGFUSE_SECRET_KEY' (Get-EnvValue 'LANGFUSE_INIT_PROJECT_SECRET_KEY')
        Write-Ok 'Langfuse enabled (UI at http://localhost:4000)'
    }
    if ($state.observability) {
        Set-EnvValue 'OTEL_HOST' 'otelcol:8148'
        Write-Ok 'Observability enabled'
    }

    Resolve-PortConflicts

    if ($state.lan) {
        $ip = Get-LanIPv4
        if (-not $ip) { Write-Warn2 'Could not detect a LAN IPv4 address; LAN exposure skipped' }
        else {
            $port = Get-EnvValue 'PENTAGI_LISTEN_PORT'; if (-not $port) { $port = '8443' }
            Set-EnvValue 'PENTAGI_LISTEN_IP' '0.0.0.0'
            Set-EnvValue 'PENTAGI_LISTEN_PORT' $port
            Set-EnvValue 'PUBLIC_URL' "https://${ip}:$port"
            Set-EnvValue 'CORS_ORIGINS' "https://localhost:$port,https://${ip}:$port"
            Add-FirewallRule $port
            Write-Ok "LAN access configured at https://${ip}:$port"
        }
    }
    Write-Ok "Configuration written to $script:EnvPath"
}

function Add-FirewallRule([string]$port) {
    if (-not (Test-IsWindows)) { return }
    $name = "PentAGI $port"
    if (Get-NetFirewallRule -DisplayName $name -ErrorAction SilentlyContinue) { Write-Ok "Firewall rule '$name' exists"; return }
    $cmd = "New-NetFirewallRule -DisplayName '$name' -Direction Inbound -Protocol TCP -LocalPort $port -Action Allow -Profile Private,Domain | Out-Null"
    if (Test-IsAdmin) {
        New-NetFirewallRule -DisplayName $name -Direction Inbound -Protocol TCP -LocalPort $port -Action Allow -Profile Private,Domain | Out-Null
    }
    else {
        Write-Info 'Adding a firewall rule needs administrator rights (approve the UAC prompt)...'
        $exe = (Get-Process -Id $PID).Path
        Start-Process -FilePath $exe -Verb RunAs -Wait -ArgumentList @('-NoProfile', '-Command', $cmd) | Out-Null
    }
    Write-Ok "Firewall rule '$name' added (Private and Domain networks only)"
}

function Wait-PentagiReady([int]$minutes = 10) {
    Write-Step 'Waiting for the web UI'
    $url = Get-LocalUrl
    $deadline = (Get-Date).AddMinutes($minutes)
    while ((Get-Date) -lt $deadline) {
        $code = Get-HttpCode "$url/api/v1/info"
        if ($code -match '^[234]\d\d$') { Write-Ok "PentAGI is answering at $url"; return $true }
        Start-Sleep -Seconds 5
    }
    Write-Warn2 "PentAGI did not answer within $minutes minutes. Check: -Action logs -Service pentagi"
    return $false
}

function Invoke-Up {
    Start-DockerDesktop
    if (-not (Test-Path $script:EnvPath)) { Invoke-Configure }
    Write-Step 'Pulling images (first run downloads several GB)'
    Invoke-Compose @('pull') | Out-Null
    Write-Step 'Starting the core stack'
    Invoke-Compose @('up', '-d') -CoreOnly | Out-Null   # creates the shared networks first
    $files = Get-ComposeFiles
    if ($files.Count -gt 2) {
        Write-Step 'Starting optional stacks'
        Invoke-Compose @('up', '-d') | Out-Null
    }
    [void](Wait-PentagiReady)
}

function Invoke-Verify {
    Write-Step 'Testing providers inside the pentagi container'
    if (-not (Test-ContainerRunning 'pentagi')) { Stop-WithCode 1 'The pentagi container is not running. Run -Action up first.' }
    $failed = 0
    Write-Info 'ctester: LLM provider and agent capabilities (makes real API calls)'
    if ((Invoke-Native -File 'docker' -Arguments @('exec', 'pentagi', '/opt/pentagi/bin/ctester') -AllowFail) -ne 0) { $failed++; Write-Warn2 'ctester reported failures' } else { Write-Ok 'ctester passed' }
    Write-Info 'etester: embedding provider'
    if ((Invoke-Native -File 'docker' -Arguments @('exec', 'pentagi', '/opt/pentagi/bin/etester', 'test') -AllowFail) -ne 0) { $failed++; Write-Warn2 'etester reported failures' } else { Write-Ok 'etester passed' }
    if ($failed -gt 0) { Write-Warn2 'Some provider tests failed. Fix the keys in .env (or the keys file), then run -Action configure and -Action up.' }
    return $failed
}

function Invoke-SecureAdmin {
    Write-Step 'Replacing the default admin password'
    if (Test-Path $AdminSecretFile) { Write-Ok "Admin password already rotated (stored in $AdminSecretFile)"; return }
    $url = Get-LocalUrl
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('pentagi-' + [guid]::NewGuid().ToString())
    New-Item -ItemType Directory -Path $tmp | Out-Null
    try {
        $jar = Join-Path $tmp 'cookies.txt'
        $loginBody = Join-Path $tmp 'login.json'
        $pwBody = Join-Path $tmp 'password.json'
        Write-Utf8NoBom $loginBody (@{ mail = $DefaultAdmin; password = 'admin' } | ConvertTo-Json -Compress)
        $code = Invoke-Curl @('-k', '-s', '-o', (Join-Path $tmp 'out1'), '-w', '%{http_code}', '-c', $jar,
            '-H', 'Content-Type: application/json', '--data-binary', "@$loginBody", "$url/api/v1/auth/login")
        if ($code -ne '200') {
            Write-Warn2 "Login with the default password failed (HTTP $code). It was probably changed already; nothing to do."
            return
        }
        $new = New-AdminPassword
        # Save first, so the new password can never be lost between the API call and the write.
        New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
        Write-Utf8NoBom $AdminSecretFile ("PentAGI web UI: $(Get-PublicUrl)`nEmail: $DefaultAdmin`nPassword: $new`n")
        Protect-UserFile $AdminSecretFile
        Write-Utf8NoBom $pwBody (@{ current_password = 'admin'; password = $new; confirm_password = $new } | ConvertTo-Json -Compress)
        $code = Invoke-Curl @('-k', '-s', '-o', (Join-Path $tmp 'out2'), '-w', '%{http_code}', '-b', $jar, '-X', 'PUT',
            '-H', 'Content-Type: application/json', '--data-binary', "@$pwBody", "$url/api/v1/user/password")
        if ($code -ne '200') {
            Remove-Item $AdminSecretFile -Force -ErrorAction SilentlyContinue
            Write-Warn2 "Password change failed (HTTP $code). The default password is unchanged; change it after logging in."
            return
        }
        Write-Ok "Admin password replaced. Credentials saved (readable only by you) to $AdminSecretFile"
    } finally {
        Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    }
}

function Invoke-Status {
    Write-Step "PentAGI status ($script:InstallDir)"
    if (-not (Test-DockerReady)) { Write-Warn2 'Docker engine is not running'; return }
    Invoke-Compose @('ps') -AllowFail | Out-Null
    $url = Get-LocalUrl
    $code = Get-HttpCode "$url/api/v1/info"
    if ($code -match '^[234]\d\d$') { Write-Ok "Web UI answering at $url (public URL: $(Get-PublicUrl))" } else { Write-Warn2 "Web UI not answering at $url" }
    if (Test-Path $AdminSecretFile) { Write-Info "Admin credentials: $AdminSecretFile" } else { Write-Info "Admin login: $DefaultAdmin / admin (change it)" }
}

function Invoke-Backup {
    Write-Step 'Backing up the PentAGI database'
    if (-not (Test-ContainerRunning 'pgvector')) { Stop-WithCode 1 'The pgvector container is not running.' }
    $dir = Join-Path $script:InstallDir 'backups'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $user = Get-EnvValue 'PENTAGI_POSTGRES_USER'; if (-not $user) { $user = 'postgres' }
    $db = Get-EnvValue 'PENTAGI_POSTGRES_DB'; if (-not $db) { $db = 'pentagidb' }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $inContainer = "/tmp/pentagi-$stamp.dump"
    $file = Join-Path $dir "pentagi-$stamp.dump"
    Invoke-Native -File 'docker' -Arguments @('exec', 'pgvector', 'pg_dump', '-U', $user, '-d', $db, '-Fc', '-f', $inContainer) | Out-Null
    Invoke-Native -File 'docker' -Arguments @('cp', "pgvector:$inContainer", $file) | Out-Null
    Invoke-Native -File 'docker' -Arguments @('exec', 'pgvector', 'rm', '-f', $inContainer) -AllowFail | Out-Null
    Write-Ok "Database dump written to $file (it can contain credentials and findings; store it securely)"
    Write-Info "Restore: docker cp `"$file`" pgvector:/tmp/r.dump; docker exec pgvector pg_restore -U $user -d $db --clean /tmp/r.dump"
}

function Invoke-Uninstall {
    Write-Step 'Removing PentAGI containers'
    if ($RemoveData -and -not $NonInteractive) {
        $answer = Read-Host 'This deletes ALL PentAGI data volumes (flows, database, knowledge graph). Type DELETE to confirm'
        if ($answer -ne 'DELETE') { Stop-WithCode 2 'Cancelled.' }
    }
    $downArgs = @('down')
    if ($RemoveData) { $downArgs += '-v' }
    Invoke-Compose $downArgs -AllowFail | Out-Null
    if ($RemoveData) { Write-Ok 'Containers and volumes removed' } else { Write-Ok 'Containers removed; data volumes kept (use -RemoveData to delete them)' }
    Write-Info "Files in $script:InstallDir and $StateDir were left in place."
}

function Open-Ui {
    if ($NoBrowser) { return }
    $u = Get-PublicUrl
    if (Test-IsWindows) { Start-Process $u | Out-Null; Write-Ok "Opened $u (accept the self-signed certificate warning)" }
}

function Invoke-Install {
    $problems = Invoke-Doctor
    if ($problems -gt 0 -and $NonInteractive) { Stop-WithCode 2 'Resolve the blocking issues above, then re-run.' }
    Invoke-Prereqs
    Invoke-Configure
    Invoke-Up
    if (-not $SkipTests) { [void](Invoke-Verify) } else { Write-Info 'Provider tests skipped (-SkipTests)' }
    if (-not $SkipAdminRotate) { Invoke-SecureAdmin } else { Write-Warn2 'Default admin password kept (-SkipAdminRotate). Change it after logging in.' }
    Invoke-Status
    Open-Ui
    Write-Host ''
    Write-Ok 'PentAGI is installed. Only test systems you own or are authorized to test.'
}

# ---------------------------------------------------------------------------------------------
# Dispatch
# ---------------------------------------------------------------------------------------------
try {
    if (Test-IsWindows) { Update-SessionPath }
    switch ($Action) {
        'install'      { Invoke-Install }
        'doctor'       { $p = Invoke-Doctor; if ($p -gt 0) { exit 2 } }
        'prereqs'      { Invoke-Prereqs }
        'configure'    { Invoke-Configure }
        'up'           { Invoke-Up }
        'verify'       { $f = Invoke-Verify; if ($f -gt 0) { exit 1 } }
        'secure-admin' { Invoke-SecureAdmin }
        'status'       { Invoke-Status }
        'logs'         { $a = @('logs', '--tail', "$Tail"); if ($Service) { $a += $Service }; Invoke-Compose $a -AllowFail | Out-Null }
        'start'        { Start-DockerDesktop; Invoke-Compose @('up', '-d') -CoreOnly | Out-Null; Invoke-Compose @('up', '-d') | Out-Null; [void](Wait-PentagiReady) }
        'stop'         { Invoke-Compose @('stop') | Out-Null; Write-Ok 'Stopped (data kept)' }
        'update'       {
            Start-DockerDesktop
            if (Test-Path (Join-Path $script:InstallDir '.git')) {
                Push-Location $script:InstallDir
                try { Invoke-Native -File 'git' -Arguments @('pull', '--ff-only') -AllowFail | Out-Null } finally { Pop-Location }
            }
            if (Test-ContainerRunning 'pgvector') { Invoke-Backup } else { Write-Info 'Database not running; backup skipped' }
            Invoke-Configure
            Invoke-Up
        }
        'backup'       { Invoke-Backup }
        'uninstall'    { Invoke-Uninstall }
        'open'         { Open-Ui }
    }
    exit 0
} catch {
    Write-Host "  [error] $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
