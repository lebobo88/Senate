#requires -Version 7
<#
.SYNOPSIS
  Reverse install-user-scope.ps1 for Senate. Reads the manifest and removes everything.
#>
[CmdletBinding()]
param(
  [string]$UserClaude = (Join-Path $env:USERPROFILE ".claude"),
  [switch]$KeepSettings
)

$ErrorActionPreference = "Stop"
$ManifestPath = Join-Path $UserClaude ".senate-installed.json"
$SettingsPath = Join-Path $UserClaude "settings.json"
$Sentinel = "senate"

function Write-Senate($msg, $level = "info") {
  $prefix = "[senate.uninstall]"
  switch ($level) {
    "warn"  { Write-Host "$prefix $msg" -ForegroundColor Yellow }
    "error" { Write-Host "$prefix $msg" -ForegroundColor Red }
    "ok"    { Write-Host "$prefix $msg" -ForegroundColor Green }
    default { Write-Host "$prefix $msg" }
  }
}

if (-not (Test-Path $ManifestPath)) {
  Write-Senate "no manifest at $ManifestPath — nothing to uninstall" "warn"
  exit 0
}

$manifest = Get-Content $ManifestPath -Raw | ConvertFrom-Json
Write-Senate "removing $($manifest.items.Count) installed items…"

foreach ($item in $manifest.items) {
  $target = $item.target
  if (-not (Test-Path $target)) { Write-Senate "already gone: $target" "warn"; continue }
  try {
    Remove-Item $target -Recurse -Force
    Write-Senate "removed $($item.kind): $($item.name)"
  } catch {
    Write-Senate "failed to remove $target : $_" "error"
  }
}

if (-not $KeepSettings -and (Test-Path $SettingsPath)) {
  $stamp = (Get-Date -Format "yyyyMMdd-HHmmss")
  Copy-Item $SettingsPath "$SettingsPath.senate.bak.$stamp" -Force
  $settings = Get-Content $SettingsPath -Raw | ConvertFrom-Json -AsHashtable
  $removed = 0
  if ($settings.ContainsKey("hooks")) {
    foreach ($eventName in @($settings["hooks"].Keys)) {
      $kept = @()
      foreach ($entry in $settings["hooks"][$eventName]) {
        if ($entry -is [hashtable] -and $entry['$installed_by'] -eq $Sentinel) {
          $removed += 1
        } else {
          $kept += $entry
        }
      }
      $settings["hooks"][$eventName] = $kept
    }
  }
  ($settings | ConvertTo-Json -Depth 12) | Set-Content $SettingsPath -Encoding utf8
  Write-Senate "stripped $removed Senate hook entries" "ok"
}

Remove-Item $ManifestPath -Force
Write-Senate "uninstalled Senate user-scope components." "ok"
