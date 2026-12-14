#Requires -Version 5.1
<#
.SYNOPSIS
  AGSwitch table updater: refresh Google IP table from multiple open sources.
.DESCRIPTION
  1) gstatic goog.json   - Google's official full range list
  2) gstatic cloud.json  - Google Cloud service ranges
  3) SPF netblocks       - _netblocks{,2,3}.google.com TXT records
  4) RADB whois          - every prefix announced by Google ASNs
  Merge + dedupe -> google_table.txt (v4 + v6).
  Runs fine without admin (the daily scheduled task runs it as SYSTEM anyway).
#>

$ErrorActionPreference = 'Stop'
$Dir = Split-Path -Parent $MyInvocation.MyCommand.Path
$Tmp = Join-Path $Dir '.update_tmp'
$Out = Join-Path $Dir 'google_table.txt'
New-Item -ItemType Directory -Force -Path $Tmp | Out-Null
$all = New-Object System.Collections.Generic.List[string]

function Add-JsonPrefixes([string]$file) {
    $j = Get-Content -Raw -Path $file | ConvertFrom-Json
    foreach ($p in $j.prefixes) {
        if ($p.ipv4Prefix) { $all.Add([string]$p.ipv4Prefix) }
        if ($p.ipv6Prefix) { $all.Add([string]$p.ipv6Prefix) }
    }
}

Invoke-WebRequest -UseBasicParsing -TimeoutSec 30 'https://www.gstatic.com/ipranges/goog.json'  -OutFile (Join-Path $Tmp 'goog.json')
Add-JsonPrefixes (Join-Path $Tmp 'goog.json')

Invoke-WebRequest -UseBasicParsing -TimeoutSec 30 'https://www.gstatic.com/ipranges/cloud.json' -OutFile (Join-Path $Tmp 'cloud.json')
Add-JsonPrefixes (Join-Path $Tmp 'cloud.json')

# SPF netblocks
foreach ($nb in '_netblocks.google.com', '_netblocks2.google.com', '_netblocks3.google.com') {
    try {
        $answers = @(Resolve-DnsName -Type TXT -Name $nb -ErrorAction Stop)
        foreach ($rr in $answers) {
            $txt = [string]($rr.Strings -join '')
            foreach ($tok in ($txt -split ' ')) {
                if ($tok -match '^ip[46]:(.+)$') { $all.Add($Matches[1]) }
            }
        }
    } catch { Write-Host "[warn] SPF $nb unavailable" }
}

# RADB whois: every prefix announced by Google ASNs
foreach ($asn in 'AS15169', 'AS36003', 'AS36384', 'AS36385', 'AS36492', 'AS396982', 'AS19527', 'AS43515', 'AS41264', 'AS41295') {
    try {
        $client = New-Object System.Net.Sockets.TcpClient('whois.radb.net', 43)
        $stream = $client.GetStream()
        $writer = New-Object System.IO.StreamWriter($stream)
        $writer.WriteLine("-i origin $asn")
        $writer.Flush()
        $reader = New-Object System.IO.StreamReader($stream)
        $resp = $reader.ReadToEnd()
        $client.Close()
        foreach ($line in ($resp -split "`n")) {
            if ($line -match '^route6?:\s*(\S+)') { $all.Add($Matches[1]) }
        }
    } catch { Write-Host "[warn] RADB $asn unavailable" }
}

$uniq = @($all | Sort-Object -Unique)
# Fail-closed guard: a healthy table is ~1300 prefixes. Far fewer means the
# sources failed — keep the previous table instead of writing a crippled one.
if ($uniq.Count -lt 500) {
    Write-Host ("!!! collected only {0} prefixes (< 500) — sources broken, KEEPING the existing google_table.txt" -f $uniq.Count)
    Remove-Item -Path $Tmp -Recurse -Force -ErrorAction SilentlyContinue
    exit 1
}
Set-Content -Path $Out -Value $uniq -Encoding ASCII
Write-Host ("google_table.txt: {0} prefixes" -f $uniq.Count)

Remove-Item -Path $Tmp -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "Note: rebuild firewall rules to apply: agson (the daily task rebuilds automatically)"
