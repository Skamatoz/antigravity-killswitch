#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
  AGSwitch - google-only kill switch for Windows (Windows Firewall / WFP).
.DESCRIPTION
  Blocks DIRECT outbound access to Google-owned IP ranges on every network
  adapter EXCEPT the VPN tunnel adapter. When the tunnel is up, Google traffic
  flows through it; when it is down, packets to Google are dropped by the
  firewall. Everything non-Google is untouched.
  Includes self-test with automatic rollback: if BOTH google and a neutral
  site fail right after enabling, rules are removed (internet restored).
.PARAMETER Command
  on | off | status | update | refresh
.EXAMPLE
  powershell -File agswitch.ps1 on
#>
param(
    [Parameter(Position = 0)][string]$Command = 'status'
)

$ErrorActionPreference = 'Stop'
$Dir       = Split-Path -Parent $MyInvocation.MyCommand.Path
$Table     = Join-Path $Dir 'google_table.txt'
$Config    = Join-Path $Dir 'agswitch.config.json'
$Group     = 'AGSwitch'
$BatchSize = 150

$GoogleCheck   = 'https://www.google.com/generate_204'
$FallbackCheck = 'https://example.com'
if (Test-Path $Config) {
    try {
        $cfg = Get-Content -Raw -Path $Config | ConvertFrom-Json
        if ($cfg.googleCheckUrl)   { $GoogleCheck   = [string]$cfg.googleCheckUrl }
        if ($cfg.fallbackCheckUrl) { $FallbackCheck = [string]$cfg.fallbackCheckUrl }
    } catch { Write-Host "[warn] config unreadable, using defaults" }
}

function Get-VpnAdapterNames {
    # explicit config entries first, then heuristic detection of tunnel adapters
    $explicit = @()
    if (Test-Path $Config) {
        try {
            $c = Get-Content -Raw -Path $Config | ConvertFrom-Json
            if ($c.vpnInterfaceNames) { $explicit = @($c.vpnInterfaceNames) }
        } catch {}
    }
    $auto = @(Get-NetAdapter | Where-Object {
        $_.InterfaceDescription -match '(?i)wintun|tap|tun|wireguard|openvpn|packettunnel|xray|sing-box|v2ray' -or
        $_.Name -match '(?i)tun|vpn'
    } | ForEach-Object { $_.Name })
    (@($explicit) + $auto) | Select-Object -Unique
}

function Remove-AGRules {
    Get-NetFirewallRule -Group $Group -ErrorAction SilentlyContinue | Remove-NetFirewallRule
}

function New-AGRules {
    $subnets = @(Get-Content -Path $Table | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($subnets.Count -eq 0) { throw "google_table.txt is empty - run first: ags update" }

    $vpnNames = Get-VpnAdapterNames
    $adapters = @(Get-NetAdapter | Where-Object { $vpnNames -notcontains $_.Name } | ForEach-Object { $_.Name })
    if ($adapters.Count -eq 0) { throw "no non-VPN network adapters found" }

    Remove-AGRules

    $batches = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt $subnets.Count; $i += $BatchSize) {
        $end = [Math]::Min($i + $BatchSize, $subnets.Count) - 1
        $batches.Add([string[]]$subnets[$i..$end])
    }

    foreach ($if in $adapters) {
        $safe = $if -replace '[^\w-]', '_'
        for ($n = 0; $n -lt $batches.Count; $n++) {
            New-NetFirewallRule -DisplayName "AGSwitch block $safe #$n" `
                -Group $Group -Direction Outbound -Action Block `
                -RemoteAddress $batches[$n] -InterfaceAlias $if `
                -Profile Any -Enabled True | Out-Null
        }
    }

    # make dropped packets visible in pfirewall.log (for aglog)
    Set-NetFirewallProfile -All -LogDroppedBlocks True -LogMaxSizeKilobytes 4096 | Out-Null
    return $adapters
}

function Invoke-SelfTest {
    Start-Sleep -Seconds 1
    $gOk = $false; $fOk = $false
    try { $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 8 -Uri $GoogleCheck;   $gOk = ($r.StatusCode -lt 400) } catch {}
    try { $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 6 -Uri $FallbackCheck; $fOk = ($r.StatusCode -lt 400) } catch {}
    Write-Host ("selftest: google {0}, non-google {1}" -f $(if ($gOk) {'OK'} else {'FAIL'}), $(if ($fOk) {'OK'} else {'FAIL'}))
    if (-not $gOk -and -not $fOk) {
        Write-Host "!!! BOTH FAIL - rolling back kill switch (internet restored)" -ForegroundColor Yellow
        Remove-AGRules
        exit 1
    }
}

switch ($Command) {
    'on' {
        $ifs = New-AGRules
        Write-Host ("KILL SWITCH ON: direct-to-Google blocked on: {0}" -f ($ifs -join ', '))
        Write-Host ("VPN tunnel adapters (not blocked): {0}" -f ((Get-VpnAdapterNames) -join ', '))
        Invoke-SelfTest
    }
    'off' {
        Remove-AGRules
        Write-Host "KILL SWITCH OFF"
    }
    'status' {
        $rules = @(Get-NetFirewallRule -Group $Group -ErrorAction SilentlyContinue)
        if ($rules.Count -gt 0) { Write-Host ("ON ({0} firewall rules active)" -f $rules.Count) -ForegroundColor Green }
        else { Write-Host "OFF" -ForegroundColor Yellow }
        Write-Host ("VPN tunnel adapters detected: {0}" -f ((Get-VpnAdapterNames) -join ', '))
        if (Test-Path $Table) {
            $cnt = @(Get-Content -Path $Table | Where-Object { $_.Trim() }).Count
            $age = ((Get-Date) - (Get-Item $Table).LastWriteTime).TotalHours
            Write-Host ("google_table.txt: {0} prefixes, updated {1:N1}h ago" -f $cnt, $age)
        } else {
            Write-Host "google_table.txt: MISSING - run: ags update"
        }
    }
    'update' {
        & (Join-Path $Dir 'agupdate.ps1')
        $rules = @(Get-NetFirewallRule -Group $Group -ErrorAction SilentlyContinue)
        if ($rules.Count -gt 0) {
            New-AGRules | Out-Null
            Write-Host "firewall rules rebuilt with fresh table"
        } else {
            Write-Host "kill switch is OFF - table updated, rules will pick it up on next 'agson'"
        }
    }
    'refresh' {
        # scheduled-task helper: rebuild rules only when enabled (keeps adapter list in sync)
        $rules = @(Get-NetFirewallRule -Group $Group -ErrorAction SilentlyContinue)
        if ($rules.Count -gt 0) { New-AGRules | Out-Null }
    }
    default {
        Write-Host "usage: agswitch.ps1 on|off|status|update|refresh"
        exit 1
    }
}
