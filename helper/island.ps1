# Island for Orca helper, Windows: a PowerShell + WPF pill. Interpreted, so nothing is compiled
# or installed. Same JSON-Lines protocol as helper/island.swift and helper/island.jxa.js
# (subset: hello/upsert/remove/ping/reset/quit/peek/debug_state/debug_click -> ready/pong/clicked/state/error).
# Run: powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File helper\island.ps1
# shortcut: the collapsed pill only (no list, peeks, answering or hotkey), on the primary screen, with no
# singleton lock; grow towards island.swift once Windows users want more than the pill.
$ErrorActionPreference = 'Stop'

try {
  Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, Microsoft.VisualBasic | Out-Null
} catch {
  [Console]::Error.WriteLine('[island-ps] WPF unavailable: ' + $_)
  exit 1
}

# UTF-8 stdout without touching [Console]::OutputEncoding (that setter can throw when redirected).
$script:out = New-Object System.IO.StreamWriter([Console]::OpenStandardOutput(), (New-Object System.Text.UTF8Encoding $false))
$script:out.AutoFlush = $true
function Out-Msg([hashtable]$obj) {
  $obj['v'] = 1
  $script:out.WriteLine((ConvertTo-Json -InputObject $obj -Compress -Depth 8))
}
function Log([string]$s) { [Console]::Error.WriteLine('[island-ps] ' + $s) }

$script:items = @{}
$script:top = $null
$script:bc = New-Object System.Windows.Media.BrushConverter

# Same ranking as the worker's PRIORITY (src/state.ts): needs-you, failed, finished, then working.
$RANK = @{ needs_you = 0; failed = 1; done = 2; interrupted = 2; working = 4 }
function RankOf($s) { if ($RANK.ContainsKey([string]$s)) { return $RANK[[string]$s] }; return 9 }

# Glyphs as code points: this file stays pure ASCII (PS 5.1 reads no-BOM files as ANSI).
$STYLE = @{
  needs_you   = @{ sym = [char]0x203C; color = '#FF9F0A' }
  failed      = @{ sym = [char]0x2717; color = '#FF453A' }
  done        = @{ sym = [char]0x2713; color = '#32D74B' }
  interrupted = @{ sym = [char]0x2298; color = '#98989D' }
  working     = @{ sym = [char]0x25CC; color = '#FCBD00' }
}

# ---- the pill window -----------------------------------------------------------------------------

# ISLAND_OFFSCREEN=1 (the tests): the pill is updated but its window is never shown, as with island.swift off-screen.
$script:offscreen = [Environment]::GetEnvironmentVariable('ISLAND_OFFSCREEN') -eq '1'
$script:win = New-Object System.Windows.Window
$script:win.WindowStyle = [System.Windows.WindowStyle]::None
$script:win.AllowsTransparency = $true
$script:win.Background = [System.Windows.Media.Brushes]::Transparent
$script:win.ResizeMode = [System.Windows.ResizeMode]::NoResize
$script:win.ShowInTaskbar = $false
$script:win.ShowActivated = $false
$script:win.Focusable = $false
$script:win.Topmost = $true
$script:win.SizeToContent = [System.Windows.SizeToContent]::WidthAndHeight

$script:border = New-Object System.Windows.Controls.Border
$script:border.CornerRadius = New-Object System.Windows.CornerRadius 13
$script:border.Background = $script:bc.ConvertFromString('#EE1C1C1E')
$script:border.BorderThickness = New-Object System.Windows.Thickness 1.5
$script:border.Padding = New-Object System.Windows.Thickness 14,4,14,4
$script:border.BorderBrush = $script:bc.ConvertFromString('#8E8E93')

$script:text = New-Object System.Windows.Controls.TextBlock
$script:text.FontFamily = New-Object System.Windows.Media.FontFamily 'Segoe UI'
$script:text.FontSize = 12.5
$script:text.FontWeight = [System.Windows.FontWeights]::Bold
$script:text.Foreground = $script:bc.ConvertFromString('#F2FFFFFF')
$script:text.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
$script:text.TextTrimming = [System.Windows.TextTrimming]::CharacterEllipsis
$script:text.MaxWidth = 460

$script:border.Child = $script:text
$script:win.Content = $script:border

$script:border.Add_MouseLeftButtonUp({ Invoke-Click })

# The pill sits centred on the top edge of the primary screen's work area, re-placed whenever its width changes.
function Place-Pill {
  $wa = [System.Windows.SystemParameters]::WorkArea
  $script:win.Left = $wa.Left + [Math]::Max(0, ($wa.Width - $script:win.ActualWidth) / 2)
  $script:win.Top = $wa.Top + 1
}
$script:win.Add_SizeChanged({ Place-Pill })

function Update-Pill {
  $list = @($script:items.Values)
  if ($list.Count -eq 0) {
    $script:top = $null
    if ($script:win.IsVisible) { $script:win.Hide() }
    return
  }
  $sorted = @($list | Sort-Object -Property @{ Expression = { RankOf $_.state } }, @{ Expression = { - $_.t } })
  $script:top = $sorted[0]
  $st = [string]$script:top.state
  $style = $STYLE[[string]$st]
  if (-not $style) { $style = @{ sym = [char]0x2022; color = '#8E8E93' } }
  $script:border.BorderBrush = $script:bc.ConvertFromString($style.color)
  $script:text.Text = ('{0} {1}   {2}' -f $style.sym, $list.Count, [string]$script:top.title)
  if (-not $script:offscreen -and -not $script:win.IsVisible) {
    # Placed before the first Show(): with Left/Top unset, Windows picks a default position and
    # rounds the height up to a default minimum, so the pill came out about 10 DIP too tall.
    Place-Pill
    $script:win.Show()
  }
}

# ---- protocol ------------------------------------------------------------------------------------

function Invoke-Click {
  # Same as island.jxa.js: bring Orca forward first (best effort), then the worker jumps to the item.
  # Orca's window belongs to its main process; the worker runs under a child of it, so go by name.
  if (-not $script:offscreen) {
    $main = @([System.Diagnostics.Process]::GetProcessesByName('Orca') | Where-Object { $_.MainWindowHandle -ne 0 })[0]
    if ($main) { try { [Microsoft.VisualBasic.Interaction]::AppActivate($main.Id) } catch { Log ('activate: ' + $_) } }
  }
  if ($script:top) { Out-Msg @{ type = 'clicked'; id = [string]$script:top.id; action = 'focus' } }
}

function Handle-Line([string]$line) {
  $m = $null
  try { $m = ConvertFrom-Json $line } catch { Out-Msg @{ type = 'error'; code = 'bad_json'; message = $line }; return }
  switch ([string]$m.type) {
    'hello' { }
    'upsert' {
      if ($m.item -and $m.item.id) {
        $title = [string]$m.item.id
        if ($m.item.title) { $title = [string]$m.item.title }
        $state = [string]$m.item.state
        if ($state -eq '') { $state = 'working' }
        $script:items[[string]$m.item.id] = [pscustomobject]@{
          id = [string]$m.item.id; title = $title; state = $state; t = [DateTime]::UtcNow.Ticks
        }
        Update-Pill
      }
    }
    'remove' { $script:items.Remove([string]$m.id) | Out-Null; Update-Pill }
    'reset' { $script:items = @{}; Update-Pill }
    'ping' { Out-Msg @{ type = 'pong'; seq = $m.seq } }
    'peek' { if ($m.sound) { [System.Media.SystemSounds]::Asterisk.Play() } }
    'debug_state' { Out-Msg @{ type = 'state'; impl = 'ps'; items = $script:items.Count } }
    'debug_click' { if ($script:offscreen) { Invoke-Click } } # the tests only: never activates Orca on a real desktop
    'quit' { Stop-Island }
    default { }
  }
}

function Stop-Island {
  if ($script:timer) { $script:timer.Stop() }
  $script:win.Close()
  [System.Windows.Threading.Dispatcher]::CurrentDispatcher.InvokeShutdown()
}

# ---- stdin pump + dispatcher ---------------------------------------------------------------------

# Stdin is read on a second runspace (a blocking ReadLine loop); lines are handed to the UI thread
# through a synchronized queue drained by a DispatcherTimer, so no scriptblock ever runs on a
# thread without its runspace.
$script:q = [System.Collections.Queue]::Synchronized([System.Collections.Queue]::new())
$reader = [System.Management.Automation.PowerShell]::Create() # no public constructor
$reader.Runspace = [runspacefactory]::CreateRunspace()
$reader.Runspace.Open()
$null = $reader.AddScript({
  param($q)
  $sr = New-Object System.IO.StreamReader([Console]::OpenStandardInput(), (New-Object System.Text.UTF8Encoding $false))
  while ($null -ne ($line = $sr.ReadLine())) { $q.Enqueue($line) }
  $q.Enqueue('__EOF__')
}).AddArgument($script:q)
$null = $reader.BeginInvoke()

$script:timer = New-Object System.Windows.Threading.DispatcherTimer
$script:timer.Interval = [TimeSpan]::FromMilliseconds(80)
$script:timer.Add_Tick({
  try {
    while ($script:q.Count -gt 0) {
      $line = [string]$script:q.Dequeue()
      if ($line -eq '__EOF__') { Stop-Island; return }
      if ($line.Trim()) { Handle-Line $line }
    }
  } catch {
    try { Out-Msg @{ type = 'error'; code = 'exception'; message = [string]$_ } } catch { }
  }
})
$script:timer.Start()

$wa = [System.Windows.SystemParameters]::WorkArea
$version = ([IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\orca-plugin.json')) | ConvertFrom-Json).version
Out-Msg @{
  type = 'ready'; version = $version; impl = 'ps'; pid = $PID
  screens = @(@{ primary = $true; w = [int]$wa.Width; h = [int]$wa.Height })
}

# Stdin EOF and 'quit' both end Dispatcher::Run(). Leave through `exit`, not [Environment]::Exit: that one
# waits about 2 s for WPF finalizers that need this very thread. The stdin reader is a background thread,
# so one still blocked in ReadLine cannot keep the process alive either.
try {
  [System.Windows.Threading.Dispatcher]::Run()
} catch {
  Log ('fatal: ' + $_)
  exit 1
}
exit 0
