# =============================================================================
# Test harness: drive the palette headlessly on an isolated psmux server.
# =============================================================================
#
# Everything runs on a private `-L` namespace, so the sessions you are using
# are never touched. With no client attached, the harness opens the palette
# the same way the key binding does (display-popup), types into it with the
# server's popup-input command, and reads the popup's screen back from
# dump-state.
# =============================================================================

$ErrorActionPreference = 'Continue'

# When the tests run from inside a psmux pane, these would route commands to
# (and nest-guard against) the session you are sitting in.
foreach ($v in 'TMUX', 'TMUX_PANE', 'PSMUX_SESSION', 'PSMUX_TARGET_SESSION') { Remove-Item "env:$v" -ErrorAction SilentlyContinue }

$script:PSMUX = (Get-Command psmux, pmux -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
$script:NS = "cptest$(Get-Random -Minimum 1000 -Maximum 9999)"
$script:SESSION = 'main'
$script:Root = Split-Path -Parent $PSScriptRoot

# Plain function (no param block), so psmux flags such as -p are not taken
# for PowerShell's common parameters.
function Invoke-T {
    (& $script:PSMUX -L $script:NS @args 2>&1 | Out-String).TrimEnd()
}

# Send a raw command line to the test server (see Send-PsmuxLine).
function Send-T {
    param([string]$Line, [string]$Session = $script:SESSION)
    Invoke-T if-shell -t $Session 1 $Line
}

function Get-DataDir {
    if ($env:PSMUX_DATA_DIR) { $env:PSMUX_DATA_DIR } else { Join-Path $env:USERPROFILE '.psmux' }
}

# Run a block with $TMUX pointing at a test session, so plain `psmux` calls
# (the plugin entry script, the palette in -List mode) reach the test server.
function Use-TestSession {
    param([scriptblock]$Block, [string]$Session = $script:SESSION)
    $saved = @{ TMUX = $env:TMUX; TMUX_PANE = $env:TMUX_PANE; PSMUX_SESSION = $env:PSMUX_SESSION; PSMUX_TARGET_SESSION = $env:PSMUX_TARGET_SESSION }
    try {
        $port = (Get-Content (Join-Path (Get-DataDir) "$($script:NS)__$Session.port") -TotalCount 1).Trim()
        $env:TMUX = "/tmp/psmux/$($script:NS)__$Session,$port,0"
        $env:TMUX_PANE = $null
        $env:PSMUX_SESSION = $Session
        $env:PSMUX_TARGET_SESSION = "$($script:NS)__$Session"
        & $Block
    } finally {
        foreach ($k in $saved.Keys) { Set-Item "env:$k" -Value $saved[$k] -ErrorAction SilentlyContinue; if ($null -eq $saved[$k]) { Remove-Item "env:$k" -ErrorAction SilentlyContinue } }
    }
}

function Start-TestServer {
    param([string[]]$Sessions = @('main'))
    foreach ($s in $Sessions) {
        Invoke-T new-session -d -s $s | Out-Null
    }
    $deadline = (Get-Date).AddSeconds(15)
    foreach ($s in $Sessions) {
        while ((Get-Date) -lt $deadline) {
            if ((Invoke-T has-session -t $s) -notmatch 'no server|error|can''t') {
                if (Test-Path (Join-Path (Get-DataDir) "$($script:NS)__$s.port")) { break }
            }
            Start-Sleep -Milliseconds 200
        }
    }
    Start-Sleep -Milliseconds 500
}

function Stop-TestServer {
    Invoke-T kill-server | Out-Null
    Start-Sleep -Milliseconds 500
    Get-ChildItem (Get-DataDir) -Filter "$($script:NS)__*" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
}

function Get-TestState {
    param([string]$Session = $script:SESSION)
    try { Invoke-T dump-state -t $Session | ConvertFrom-Json } catch { $null }
}

# The popup's visible text, one string per row.
function Get-PopupScreen {
    param([string]$Session = $script:SESSION)
    $st = Get-TestState $Session
    if (-not $st -or -not $st.popup_active) { return $null }
    , @($st.popup_rows | ForEach-Object { ($_.runs | ForEach-Object { $_.text }) -join '' })
}

function Wait-PopupText {
    param([string]$Pattern, [int]$TimeoutMs = 8000, [string]$Session = $script:SESSION)
    $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
    while ((Get-Date) -lt $deadline) {
        $scr = Get-PopupScreen $Session
        if ($scr -and (($scr -join "`n") -match $Pattern)) { return $scr }
        Start-Sleep -Milliseconds 150
    }
    Get-PopupScreen $Session
}

function Wait-PopupClosed {
    param([int]$TimeoutMs = 8000, [string]$Session = $script:SESSION)
    $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
    while ((Get-Date) -lt $deadline) {
        $st = Get-TestState $Session
        if ($st -and -not $st.popup_active) { return $true }
        Start-Sleep -Milliseconds 150
    }
    $false
}

$script:KeyMap = @{
    Enter = "`r"; Esc = "`e"; Up = "`e[A"; Down = "`e[B"; Right = "`e[C"; Left = "`e[D"
    BSpace = [string][char]0x7f; Tab = "`t"; Home = "`e[H"; End = "`e[F"
    'C-u' = [string][char]21; 'C-w' = [string][char]23; 'C-c' = [string][char]3; 'C-n' = [string][char]14; 'C-p' = [string][char]16
}

# Type into the popup. Named keys (Enter, Esc, Up, ...) are sent as keys,
# anything else as literal text.
function Send-PopupKeys {
    param([string[]]$Keys, [string]$Session = $script:SESSION, [int]$DelayMs = 120)
    foreach ($k in $Keys) {
        $bytes = if ($script:KeyMap.ContainsKey($k)) { $script:KeyMap[$k] } else { $k }
        $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($bytes))
        Send-T "popup-input $b64" $Session | Out-Null
        Start-Sleep -Milliseconds $DelayMs
    }
}

# Load the plugin into a test session exactly as PPM would.
function Install-TestPlugin {
    param([string]$Session = $script:SESSION)
    Use-TestSession -Session $Session { & pwsh -NoProfile -File (Join-Path $script:Root 'tmux-command-palette.ps1') 2>&1 | Out-String }
}

# Open the palette the way its key binding does: run the bound command line.
function Open-Palette {
    param([string]$Session = $script:SESSION)
    $keys = Invoke-T list-keys -t $Session
    $line = ($keys -split "`r?`n" | Where-Object { $_ -match 'display-popup .*command-palette' } | Select-Object -First 1)
    if (-not $line) { throw 'palette binding not found' }
    $cmd = $line -replace '^bind-key\s+(-r\s+)?-T\s+\S+\s+\S+\s+', ''
    Send-T $cmd $Session | Out-Null
}
