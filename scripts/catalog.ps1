# =============================================================================
# tmux-command-palette (psmux) - command catalog
# =============================================================================
#
# Every entry the palette offers, with a plain-English description. Dot-source
# this file and call Get-PaletteCatalog.
#
# Entry fields:
#   Name     What the palette shows and matches against (the psmux command).
#   Desc     One-line description, also searchable.
#   Group    session / window / pane / layout / copy / config / info.
#   Line     The psmux command line to run. It is sent to the server exactly
#            the way a key binding's command is, so quoting and #{formats}
#            behave as they do in bind-key.
#   Server   Run the line through the server's command executor instead, so
#            list-* output lands in psmux's scrollable text popup.
#   Match    Extra binding commands that count as "this entry" when the
#            palette looks up which key it is bound to (Line always counts).
#   MatchRe  A regex matched against binding commands, for families such as
#            `select-window -t :N` bound to 0-9.
#   Prompt   Ask for text first. Template receives it as {0} (already
#            quoted). Initial is a context key used to pre-fill the input.
#   Cli      Run the psmux CLI with these arguments ({0} = raw input)
#            instead of sending a line, for commands only the CLI can do,
#            such as new-session, which starts a new server.
#   View     Open a picker instead of running anything: windows, sessions
#            or buffers.
#   Toggle   A context key holding on/off; {0} in Line becomes the opposite.
# =============================================================================

function New-PaletteEntry {
    param(
        [string]$Name,
        [string]$Desc,
        [string]$Group,
        [string]$Line = $null,
        [hashtable]$Extra = @{}
    )
    $e = [ordered]@{
        Id       = $Name
        Name     = $Name
        Desc     = $Desc
        Group    = $Group
        Line     = if ($PSBoundParameters.ContainsKey('Line')) { $Line } else { $Name }
        Server   = $false
        Match    = @()
        MatchRe  = $null
        Prompt   = $null
        Template = $null
        Initial  = $null
        Cli      = $null
        View     = $null
        Toggle   = $null
        Key      = ''
        Usage    = $null
        Order    = 0
        Current  = $false
    }
    foreach ($k in $Extra.Keys) { $e[$k] = $Extra[$k] }
    [pscustomobject]$e
}

function Get-PaletteCatalog {
    $E = ${function:New-PaletteEntry}
    @(
        # ---- Sessions --------------------------------------------------------
        & $E 'new-session'       'Create a new session and switch to it' 'session' $null @{
            Prompt = 'New session name'; Cli = @(@('new-session', '-d', '-s', '{0}'), @('switch-client', '-t', '{0}'))
            Usage = 'new-session -d -s <name> ; switch-client -t <name>' }
        & $E 'rename-session'    'Rename the current session' 'session' $null @{
            Prompt = 'New session name'; Initial = 'session_name'; Cli = @(, @('rename-session', '{0}'))
            Usage = 'rename-session <name>' }
        & $E 'choose-session'    'Pick a session to switch to' 'session' $null @{ View = 'sessions' }
        & $E 'switch-client -n'  'Switch to the next session' 'session'
        & $E 'switch-client -p'  'Switch to the previous session' 'session'
        & $E 'switch-client -l'  'Switch to the last (previously used) session' 'session'
        & $E 'detach-client'     'Detach from this session (it keeps running)' 'session'
        & $E 'kill-session'      'Kill the current session' 'session' "confirm-before -p 'kill-session #S? (y/n)' kill-session"
        & $E 'list-sessions'     'List all sessions' 'session' 'list-sessions' @{ Server = $true }
        & $E 'kill-server'       'Kill the server and every session' 'session' "confirm-before -p 'kill-server (all sessions)? (y/n)' kill-server"

        # ---- Windows ---------------------------------------------------------
        & $E 'new-window'        'Create a new window' 'window'
        & $E 'new-window -c'     'Create a new window in the current directory' 'window' 'new-window -c "#{pane_current_path}"'
        & $E 'new-window -n'     'Create a new window with a name' 'window' $null @{
            Prompt = 'New window name'; Template = 'new-window -n {0}'; Usage = 'new-window -n <name>' }
        & $E 'rename-window'     'Rename the current window' 'window' $null @{
            Prompt = 'New window name'; Initial = 'window_name'; Template = 'rename-window {0}'
            Match = @('rename-window'); Usage = 'rename-window <name>' }
        & $E 'kill-window'       'Kill the current window' 'window' "confirm-before -p 'kill-window #W? (y/n)' kill-window"
        & $E 'next-window'       'Go to the next window' 'window'
        & $E 'previous-window'   'Go to the previous window' 'window'
        & $E 'last-window'       'Go to the previously used window' 'window'
        & $E 'select-window'     'Go to a window by its number' 'window' $null @{
            Prompt = 'Window number'; Template = 'select-window -t :{0}'
            Match = @('select-window-index'); MatchRe = '^select-window -t :?\d$'; Usage = 'select-window -t :<number>' }
        & $E 'choose-tree'       'Pick a window from any session' 'window' $null @{
            View = 'windows'; Match = @('choose-tree', 'choose-window') }
        & $E 'find-window'       'Find windows whose name or content matches' 'window' $null @{
            Prompt = 'Search for'; Template = 'find-window {0}'; Server = $true; Usage = 'find-window <text>' }
        & $E 'rotate-window'     'Rotate the panes in the current window' 'window'
        & $E 'list-windows'      'List the windows in this session' 'window' 'list-windows' @{ Server = $true }

        # ---- Panes -----------------------------------------------------------
        & $E 'split-window -h'   'Split the pane left/right (side by side)' 'pane'
        & $E 'split-window -v'   'Split the pane top/bottom (stacked)' 'pane'
        & $E 'split-window -h -c' 'Split left/right, starting in the current directory' 'pane' 'split-window -h -c "#{pane_current_path}"'
        & $E 'split-window -v -c' 'Split top/bottom, starting in the current directory' 'pane' 'split-window -v -c "#{pane_current_path}"'
        & $E 'select-pane -U'    'Move to the pane above' 'pane'
        & $E 'select-pane -D'    'Move to the pane below' 'pane'
        & $E 'select-pane -L'    'Move to the pane on the left' 'pane'
        & $E 'select-pane -R'    'Move to the pane on the right' 'pane'
        & $E 'select-pane -t +'  'Move to the next pane' 'pane'
        & $E 'last-pane'         'Move to the previously active pane' 'pane'
        & $E 'display-panes'     'Show pane numbers (press one to jump to it)' 'pane'
        & $E 'resize-pane -Z'    'Zoom or unzoom the current pane' 'pane' 'resize-pane -Z' @{ Match = @('zoom-pane') }
        & $E 'resize-pane -U'    'Grow/shrink the pane upward by 1 cell' 'pane'
        & $E 'resize-pane -D'    'Grow/shrink the pane downward by 1 cell' 'pane'
        & $E 'resize-pane -L'    'Grow/shrink the pane leftward by 1 cell' 'pane'
        & $E 'resize-pane -R'    'Grow/shrink the pane rightward by 1 cell' 'pane'
        & $E 'resize-pane -U 5'  'Grow/shrink the pane upward by 5 cells' 'pane'
        & $E 'resize-pane -D 5'  'Grow/shrink the pane downward by 5 cells' 'pane'
        & $E 'resize-pane -L 5'  'Grow/shrink the pane leftward by 5 cells' 'pane'
        & $E 'resize-pane -R 5'  'Grow/shrink the pane rightward by 5 cells' 'pane'
        & $E 'swap-pane -U'      'Swap the pane with the previous one' 'pane'
        & $E 'swap-pane -D'      'Swap the pane with the next one' 'pane'
        & $E 'break-pane'        'Move the current pane into its own new window' 'pane'
        & $E 'join-pane'         'Pull a pane from another window into this one' 'pane' $null @{
            Prompt = 'Source window (e.g. 2 or 2.1)'; Template = 'join-pane -s :{0}'; Usage = 'join-pane -s :<window>[.<pane>]' }
        & $E 'kill-pane'         'Kill the current pane' 'pane' "confirm-before -p 'kill-pane #P? (y/n)' kill-pane"
        & $E 'respawn-pane -k'   "Restart the pane's shell (kills what is running)" 'pane'
        & $E 'select-pane -T'    'Set the title of the current pane' 'pane' $null @{
            Prompt = 'Pane title'; Template = 'select-pane -T {0}'; Usage = 'select-pane -T <title>' }
        & $E 'select-pane -m'    'Mark the current pane (a target for join-pane/swap-pane)' 'pane'
        & $E 'select-pane -M'    'Clear the marked pane' 'pane'
        & $E 'synchronize-panes' 'Toggle typing into every pane of the window at once' 'pane' 'set -w synchronize-panes {0}' @{
            Toggle = 'synchronize-panes'; Usage = 'set -w synchronize-panes on|off' }
        & $E 'clear-history'     "Clear the pane's scrollback history" 'pane'
        & $E 'list-panes'        'List the panes in this window' 'pane' 'list-panes' @{ Server = $true }

        # ---- Layouts ---------------------------------------------------------
        & $E 'next-layout'                    'Cycle to the next layout' 'layout'
        & $E 'previous-layout'                'Cycle to the previous layout' 'layout'
        & $E 'select-layout even-horizontal'  'Layout: all panes side by side, equal widths' 'layout'
        & $E 'select-layout even-vertical'    'Layout: all panes stacked, equal heights' 'layout'
        & $E 'select-layout main-horizontal'  'Layout: one big pane on top, the rest below' 'layout'
        & $E 'select-layout main-vertical'    'Layout: one big pane on the left, the rest beside it' 'layout'
        & $E 'select-layout tiled'            'Layout: tile all panes in a grid' 'layout'

        # ---- Copy mode & buffers --------------------------------------------
        & $E 'copy-mode'         'Enter copy/scroll mode' 'copy'
        & $E 'copy-mode -u'      'Enter copy mode and scroll up one page' 'copy'
        & $E 'paste-buffer'      'Paste the most recent buffer' 'copy'
        & $E 'choose-buffer'     'Pick a buffer to paste' 'copy' $null @{ View = 'buffers'; Match = @('choose-buffer') }
        & $E 'list-buffers'      'List paste buffers' 'copy' 'list-buffers' @{ Server = $true }
        & $E 'delete-buffer'     'Delete the most recent buffer' 'copy'

        # ---- Config & options ------------------------------------------------
        & $E 'source-file'       'Reload ~/.psmux.conf' 'config' 'source-file ~/.psmux.conf'
        & $E 'mouse'             'Toggle mouse support' 'config' 'set -g mouse {0}' @{
            Toggle = 'mouse'; Usage = 'set -g mouse on|off' }
        & $E 'status'            'Toggle the status bar' 'config' 'set -g status {0}' @{
            Toggle = 'status'; Usage = 'set -g status on|off' }
        & $E 'command-prompt'    'Type any psmux command and run it' 'config' $null @{
            Prompt = 'Command'; Template = '{raw}'; Usage = '<any psmux command>' }
        & $E 'show-options'      'Show all option values' 'config' 'show-options' @{ Server = $true }
        & $E 'show-hooks'        'Show the hooks that are set' 'config' 'show-hooks' @{ Server = $true }
        & $E 'show-environment'  'Show the environment new panes get' 'config' 'show-environment' @{ Server = $true }

        # ---- Info & misc -----------------------------------------------------
        & $E 'list-keys'         'Show every key binding' 'info' 'list-keys' @{ Server = $true }
        & $E 'list-commands'     'Show every psmux command' 'info' 'list-commands' @{ Server = $true }
        & $E 'list-clients'      'List attached clients' 'info' 'list-clients' @{ Server = $true }
        & $E 'display-message'   'Show info about the current pane' 'info'
        & $E 'show-messages'     'Show the message log' 'info' 'show-messages' @{ Server = $true }
        & $E 'server-info'       'Show server information' 'info' 'server-info' @{ Server = $true }
        & $E 'clock-mode'        'Show a big clock in the pane' 'info'
        & $E 'refresh-client'    'Redraw the screen' 'info'
    )
}
