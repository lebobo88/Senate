#requires -Version 7
<#
.SYNOPSIS
  Install Senate Legal Wing at user scope (~/.claude/ and ~/.agents/).

.DESCRIPTION
  Idempotent. Symlinks .claude/{agents,skills,commands,rubrics} from Senate
  into ~/.claude/ and skills into ~/.agents/skills/, falling back to copy if
  symlinks are not permitted.
  Merges hooks into ~/.claude/settings.json with an `$installed_by`
  sentinel so uninstall can revert cleanly. Writes a manifest at
  ~/.claude/.senate-installed.json.
#>
[CmdletBinding()]
param(
  [string]$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path,
  [string]$UserClaude = (Join-Path $env:USERPROFILE ".claude"),
  [string]$UserAgents = (Join-Path $env:USERPROFILE ".agents"),
  [switch]$Force
)

$ErrorActionPreference = "Stop"
$RepoRoot = ($RepoRoot -replace '\\','/').TrimEnd('/')
$ManifestPath = Join-Path $UserClaude ".senate-installed.json"
$SettingsPath = Join-Path $UserClaude "settings.json"
$HooksJsonPath = Join-Path $RepoRoot "hooks.json"
$Sentinel = "senate"

function Write-Senate($msg, $level = "info") {
  $prefix = "[senate.install]"
  switch ($level) {
    "warn"  { Write-Host "$prefix $msg" -ForegroundColor Yellow }
    "error" { Write-Host "$prefix $msg" -ForegroundColor Red }
    "ok"    { Write-Host "$prefix $msg" -ForegroundColor Green }
    default { Write-Host "$prefix $msg" }
  }
}

function Test-SymlinkCapability {
  $probeDir = Join-Path $env:TEMP "senate-symlink-probe"
  $probeTarget = Join-Path $probeDir "target.txt"
  $probeLink = Join-Path $probeDir "link.txt"
  try {
    New-Item -ItemType Directory -Path $probeDir -Force | Out-Null
    "ok" | Out-File -FilePath $probeTarget -Encoding utf8
    if (Test-Path $probeLink) { Remove-Item $probeLink -Force }
    New-Item -ItemType SymbolicLink -Path $probeLink -Target $probeTarget -ErrorAction Stop | Out-Null
    return $true
  } catch {
    return $false
  } finally {
    if (Test-Path $probeDir) { Remove-Item $probeDir -Recurse -Force -ErrorAction SilentlyContinue }
  }
}

function Install-Item([string]$Source, [string]$Target, [bool]$PreferSymlink) {
  if (Test-Path $Target) {
    if (-not $Force) {
      $existing = Get-Item $Target -Force
      if ($existing.Target -and ($existing.Target -replace '\\','/') -eq ($Source -replace '\\','/')) {
        return "already-linked"
      }
      throw "refusing to overwrite existing path: $Target (re-run with -Force to clobber)"
    }
    Remove-Item $Target -Recurse -Force
  }
  $parent = Split-Path -Parent $Target
  if (-not (Test-Path $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
  if ($PreferSymlink) {
    try {
      New-Item -ItemType SymbolicLink -Path $Target -Target $Source -ErrorAction Stop | Out-Null
      return "symlink"
    } catch {
      Write-Senate "symlink failed for $Target — falling back to copy: $_" "warn"
    }
  }
  if ((Get-Item $Source).PSIsContainer) {
    Copy-Item -Path $Source -Destination $Target -Recurse -Force
  } else {
    Copy-Item -Path $Source -Destination $Target -Force
  }
  return "copy"
}

function Merge-Hooks {
  if (-not (Test-Path $HooksJsonPath)) {
    Write-Senate "no hooks.json at $HooksJsonPath — skipping hook merge" "warn"
    return @()
  }
  $repoHooks = (Get-Content $HooksJsonPath -Raw | ConvertFrom-Json -AsHashtable).hooks

  # Backup settings
  if (Test-Path $SettingsPath) {
    $stamp = (Get-Date -Format "yyyyMMdd-HHmmss")
    $backup = "$SettingsPath.senate.bak.$stamp"
    Copy-Item $SettingsPath $backup -Force
    Write-Senate "backed up settings.json -> $backup"
    $settings = Get-Content $SettingsPath -Raw | ConvertFrom-Json -AsHashtable
  } else {
    $settings = @{}
  }
  if (-not $settings.ContainsKey("hooks")) { $settings["hooks"] = @{} }

  $added = @()
  foreach ($eventName in $repoHooks.Keys) {
    if (-not $settings["hooks"].ContainsKey($eventName)) {
      $settings["hooks"][$eventName] = @()
    }
    foreach ($matcherBlock in $repoHooks[$eventName]) {
      $tagged = $matcherBlock.Clone()
      $tagged['$installed_by'] = $Sentinel

      # Expand relative paths to absolute RepoRoot paths if needed
      if ($tagged.ContainsKey('hooks')) {
        $updatedHooks = @()
        foreach ($h in $tagged['hooks']) {
          $hClone = $h.Clone()
          if ($hClone.ContainsKey('command')) {
            $cmd = [string]$hClone['command']
            if ($cmd -match "Test-Path 'CONSTITUTION\.md'") {
              $hClone['command'] = "powershell -NoProfile -ExecutionPolicy Bypass -Command ""`$c = if (Test-Path 'CONSTITUTION.md') { 'CONSTITUTION.md' } elseif (Test-Path '$RepoRoot/CONSTITUTION.md') { '$RepoRoot/CONSTITUTION.md' } else { `$null }; if (`$c) { `$h = (Get-FileHash `$c -Algorithm SHA256).Hash.Substring(0,12).ToLower(); Write-Output ('[senate] The Twelve Tables loaded  sha256=' + `$h + '  | Curia of 12 jurists ready. Entry: /senate, /legal-opinion, /senate-roster') } else { Write-Output '[senate] WARN: CONSTITUTION.md missing - the Curia will not deliberate without the Twelve Tables.' }"""
            }
          }
          $updatedHooks += $hClone
        }
        $tagged['hooks'] = $updatedHooks
      }

      # Skip if an entry with this sentinel + matcher already present
      $exists = $false
      foreach ($existing in $settings["hooks"][$eventName]) {
        if ($existing -is [hashtable] -and $existing['$installed_by'] -eq $Sentinel) {
          $matchA = if ($existing.ContainsKey('matcher')) { $existing['matcher'] } else { '*' }
          $matchB = if ($tagged.ContainsKey('matcher')) { $tagged['matcher'] } else { '*' }
          if ($matchA -eq $matchB) {
            $exists = $true; break
          }
        }
      }
      if (-not $exists) {
        $settings["hooks"][$eventName] += $tagged
        $m = if ($tagged.ContainsKey('matcher')) { $tagged['matcher'] } else { '*' }
        $added += "${eventName}:${m}"
      }
    }
  }

  $json = $settings | ConvertTo-Json -Depth 12
  Set-Content -Path $SettingsPath -Value $json -Encoding utf8 -NoNewline:$false
  Write-Senate "merged hooks: $($added.Count)" "ok"
  return $added
}

# ---- main ----

Write-Senate "repo_root = $RepoRoot"
Write-Senate "user .claude = $UserClaude"
Write-Senate "user .agents = $UserAgents"

if (-not (Test-Path $UserClaude)) {
  New-Item -ItemType Directory -Path $UserClaude -Force | Out-Null
}

$symlinkOk = Test-SymlinkCapability
if ($symlinkOk) {
  Write-Senate "symlinks: enabled" "ok"
} else {
  Write-Senate "symlinks: NOT permitted on this machine — using copy fallback (re-run installer after git pull)" "warn"
}

$items = @()

# 1. Agents
$agentsSrc = "$RepoRoot/.claude/agents"
$agentsDst = "$UserClaude/agents"
if (Test-Path $agentsSrc) {
  foreach ($f in Get-ChildItem -Path $agentsSrc -File -Filter *.md -ErrorAction SilentlyContinue) {
    $target = Join-Path $agentsDst $f.Name
    $strategy = Install-Item -Source $f.FullName -Target $target -PreferSymlink:$symlinkOk
    Write-Senate "$strategy agent: $($f.Name)"
    $items += @{ kind = "agent"; name = $f.BaseName; source = $f.FullName; target = $target; strategy = $strategy }
  }
}

# 2. Skills -> ~/.claude/skills and ~/.agents/skills
$skillsSrc = "$RepoRoot/.claude/skills"
$skillsDstClaude = "$UserClaude/skills"
$skillsDstAgents = "$UserAgents/skills"
if (Test-Path $skillsSrc) {
  foreach ($d in Get-ChildItem -Path $skillsSrc -Directory -ErrorAction SilentlyContinue) {
    $targetClaude = Join-Path $skillsDstClaude $d.Name
    $strategyClaude = Install-Item -Source $d.FullName -Target $targetClaude -PreferSymlink:$symlinkOk
    Write-Senate "$strategyClaude claude skill: $($d.Name)"
    $items += @{ kind = "skill"; name = $d.Name; source = $d.FullName; target = $targetClaude; strategy = $strategyClaude }

    if (Test-Path (Split-Path -Parent $skillsDstAgents)) {
      $targetAgents = Join-Path $skillsDstAgents $d.Name
      $strategyAgents = Install-Item -Source $d.FullName -Target $targetAgents -PreferSymlink:$symlinkOk
      Write-Senate "$strategyAgents agents skill: $($d.Name)"
      $items += @{ kind = "agents-skill"; name = $d.Name; source = $d.FullName; target = $targetAgents; strategy = $strategyAgents }
    }
  }
}

# 3. Commands
$commandsSrc = "$RepoRoot/.claude/commands"
$commandsDst = "$UserClaude/commands"
if (Test-Path $commandsSrc) {
  foreach ($f in Get-ChildItem -Path $commandsSrc -File -Filter *.md -ErrorAction SilentlyContinue) {
    $target = Join-Path $commandsDst $f.Name
    $strategy = Install-Item -Source $f.FullName -Target $target -PreferSymlink:$symlinkOk
    Write-Senate "$strategy command: $($f.Name)"
    $items += @{ kind = "command"; name = $f.BaseName; source = $f.FullName; target = $target; strategy = $strategy }
  }
}

# 4. Rubrics
$rubricsSrc = "$RepoRoot/.claude/rubrics"
$rubricsDst = "$UserClaude/rubrics"
if (Test-Path $rubricsSrc) {
  foreach ($f in Get-ChildItem -Path $rubricsSrc -File -Filter *.md -ErrorAction SilentlyContinue) {
    $target = Join-Path $rubricsDst $f.Name
    $strategy = Install-Item -Source $f.FullName -Target $target -PreferSymlink:$symlinkOk
    Write-Senate "$strategy rubric: $($f.Name)"
    $items += @{ kind = "rubric"; name = $f.BaseName; source = $f.FullName; target = $target; strategy = $strategy }
  }
}

# 5. Merge Hooks
$hooksAdded = Merge-Hooks

# 6. Write manifest
$manifest = [pscustomobject]@{
  version          = "1.0.0"
  installed_at     = (Get-Date).ToString("o")
  repo_root        = $RepoRoot
  user_claude      = $UserClaude
  user_agents      = $UserAgents
  sentinel         = $Sentinel
  symlink_capable  = $symlinkOk
  items            = $items
  hooks_added      = $hooksAdded
}
$manifestJson = $manifest | ConvertTo-Json -Depth 8
Set-Content -Path $ManifestPath -Value $manifestJson -Encoding utf8
Write-Senate "wrote manifest: $ManifestPath" "ok"

Write-Senate "installation complete: $($items.Count) components installed at user scope." "ok"
