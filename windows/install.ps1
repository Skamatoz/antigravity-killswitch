#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
  AGSwitch installer for Windows.
.DESCRIPTION
  Copies scripts to %ProgramData%\AGSwitch, creates 2 scheduled tasks
  (daily table update 07:05 + rules refresh every 15 min), adds agson/agsoff/
  ags/aglog functions to the PowerShell profile, refreshes the IP table and
  enables the kill switch with self-test. Idempotent: safe to re-run.
.PARAMETER NoStart
  Install everything but do not enable the kill switch now.
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\install.ps1 -NoStart
#>
param(
    [switch]$NoStart
)

$RepoDir    = Split-Path -Parent $MyInvocation.MyCommand.Path   # ...\windows
$DataFile   = Join-Path (Split-Path -Parent $RepoDir) 'data\google_table.txt'
$InstallDir = Join-Path $env:ProgramData 'AGSwitch'

Write-Host "== AGSwitch installer (Windows) =="
Write-Host "install dir : $InstallDir"

# --- copy scripts ---
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
Copy-Item -Path (Join-Path $RepoDir 'agswitch.ps1'), (Join-Path $RepoDir 'agupdate.ps1'), (Join-Path $RepoDir 'aglog.ps1') -Destination $InstallDir -Force
if (Test-Path $DataFile) { Copy-Item -Path $DataFile -Destination $InstallDir -Force }

# --- config template (kept on re-install so user overrides survive) ---
$cfgPath = Join-Path $InstallDir 'agswitch.config.json'
if (-not (Test-Path $cfgPath)) {
    Set-Content -Path $cfgPath -Encoding ASCII -Value @'
{
  "vpnInterfaceNames": [],
  "googleCheckUrl": "https://www.google.com/generate_204",
  "fallbackCheckUrl": "https://example.com"
}
'@
    Write-Host "[ok] config template created (put your VPN adapter name into vpnInterfaceNames if autodetect fails)"
}

# --- scheduled tasks ---
$psArgs = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$InstallDir\agswitch.ps1`""

$actUpdate = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "$psArgs update"
$trgUpdate = New-ScheduledTaskTrigger -Daily -At 07:05
Register-ScheduledTask -TaskName 'AGSwitch-Update' -Action $actUpdate -Trigger $trgUpdate `
    -User 'SYSTEM' -RunLevel Highest -Force | Out-Null

$actRefresh = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "$psArgs refresh"
$trgBoot    = New-ScheduledTaskTrigger -AtStartup
$trgEvery15 = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) `
                  -RepetitionInterval (New-TimeSpan -Minutes 15) `
                  -RepetitionDuration (New-TimeSpan -Days 3650)
Register-ScheduledTask -TaskName 'AGSwitch-Refresh' -Action $actRefresh -Trigger @($trgBoot, $trgEvery15) `
    -User 'SYSTEM' -RunLevel Highest -Force | Out-Null

Write-Host "[ok] scheduled tasks: AGSwitch-Update (daily 07:05), AGSwitch-Refresh (boot + every 15 min)"

# --- PowerShell profile helpers (agson/agsoff/ags/aglog) ---
$markerStart = '# >>> agswitch >>>'
$markerEnd   = '# <<< agswitch <<<'
$profilePath = $PROFILE.CurrentUserAllHosts
if ([string]::IsNullOrEmpty($profilePath)) { $profilePath = $PROFILE }
if (-not (Test-Path $profilePath)) { New-Item -ItemType File -Force -Path $profilePath | Out-Null }
$profileText = Get-Content -Raw -Path $profilePath -ErrorAction SilentlyContinue
if ($profileText -and $profileText.Contains($markerStart)) {
    # strip previous block (idempotent)
    $pattern = [regex]::Escape($markerStart) + '[\s\S]*?' + [regex]::Escape($markerEnd)
    $profileText = [regex]::Replace($profileText, $pattern, '') -replace '\r?\n{3,}', "`r`n`r`n"
    Set-Content -Path $profilePath -Value $profileText.TrimEnd() -Encoding UTF8
}
@"

$markerStart (added by antigravity-killswitch install.ps1)
`$agDir = '$InstallDir'
function agson  { Start-Process powershell -Verb RunAs -Wait -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',"`$agDir\agswitch.ps1",'on' }
function agsoff { Start-Process powershell -Verb RunAs -Wait -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',"`$agDir\agswitch.ps1",'off' }
function ags    { Start-Process powershell -Verb RunAs -Wait -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',"`$agDir\agswitch.ps1",'status' }
function aglog  { Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',"`$agDir\aglog.ps1" }
$markerEnd
"@ | Add-Content -Path $profilePath -Encoding UTF8
Write-Host "[ok] PowerShell functions added: agson / agsoff / ags / aglog (UAC prompt on use)"

# --- refresh the IP table (bundled snapshot as fallback) ---
Write-Host "== refreshing Google IP table =="
try {
    & (Join-Path $InstallDir 'agupdate.ps1')
} catch {
    Write-Host "[warn] table refresh failed - using bundled snapshot from data/"
}

# --- enable ---
if (-not $NoStart) {
    Write-Host "== enabling kill switch =="
    & (Join-Path $InstallDir 'agswitch.ps1') on
} else {
    Write-Host "[skip] -NoStart: not enabling. Enable later with: agson"
}

Write-Host ""
Write-Host "== done =="
Write-Host "commands: agson / agsoff / ags / aglog  (in a NEW PowerShell window)"
