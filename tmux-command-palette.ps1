#!/usr/bin/env pwsh
# =============================================================================
# tmux-command-palette (psmux) - a searchable command palette for psmux
# =============================================================================
#
# Opens a popup listing every psmux command with a description and the key it
# is bound to. Type to narrow the list, Enter to run.
#
# Key bindings:
#   Prefix + C-p     - Open the command palette
#
# Options:
#   set -g @command-palette-key 'C-p'          # prefix-table key ('' = none)
#   set -g @command-palette-root-key ''        # key that works without the prefix, e.g. 'M-p'
#   set -g @command-palette-width '70%'        # popup width (columns or %)
#   set -g @command-palette-height '60%'       # popup height (rows or %)
#   set -g @command-palette-show-bindings 'on' # also list custom/plugin bindings
#   set -g @command-palette-history 'on'       # recently used commands first
# =============================================================================

$ErrorActionPreference = 'Continue'

# psmux runs plugin scripts with a $TMUX that can point at another server, so
# bindings would land there. Point $TMUX at the server being configured, named
# by PSMUX_TARGET_SESSION/PSMUX_SESSION (psmux reads only the port from it).
# Unlike in the palette, "__warm__" is valid here: a warm-pool server loads its
# config under that name before it is handed out as a session.
$dataDir = if ($env:PSMUX_DATA_DIR) { $env:PSMUX_DATA_DIR } else { Join-Path $env:USERPROFILE '.psmux' }
foreach ($cand in @($env:PSMUX_TARGET_SESSION, $env:PSMUX_SESSION)) {
    if (-not $cand) { continue }
    try {
        $port = (Get-Content -LiteralPath (Join-Path $dataDir "$cand.port") -TotalCount 1 -ErrorAction Stop).Trim()
        if ($port -match '^\d+$') { $env:TMUX = "/tmp/psmux/$cand,$port,0"; break }
    } catch {}
}

function Get-PsmuxBin {
    foreach ($n in @('psmux', 'pmux', 'tmux')) {
        $b = Get-Command $n -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($b) { return $b.Source }
    }
    return 'psmux'
}

$PSMUX = Get-PsmuxBin

function Get-PsmuxOption {
    param([string]$Name, [string]$Default)
    $val = (& $PSMUX show-options -g -v $Name 2>&1 | Out-String).Trim()
    if ($val -and $val -notmatch 'unknown|error|invalid') { return $val }
    return $Default
}

# An option explicitly set to '' means "no binding", which show-options cannot
# tell apart from unset, so check whether the option exists at all.
function Test-PsmuxOptionSet {
    param([string]$Name)
    $all = (& $PSMUX show-options -g 2>&1 | Out-String)
    $all -match "(?m)^$([regex]::Escape($Name))\s"
}

$key     = if (Test-PsmuxOptionSet '@command-palette-key') { Get-PsmuxOption '@command-palette-key' '' } else { 'C-p' }
$rootKey = Get-PsmuxOption '@command-palette-root-key' ''
$width   = Get-PsmuxOption '@command-palette-width' '70%'
$height  = Get-PsmuxOption '@command-palette-height' '60%'

# psmux strips backslashes from stored commands, so hand it forward slashes.
$scriptsDir = (Join-Path $PSScriptRoot 'scripts') -replace '\\', '/'

# The popup runs its command with `pwsh -NoProfile -Command` and shows that
# command as its title, so start it in the scripts folder and run the script
# by its short relative name: the border then reads "./command-palette".
$popup = "display-popup -w $width -h $height -d `"$scriptsDir`" -E ./command-palette"

# Hand the palette the binary resolved here, so it can skip its own PATH search.
& $PSMUX set-environment -g PSMUX_COMMAND_PALETTE_BIN ($PSMUX -replace '\\', '/') 2>&1 | Out-Null

if ($key) { & $PSMUX bind-key $key $popup 2>&1 | Out-Null }
if ($rootKey) { & $PSMUX bind-key -n $rootKey $popup 2>&1 | Out-Null }

$hint = @()
if ($key) { $hint += "Prefix+$key" }
if ($rootKey) { $hint += $rootKey }
Write-Host "tmux-command-palette: loaded ($($hint -join ', '))" -ForegroundColor DarkGray
