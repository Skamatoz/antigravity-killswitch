#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
  AGSwitch live log of dropped packets (direct-to-Google blocks).
.DESCRIPTION
  Enables dropped-packet logging for all firewall profiles and tails
  pfirewall.log in real time. Every "DROP" line here is a packet the kill
  switch swallowed instead of letting it reach Google directly.
  VPN up   -> mostly quiet (Google goes through the tunnel).
  VPN down -> a stream of drops: that is the kill switch working.
.PARAMETER Seconds
  Auto-stop after N seconds (0 = until Ctrl+C).
.EXAMPLE
  powershell -File aglog.ps1 60
#>
param(
    [int]$Seconds = 0
)

$log = Join-Path $env:SystemRoot 'System32\LogFiles\Firewall\pfirewall.log'
Set-NetFirewallProfile -All -LogDroppedBlocks True -LogMaxSizeKilobytes 4096 | Out-Null

if (-not (Test-Path $log)) {
    Write-Host "log file will appear after the first dropped packet:"
    Write-Host "  $log"
}

Write-Host "watching: $log  (Ctrl+C to stop)"
if ($Seconds -gt 0) { Write-Host "auto-stop after ${Seconds}s" }

if ($Seconds -gt 0) {
    $job = Start-Job -ScriptBlock {
        param($p)
        Get-Content -Path $p -Tail 20 -Wait | Where-Object { $_ -match 'DROP' }
    } -ArgumentList $log
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $deadline) {
        Receive-Job -Job $job
        Start-Sleep -Milliseconds 500
    }
    Stop-Job -Job $job
    Receive-Job -Job $job
    Remove-Job -Job $job
} else {
    Get-Content -Path $log -Tail 20 -Wait | Where-Object { $_ -match 'DROP' }
}
