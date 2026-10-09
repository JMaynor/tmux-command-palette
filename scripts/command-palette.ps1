#!/usr/bin/env pwsh
# =============================================================================
# tmux-command-palette (psmux) - the palette itself
# =============================================================================
#
# Runs inside `display-popup`. Shows every psmux command with a description
# and the key it is bound to, narrows the list as you type, and runs the one
# you pick.
#
#   -List [-Query <text>]   Print what the palette would show and exit
#                           (no TUI). Used by the tests and handy for
#                           checking the catalog from a normal shell.
# =============================================================================
[CmdletBinding()]
param(
    [switch]$List,
    [string]$Query = ''
)

$ErrorActionPreference = 'Continue'

# Set PSMUX_COMMAND_PALETTE_DEBUG to a file path to log startup timings.
function Write-Timing {
    param([string]$What)
    if (-not $env:PSMUX_COMMAND_PALETTE_DEBUG) { return }
    $ms = ([DateTime]::Now - [System.Diagnostics.Process]::GetCurrentProcess().StartTime).TotalMilliseconds
    [IO.File]::AppendAllText($env:PSMUX_COMMAND_PALETTE_DEBUG, ('{0,7:n0} ms  {1}' -f $ms, $What) + [Environment]::NewLine)
}
Write-Timing 'script start'

function Get-PsmuxBin {
    foreach ($n in @('psmux', 'pmux', 'tmux')) {
        $b = @(Get-Command $n -CommandType Application -ErrorAction SilentlyContinue)[0]
        if ($b) { return $b.Source }
    }
    return 'psmux'
}

# The plugin passes the binary it resolved, which saves a PATH search here.
$PSMUX = if ($env:PSMUX_COMMAND_PALETTE_BIN -and [IO.File]::Exists($env:PSMUX_COMMAND_PALETTE_BIN)) { $env:PSMUX_COMMAND_PALETTE_BIN } else { Get-PsmuxBin }
. ([IO.Path]::Combine($PSScriptRoot, 'catalog.ps1'))
Write-Timing 'catalog loaded'

# Older psmux gives a popup no $TMUX, and 3.4.0 gives it one that can point at
# a different session's server (seen: "main" while the popup was elsewhere).
# Either way psmux would send commands to the wrong session, so point $TMUX at
# the server named by PSMUX_TARGET_SESSION/PSMUX_SESSION (psmux reads only the
# port from it), keeping any inherited $TMUX only if that lookup fails.
#
# Servers handed out by psmux's warm pool can carry a stale "__warm__" name in
# these variables; that names the standby server, never this one.
$ServerBase = $null
$dataDir = if ($env:PSMUX_DATA_DIR) { $env:PSMUX_DATA_DIR } else { [IO.Path]::Combine($env:USERPROFILE, '.psmux') }
foreach ($cand in @($env:PSMUX_TARGET_SESSION, $env:PSMUX_SESSION)) {
    if (-not $cand -or $cand -match '__warm__$') { continue }
    try {
        $port = [IO.File]::ReadAllLines([IO.Path]::Combine($dataDir, "$cand.port"))[0].Trim()
        if ($port -match '^\d+$') { $env:TMUX = "/tmp/psmux/$cand,$port,0"; $ServerBase = $cand; break }
    } catch {}
}

# A server started with `-L <name>` registers as "<name>__<session>". Pass the
# same -L on, so new-session and list-sessions stay inside that namespace.
$PsmuxNs = @()
if ($ServerBase -match '^([^_].*?)__.+$') { $PsmuxNs = @('-L', $Matches[1]) }

$HistoryFile = if ($env:PSMUX_COMMAND_PALETTE_HISTORY) { $env:PSMUX_COMMAND_PALETTE_HISTORY } else { [IO.Path]::Combine($env:USERPROFILE, '.psmux', 'command-palette-history') }
$HistoryMax = 30

# -----------------------------------------------------------------------------
# Talking to psmux
# -----------------------------------------------------------------------------

# Start a psmux CLI call without waiting for it, so independent queries can run
# side by side (each call is a process spawn plus a round trip to the server).
function Start-Psmux {
    param([string[]]$Arguments)
    $psi = [System.Diagnostics.ProcessStartInfo]::new($PSMUX)
    foreach ($a in @($PsmuxNs) + @($Arguments)) { $psi.ArgumentList.Add($a) }
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $p = [System.Diagnostics.Process]::Start($psi)
    [pscustomobject]@{ Process = $p; Out = $p.StandardOutput.ReadToEndAsync(); Err = $p.StandardError.ReadToEndAsync() }
}

function Wait-Psmux {
    param($Call)
    $Call.Process.WaitForExit(5000) | Out-Null
    $Call.Out.GetAwaiter().GetResult()
}

function Invoke-PsmuxCli {
    param([string[]]$Arguments)
    ((& $PSMUX @PsmuxNs @Arguments 2>&1 | ForEach-Object { "$_" }) -join "`n").Trim()
}

# Send a command line to the server exactly the way the client sends a key
# binding's command. `if-shell 1 <line>` forwards <line> to the server
# verbatim, so quoting, #{formats} and confirm-before prompts all behave as
# they do in bind-key.
function Send-PsmuxLine {
    param([string]$Line)
    Invoke-PsmuxCli @('if-shell', '1', $Line)
}

# Run a line through the server's own command executor (the path key bindings
# take inside the server). Output commands such as list-keys then open psmux's
# scrollable text popup instead of printing to our stdout. Arguments are
# re-split on whitespace on the way in, so keep these lines unquoted.
function Send-PsmuxServerLine {
    param([string]$Line)
    Invoke-PsmuxCli @('if-shell', '1', "run-command $Line")
}

function Show-PsmuxMessage {
    param([string]$Text)
    & $PSMUX @PsmuxNs display-message $Text 2>&1 | Out-Null
}

# Quote a value for a psmux command line (double quotes; \ and " escaped).
function ConvertTo-PsmuxArg {
    param([string]$Text)
    if ($Text -match '^[\w.:%@+/-]+$') { return $Text }
    '"' + ($Text -replace '\\', '\\' -replace '"', '\"') + '"'
}

# Split a binding's command list on `\;` / `;` separators outside quotes.
function Split-PsmuxCommands {
    param([string]$Line)
    if (-not $Line.Contains(';')) { return , @($Line.Trim()) }
    $parts = [System.Collections.Generic.List[string]]::new()
    $cur = [System.Text.StringBuilder]::new()
    $q = [char]0
    for ($i = 0; $i -lt $Line.Length; $i++) {
        $c = $Line[$i]
        if ($q) {
            if ($c -eq $q) { $q = [char]0 }
            [void]$cur.Append($c)
            continue
        }
        if ($c -eq '"' -or $c -eq "'") { $q = $c; [void]$cur.Append($c); continue }
        $sep = $false
        if ($c -eq '\' -and $i + 1 -lt $Line.Length -and $Line[$i + 1] -eq ';') { $sep = $true; $i++ }
        elseif ($c -eq ';' -and ($i -eq 0 -or $Line[$i - 1] -match '\s')) { $sep = $true }
        if ($sep) {
            $s = $cur.ToString().Trim()
            if ($s) { $parts.Add($s) }
            [void]$cur.Clear()
            continue
        }
        [void]$cur.Append($c)
    }
    $s = $cur.ToString().Trim()
    if ($s) { $parts.Add($s) }
    , $parts.ToArray()
}

# Collapse a command for comparison: no quotes, single spaces. Case is kept:
# flags such as -m and -M mean different things.
function Get-CommandKey {
    param([string]$Line)
    (($Line -replace '["'']', '') -replace '\s+', ' ').Trim()
}

# PowerShell's @{} ignores case; these lookups must not.
function New-OrdinalMap { [System.Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal) }

# -----------------------------------------------------------------------------
# Context: prefix, styles and the few option values the palette displays
# -----------------------------------------------------------------------------

$CtxFields = @(
    'session_name', 'window_index', 'window_name', 'pane_current_path', 'prefix', 'mode-style',
    'popup-border-style', 'mouse', 'status', 'synchronize-panes',
    '@command-palette-show-bindings', '@command-palette-history'
)

function Read-Context {
    param([string]$Raw)
    $ctx = @{}
    $vals = ($Raw -replace "`r", '').TrimEnd("`n") -split "`t"
    for ($i = 0; $i -lt $CtxFields.Count; $i++) {
        $v = if ($i -lt $vals.Count) { $vals[$i] } else { '' }
        # An unset option comes back as the literal format text.
        if ($v -like '#{*}') { $v = '' }
        $ctx[$CtxFields[$i]] = $v
    }
    if (-not $ctx['session_name'] -and $env:PSMUX_SESSION -notmatch '__warm__$') { $ctx['session_name'] = $env:PSMUX_SESSION }
    if (-not $ctx['prefix']) { $ctx['prefix'] = 'C-b' }
    if (-not $ctx['mode-style']) { $ctx['mode-style'] = 'bg=yellow,fg=black' }
    if (-not $ctx['popup-border-style']) { $ctx['popup-border-style'] = 'fg=yellow' }
    $ctx
}

# -----------------------------------------------------------------------------
# Key bindings -> key hints
# -----------------------------------------------------------------------------

function Read-Bindings {
    param([string]$Raw)
    $out = [System.Collections.Generic.List[object]]::new()
    foreach ($line in ($Raw -split "`r?`n")) {
        $t = $line.Trim()
        if (-not $t.StartsWith('bind-key')) { continue }
        # bind-key [-r] [-N note] -T <table> <key> <command...>
        $rest = $t.Substring(8).TrimStart()
        $table = 'prefix'
        while ($rest.StartsWith('-')) {
            if ($rest -match '^-T\s+(\S+)\s+') { $table = $Matches[1]; $rest = $rest.Substring($Matches[0].Length); continue }
            if ($rest -match '^-N\s+("[^"]*"|''[^'']*''|\S+)\s+') { $rest = $rest.Substring($Matches[0].Length); continue }
            if ($rest -match '^-n\s+') { $table = 'root'; $rest = $rest.Substring($Matches[0].Length); continue }
            if ($rest -match '^-\w+\s+') { $rest = $rest.Substring($Matches[0].Length); continue }
            break
        }
        if ($rest -notmatch '^(\S+)\s+(.+)$') { continue }
        $out.Add([pscustomobject]@{ Table = $table; Key = $Matches[1]; Command = $Matches[2].Trim(); First = $null })
    }
    , $out.ToArray()
}

function Format-KeyHint {
    param($Binding, [string]$Prefix)
    if ($Binding.Table -eq 'root') { return $Binding.Key }
    "$Prefix $($Binding.Key)"
}

function Join-KeyHints {
    param([object[]]$Bindings, [string]$Prefix)
    if (-not $Bindings) { return '' }
    $hints = [System.Collections.Generic.List[string]]::new()
    # A run of digit keys (select-window 0-9) reads better as a range.
    $tables = [System.Collections.Generic.List[string]]::new()
    foreach ($b in $Bindings) { if (-not $tables.Contains($b.Table)) { $tables.Add($b.Table) } }
    foreach ($table in $tables) {
        $digits = [System.Collections.Generic.List[string]]::new()
        foreach ($b in $Bindings) {
            if ($b.Table -ne $table) { continue }
            if ($b.Key -match '^\d$') { $digits.Add($b.Key) } else { $hints.Add((Format-KeyHint $b $Prefix)) }
        }
        $digits.Sort([StringComparer]::Ordinal)
        if ($digits.Count -gt 2) {
            $hints.Add((Format-KeyHint ([pscustomobject]@{ Table = $table; Key = "$($digits[0])-$($digits[-1])" }) $Prefix))
        } else {
            foreach ($d in $digits) { $hints.Add((Format-KeyHint ([pscustomobject]@{ Table = $table; Key = $d }) $Prefix)) }
        }
    }
    $hints.GetRange(0, [Math]::Min(2, $hints.Count)) -join ', '
}

function Get-ShortCommandName {
    param([string]$Command)
    if ($Command -match '^run(-shell)?\b.*?([\w.-]+\.ps1)') { return "run-shell $($Matches[2])" }
    $Command
}

function Get-PaletteItems {
    param([hashtable]$Ctx, [object[]]$Bindings, [string]$SelfMarker = 'command-palette')
    $items = @(Get-PaletteCatalog)
    $prefix = $Ctx['prefix']

    # Only the tables a person presses keys in outside copy mode. Each binding
    # is indexed by its first command (what an entry has to match) and by its
    # whole command list (to group keys bound to the same thing).
    $byFirst = New-OrdinalMap
    $byFull = New-OrdinalMap
    $fullOrder = [System.Collections.Generic.List[string]]::new()
    foreach ($b in $Bindings) {
        if ($b.Table -ne 'prefix' -and $b.Table -ne 'root') { continue }
        $first = (Split-PsmuxCommands $b.Command)[0]
        if (-not $first) { continue }
        $k = Get-CommandKey $first
        $b.First = $k
        if (-not $byFirst.ContainsKey($k)) { $byFirst[$k] = [System.Collections.Generic.List[object]]::new() }
        $byFirst[$k].Add($b)
        $full = Get-CommandKey $b.Command
        if (-not $byFull.ContainsKey($full)) { $byFull[$full] = [System.Collections.Generic.List[object]]::new(); $fullOrder.Add($full) }
        $byFull[$full].Add($b)
    }

    $claimed = New-OrdinalMap
    foreach ($it in $items) {
        if ($it.Toggle) {
            $cur = $Ctx[$it.Toggle]
            if ($cur) { $it.Desc = "$($it.Desc) (now $cur)" }
        }
        if ($byFirst.Count -eq 0) { continue }
        $found = [System.Collections.Generic.List[object]]::new()
        $cands = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        [void]$cands.Add((Get-CommandKey $it.Name))
        foreach ($m in $it.Match) { [void]$cands.Add((Get-CommandKey $m)) }
        if ($it.Line) { [void]$cands.Add((Get-CommandKey $it.Line)) }
        foreach ($k in $cands) {
            if ($byFirst.ContainsKey($k)) {
                foreach ($b in $byFirst[$k]) { $found.Add($b) }
                $claimed[$k] = $true
            }
        }
        if ($it.MatchRe) {
            foreach ($k in @($byFirst.Keys)) {
                if ($k -match $it.MatchRe) {
                    foreach ($b in $byFirst[$k]) { $found.Add($b) }
                    $claimed[$k] = $true
                }
            }
        }
        if ($found.Count) {
            $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            $uniq = [System.Collections.Generic.List[object]]::new()
            foreach ($b in $found) { if ($seen.Add("$($b.Table) $($b.Key)")) { $uniq.Add($b) } }
            $uniq.Sort([Comparison[object]] {
                param($x, $y)
                $c = [string]::Compare($x.Table, $y.Table, [StringComparison]::CurrentCultureIgnoreCase)
                if ($c) { $c } else { [string]::Compare($x.Key, $y.Key, [StringComparison]::CurrentCultureIgnoreCase) }
            })
            $it.Key = Join-KeyHints $uniq.ToArray() $prefix
        }
    }

    # Every other binding (plugin and custom ones included) becomes an entry,
    # so the palette always reflects what is actually bound.
    if ($Ctx['@command-palette-show-bindings'] -ne 'off') {
        foreach ($full in $fullOrder) {
            $same = $byFull[$full]
            $b = $same[0]
            if ($claimed.ContainsKey($b.First)) { continue }
            if ($b.Command -match $SelfMarker) { continue }
            if ($b.First -eq 'send-prefix') { continue }
            $items += New-PaletteEntry -Name (Get-ShortCommandName $b.Command) -Desc 'Key binding' -Group 'binding' -Line $b.Command -Extra @{
                Id = "bind:$full"; Key = (Join-KeyHints @($same) $prefix) }
        }
    }
    $i = 0
    foreach ($it in $items) { $it.Order = $i++ }
    , $items
}

# -----------------------------------------------------------------------------
# Matching
# -----------------------------------------------------------------------------

function Get-MatchScore {
    param($Item, [string[]]$Terms)
    if (-not $Terms) { return 1 }
    $name = $Item.Name.ToLowerInvariant()
    $rest = "$($Item.Desc) $($Item.Group) $($Item.Key) $($Item.Line)".ToLowerInvariant()
    $score = 0
    foreach ($t in $Terms) {
        $idx = $name.IndexOf($t)
        if ($idx -eq 0) { $score += 100 }
        elseif ($idx -gt 0 -and $name[$idx - 1] -match '[\s-]') { $score += 80 }
        elseif ($idx -gt 0) { $score += 60 }
        elseif ($rest.Contains($t)) { $score += 30 }
        else { return 0 }
    }
    $score
}

function Select-PaletteItems {
    param([object[]]$Items, [string]$Query, $Recent = (New-OrdinalMap))
    $terms = @($Query.ToLowerInvariant() -split '\s+' | Where-Object { $_ })
    # Each match gets a three-part sort key, compared in order (lowest first).
    $scored = [System.Collections.Generic.List[object]]::new()
    foreach ($it in $Items) {
        $s = Get-MatchScore $it $terms
        if ($s -le 0) { continue }
        $r = if ($Recent.ContainsKey($it.Id)) { [int]$Recent[$it.Id] } else { -1 }
        $sortKey = if (-not $terms) {
            # Nothing typed: recently used first (most recent on top), then the
            # catalog in its natural order.
            if ($r -ge 0) { 0, $r, $it.Order } else { 1, 0, $it.Order }
        } else {
            # Best score first (recent use adds a little), then shorter names.
            $bonus = if ($r -ge 0) { [Math]::Max(0, 10 - $r) } else { 0 }
            (-($s + $bonus)), $it.Name.Length, $it.Order
        }
        $scored.Add([pscustomobject]@{ Item = $it; SortKey = [int[]]$sortKey })
    }
    $scored.Sort([Comparison[object]] {
        param($x, $y)
        for ($i = 0; $i -lt 3; $i++) {
            $c = $x.SortKey[$i].CompareTo($y.SortKey[$i])
            if ($c) { return $c }
        }
        0
    })
    , @(foreach ($m in $scored) { $m.Item })
}

# -----------------------------------------------------------------------------
# History (most recent first)
# -----------------------------------------------------------------------------

function Read-History {
    $h = New-OrdinalMap
    try {
        if ([IO.File]::Exists($HistoryFile)) {
            $i = 0
            foreach ($l in [IO.File]::ReadAllLines($HistoryFile)) {
                if ($l -and -not $h.ContainsKey($l)) { $h[$l] = $i++ }
            }
        }
    } catch {}
    $h
}

function Save-History {
    param([string]$Id)
    try {
        $old = if ([IO.File]::Exists($HistoryFile)) { [IO.File]::ReadAllLines($HistoryFile) } else { @() }
        $new = [System.Collections.Generic.List[string]]::new()
        $new.Add($Id)
        foreach ($l in $old) {
            if ($new.Count -ge $HistoryMax) { break }
            if ($l -and $l -ne $Id) { $new.Add($l) }
        }
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($HistoryFile))
        [IO.File]::WriteAllLines($HistoryFile, $new)
    } catch {}
}

# -----------------------------------------------------------------------------
# Pickers (choose-tree / choose-session / choose-buffer)
# -----------------------------------------------------------------------------
# psmux draws its own choosers in the attached client, and a script cannot
# open them, so the palette provides its own. Each returns items whose Line
# is what selecting them runs.

function Get-WindowItems {
    param([hashtable]$Ctx)
    $fmt = "#{session_name}`t#{window_index}`t#{window_name}`t#{window_panes}`t#{window_active}"
    $raw = Invoke-PsmuxCli @('list-windows', '-a', '-F', $fmt)
    $items = @()
    $i = 0
    foreach ($l in ($raw -split "`r?`n")) {
        $f = $l -split "`t"
        if ($f.Count -lt 5) { continue }
        $sess, $idx, $name, $panes, $active = $f
        $here = $sess -eq $Ctx['session_name']
        $line = if ($here) { "select-window -t :$idx" } else { "switch-client -t $(ConvertTo-PsmuxArg "${sess}:$idx")" }
        $note = "$panes pane$(if ($panes -ne '1') { 's' })"
        if ($here -and $active -eq '1') { $note += ' - current' }
        $items += New-PaletteEntry -Name "${sess}:$idx  $name" -Desc $note -Group 'window' -Line $line -Extra @{
            Id = "win:${sess}:$idx"; Order = $i++; Current = ($here -and $active -eq '1') }
    }
    , $items
}

function Get-SessionItems {
    param([hashtable]$Ctx)
    $raw = Invoke-PsmuxCli @('list-sessions', '-F', "#{session_name}`t#{session_windows}`t#{session_attached}")
    $items = @()
    $i = 0
    foreach ($l in ($raw -split "`r?`n")) {
        $f = $l -split "`t"
        if ($f.Count -lt 3 -or -not $f[0]) { continue }
        $sess, $wins, $att = $f
        $here = $sess -eq $Ctx['session_name']
        $note = "$wins window$(if ($wins -ne '1') { 's' })"
        if ($here) { $note += ' - current' } elseif ($att -and $att -ne '0') { $note += ' - attached' }
        $items += New-PaletteEntry -Name $sess -Desc $note -Group 'session' -Line "switch-client -t $(ConvertTo-PsmuxArg $sess)" -Extra @{
            Id = "sess:$sess"; Order = $i++; Current = $here }
    }
    , $items
}

function Get-BufferItems {
    param([hashtable]$Ctx)
    $raw = Invoke-PsmuxCli @('list-buffers', '-F', "#{buffer_name}`t#{buffer_size}`t#{buffer_sample}")
    $items = @()
    $i = 0
    foreach ($l in ($raw -split "`r?`n")) {
        $f = $l -split "`t", 3
        if ($f.Count -lt 3 -or -not $f[0]) { continue }
        $items += New-PaletteEntry -Name $f[0] -Desc "$($f[1]) bytes: $($f[2])" -Group 'copy' -Line "paste-buffer -b $(ConvertTo-PsmuxArg $f[0])" -Extra @{
            Id = "buf:$($f[0])"; Order = $i++ }
    }
    , $items
}

function Get-ViewItems {
    param([string]$View, [hashtable]$Ctx)
    switch ($View) {
        'windows'  { Get-WindowItems $Ctx }
        'sessions' { Get-SessionItems $Ctx }
        'buffers'  { Get-BufferItems $Ctx }
        default    { , @() }
    }
}

# -----------------------------------------------------------------------------
# Running an entry
# -----------------------------------------------------------------------------

function Test-PsmuxError {
    param([string]$Output)
    $Output -match '(?m)^(ERROR|error:|psmux: |unknown command|usage:)'
}

function Invoke-PaletteItem {
    param($Item, [hashtable]$Ctx, [string]$Text = $null)

    if ($Item.Cli) {
        # The popup starts in the plugin's scripts folder; a new session should
        # start where the pane is instead.
        if ($Ctx['pane_current_path'] -and [IO.Directory]::Exists($Ctx['pane_current_path'])) {
            Set-Location -LiteralPath $Ctx['pane_current_path']
        }
        foreach ($argv in $Item.Cli) {
            $a = @($argv | ForEach-Object { $_.Replace('{0}', [string]$Text) })
            $out = Invoke-PsmuxCli $a
            if (Test-PsmuxError $out) { Show-PsmuxMessage "command-palette: $($a -join ' '): $out"; return }
        }
        return
    }

    $line = $Item.Line
    if ($Item.Prompt) {
        $t = $Item.Template
        $line = if ($t -eq '{raw}') { $Text } else { $t.Replace('{0}', (ConvertTo-PsmuxArg $Text)) }
    }
    if ($Item.Toggle) {
        $next = if ($Ctx[$Item.Toggle] -eq 'on') { 'off' } else { 'on' }
        $line = $line.Replace('{0}', $next)
    }
    if (-not $line) { return }

    foreach ($cmd in (Split-PsmuxCommands $line)) {
        $out = if ($Item.Server) { Send-PsmuxServerLine $cmd } else { Send-PsmuxLine $cmd }
        if (Test-PsmuxError $out) { Show-PsmuxMessage "command-palette: $cmd - $out"; return }
    }
}

# -----------------------------------------------------------------------------
# Drawing
# -----------------------------------------------------------------------------

$ESC = [char]27

function ConvertTo-Sgr {
    param([string]$Style)
    $named = @{ black = 0; red = 1; green = 2; yellow = 3; blue = 4; magenta = 5; cyan = 6; white = 7 }
    $codes = [System.Collections.Generic.List[string]]::new()
    foreach ($part in ($Style -split '[,\s]+' | Where-Object { $_ })) {
        $p = $part.ToLowerInvariant()
        if ($p -match '^(fg|bg)=(.+)$') {
            $base = if ($Matches[1] -eq 'fg') { 30 } else { 40 }
            $c = $Matches[2]
            if ($named.ContainsKey($c)) { $codes.Add([string]($base + $named[$c])) }
            elseif ($c -match '^bright(\w+)$' -and $named.ContainsKey($Matches[1])) { $codes.Add([string]($base + 60 + $named[$Matches[1]])) }
            elseif ($c -match '^colou?r(\d{1,3})$') { $codes.Add("$($base + 8);5;$($Matches[1])") }
            elseif ($c -match '^#([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})$') {
                $codes.Add("$($base + 8);2;$([Convert]::ToInt32($Matches[1],16));$([Convert]::ToInt32($Matches[2],16));$([Convert]::ToInt32($Matches[3],16))")
            }
            elseif ($c -eq 'default') { $codes.Add([string]($base + 9)) }
            continue
        }
        switch ($p) {
            'bold'          { $codes.Add('1') }
            'bright'        { $codes.Add('1') }
            'dim'           { $codes.Add('2') }
            'italics'       { $codes.Add('3') }
            'underscore'    { $codes.Add('4') }
            'blink'         { $codes.Add('5') }
            'reverse'       { $codes.Add('7') }
            'hidden'        { $codes.Add('8') }
            'strikethrough' { $codes.Add('9') }
        }
    }
    if (-not $codes.Count) { return "$ESC[7m" }
    "$ESC[" + ($codes -join ';') + 'm'
}

function Get-Fit {
    param([string]$Text, [int]$Width)
    if ($Width -le 0) { return '' }
    if ($Text.Length -le $Width) { return $Text.PadRight($Width) }
    if ($Width -eq 1) { return [string][char]0x2026 }
    $Text.Substring(0, $Width - 1) + [char]0x2026
}

# Name with the typed terms emphasised. $Base restores the row's own style.
function Format-Highlighted {
    param([string]$Text, [int]$Width, [string[]]$Terms, [string]$Base, [string]$Accent)
    $fit = Get-Fit $Text $Width
    if (-not $Terms) { return $fit }
    $mark = [bool[]]::new($fit.Length)
    $low = $fit.ToLowerInvariant()
    foreach ($t in $Terms) {
        $i = $low.IndexOf($t)
        if ($i -lt 0) { continue }
        for ($k = $i; $k -lt [Math]::Min($i + $t.Length, $fit.Length); $k++) { $mark[$k] = $true }
    }
    $sb = [System.Text.StringBuilder]::new()
    $on = $false
    for ($k = 0; $k -lt $fit.Length; $k++) {
        if ($mark[$k] -and -not $on) { [void]$sb.Append($Accent); $on = $true }
        elseif (-not $mark[$k] -and $on) { [void]$sb.Append("$ESC[0m$Base"); $on = $false }
        [void]$sb.Append($fit[$k])
    }
    if ($on) { [void]$sb.Append("$ESC[0m$Base") }
    $sb.ToString()
}

function Get-AccentSgr {
    param([string]$BorderStyle)
    # Keys and matches use the popup border colour, so the palette follows
    # whatever popup-border-style the theme sets.
    $fg = @(($BorderStyle -split ',') -match '^\s*fg=')[0]
    if (-not $fg) { $fg = 'fg=yellow' }
    ConvertTo-Sgr $fg.Trim()
}

function Write-Frame {
    param($State)
    $W = [Math]::Max(20, [Console]::WindowWidth)
    $H = [Math]::Max(6, [Console]::WindowHeight)
    $RST = "$ESC[0m"
    $dim = "$ESC[2m"
    $sel = $State.SelStyle
    $acc = $State.Accent
    $bold = "$ESC[1m"
    $view = $State.Views[-1]
    $rows = [System.Collections.Generic.List[string]]::new()
    $cursorCol = 0

    $crumb = @(for ($i = 1; $i -lt $State.Views.Count; $i++) { $State.Views[$i].Title }) -join ' > '
    $lead = if ($crumb) { " $crumb > " } else { ' > ' }

    if ($State.Mode -eq 'prompt') {
        $item = $State.PromptItem
        $label = " $($item.Name) > $($item.Prompt): "
        $text = $State.PromptText
        $avail = $W - $label.Length - 1
        $shown = if ($text.Length -gt $avail) { $text.Substring($text.Length - $avail) } else { $text }
        $rows.Add("$bold$label$RST$shown" + (' ' * [Math]::Max(0, $W - $label.Length - $shown.Length)))
        $cursorCol = $label.Length + $shown.Length
        $rows.Add($dim + ([string][char]0x2500 * $W) + $RST)
        $rows.Add(' ' + (Get-Fit $item.Desc ($W - 1)))
        if ($item.Usage) { $rows.Add("$dim " + (Get-Fit $item.Usage ($W - 1)) + $RST) }
        while ($rows.Count -lt $H - 1) { $rows.Add(''.PadRight($W)) }
        $rows.Add($dim + (Get-Fit ' enter run   esc back   ctrl-u clear' $W) + $RST)
    } else {
        $matched = $view.Matched
        $count = "$($matched.Count)/$($view.Items.Count) "
        $avail = $W - $lead.Length - $count.Length - 1
        $q = $view.Query
        $shown = if ($q.Length -gt $avail) { $q.Substring($q.Length - $avail) } else { $q }
        $pad = [Math]::Max(0, $W - $lead.Length - $shown.Length - $count.Length)
        $rows.Add("$bold$lead$RST$shown" + (' ' * $pad) + "$dim$count$RST")
        $cursorCol = $lead.Length + $shown.Length
        $rows.Add($dim + ([string][char]0x2500 * $W) + $RST)

        $listH = [Math]::Max(1, $H - 4)
        if ($view.Sel -ge $matched.Count) { $view.Sel = [Math]::Max(0, $matched.Count - 1) }
        if ($view.Sel -lt $view.Scroll) { $view.Scroll = $view.Sel }
        if ($view.Sel -ge $view.Scroll + $listH) { $view.Scroll = $view.Sel - $listH + 1 }

        $terms = @($q.ToLowerInvariant() -split '\s+' | Where-Object { $_ })
        $keyW = 0; $nameW = 0
        # Size the columns to what is on screen, so narrowing the list gives
        # descriptions more room.
        for ($i = $view.Scroll; $i -lt [Math]::Min($matched.Count, $view.Scroll + $listH); $i++) {
            $it = $matched[$i]
            if ($it.Key.Length -gt $keyW) { $keyW = $it.Key.Length }
            if ($it.Name.Length -gt $nameW) { $nameW = $it.Name.Length }
        }
        $keyW = [Math]::Min($keyW, [Math]::Max(0, [int]($W * 0.25)))
        $nameW = [Math]::Min($nameW, [int]($W * 0.4))
        # Row: " " name "  " [desc "  "] key " "  ==  exactly $W columns.
        $descW = $W - $nameW - $keyW - 6
        if ($descW -lt 8) { $descW = 0; $nameW = [Math]::Max(1, $W - $keyW - 4) }

        for ($r = 0; $r -lt $listH; $r++) {
            $i = $view.Scroll + $r
            if ($i -ge $matched.Count) {
                if ($r -eq 0 -and $matched.Count -eq 0) { $rows.Add($dim + (Get-Fit '  no matching commands' $W) + $RST) }
                else { $rows.Add(''.PadRight($W)) }
                continue
            }
            $it = $matched[$i]
            $isSel = $i -eq $view.Sel
            $base = if ($isSel) { $sel } else { '' }
            $nameAcc = if ($isSel) { "$sel$bold" } else { "$acc$bold" }
            $name = Format-Highlighted $it.Name $nameW $terms $base $nameAcc
            $desc = if ($descW -gt 0) { Get-Fit $it.Desc $descW } else { '' }
            $key = (Get-Fit $it.Key $keyW)
            $keyTxt = $key.TrimEnd().PadLeft($keyW)
            if ($isSel) {
                $d = if ($descW -gt 0) { "$desc  " } else { '' }
                $rows.Add("$sel $name  $d$keyTxt $RST")
            } else {
                $d = if ($descW -gt 0) { "$dim$desc$RST  " } else { '' }
                $rows.Add(" $name  $d$acc$keyTxt$RST ")
            }
        }

        $rows.Add($dim + ([string][char]0x2500 * $W) + $RST)
        $cur = if ($matched.Count) { $matched[$view.Sel] } else { $null }
        $hint = if ($State.Views.Count -gt 1) { 'enter pick  esc back ' } else { 'enter run  esc close ' }
        $usage = ''
        if ($cur) {
            $usage = if ($cur.Usage) { $cur.Usage } elseif ($cur.View) { "$($cur.Name) (opens a picker)" } elseif ($cur.Line) { $cur.Line } else { $cur.Name }
        }
        $uw = [Math]::Max(0, $W - $hint.Length - 1)
        $rows.Add(" $acc" + (Get-Fit $usage $uw) + "$RST$dim$hint$RST")
    }

    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append("$ESC[?25l$ESC[H")
    for ($r = 0; $r -lt [Math]::Min($rows.Count, $H); $r++) {
        [void]$sb.Append($rows[$r])
        [void]$sb.Append("$ESC[0m")
        if ($r -lt $H - 1) { [void]$sb.Append("`r`n") }
    }
    [void]$sb.Append("$ESC[1;$([Math]::Min($W, $cursorCol + 1))H$ESC[?25h")
    [Console]::Write($sb.ToString())
}

# -----------------------------------------------------------------------------
# Main
# -----------------------------------------------------------------------------

# The two psmux queries run in the background while the first frame is drawn;
# key hints and custom bindings fill in as soon as they answer.
$fmt = ($CtxFields | ForEach-Object { "#{$_}" }) -join "`t"
$keysCall = Start-Psmux @('list-keys')
$ctxCall = Start-Psmux @('display-message', '-p', $fmt)

function Get-LoadedData {
    $ctx = Read-Context (Wait-Psmux $ctxCall)
    $items = Get-PaletteItems $ctx (Read-Bindings (Wait-Psmux $keysCall))
    $recent = if ($ctx['@command-palette-history'] -eq 'off') { New-OrdinalMap } else { Read-History }
    @{ Ctx = $ctx; Items = $items; Recent = $recent }
}

if ($List) {
    $d = Get-LoadedData
    foreach ($it in (Select-PaletteItems $d.Items $Query $d.Recent)) {
        "$($it.Name)`t$($it.Key)`t$($it.Desc)`t$($it.Line)"
    }
    return
}

[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
[Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false)
try { [Console]::TreatControlCAsInput = $true } catch {}

function New-View {
    param([string]$Title, [object[]]$ViewItems)
    [pscustomobject]@{ Title = $Title; Items = $ViewItems; Query = ''; Sel = 0; Scroll = 0; Matched = @() }
}

# Re-filter a view. Keeps the highlighted entry highlighted when it is still
# in the list; otherwise starts at the top (or at the "current" entry of a
# picker when nothing is typed).
function Update-Matches {
    param($State, $View = $State.Views[-1], [switch]$KeepSelection)
    $keepId = $null
    if ($KeepSelection -and $View.Matched.Count -gt $View.Sel) { $keepId = $View.Matched[$View.Sel].Id }
    $recent = if ([object]::ReferenceEquals($View, $State.Views[0])) { $State.Recent } else { New-OrdinalMap }
    $View.Matched = Select-PaletteItems $View.Items $View.Query $recent
    $View.Sel = 0
    $View.Scroll = 0
    for ($i = 0; $i -lt $View.Matched.Count; $i++) {
        $m = $View.Matched[$i]
        if ($keepId) { if ($m.Id -eq $keepId) { $View.Sel = $i; break } }
        elseif (-not $View.Query -and $m.Current) { $View.Sel = $i; break }
    }
}

function Complete-Load {
    param($State)
    if ($State.Loaded) { return }
    $d = Get-LoadedData
    $script:Ctx = $d.Ctx
    $State.Recent = $d.Recent
    $State.SelStyle = ConvertTo-Sgr $d.Ctx['mode-style']
    $State.Accent = Get-AccentSgr $d.Ctx['popup-border-style']
    $State.Views[0].Items = $d.Items
    Update-Matches $State $State.Views[0] -KeepSelection
    $State.Loaded = $true
}

Write-Timing 'functions defined'
$Ctx = Read-Context ''
$State = [pscustomobject]@{
    Views      = [System.Collections.Generic.List[object]]::new()
    Mode       = 'list'
    PromptItem = $null
    PromptText = ''
    Recent     = Read-History
    SelStyle   = ConvertTo-Sgr $Ctx['mode-style']
    Accent     = Get-AccentSgr $Ctx['popup-border-style']
    Loaded     = $false
}
$State.Views.Add((New-View '' (Get-PaletteItems $Ctx @())))
Write-Timing 'items built'
if ($Query) { $State.Views[0].Query = $Query }
Update-Matches $State

Write-Timing 'ready to draw'
$run = $null
[Console]::Write("$ESC[2J")
while ($true) {
    Write-Frame $State
    if (-not $State.Loaded) {
        while (-not [Console]::KeyAvailable) {
            if ($keysCall.Process.HasExited -and $ctxCall.Process.HasExited) {
                Complete-Load $State
                Write-Frame $State
                Write-Timing 'loaded and redrawn'
                break
            }
            [Threading.Thread]::Sleep(10)
        }
    }
    $k = [Console]::ReadKey($true)
    $ctrl = ($k.Modifiers -band [ConsoleModifiers]::Control) -ne 0
    $ch = $k.KeyChar
    $view = $State.Views[-1]

    if ($State.Mode -eq 'prompt') {
        if ($k.Key -eq 'Escape') { $State.Mode = 'list'; continue }
        if ($k.Key -eq 'Enter') {
            if ($State.PromptText.Trim()) { $run = @{ Item = $State.PromptItem; Input = $State.PromptText }; break }
            continue
        }
        if ($ctrl -and $k.Key -eq 'C') { break }
        if ($k.Key -eq 'Backspace') {
            if ($State.PromptText.Length) { $State.PromptText = $State.PromptText.Substring(0, $State.PromptText.Length - 1) }
            continue
        }
        if (($ctrl -and $k.Key -eq 'U') -or [int]$ch -eq 21) { $State.PromptText = ''; continue }
        if (($ctrl -and $k.Key -eq 'W') -or [int]$ch -eq 23) { $State.PromptText = $State.PromptText -replace '\S*\s*$', ''; continue }
        if ([int]$ch -ge 32) { $State.PromptText += $ch }
        continue
    }

    $n = $view.Matched.Count
    switch ($true) {
        { $k.Key -eq 'Escape' } {
            if ($view.Query) { $view.Query = ''; Update-Matches $State }
            elseif ($State.Views.Count -gt 1) { $State.Views.RemoveAt($State.Views.Count - 1) }
            else { $run = 'quit' }
            break
        }
        { $ctrl -and ($k.Key -eq 'C' -or $k.Key -eq 'G') } { $run = 'quit'; break }
        { $k.Key -eq 'UpArrow' -or ($ctrl -and ($k.Key -eq 'P' -or $k.Key -eq 'K')) -or [int]$ch -eq 16 -or [int]$ch -eq 11 } {
            if ($n) { $view.Sel = ($view.Sel - 1 + $n) % $n }; break
        }
        { $k.Key -eq 'DownArrow' -or ($ctrl -and ($k.Key -eq 'N' -or $k.Key -eq 'J')) -or [int]$ch -eq 14 -or [int]$ch -eq 10 } {
            if ($n) { $view.Sel = ($view.Sel + 1) % $n }; break
        }
        { $k.Key -eq 'PageUp' } { $view.Sel = [Math]::Max(0, $view.Sel - ([Console]::WindowHeight - 4)); break }
        { $k.Key -eq 'PageDown' } { if ($n) { $view.Sel = [Math]::Min($n - 1, $view.Sel + ([Console]::WindowHeight - 4)) }; break }
        { $k.Key -eq 'Home' } { $view.Sel = 0; break }
        { $k.Key -eq 'End' } { if ($n) { $view.Sel = $n - 1 }; break }
        { $k.Key -eq 'Backspace' } {
            if ($view.Query) { $view.Query = $view.Query.Substring(0, $view.Query.Length - 1); Update-Matches $State }
            elseif ($State.Views.Count -gt 1) { $State.Views.RemoveAt($State.Views.Count - 1) }
            break
        }
        { ($ctrl -and $k.Key -eq 'U') -or [int]$ch -eq 21 } { $view.Query = ''; Update-Matches $State; break }
        { ($ctrl -and $k.Key -eq 'W') -or [int]$ch -eq 23 } { $view.Query = $view.Query -replace '\S*\s*$', ''; Update-Matches $State; break }
        { $k.Key -eq 'Enter' } {
            # Run what is highlighted with real key hints and option values.
            if (-not $State.Loaded) { Complete-Load $State; $n = $view.Matched.Count }
            if (-not $n) { break }
            $it = $view.Matched[$view.Sel]
            if ($it.View) {
                $State.Views.Add((New-View $it.Name (Get-ViewItems $it.View $Ctx)))
                Update-Matches $State
                Save-History $it.Id
            } elseif ($it.Prompt) {
                $State.Mode = 'prompt'
                $State.PromptItem = $it
                $State.PromptText = if ($it.Initial) { [string]$Ctx[$it.Initial] } else { '' }
            } else {
                $run = @{ Item = $it; Input = $null }
            }
            break
        }
        { [int]$ch -ge 32 -and -not $ctrl } { $view.Query += $ch; Update-Matches $State; break }
    }
    if ($run) { break }
}

[Console]::Write("$ESC[0m$ESC[2J$ESC[H")
if ($run -is [hashtable]) {
    # Record first: a command that opens another overlay replaces this popup
    # and may end this process before anything after it runs.
    if ($State.Views.Count -eq 1 -and $Ctx['@command-palette-history'] -ne 'off') { Save-History $run.Item.Id }
    Invoke-PaletteItem $run.Item $Ctx $run.Input
}
