#!/usr/bin/env pwsh
# =============================================================================
# tmux-command-palette tests
# =============================================================================
#
# Runs against a private psmux server (`-L cptest<random>`), so it is safe to
# run from inside a session you are using. No client is attached: the palette
# is opened with the same command line its key binding runs, typed into with
# popup-input, and read back from dump-state.
#
#   pwsh -NoProfile -File tests/test_command_palette.ps1
# =============================================================================

. (Join-Path $PSScriptRoot 'harness.ps1')

$pass = 0; $fail = 0
function Check {
    param([string]$Name, [bool]$Cond, [string]$Detail = '')
    if ($Cond) { Write-Host "  PASS: $Name" -ForegroundColor Green; $script:pass++ }
    else { Write-Host "  FAIL: $Name$(if ($Detail) { " - $Detail" })" -ForegroundColor Red; $script:fail++ }
}

function Get-WindowNames { @((Invoke-T list-windows -t main -F '#{window_name}') -split "`r?`n" | Where-Object { $_ }) }
function Get-ActiveWindow { (Invoke-T display-message -t main -p '#{window_index}').Trim() }

# Open the palette, type, and wait for it to settle.
function Start-Palette {
    param([string[]]$Keys = @(), [string]$Expect = '> ')
    if ((Get-TestState).popup_active) { Send-T 'overlay-close' | Out-Null; Start-Sleep -Milliseconds 300 }
    Open-Palette
    $null = Wait-PopupText 'C-b c'
    if ($Keys) { Send-PopupKeys $Keys }
    Wait-PopupText $Expect
}

if (-not $script:PSMUX) { Write-Host 'psmux not found' -ForegroundColor Red; exit 1 }
Write-Host "`n=== tmux-command-palette tests (server -L $NS) ===" -ForegroundColor Magenta

try {
    Start-TestServer @('main', 'other')
    Invoke-T bind-key -t main g set -g @cp-test from-custom-binding | Out-Null
    # Keep the palette's history out of your real one.
    $env:PSMUX_COMMAND_PALETTE_HISTORY = Join-Path ([IO.Path]::GetTempPath()) "$NS-history"
    Invoke-T set-environment -g -t main PSMUX_COMMAND_PALETTE_HISTORY $env:PSMUX_COMMAND_PALETTE_HISTORY | Out-Null

    # ---------------------------------------------------------------- loading
    Write-Host "`n--- Loading ---" -ForegroundColor Yellow
    $load = Install-TestPlugin
    Check 'entry script reports loaded' ($load -match 'tmux-command-palette: loaded')
    $keys = Invoke-T list-keys -t main
    $bind = ($keys -split "`r?`n" | Where-Object { $_ -match '^bind-key -T prefix .*display-popup' } | Select-Object -First 1)
    Check 'prefix C-p opens the palette popup' ($bind -match '^bind-key -T prefix C-p display-popup .*-E \./command-palette$') $bind
    Check 'popup starts in the scripts folder' ($bind -match '-d "?[^"]*/scripts"? ') $bind
    Check 'popup path uses forward slashes' ($bind -notmatch '\\') $bind

    Invoke-T set -g -t other '@command-palette-key' 'M-p' | Out-Null
    Invoke-T set -g -t other '@command-palette-root-key' 'M-P' | Out-Null
    Invoke-T set -g -t other '@command-palette-width' '90' | Out-Null
    $null = Install-TestPlugin -Session other
    $okeys = Invoke-T list-keys -t other
    Check '@command-palette-key rebinds the prefix key' ($okeys -match '(?m)^bind-key -T prefix M-p display-popup -w 90 ')
    Check '@command-palette-root-key adds a no-prefix key' ($okeys -match '(?m)^bind-key -T root M-P display-popup')
    Check 'default key not bound when rebound' ($okeys -notmatch '(?m)^bind-key -T prefix C-p display-popup')

    # -------------------------------------------------------------- -List mode
    Write-Host "`n--- Catalog and matching (-List) ---" -ForegroundColor Yellow
    $script = Join-Path $Root 'scripts/command-palette.ps1'
    $all = Use-TestSession { @(pwsh -NoProfile -File $script -List) }
    $rows = @($all | ForEach-Object { $f = $_ -split "`t"; [pscustomobject]@{ Name = $f[0]; Key = $f[1]; Desc = $f[2]; Line = $f[3] } })
    Check 'catalog lists many commands' ($rows.Count -gt 70) "$($rows.Count) rows"
    $nw = $rows | Where-Object Name -eq 'new-window' | Select-Object -First 1
    Check 'new-window shows its key (C-b c)' ($nw.Key -eq 'C-b c') "key='$($nw.Key)'"
    $sw = $rows | Where-Object Name -eq 'select-window' | Select-Object -First 1
    Check 'select-window folds 0-9 into one hint' ($sw.Key -match "C-b 0-9") "key='$($sw.Key)'"
    Check 'custom binding appears as an entry' (($rows | Where-Object { $_.Line -match 'from-custom-binding' -and $_.Key -eq 'C-b g' }).Count -eq 1)
    Check 'the palette binding itself is not listed' (-not ($rows | Where-Object { $_.Line -match 'command-palette' }))
    $dupes = @($rows | Group-Object Name -CaseSensitive | Where-Object Count -gt 1 | ForEach-Object Name)
    Check 'names are unique' ($dupes.Count -eq 0) ($dupes -join ', ')
    $m = $rows | Where-Object { $_.Name -ceq 'select-pane -m' }
    $mm = $rows | Where-Object { $_.Name -ceq 'select-pane -M' }
    Check 'select-pane -m and -M stay separate entries' ($m -and $mm -and $m.Desc -ne $mm.Desc)

    $new = Use-TestSession { @(pwsh -NoProfile -File $script -List -Query 'new') } | ForEach-Object { ($_ -split "`t")[0] }
    Check "'new' puts new-* commands first" ((@($new | Select-Object -First 4) | Where-Object { $_ -like 'new-*' }).Count -eq 4) ($new -join ', ')
    Check "'new' does not match next-window" ($new -notcontains 'next-window')
    $zoom = Use-TestSession { @(pwsh -NoProfile -File $script -List -Query 'zoom') } | ForEach-Object { ($_ -split "`t")[0] }
    Check "'zoom' finds resize-pane -Z by description" ($zoom -contains 'resize-pane -Z')
    $multi = Use-TestSession { @(pwsh -NoProfile -File $script -List -Query 'split cur') } | ForEach-Object { ($_ -split "`t")[0] }
    Check "'split cur' narrows to the current-directory splits" ($multi.Count -eq 2 -and ($multi -contains 'split-window -h -c')) ($multi -join ', ')
    $none = Use-TestSession { @(pwsh -NoProfile -File $script -List -Query 'zzqqxx') }
    Check 'nonsense query matches nothing' ($none.Count -eq 0)

    # ------------------------------------------------------------------ the TUI
    Write-Host "`n--- Palette popup ---" -ForegroundColor Yellow
    $scr = Start-Palette
    Check 'popup opens and draws the list' ($scr -and ($scr -join "`n") -match 'new-window.*C-b c')
    Check 'footer shows the highlighted command' ($scr -and $scr[-1] -match 'enter run')
    $st = Get-TestState
    $selRow = @($st.popup_rows | Where-Object { $_.runs | Where-Object { $_.bg -ne 'default' } }) | Select-Object -First 1
    Check 'highlighted row uses mode-style (bg=yellow)' ($selRow -and ($selRow.runs | Where-Object { $_.bg -eq 'idx:3' }))

    Send-PopupKeys 'n', 'e', 'w'
    $scr = Wait-PopupText '> new'
    Check 'typing filters the list' ($scr -and ($scr -join "`n") -match '> new' -and ($scr -join "`n") -notmatch 'kill-server')
    Check 'first match is new-window' ($scr -and $scr[2] -match '^\s*new-window\s')
    Send-PopupKeys 'Esc'
    $scr = Wait-PopupText 'kill-server'
    Check 'Esc clears the query first' ($scr -and ($scr -join "`n") -match 'kill-server')
    Send-PopupKeys 'Esc'
    Check 'second Esc closes the palette' (Wait-PopupClosed)

    # ------------------------------------------------------------- running things
    Write-Host "`n--- Running commands ---" -ForegroundColor Yellow
    $before = (Get-WindowNames).Count
    $null = Start-Palette @('new-window', 'Enter')
    $closed = Wait-PopupClosed
    Start-Sleep -Milliseconds 500
    Check 'Enter runs new-window and closes' ($closed -and (Get-WindowNames).Count -eq $before + 1) "windows $before -> $((Get-WindowNames).Count)"

    $scr = Start-Palette @('rename-window', 'Enter') 'New window name'
    Check 'rename-window asks for a name' ($scr -and ($scr -join "`n") -match 'New window name')
    Send-PopupKeys 'C-u', 'my "odd" name'
    Send-PopupKeys 'Enter'
    $null = Wait-PopupClosed
    Start-Sleep -Milliseconds 300
    Check 'rename-window keeps spaces and quotes' ((Get-WindowNames) -contains 'my "odd" name') ((Get-WindowNames) -join ' | ')

    $null = Start-Palette @('mouse', 'Enter')
    $null = Wait-PopupClosed
    Check 'toggle turns mouse off' ((Invoke-T show-options -g -t main -v mouse).Trim() -eq 'off')
    $null = Start-Palette @('mouse', 'Enter')
    $null = Wait-PopupClosed
    Check 'toggle turns mouse back on' ((Invoke-T show-options -g -t main -v mouse).Trim() -eq 'on')

    $null = Start-Palette @('kill-pane', 'Enter')
    Start-Sleep -Milliseconds 800
    $st = Get-TestState
    Check 'kill-pane asks for confirmation' ($st.confirm_active -and $st.confirm_prompt -match 'kill-pane') "prompt='$($st.confirm_prompt)'"
    Send-T 'confirm-respond n' | Out-Null

    $null = Start-Palette @('list-keys', 'Enter')
    Start-Sleep -Milliseconds 800
    $st = Get-TestState
    Check 'list-keys opens the text popup' ($st.popup_active -and -not $st.popup_has_pty -and $st.popup_lines.Count -gt 20)
    Send-T 'overlay-close' | Out-Null

    $null = Start-Palette @('command-prompt', 'Enter') 'Command'
    Send-PopupKeys 'rename-window typed-cmd', 'Enter'
    $null = Wait-PopupClosed
    Start-Sleep -Milliseconds 300
    Check 'command-prompt runs what was typed' ((Get-WindowNames) -contains 'typed-cmd') ((Get-WindowNames) -join ' | ')

    $null = Start-Palette @('select-window', 'Enter') 'Window number'
    Send-PopupKeys '1', 'Enter'
    $null = Wait-PopupClosed
    Start-Sleep -Milliseconds 300
    Check 'select-window jumps to the typed number' ((Get-ActiveWindow) -eq '1') "active=$(Get-ActiveWindow)"

    $null = Start-Palette @('from-custom', 'Enter')
    $null = Wait-PopupClosed
    Start-Sleep -Milliseconds 300
    Check 'custom binding runs from the palette' ((Invoke-T show-options -g -t main -v '@cp-test').Trim() -eq 'from-custom-binding')

    # ------------------------------------------------------------------ pickers
    Write-Host "`n--- Pickers ---" -ForegroundColor Yellow
    $scr = Start-Palette @('choose-tree', 'Enter') 'main:2'
    $txt = $scr -join "`n"
    Check 'choose-tree lists windows of every session' ($txt -match 'main:1' -and $txt -match 'main:2' -and $txt -match 'other:1')
    Check 'picker shows a breadcrumb' ($scr -and $scr[0] -match 'choose-tree >')
    Send-PopupKeys 'main:2', 'Enter'
    $null = Wait-PopupClosed
    Start-Sleep -Milliseconds 300
    Check 'picking a window selects it' ((Get-ActiveWindow) -eq '2') "active=$(Get-ActiveWindow)"

    $scr = Start-Palette @('choose-tree', 'Enter') 'main:1'
    Send-PopupKeys 'Esc'
    $scr = Wait-PopupText '^ > choose-tree'
    Check 'Esc in a picker goes back to the commands, query kept' ($scr -and $scr[0] -match '^ > choose-tree' -and $scr[0] -notmatch 'choose-tree >')
    Send-PopupKeys 'Esc'
    $null = Wait-PopupClosed

    $scr = Start-Palette @('choose-session', 'Enter') 'other'
    $txt = $scr -join "`n"
    Check 'choose-session lists this namespace''s sessions' ($txt -match '(?m)^\s*main\s' -and $txt -match '(?m)^\s*other\s')
    Send-PopupKeys 'Esc', 'Esc'
    $null = Wait-PopupClosed

    $null = Start-Palette @('new-session', 'Enter') 'New session name'
    Send-PopupKeys 'fromPalette', 'Enter'
    $null = Wait-PopupClosed
    Start-Sleep -Seconds 2
    Check 'new-session creates the session in the same namespace' ((Invoke-T has-session -t fromPalette) -notmatch 'no server|can''t|error') (Invoke-T ls)

    # ------------------------------------------------------------------ history
    Write-Host "`n--- History ---" -ForegroundColor Yellow
    $scr = Start-Palette
    Check 'most recently used command is listed first' ($scr -and $scr[2] -match '^\s*new-session\s') $(if ($scr) { $scr[2] })
    Send-PopupKeys 'Esc'
    $null = Wait-PopupClosed
}
finally {
    Stop-TestServer
    if ($env:PSMUX_COMMAND_PALETTE_HISTORY) { Remove-Item $env:PSMUX_COMMAND_PALETTE_HISTORY -ErrorAction SilentlyContinue }
}

Write-Host "`nResults: $pass passed, $fail failed" -ForegroundColor $(if ($fail) { 'Red' } else { 'Green' })
exit $fail
