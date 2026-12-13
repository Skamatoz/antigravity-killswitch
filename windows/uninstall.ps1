#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
  AGSwitch uninstaller for Windows. Full teardown:
  firewall rules, scheduled tasks, profile functions, install dir.
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\uninstall.ps1
#>

$ErrorActionPreference = 'Continue'
$InstallDir = Join-Path $env:ProgramData 'AGSwitch'

Write-Host "== AGSwitch uninstaller (Windows) =="

# 1. firewall rules
Get-NetFirewallRule -Group 'AGSwitch' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
Write-Host "[ok] firewall rules removed"

# 2. scheduled tasks
Unregister-ScheduledTask -TaskName 'AGSwitch-Update'  -Confirm:$false -ErrorAction SilentlyContinue
Unregister-ScheduledTask -TaskName 'AGSwitch-Refresh' -Confirm:$false -ErrorAction SilentlyContinue
Write-Host "[ok] scheduled tasks removed"

# 3. profile functions
$markerStart = '# >>> agswitch >>>'
$markerEnd   = '# <<< agswitch <<<'
$profilePath = $PROFILE.CurrentUserAllHosts
if ([string]::IsNullOrEmpty($profilePath)) { $profilePath = $PROFILE }
if (Test-Path $profilePath) {
    $text = Get-Content -Raw -Path $profilePath
    if ($text.Contains($markerStart)) {
        $pattern = [regex]::Escape($markerStart) + '[\s\S]*?' + [regex]::Escape($markerEnd)
        $text = [regex]::Replace($text, $pattern, '') -replace '\r?\n{3,}', "`r`n`r`n"
        Set-Content -Path $profilePath -Value $text.TrimEnd() -Encoding UTF8
        Write-Host "[ok] profile functions removed"
    }
}

# 4. install dir (scripts + table + logs)
if (Test-Path $InstallDir) {
    Remove-Item -Path $InstallDir -Recurse -Force
    Write-Host "[ok] removed $InstallDir"
}

Write-Host ""
Write-Host "== done: kill switch fully removed =="
