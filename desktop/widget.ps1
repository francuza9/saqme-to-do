param([string]$DataDir = '', [switch]$SmokeTest, [switch]$Relaunched)
# Saqme To Do - to-do widget with project tabs, optionally synced with the iPhone app (see docs/).
# Runs in the system tray: X hides the window, tray icon > Quit exits.
# App files sit next to this script; your data lives in %APPDATA%\SaqmeToDo (or -DataDir / $env:SAQME_DATA_DIR;
# a "lists" folder next to the script means portable mode). Each project is one markdown file in
# lists\<Project>.md (tab order in lists\.order); sync state is in sync\.
#   Tabs                       -> click to switch, + to add, double/right-click to rename / delete
#   Click a task's text        -> edit it
#     Enter                    -> save + start a new task below
#     Shift+Enter              -> save + start a new subtask
#     Enter on an empty line   -> stop editing (empty tasks are removed)
#     Esc                      -> cancel;  Tab / Shift+Tab -> indent / outdent
#   Click the status square    -> pick status
#   Chevron                    -> open / close a task (subtasks + notes)
#   Hover a task               -> deadline, notes/links, + subtask, x delete
#   Drag the tab bar to move; drag any edge to resize.
#   Postponed tasks are listed at the bottom; done + rejected fold into "Completed".
# File format (plain markdown, editable by hand or by an AI assistant; see docs/file-format.md):
#   - [ ] task text due:2026-10-25 ^k3j9x2ab   (due: is optional; due:2026-10-25T14:00 adds a time;
#                                               the ^id is added automatically and hidden in the app)
#     > a note or link under the task     (notes are "> " lines indented one level deeper)
#     - [ ] subtask                        (two spaces per level)
#   statuses: [ ] to do  [/] in progress  [x] done  [>] postponed  [!] blocked  [-] failed / rejected  [~] abandoned
# Per-monitor DPI awareness (v2), before any WPF type loads: WPF alone only makes the process system-DPI aware, so
# on a monitor with another scale (or after the scale changes) Windows stretches the window's bitmap and it goes
# soft. With this WPF re-lays-out at the new scale and renders at device pixels. Older Windows: per-monitor (8.1),
# then system, then nothing (the look stays as it was).
try {
  Add-Type -Namespace Saqme -Name Dpi -ErrorAction Stop -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr context);
[DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int awareness);
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
'@
  $dpiOk = $false
  try { $dpiOk = [Saqme.Dpi]::SetProcessDpiAwarenessContext([IntPtr]::new(-4)) } catch {}   # PER_MONITOR_AWARE_V2 (Win10 1703+)
  if (-not $dpiOk) { try { $dpiOk = ([Saqme.Dpi]::SetProcessDpiAwareness(2) -eq 0) } catch {} }
  if (-not $dpiOk) { try { [void][Saqme.Dpi]::SetProcessDPIAware() } catch {} }
} catch {}
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing
# own taskbar identity, so Windows shows the Saqme icon instead of grouping it under PowerShell
$AppId = 'Saqme.ToDo'
Add-Type -Namespace Saqme -Name Shell -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id);'
[void][Saqme.Shell]::SetCurrentProcessExplicitAppUserModelID($AppId)
try {
  [void][Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
  [void][Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]
  $script:toastOk = $true
} catch { $script:toastOk = $false }

$dir = Split-Path -Parent $MyInvocation.MyCommand.Path      # app files (scripts, assets)
. (Join-Path $dir 'sync-core.ps1')
# The app's words (i18n.ps1: T, TN, from the phone app's lang files; this file has none of its own). The language is
# the one chosen in Settings > General, '' = the system's: Windows' display language, or SAQME_LANG when set (tests,
# renders). Until the settings are read (below), the system's.
. (Join-Path $dir 'i18n.ps1')
function Get-SystemLanguage { return (Get-PickedLanguage '' $(if ($env:SAQME_LANG) { $env:SAQME_LANG } else { [Globalization.CultureInfo]::CurrentUICulture.Name })) }
function Set-WidgetLanguage([string]$choice) {
  # (the self-check, which setup also runs, finds controls by their English names whatever Windows' language; at its
  # end it draws every view in each language)
  if ($SmokeTest) { return (Set-AppLanguage 'en') }
  return (Set-AppLanguage $(if ($script:Langs -ccontains $choice) { $choice } else { Get-SystemLanguage }))
}
[void](Set-WidgetLanguage '')
# the data folder; the self-check never touches real lists (a temp folder without -DataDir, see Resolve-WidgetDataDir)
$where = Resolve-WidgetDataDir $DataDir -SmokeTest:$SmokeTest $dir $env:SAQME_DATA_DIR ([Environment]::GetFolderPath('ApplicationData')) ([IO.Path]::GetTempPath())
if ($where.Refused) { Write-Output "SMOKE FAIL: $($where.Refused)"; exit 2 }
$DataDir = $where.Dir
$script:smokeTemp = $where.Temp
if ($script:smokeTemp) { Write-Output "SMOKE DATA: no -DataDir given, so the self-check runs in a new temp folder, $DataDir (deleted afterwards)" }
# Started from inside another app's container (an AI assistant's shell in a Store app such as Claude Desktop), this
# process may see that app's private copy of AppData: its saves would land there, and could delete the real files
# (sync-core.ps1 Get-AppDataRedirect). Before anything touches the data folder the app starts again outside it,
# or, if that does not work, does not start. (The self-check, in a scratch folder, runs anywhere.)
if (-not $SmokeTest -and ((Test-InAppData $DataDir) -or (Test-InAppData $dir))) {
  $redirect = Get-AppDataRedirect
  if ($redirect) {
    $ps = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not $Relaunched -and (Start-OutsideContainer "`"$ps`" -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File `"$PSCommandPath`" -DataDir `"$DataDir`" -Relaunched")) {
      Write-Output "Started again outside $redirect (its private copy of AppData is not your real data folder)."
      exit 0
    }
    $why = "Saqme was started from inside another app ($redirect). Windows would keep its changes to your lists in that app's private copy of AppData instead of your real lists folder, so it does not start this way.`n`nStart Saqme from the Start menu."
    Write-Output "REFUSED: $why"
    # (a dialog for a person, in their language; a script that reads this output gets the line above instead)
    if (-not [Console]::IsOutputRedirected) { try { [void][System.Windows.MessageBox]::Show((T 'win.start.refused' @{ app = $redirect }), 'Saqme To Do', 'OK', 'Warning') } catch {} }
    exit 3
  }
}
if (-not (Test-Path -LiteralPath $DataDir)) { [void](New-Item -ItemType Directory -Path $DataDir -Force) }
$listsDir  = Join-Path $DataDir 'lists'
$orderFile = Join-Path $listsDir '.order'
$stateFile = Join-Path $listsDir '.state'
$posFile   = Join-Path $DataDir '.widget-pos'
$cfgFile   = Join-Path $DataDir '.widget-settings'
$syncDir   = Join-Path $DataDir 'sync'
$syncCfgFile = Join-Path $syncDir 'config.json'
$logoFile  = Join-Path $dir 'assets\saqme-glyph.png'
$iconFile  = Join-Path $dir 'assets\saqme.png'
$notifFile = Join-Path $listsDir '.notified'
$CI        = [Globalization.CultureInfo]::InvariantCulture
. (Join-Path $dir 'qr.ps1')
. (Join-Path $dir 'update-core.ps1')
# this version (release.json, from worker\package.json) and where it is installed: <install>\versions\<v>\ (setup.ps1);
# $null when it runs from a copy of the repository, which does not update itself (docs/setup.md, "Updating")
$script:Release = Get-AppRelease $dir
$InstallRoot = Get-InstallRoot $dir
# what starts the app (shortcuts, start with Windows, a restart): the launcher next to versions\ picks the current one
$Launcher = $(if ($InstallRoot -and (Test-Path -LiteralPath (Join-Path $InstallRoot 'start-widget.vbs'))) { Join-Path $InstallRoot 'start-widget.vbs' } else { Join-Path $dir 'start-widget.vbs' })
$script:startHidden = ($env:SAQME_START_HIDDEN -eq '1')   # the updater restarted an app whose window was hidden
Remove-Item Env:\SAQME_START_HIDDEN -ErrorAction SilentlyContinue

# one instance per user: a second start just shows the running one; setup.ps1 can ask it to quit.
# SAQME_INSTANCE (Local\SaqmeToDo.<something>) gives a test copy a name of its own (setup's sandbox).
$instance = $(if ($SmokeTest) { "Local\SaqmeToDo.Smoke.$PID" } elseif ($env:SAQME_INSTANCE -match '^Local\\SaqmeToDo\.[\w.-]+$') { $env:SAQME_INSTANCE } else { 'Local\SaqmeToDo' })
$showEvt = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, "$instance.Show")
$quitEvt = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, "$instance.Quit")
$mutex = New-Object System.Threading.Mutex($false, "$instance.Instance")
try { $got = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $got = $true }
if (-not $got) {
  # already running: ask that instance to show itself, and hand it the saqme:// link this start came with (an
  # invite to a shared list: start-widget.vbs puts it in SAQME_OPEN_URL; the running app asks before it joins)
  if ($env:SAQME_OPEN_URL -and -not $SmokeTest) { try { [IO.File]::WriteAllText((Join-Path $DataDir '.open-url'), $env:SAQME_OPEN_URL) } catch {} }
  [void]$showEvt.Set(); exit
}
$script:mutexHeld = $true
$script:pendingUrl = $env:SAQME_OPEN_URL   # (handled once the window is up)
Remove-Item Env:\SAQME_OPEN_URL -ErrorAction SilentlyContinue   # not for the programs this app starts

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
function Write-Utf8([string]$path, [string]$text) { Assert-RealAppData $path; [IO.File]::WriteAllText($path, $text, $Utf8NoBom) }
function Read-Lines([string]$path) {
  if (Test-Path -LiteralPath $path) { try { return [IO.File]::ReadAllLines($path, [Text.Encoding]::UTF8) } catch {} }
  return @()
}

# ---------------------------------------------------------------- first run / migration
if (-not (Test-Path -LiteralPath $listsDir)) { [void](New-Item -ItemType Directory -Path $listsDir) }
if (-not (Get-ChildItem -LiteralPath $listsDir -Filter *.md -File)) {
  $old = Join-Path $DataDir 'todo.md'
  if (Test-Path -LiteralPath $old) { Move-Item -LiteralPath $old -Destination (Join-Path $listsDir 'General.md') }
  else { Write-Utf8 (Join-Path $listsDir 'General.md') '' }
  if (-not (Test-Path -LiteralPath $orderFile)) { Write-Utf8 $orderFile "General`n" }
}

# a copy of the lists, each time the app starts (only when they changed since the last one: sync-core.ps1 New-ListsBackup)
[void](New-ListsBackup $DataDir 'start')

# ---------------------------------------------------------------- settings + open/closed state
$script:cfg = @{ showCompleted = '0'; active = ''; width = ''; height = ''; theme = 'auto'; notifyAt = '10:00'; autoUpdate = '1'; updatedSeen = ''; lang = '' }
foreach ($l in (Read-Lines $cfgFile)) { if ($l -match '^(\w+)=(.*)$') { $script:cfg[$matches[1]] = $matches[2] } }
function Save-Settings {
  $t = ($script:cfg.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join "`n"
  try { Write-Utf8 $cfgFile ($t + "`n") } catch {}
}
$script:openState = @{}
# keys: task id (current) or "project<TAB>text" (written by older versions, still honoured)
foreach ($l in (Read-Lines $stateFile)) {
  $p = $l.Split("`t")
  if ($p.Count -eq 3) { $script:openState["$($p[0])`t$($p[1])"] = $p[2] }
  elseif ($p.Count -eq 2) { $script:openState[$p[0]] = $p[1] }
}
function Save-State {
  $t = ($script:openState.GetEnumerator() | ForEach-Object { "$($_.Key)`t$($_.Value)" }) -join "`n"
  try { Write-Utf8 $stateFile ($t + "`n") } catch {}
}

# ---------------------------------------------------------------- theme + type (shared with the phone app)
# $Tokens and $Themes come from tokens.ps1, generated from design/tokens.json (docs/design.md)
. (Join-Path $dir 'tokens.ps1')
. (Join-Path $dir 'rules.ps1')
# the language chosen in Settings > General ('' = the system's; Set-Language changes it while the app runs)
if (-not ($script:Langs -ccontains $script:cfg.lang)) { $script:cfg.lang = '' }
[void](Set-WidgetLanguage $script:cfg.lang)
# Words that tables and controls built once take (Settings' page names, the shortcuts, the header's buttons, the tray
# menu, ...): each block that sets them is registered here and runs at once, and again when the language changes
# (Update-Words). Everything else asks T when it is drawn.
$script:wordBlocks = New-Object System.Collections.ArrayList
function Register-Words([scriptblock]$block) { [void]$script:wordBlocks.Add($block); & $block }
function Update-Words { foreach ($b in @($script:wordBlocks)) { & $b } }
# a date or time for people: English as the app always wrote it (the invariant culture's English names, as Due-Label),
# the other languages in their own culture (German puts a dot after the day: "17. Okt")
function Format-UiDate([datetime]$d, [string]$fmt) {
  if ($script:Lang -ceq 'en' -or -not $script:LangCulture) { return $d.ToString($fmt, $CI) }
  if ($script:Lang -ceq 'de') { $fmt = $fmt.Replace('d MMM', 'd. MMM') }
  return $d.ToString($fmt, $script:LangCulture)
}
. (Join-Path $dir 'claude-desktop.ps1')
$TypeSize = @{}; foreach ($k in $Tokens.Type.Keys) { $TypeSize[$k] = [double]$Tokens.Type[$k].Size }
function Resolve-Theme([string]$pref) {
  if ($pref -eq 'light' -or $pref -eq 'dark') { return $pref }
  try {
    $v = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme
    if ($v -eq 1) { return 'light' }
  } catch {}
  return 'dark'
}
if (@('dark', 'light', 'auto') -notcontains $script:cfg.theme) { $script:cfg.theme = 'auto' }

$MDL2 = New-Object System.Windows.Media.FontFamily('Segoe MDL2 Assets')
# the phone app's typeface (FiraGO), loaded from the bundled files; Segoe UI if they are missing
function Get-UiFont {
  foreach ($fd in @((Join-Path $dir 'fonts'), (Join-Path $dir '..\worker\public\fonts'))) {
    if (-not (Test-Path -LiteralPath (Join-Path $fd $Tokens.Font.Files[0]))) { continue }
    try {
      $uri = New-Object Uri(((Resolve-Path -LiteralPath $fd).ProviderPath.TrimEnd('\') + '\'))
      $found = @([System.Windows.Media.Fonts]::GetFontFamilies($uri) | Where-Object { $_.Source -like "*#$($Tokens.Font.Family)" })
      if ($found.Count) {
        $script:FontSource = $uri.AbsoluteUri + '#' + $Tokens.Font.Family + ', ' + $Tokens.Font.Fallback   # for the XAML styles
        return New-Object System.Windows.Media.FontFamily($uri, "./#$($Tokens.Font.Family), $($Tokens.Font.Fallback)")
      }
    } catch {}
  }
  $script:FontSource = $Tokens.Font.Fallback
  return New-Object System.Windows.Media.FontFamily($Tokens.Font.Fallback)
}
$UI = Get-UiFont
function Set-Tabular($tb) { [System.Windows.Documents.Typography]::SetNumeralAlignment($tb, [System.Windows.FontNumeralAlignment]::Tabular) }

# ---------------------------------------------------------------- accessibility (a11y.cs, docs/accessibility.md)
# Compiled once with the .NET Framework's own compiler into cache\, then loaded from there (fast). If that fails
# for any reason the widget still runs, with plain Borders (mouse and shortcuts work, screen readers see less).
function Import-A11y {
  if ('Saqme.AccessibleBorder' -as [type]) { return $true }
  try {
    Add-Type -AssemblyName UIAutomationProvider, UIAutomationTypes
    $src = [IO.File]::ReadAllText((Join-Path $dir 'a11y.cs'))
    $sha = [Security.Cryptography.SHA256]::Create()
    $hash = -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($src))[0..7] | ForEach-Object { $_.ToString('x2') })
    $refs = @([System.Windows.Controls.Border].Assembly.Location, [System.Windows.UIElement].Assembly.Location, [System.Windows.DependencyObject].Assembly.Location,
              [System.Windows.Automation.Provider.IInvokeProvider].Assembly.Location, [System.Windows.Automation.AutomationElementIdentifiers].Assembly.Location,
              [System.Xaml.XamlType].Assembly.Location)
    foreach ($cache in @((Join-Path $dir 'cache'), (Join-Path ([IO.Path]::GetTempPath()) 'saqme-cache'))) {
      $dll = Join-Path $cache "a11y-$hash.dll"
      try {
        if (-not (Test-Path -LiteralPath $dll)) {
          [void](New-Item -ItemType Directory -Path $cache -Force)
          Add-Type -TypeDefinition $src -ReferencedAssemblies $refs -OutputAssembly $dll -OutputType Library -ErrorAction Stop
        }
        Add-Type -Path $dll -ErrorAction Stop
        # builds from earlier versions of a11y.cs are not needed any more
        Get-ChildItem -LiteralPath $cache -Filter 'a11y-*.dll' -ErrorAction SilentlyContinue | Where-Object { $_.FullName -ne $dll } | Remove-Item -Force -ErrorAction SilentlyContinue
        return $true
      } catch {}
    }
    Add-Type -TypeDefinition $src -ReferencedAssemblies $refs -ErrorAction Stop   # in memory
    return $true
  } catch { return $false }
}
$script:HasA11y = Import-A11y

# A Border that is also a control for keyboards and screen readers; Activate runs on Enter / Space and when
# UI Automation (Narrator) invokes, selects or toggles it. Mouse handlers are added by the caller as before.
#   role: button | listitem | tab | toggle | radio | link
function New-Control([string]$role, [string]$name, [string]$help = '', [scriptblock]$onActivate = $null) {
  if ($script:HasA11y) {
    $b = New-Object Saqme.AccessibleBorder
    $b.Role = $role
    if ($role -eq 'listitem') { $b.ActivateOnKeys = $false }
    if ($role -eq 'none') { $b.Focusable = $false; $b.ActivateOnKeys = $false }
    if ($onActivate) { $b.Add_Activate($onActivate) }
    $b.FocusVisualStyle = $script:FocusRing
  } else { $b = New-Object System.Windows.Controls.Border }
  Set-Name $b $name $help
  return $b
}
# Press feedback (a11y.cs, docs/design.md "Motion"): while the mouse button is down on it, a control shrinks a little
# ($scale, e.g. 0.92 for an icon) and/or tints ($brush, a row: rows only tint). Plain Borders (no a11y.cs) have none.
function Set-Press($el, [double]$scale = 1, $brush = $null) {
  if (-not $script:HasA11y -or $el -isnot [Saqme.AccessibleBorder]) { return }
  $el.PressScale = $scale
  if ($brush) { $el.PressBrush = $brush }
}
# Wraps a purely visual element (a placeholder over a text box, an icon) so screen readers skip it; keeps its
# place in a Grid. The text box or button next to it carries the words.
function Hide-Decoration($el) {
  if (-not $script:HasA11y) { return $el }
  $d = New-Control 'none' ''
  foreach ($p in 'Margin', 'HorizontalAlignment', 'VerticalAlignment', 'IsHitTestVisible') { $d.$p = $el.$p }
  [System.Windows.Controls.Grid]::SetColumn($d, [System.Windows.Controls.Grid]::GetColumn($el)); [System.Windows.Controls.Grid]::SetRow($d, [System.Windows.Controls.Grid]::GetRow($el))
  $el.Margin = '0'
  $d.Child = $el
  return $d
}
function Set-Name($el, [string]$name, [string]$help = '') {
  [System.Windows.Automation.AutomationProperties]::SetName($el, $name)
  if ($help) { [System.Windows.Automation.AutomationProperties]::SetHelpText($el, $help) }
}
function New-AccessibleList([string]$role, [string]$name) {
  $p = $(if ($script:HasA11y) { $x = New-Object Saqme.AccessiblePanel; $x.Role = $role; $x } else { New-Object System.Windows.Controls.StackPanel })
  Set-Name $p $name
  return $p
}
function Brush([string]$hex) {
  $b = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString($hex))
  $b.Freeze(); return $b
}
function G([int]$code) { return [string][char]$code }

function St([string]$m) {
  foreach ($s in $script:Statuses) { if ($s.Mark -eq $m) { return $s } }
  return $script:Statuses[0]
}
# 0 = active, 1 = postponed, 2 = closed (done / rejected / abandoned)
function Rank([string]$m) { if ($m -eq 'x' -or $m -eq '-' -or $m -eq '~') { return 2 } elseif ($m -eq '>') { return 1 } else { return 0 } }

# styles for menus, tooltips and the scrollbar (popups otherwise use the plain Windows look)
$script:stylesTemplate = @'
<ResourceDictionary xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
  <Style TargetType="ContextMenu">
    <Setter Property="HasDropShadow" Value="False"/>
    <Setter Property="SnapsToDevicePixels" Value="True"/>
    <Setter Property="Template">
      <Setter.Value>
        <ControlTemplate TargetType="ContextMenu">
          <Grid>
            <Border Margin="0,0,10,10" Background="{MenuBg}" CornerRadius="10" IsHitTestVisible="False">
              <Border.Effect><DropShadowEffect BlurRadius="14" ShadowDepth="3" Opacity="0.3"/></Border.Effect>
            </Border>
            <Border Margin="0,0,10,10" Background="{MenuBg}" BorderBrush="{Edge}" BorderThickness="1" CornerRadius="10" Padding="4">
              <StackPanel IsItemsHost="True" KeyboardNavigation.DirectionalNavigation="Cycle"/>
            </Border>
          </Grid>
        </ControlTemplate>
      </Setter.Value>
    </Setter>
  </Style>
  <Style TargetType="MenuItem">
    <Setter Property="FontFamily" Value="{Font}"/>
    <Setter Property="FontSize" Value="{LabelSize}"/>
    <Setter Property="Foreground" Value="{Ink}"/>
    <Setter Property="Cursor" Value="Hand"/>
    <Setter Property="Template">
      <Setter.Value>
        <ControlTemplate TargetType="MenuItem">
          <Border x:Name="bd" Background="Transparent" CornerRadius="7" Padding="12,7,20,7" MinWidth="160">
            <ContentPresenter ContentSource="Header" RecognizesAccessKey="False" VerticalAlignment="Center"/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsHighlighted" Value="True">
              <Setter TargetName="bd" Property="Background" Value="{MenuHover}"/>
            </Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value>
    </Setter>
  </Style>
  <Style TargetType="Separator">
    <Setter Property="Template">
      <Setter.Value>
        <ControlTemplate TargetType="Separator">
          <Border Height="1" Background="{Line}" Margin="8,4"/>
        </ControlTemplate>
      </Setter.Value>
    </Setter>
  </Style>
  <Style TargetType="ToolTip">
    <Setter Property="Template">
      <Setter.Value>
        <ControlTemplate TargetType="ToolTip">
          <Border Background="{TipBg}" CornerRadius="5" Padding="8,4" Margin="0,0,6,6">
            <ContentPresenter TextElement.Foreground="{TipFg}" TextElement.FontSize="{SmallSize}"
                              TextElement.FontFamily="{Font}"/>
          </Border>
        </ControlTemplate>
      </Setter.Value>
    </Setter>
  </Style>
  <Style TargetType="ScrollBar">
    <Setter Property="Width" Value="6"/>
    <Setter Property="MinWidth" Value="6"/>
    <Setter Property="Template">
      <Setter.Value>
        <ControlTemplate TargetType="ScrollBar">
          <Track x:Name="PART_Track" IsDirectionReversed="True">
            <Track.Thumb>
              <Thumb>
                <Thumb.Template>
                  <ControlTemplate TargetType="Thumb">
                    <Border Background="{Thumb}" CornerRadius="3"/>
                  </ControlTemplate>
                </Thumb.Template>
              </Thumb>
            </Track.Thumb>
          </Track>
        </ControlTemplate>
      </Setter.Value>
    </Setter>
  </Style>
</ResourceDictionary>
'@

# The focus ring is for the keyboard only. WPF draws a control's focus visual after keys (and after every focus change
# when Windows' "Underline access keys" is on); the ring is visible only while this element is, which follows the last
# kind of input (Set-InputKind): a click or a tap never leaves a ring, also not on focus the app moves after it.
$script:ringCue = New-Object System.Windows.Controls.Border
$script:ringCue.Visibility = 'Hidden'   # (until a key is pressed)
function Set-InputKind([string]$kind) {
  $v = $(if ($kind -eq 'keys') { 'Visible' } else { 'Hidden' })
  if ($script:ringCue.Visibility -ne $v) { $script:ringCue.Visibility = $v }
}
$script:ModKeys = @('LeftShift', 'RightShift', 'LeftCtrl', 'RightCtrl', 'LeftAlt', 'RightAlt', 'LWin', 'RWin', 'CapsLock', 'System')
function Watch-KeyInput($e) {
  $k = [string]$(if ($e.Key -eq 'System') { $e.SystemKey } else { $e.Key })
  if ($script:ModKeys -contains $k) { return }
  # typing in a text box is not moving around (Tab and Esc are)
  if ($e.OriginalSource -is [System.Windows.Controls.TextBox] -and $k -ne 'Tab' -and $k -ne 'Escape') { return }
  Set-InputKind 'keys'
}

# everything colour-dependent is (re)built here; Apply-Theme also repaints the window live
function Set-Palette([string]$name) {
  $script:themeName = $name
  $script:T = $Themes[$name]
  $T = $script:T
  # (Key: the status' name is T "status.<Key>", the phone app's model.js STATUSES[].key; Update-Words renames them)
  $script:Statuses = @(
    [pscustomobject]@{ Mark=' '; Key='todo';  Name=(T 'status.todo');  Chip='#00000000';    Edge=$T.S_todo_edge;  Text=$T.S_todo_text;  Glyph='';           Strike=$false; Half=$false; Italic=$false }
    [pscustomobject]@{ Mark='/'; Key='prog';  Name=(T 'status.prog');  Chip=$T.S_prog_chip; Edge=$T.S_prog_chip;  Text=$T.S_prog_text;  Glyph='';           Strike=$false; Half=$true;  Italic=$false }
    [pscustomobject]@{ Mark='x'; Key='done';  Name=(T 'status.done');  Chip=$T.S_done_chip; Edge=$T.S_done_chip;  Text=$T.S_done_text;  Glyph=(G 0xE73E); GlyphInk=$T.S_done_glyph;  Strike=$true;  Half=$false; Italic=$false }
    [pscustomobject]@{ Mark='>'; Key='post';  Name=(T 'status.post');  Chip=$T.S_post_chip; Edge=$T.S_post_chip;  Text=$T.S_post_text;  Glyph=(G 0xE823); GlyphInk=$T.S_post_glyph;  Strike=$false; Half=$false; Italic=$true  }
    [pscustomobject]@{ Mark='!'; Key='block'; Name=(T 'status.block'); Chip=$T.S_block_chip; Edge=$T.S_block_chip; Text=$T.S_block_text; Glyph=(G 0xE8C9); GlyphInk=$T.S_block_glyph; Strike=$false; Half=$false; Italic=$false }
    [pscustomobject]@{ Mark='-'; Key='rej';   Name=(T 'status.rej');   Chip=$T.S_rej_chip;  Edge=$T.S_rej_chip;   Text=$T.S_rej_text;   Glyph=(G 0xE711); GlyphInk=$T.S_rej_glyph;   Strike=$true;  Half=$false; Italic=$false }
    [pscustomobject]@{ Mark='~'; Key='aband'; Name=(T 'status.aband'); Chip=$T.S_aband_chip; Edge=$T.S_aband_chip; Text=$T.S_aband_text; Glyph=(G 0xE738); GlyphInk=$T.S_aband_glyph; Strike=$true;  Half=$false; Italic=$true  }
  )

  foreach ($pair in @(
      @('Card','Card'), @('StripBg','Strip'), @('Edge','Edge'), @('Hover','Hover'), @('TabHover','TabHover'), @('TabInk','TabInk'),
      @('Ink','Ink'), @('Faint','Faint'), @('Line','Line'), @('Accent','Accent'), @('NoteBg','NoteBg'), @('NoteInk','NoteInk'),
      @('MenuBg','MenuBg'), @('MenuHover','MenuHover'), @('Red','Red'), @('RedSoft','RedSoft'), @('Amber','Amber'),
      @('AmberSoft','AmberSoft'), @('CloseHover','CloseHover'), @('CloseGlyph','CloseGlyph'), @('Paper','Paper'), @('Selected','Selected'), @('ButtonBg','ButtonBg'),
      @('OnAccent','OnAccent'), @('Closed','Closed'),
      @('GroupBg','Group'), @('GroupHover','GroupHover'), @('GroupPress','GroupPress'), @('GroupSel','GroupSel'), @('GroupLine','GroupLine'))) {
    Set-Variable -Scope Script -Name $pair[0] -Value (Brush $T[$pair[1]])
  }
  $script:Clear = [System.Windows.Media.Brushes]::Transparent
  $x = $script:stylesTemplate
  foreach ($k in 'MenuBg', 'Edge', 'Ink', 'MenuHover', 'Line', 'TipBg', 'TipFg', 'Thumb') { $x = $x.Replace("{$k}", $T[$k]) }
  $x = $x.Replace('{Font}', [System.Security.SecurityElement]::Escape($script:FontSource)).Replace('{LabelSize}', [string]$TypeSize.label).Replace('{SmallSize}', [string]$TypeSize.small)
  $script:Styles = [Windows.Markup.XamlReader]::Parse($x)
  # keyboard focus ring for the widget's own controls: 2 px violet, drawn only for keyboard focus (its Visibility is
  # the ring cue's, above)
  $ring = New-Object System.Windows.FrameworkElementFactory([System.Windows.Shapes.Rectangle])
  $ring.SetValue([System.Windows.Shapes.Shape]::StrokeProperty, (Brush $T.Accent))
  $ring.SetValue([System.Windows.Shapes.Shape]::StrokeThicknessProperty, [double]2)
  $ring.SetValue([System.Windows.Shapes.Rectangle]::RadiusXProperty, [double]6)
  $ring.SetValue([System.Windows.Shapes.Rectangle]::RadiusYProperty, [double]6)
  $ring.SetValue([System.Windows.FrameworkElement]::MarginProperty, (New-Object System.Windows.Thickness(-1)))
  $ring.SetValue([System.Windows.UIElement]::SnapsToDevicePixelsProperty, $true)
  $cue = New-Object System.Windows.Data.Binding('Visibility'); $cue.Source = $script:ringCue
  $ring.SetBinding([System.Windows.UIElement]::VisibilityProperty, $cue)
  $tpl = New-Object System.Windows.Controls.ControlTemplate; $tpl.VisualTree = $ring
  $script:FocusRing = New-Object System.Windows.Style
  $script:FocusRing.Setters.Add((New-Object System.Windows.Setter([System.Windows.Controls.Control]::TemplateProperty, $tpl)))
}
Set-Palette (Resolve-Theme $script:cfg.theme)

function Apply-Theme([string]$name) {
  if ($name -eq $script:themeName) { Render; return }
  Commit-Edit
  Set-Palette $name
  foreach ($k in @($w.Resources.Keys)) { $w.Resources.Remove($k) }
  foreach ($k in $script:Styles.Keys) { $w.Resources[$k] = $script:Styles[$k] }
  $outer.Background = $Card; $outer.BorderBrush = $Edge
  $strip.Background = $StripBg; $strip.BorderBrush = $Line
  $countText.Foreground = $Faint
  foreach ($b in @($menuBtn, $minBtn, $maxBtn, $clsBtn)) { $b.Child.Foreground = $TabInk }
  $addBorder.Background = $GroupBg; $addBox.Foreground = $Ink; $addBox.CaretBrush = $Accent
  $ph.Foreground = $Accent; $phText.Foreground = $Faint
  $conflictBadge.Background = $AmberSoft; $cbText.Foreground = $Amber
  if ($notice) { Update-NoticeColors }   # (defined further down; not yet at the first theme)
  [void](Update-SyncIndicator -Force)
  try {
    $cms.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#' + $T.MenuBg.Substring(3))
    $cms.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#' + $T.Ink.Substring(3))
  } catch {}
  Render
}
function New-Menu {
  $m = New-Object System.Windows.Controls.ContextMenu
  $m.Style = $script:Styles[[System.Windows.Controls.ContextMenu]]
  return $m
}
function New-MenuItem($header) {
  $mi = New-Object System.Windows.Controls.MenuItem
  $mi.Style = $script:Styles[[System.Windows.Controls.MenuItem]]
  $mi.Header = $header
  return $mi
}
function New-Separator {
  $s = New-Object System.Windows.Controls.Separator
  $s.Style = $script:Styles[[System.Windows.Controls.Separator]]
  return $s
}

# ---------------------------------------------------------------- projects
function Proj-Path([string]$name) { return (Join-Path $listsDir "$name.md") }
function Get-ProjectNames {
  $files = @(Get-ChildItem -LiteralPath $listsDir -Filter *.md -File | ForEach-Object { $_.BaseName } | Where-Object { -not $script:leaving.ContainsKey($_) })
  $order = @(Read-Lines $orderFile | Where-Object { $_ -and ($files -contains $_) } | Select-Object -Unique)
  $rest  = @($files | Where-Object { $order -notcontains $_ } | Sort-Object)
  return @($order + $rest)
}

# ---------------------------------------------------------------- shared lists (docs/sync.md, "Shared lists")
# A list someone shares with this PC is a file like any other, bound in lists\.remotes.json to its owner's server
# (sync-core.ps1 Read-ShareBindings; the sync loop keeps it in step, and makes every change to the bindings). With
# view access it is read-only here. Lists of this PC that others have come from the sync loop (SharedByMe).
$script:bindings = @(); $script:bindSig = $null; $script:leaving = @{}; $script:readOnly = $false
function Update-Bindings {
  $p = Join-Path $listsDir '.remotes.json'
  $sig = $(try { [string](Get-Item -LiteralPath $p -ErrorAction Stop).LastWriteTimeUtc.Ticks } catch { '' })
  if ($sig -eq $script:bindSig) { return }
  $script:bindSig = $sig
  $script:bindings = @((Read-ShareBindings $listsDir) | Where-Object { -not $_['left'] })
}
function Get-ShareOf([string]$name) {
  foreach ($b in $script:bindings) { if ([string]$b['file'] -eq $name) { return $b } }
  return $null
}
function Test-SharedByMe([string]$name) { return [bool]($script:sync -and $script:sync.SharedByMe -and $script:sync.SharedByMe.ContainsKey($name)) }
function Update-ReadOnly {
  Update-Bindings
  $b = Get-ShareOf $script:proj
  $script:readOnly = [bool]($b -and [string]$b['access'] -ne 'edit')
}
function Get-ShareHost($b) { try { return ([Uri][string]$b['server']).Host } catch { return [string]$b['server'] } }
Register-Words {
  # @(label, what it means, the label inside a sentence: "from nuca.workers.dev, can edit")
  $script:AccessText = @{
    edit = @((T 'win.share.canEdit'), (T 'win.share.canEditHelp'), (T 'win.share.canEditInline'))
    view = @((T 'win.share.canView'), (T 'win.share.canViewHelp'), (T 'win.share.canViewInline'))
  }
  $script:ShareNeedsSync = T 'win.share.needsSync'
  $script:WorkerTooOld = T 'win.share.workerTooOld'
}
# a Worker below this API has no shared lists (worker/src/version.js SHARING_API; the phone app's store.js says the same)
$script:SharingApi = 2
# from this API on the Worker can update itself, given a token (worker/src/version.js SELF_UPDATE_API; store.js too)
$script:SelfUpdateApi = 4
# from this API on the Worker has the AI connector (worker/src/version.js CONNECTOR_API; store.js too)
$script:ConnectorApi = 5
function Save-Order($names) { try { Write-Utf8 $orderFile ((@($names) -join "`n") + "`n") } catch {} }
function Open-Count([string]$name) {
  $n = 0
  foreach ($l in (Read-Lines (Proj-Path $name))) { if ($l -match '^\s*[-*]\s+\[[ /!]\]\s*\S') { $n++ } }
  return $n
}
function Tab-Signature {
  $parts = @(Get-ChildItem -LiteralPath $listsDir -Filter *.md -File | ForEach-Object { "$($_.Name):$($_.LastWriteTimeUtc.Ticks)" })
  foreach ($f in @($orderFile, (Join-Path $listsDir '.remotes.json'))) { if (Test-Path -LiteralPath $f) { $parts += (Get-Item -LiteralPath $f).LastWriteTimeUtc.Ticks } }
  $parts += Tab-Extras
  return ($parts -join '|')
}
# what the tabs show besides the files (the end of Tab-Signature, cheap enough for every few ticks)
function Tab-Extras {
  $x = (Get-Date).ToString('yyyy-MM-dd')   # (what is due today changes at midnight)
  if ($script:sync -and $script:sync.SharedByMe) { $x += '|' + ((@($script:sync.SharedByMe.Keys) | Sort-Object) -join ',') }   # badges of lists shared by this PC
  return $x
}

# ---------------------------------------------------------------- row geometry
# A task row: [2 px selection edge][drag handle][chevron][status chip][gap][text ...][deadline etc.]. The handle
# and chevron columns are their click targets; the empty space around them is what was trimmed (BUGS #9).
# Everything that lines up with the rows (notes, hairlines, section headings, the add line) is derived from
# these, measured from the left edge of the card the rows sit in.
$RowGripW = 13   # six dots, 7 px wide, 3 px on each side
$RowChevW = 16   # an 8 pt chevron with room to click it
$RowChipX = $RowGripW + $RowChevW                    # where the chip column starts (after the 2 px edge)
$RowTextX = 2 + $RowChipX + 17 + $Tokens.Row.chipGap   # where the text starts: edge, columns, chip, gap
# the cards of a grouped list (docs/design.md, "Grouped lists"): inset from the window, rounded, spaced apart
$CardInset = $Tokens.Card.inset     # window edge to card
$CardPad = $Tokens.Card.padding     # card edge to a row's text (rows without an icon)
$CardGap = $Tokens.Card.gap         # between two cards (or a footnote and the next card)
$CardRadius = $Tokens.Radius.card
$RowMinH = $Tokens.Card.rowMin      # a Settings row

# ---------------------------------------------------------------- model
# parsing / writing is shared with the sync engine (sync-core.ps1: Read-Items, ConvertTo-MarkdownText)
$script:items = New-Object System.Collections.ArrayList
function New-Task([int]$level, [string]$mark, [string]$text) {
  $t = New-TaskItem $level $mark $text
  if (-not $t.Id) { $t.Id = New-SaqmeId }
  return $t
}
# text -> id per project from the last load: an editor that drops the ^id markers gets the same ids back
$script:knownIds = @{}
# The open list from disk, with ids added where lines lack them. $null when it cannot be loaded safely right
# now: another program holds it, or (-Settle) changed it in the last 1.5 s and may still be writing it (the
# sync engine waits the same), or the ids could not be written back onto exactly what was read. Callers keep
# what they have, or show the list as busy (Use-Loaded), and try again on the next tick.
function Load-Items([switch]$Settle) {
  if (-not (Test-Path -LiteralPath $script:todo)) { return ,(New-Object System.Collections.ArrayList) }
  if ($Settle) {
    try { $age = ([DateTime]::UtcNow - [IO.File]::GetLastWriteTimeUtc($script:todo)).TotalMilliseconds } catch { return $null }
    if ($age -ge 0 -and $age -lt 1500) { return $null }
  }
  $text = Read-TextFile $script:todo
  if ($null -eq $text) { return $null }
  $list = Read-Items $text
  $eol = Get-TextEol $text   # written back with the line endings it has
  if (Set-MissingIds $list $script:knownIds[$script:proj] $null) {
    $stamped = ConvertTo-MarkdownText $list 0 $eol
    try { if (-not (Write-TextFileIfUnchanged $script:todo $stamped $text)) { return $null } } catch { return $null }
    $text = $stamped
  }
  $script:eol = $eol
  $script:loadedText = $text   # what the in-memory list is based on (Save-Items merges if the file moved on)
  $map = New-TextMap
  foreach ($it in $list) { if ($it.Kind -eq 'task' -and $it.Text) { $map[$it.Text] = $it.Id } }
  $script:knownIds[$script:proj] = $map
  return ,$list
}

# shows a freshly loaded list, or "busy" when it could not be loaded (Load-Items); $true when loaded
function Use-Loaded($loaded) {
  if ($null -eq $loaded) {
    if (-not $script:listBusy) { $script:items = New-Object System.Collections.ArrayList; $script:listBusy = $true; $script:loadedText = $null }
    return $false
  }
  $script:items = $loaded; $script:listBusy = $false; $script:allowRemove.Clear()
  try { $script:lastWrite = (Get-Item -LiteralPath $script:todo).LastWriteTimeUtc } catch {}
  return $true
}

# The list could not be written this moment (another program holds it, or changed it while we saved): the
# edit stays in memory and the timer saves it, merged with that program's version, as soon as it can.
function Defer-Save([string]$why = '') {
  if (-not $script:saveFailed) { $script:saveFailedSince = Get-Date }
  $script:saveFailed = $true
  if (-not $script:saveWarned -and ((Get-Date) - $script:saveFailedSince).TotalSeconds -ge 5) {
    $script:saveWarned = $true
    Show-Toast 'Saqme To Do' $(if ($why) { T 'win.toast.busyWhy' @{ list = $script:proj; why = $why } } else { T 'win.toast.busy' @{ list = $script:proj } }) $script:proj
  }
}

# a save that keeps failing must not lose the edits when the list is closed (quit, another tab): a copy goes
# to lists\.recovery (ignored by sync), and the user is told where
function Save-Recovery {
  try {
    $dir = Join-Path $listsDir '.recovery'
    if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir) }
    $name = '{0}-{1}.md' -f $script:proj, (Get-Date -Format 'yyyyMMdd-HHmmss')
    Write-TextFileAtomic (Join-Path $dir $name) (ConvertTo-MarkdownText $script:items 0 "`n")
    Show-Toast 'Saqme To Do' (T 'win.toast.recovered' @{ list = $script:proj; file = "lists\.recovery\$name" }) $script:proj
  } catch {}
  $script:saveFailed = $false; $script:saveWarned = $false
}

function Save-Items {
  if ($script:listBusy) { return }   # nothing of this list is loaded: never write over it
  if ($script:readOnly) {
    # a view-only shared list: nothing is written, the list is shown as it is on disk (the controls that change
    # things are not there; this catches anything that slips through)
    $script:allowRemove.Clear(); $script:undoExtra = $null
    [void](Use-Loaded (Load-Items)); Render
    Show-Notice (T 'win.notice.viewOnly' @{ list = $script:proj })
    return
  }
  $text = ConvertTo-MarkdownText $script:items 0 $(if ($script:eol) { $script:eol } else { "`n" })
  if (-not (Test-Path -LiteralPath $script:todo)) {
    # the open list was renamed outside the app meanwhile: follow it instead of re-creating the old file
    $ids = @{}; foreach ($it in $script:items) { if ($it.Kind -eq 'task' -and $it.Id) { $ids[$it.Id] = $true } }
    $moved = $(if ($ids.Count) { Find-ListWithIds $listsDir $ids $script:proj } else { $null })
    if ($moved) { $script:proj = $moved; $script:todo = Proj-Path $moved; $script:cfg.active = $moved; Save-Settings }
  }
  $exists = Test-Path -LiteralPath $script:todo
  $disk = $(if ($exists) { Read-TextFile $script:todo } else { $null })
  if ($exists -and $null -eq $disk) { Defer-Save; return }   # another program holds it: never write blind
  $merged = $false
  if ($null -ne $disk -and $null -ne $script:loadedText -and $disk -cne $script:loadedText -and $disk -cne $text) {
    # changed on disk since we loaded it (an editor / AI assistant): replay our edits onto their version
    $text = Merge-ListText $script:loadedText $script:items $disk
    $merged = $true
  }
  # tasks leave a list only by an explicit delete or a move to another list: a save that would lose any other
  # is refused, so a bug can never turn into a delete that sync sends to every device
  $lost = Get-UnexplainedLoss $script:loadedText $disk $script:items $text $script:allowRemove
  if ($lost.Count) { Refuse-Save $lost; return }
  try {
    # only over what was just read and merged: if it changed again meanwhile, merge with that next time
    if (-not (Write-TextFileIfUnchanged $script:todo $text $disk)) { Defer-Save; return }
  } catch {
    Defer-Save $_.Exception.Message
    return
  }
  $script:saveFailed = $false; $script:saveWarned = $false
  if (-not $script:undoing -and $text -cne $disk) {
    # Ctrl+Z puts every file back as it was, as long as nothing else changed it meanwhile (Undo-Last)
    $files = @(@{ Path = $script:todo; Before = $disk; After = $text })
    if ($script:undoExtra) { $files += $script:undoExtra }
    [void]$script:undo.Add(@{ Proj = $script:proj; Files = $files })
    while ($script:undo.Count -gt 30) { $script:undo.RemoveAt(0) }
  }
  # what left the list by a delete here is expected to vanish: the sync never holds it back as lost (Add-LocalDiff)
  if ($script:sync -and $script:sync.Removed) { foreach ($id in $script:allowRemove) { $script:sync.Removed.Enqueue("task:$id") } }
  $script:undoExtra = $null; $script:allowRemove.Clear()
  $script:loadedText = $text
  if ($merged) { $script:items = Read-Items $text }
  try { $script:lastWrite = (Get-Item -LiteralPath $script:todo).LastWriteTimeUtc } catch {}
  Request-Sync
}
$script:saveFailed = $false; $script:saveWarned = $false; $script:saveFailedSince = Get-Date; $script:loadedText = $null; $script:openPopup = $null
$script:listBusy = $false
# ids that may leave the open list with the next save: explicit deletes, moves to another list, undo
$script:allowRemove = New-Object 'System.Collections.Generic.HashSet[string]'
$script:undo = New-Object System.Collections.ArrayList; $script:undoing = $false; $script:undoExtra = $null
$script:refusedSaves = 0

# Save-Items found that a change would make tasks disappear that nobody deleted (a bug, never what was asked
# for): nothing is written, the list is shown as it is on disk, and the user is told.
function Refuse-Save($lost) {
  $script:refusedSaves++
  $names = @((Read-Items $script:loadedText) | Where-Object { $_.Kind -eq 'task' -and $lost -contains $_.Id } | ForEach-Object { [string]$_.Text })
  $script:allowRemove.Clear(); $script:undoExtra = $null
  [void](Use-Loaded (Load-Items)); Render
  Show-Notice $(if ($names.Count -eq 1) { T 'win.notice.refusedOne' @{ task = $names[0] } } elseif ($names.Count) { TN 'win.notice.refusedN' $names.Count } else { T 'win.notice.refused' })
}
# a menu or popup holds references to task objects: never swap the list under it
function Test-PopupOpen { return ($null -ne $script:openPopup -and $script:openPopup.IsOpen) }
function Request-Sync { if ($script:sync) { [void]$script:sync.Wake.Set() } }

function Subtree-End([int]$i) {
  $L = $script:items[$i].Level; $j = $i + 1
  while ($j -lt $script:items.Count -and $script:items[$j].Kind -eq 'task' -and $script:items[$j].Level -gt $L) { $j++ }
  return $j
}
# An explicit delete (the delete button or menu, a task whose text was erased): the task and its subtasks leave
# the list and are kept in Recently deleted. The only way, besides a move to another list, that Save-Items
# lets tasks go.
function Remove-Subtree($it) {
  $i = $script:items.IndexOf($it); if ($i -lt 0) { return }
  $end = Subtree-End $i
  $block = $script:items.GetRange($i, $end - $i).ToArray()
  $parent = ''
  for ($k = $i - 1; $k -ge 0; $k--) { $p = $script:items[$k]; if ($p.Kind -eq 'task' -and $p.Level -lt $it.Level) { $parent = [string]$p.Id; break } }
  Add-DeletedEntry $block $parent $script:proj
  foreach ($b in $block) { if ($b.Id) { [void]$script:allowRemove.Add([string]$b.Id) } }
  $script:items.RemoveRange($i, $end - $i)
}
function Shift-Level($it, [int]$delta) {
  $i = $script:items.IndexOf($it); if ($i -lt 0) { return }
  if ($delta -gt 0) {
    $p = $i - 1
    if ($p -lt 0 -or $script:items[$p].Kind -ne 'task') { return }
    if ($it.Level -gt $script:items[$p].Level) { return }
  } elseif ($it.Level -eq 0) { return }
  $end = Subtree-End $i
  for ($k = $i; $k -lt $end; $k++) { $script:items[$k].Level += $delta }
}
function Add-Task([string]$text) {
  $pos = $script:items.Count
  for ($k = $script:items.Count - 1; $k -ge 0; $k--) { if ($script:items[$k].Kind -eq 'task') { $pos = $k + 1; break } }
  if ($pos -eq $script:items.Count) {
    while ($pos -gt 0 -and $script:items[$pos - 1].Kind -eq 'raw' -and $script:items[$pos - 1].Raw -match '^\s*$') { $pos-- }
  }
  $script:items.Insert($pos, (New-Task 0 ' ' $text))
  Save-Items; Render
}
function Add-Subtask($parent) {
  Commit-Edit
  if ($script:readOnly) { return }
  $i = $script:items.IndexOf($parent); if ($i -lt 0) { return }
  $end = Subtree-End $i
  $new = New-Task ($parent.Level + 1) ' ' ''
  $script:items.Insert($end, $new)
  $script:openState[(Open-Key $parent)] = '1'; Save-State
  Render
  Edit-Item $new
}

# ---------------------------------------------------------------- dates
# Parse-DueDate, Parse-Due, Due-Label, Get-DueTone, Get-Reminders: rules.ps1 (shared rules, tested with shared/fixtures)

# ---------------------------------------------------------------- UI pieces
function New-Chip($st, [double]$size) {
  $b = New-Object System.Windows.Controls.Border
  $b.Width = $size; $b.Height = $size
  $b.CornerRadius = New-Object System.Windows.CornerRadius($Tokens.Radius.chip)
  $b.BorderThickness = New-Object System.Windows.Thickness(1.5)
  $b.BorderBrush = Brush $st.Edge
  if ($st.Half) {
    $c  = [System.Windows.Media.ColorConverter]::ConvertFromString($st.Chip)
    $tr = [System.Windows.Media.Colors]::Transparent
    $lg = New-Object System.Windows.Media.LinearGradientBrush
    $lg.StartPoint = New-Object System.Windows.Point(0, 0)
    $lg.EndPoint   = New-Object System.Windows.Point(1, 0)
    $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop($c, 0)))
    $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop($c, 0.5)))
    $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop($tr, 0.5)))
    $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop($tr, 1)))
    $b.Background = $lg
  } else { $b.Background = Brush $st.Chip }
  if ($st.Glyph) {
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $st.Glyph; $t.FontFamily = $MDL2; $t.FontSize = [math]::Round($size * 0.55)
    $t.Foreground = $(if ($st.GlyphInk) { Brush $st.GlyphInk } else { $OnAccent }); $t.HorizontalAlignment = 'Center'; $t.VerticalAlignment = 'Center'
    $b.Child = $t
  }
  return $b
}

function New-IconButton([int]$code, [string]$tip, [scriptblock]$onActivate = $null) {
  $b = New-Control 'button' $tip '' $onActivate
  $t = New-Object System.Windows.Controls.TextBlock
  $t.Text = G $code; $t.FontFamily = $MDL2; $t.FontSize = 10.5; $t.Foreground = $Ink
  $b.Child = $t; $b.Margin = '3,0,0,0'; $b.Padding = '3'; $b.Cursor = 'Hand'; $b.ToolTip = $tip; $b.Background = $Clear
  $b.CornerRadius = New-Object System.Windows.CornerRadius($Tokens.Radius.chip); Set-Press $b 0.9 $GroupPress
  return $b
}

function Open-Key($it) { if ($it.Id) { return $it.Id } else { return "$($script:proj)`t$($it.Text)" } }
function Is-Open($node) {
  $k = Open-Key $node.Item
  if ($script:openState.ContainsKey($k)) { return ($script:openState[$k] -eq '1') }
  $legacy = "$($script:proj)`t$($node.Item.Text)"
  if ($script:openState.ContainsKey($legacy)) { return ($script:openState[$legacy] -eq '1') }
  return ($node.Kids.Count -gt 0)
}

function New-DuePill($it) {
  $d = [datetime]::ParseExact($it.Due, 'yyyy-MM-dd', $CI)
  $tone = Get-DueTone $it.Due $it.DueTime ((Rank $it.Mark) -eq 2)
  $over = ($tone -eq 'over')
  # (the label in the app's language, Get-DueText: i18n.ps1; English is rules.ps1's Due-Label)
  $label = (Get-DueText $d) + $(if ($it.DueTime) { ' ' + $it.DueTime } else { '' })
  $late = $over -and (Rank $it.Mark) -ne 2
  $b = New-Control 'button' $(if ($late) { T 'win.a11y.deadlineLate' @{ date = $label } } else { T 'win.a11y.deadline' @{ date = $label } }) (T 'win.a11y.changeDeadline') { param($s, $e) Show-DuePopup $s.Tag $s }
  [System.Windows.Input.KeyboardNavigation]::SetIsTabStop($b, $false)   # in the list, Ctrl+D does this
  $b.CornerRadius = New-Object System.Windows.CornerRadius($Tokens.Radius.control); $b.Padding = '0,1,0,1'; $b.Margin = '10,0,0,0'
  $b.Cursor = 'Hand'; $b.VerticalAlignment = 'Center'; $b.Tag = $it
  $b.ToolTip = T 'win.a11y.deadline' @{ date = (Get-DueLongText $d $it.DueTime) }
  $t = New-Object System.Windows.Controls.TextBlock
  $t.Text = $label; $t.FontFamily = $UI; $t.FontSize = $TypeSize.meta
  Set-Tabular $t
  $b.Background = $Clear; $t.Foreground = $Faint
  if ($tone -eq 'over' -or $tone -eq 'soon') {
    $b.Padding = '8,1,8,2'; $t.FontWeight = 'Medium'
    if ($over) { $b.Background = $RedSoft; $t.Foreground = $Red } else { $b.Background = $AmberSoft; $t.Foreground = $Amber }
  }
  $b.Child = $t; Set-Press $b 0.96
  $b.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; Show-DuePopup $s.Tag $s })
  return $b
}

function Toggle-RowOpen($chev) {
  Commit-Edit
  $script:openState[(Open-Key $chev.Tag.Item)] = $(if ($chev.Tag.Open) { '0' } else { '1' })
  Save-State; Render
}
# One phrase for a task: what it says, its status, deadline, subtasks (what a screen reader reads for the row)
function Row-Summary($node, $st) {
  $it = $node.Item
  $parts = New-Object System.Collections.ArrayList
  [void]$parts.Add($(if ($it.Text) { $it.Text } else { T 'win.a11y.untitled' })); [void]$parts.Add($st.Name)
  if ($it.Due) {
    try {
      $d = [datetime]::ParseExact($it.Due, 'yyyy-MM-dd', $CI)
      $late = (Get-DueTone $it.Due $it.DueTime ((Rank $it.Mark) -eq 2)) -eq 'over'
      # (English: "Friday 17 October"; the other languages their culture's long date)
      $when = $(if ($script:Lang -ceq 'en') { Format-UiDate $d 'dddd d MMMM' } else { Get-DueLongText $d }) + $(if ($it.DueTime) { ' ' + $it.DueTime } else { '' })
      [void]$parts.Add($(if ($late) { T 'win.a11y.rowDueLate' @{ date = $when } } else { T 'win.a11y.rowDue' @{ date = $when } }))
    } catch {}
  }
  if ($node.Kids.Count) { $dn = @($node.Kids | Where-Object { (Rank $_.Item.Mark) -eq 2 }).Count; [void]$parts.Add((TN 'win.a11y.subtasksClosed' $node.Kids.Count @{ done = $dn })) }
  if ($it.Notes) { [void]$parts.Add((T 'win.a11y.hasNotes')) }
  return ($parts -join (T 'win.a11y.sep'))
}

# (For Today lists tasks of every level flat, at the left edge)
function Get-RowLevel($it) { if ($script:todayView) { return 0 } else { return [int]$it.Level } }

function New-Row($node) {
  $it = $node.Item; $st = St $it.Mark
  $ro = $script:readOnly -or [bool]$node.ReadOnly   # a view-only shared list: read, never changed (no editing, menus, drag or hover actions)
  $hasKids = $node.Kids.Count -gt 0
  $open = Is-Open $node
  $row = New-Control 'listitem' (Row-Summary $node $st) (T 'win.a11y.rowHelp') { param($s, $e) Set-Sel $s.Tag -Focus }
  if ($script:HasA11y) { $row.IsSelected = ($it -eq $script:sel) }
  [System.Windows.Input.KeyboardNavigation]::SetIsTabStop($row, ($it -eq $script:sel))   # one Tab stop for the list (the selected task)
  $row.Add_GotKeyboardFocus({ param($s, $e) if ($e.NewFocus -eq $s -and $script:sel -ne $s.Tag) { Set-Sel $s.Tag } })
  # a row of the list's card, as wide as the card: a subtask is indented inside it. Its notes, when open, follow
  # right under the text (Render-Node), so the row keeps little room below it then.
  $notesBelow = ($open -or $script:notesEditing -eq $it) -and ($it.Notes -or $script:notesEditing -eq $it)
  $row.Padding = "$((Get-RowLevel $it) * $Tokens.Row.indent),9,8,$(if ($notesBelow) { 3 } else { 9 })"; $row.MinHeight = $Tokens.Row.minPointer
  $row.BorderThickness = '2,0,0,0'
  $row.Tag = $it
  # (For Today: a press anywhere on the row makes its list the open one before anything on it acts)
  $row.Add_PreviewMouseDown({ param($s, $e) Enter-TodayList $s.Tag })
  Paint-TaskRow $row ($it -eq $script:sel)
  $g = New-Object System.Windows.Controls.Grid
  # columns: 0 grip | 1 chevron | 2 chip | 3 text | 4 deadline, subtask count, notes mark | 5 (spare); the hover
  # actions float over 3-5. (children order: chev, chip, text, meta, acts, grip - other code relies on these indices)
  foreach ($wd in @("$RowGripW", "$RowChevW", 'Auto', '*', 'Auto', 'Auto')) {
    $cd = New-Object System.Windows.Controls.ColumnDefinition; $cd.Width = $wd; $g.ColumnDefinitions.Add($cd)
  }
  foreach ($ht in @('Auto', 'Auto')) { $rd = New-Object System.Windows.Controls.RowDefinition; $rd.Height = $ht; $g.RowDefinitions.Add($rd) }
  $row.Child = $g
  $row.Add_MouseRightButtonUp({ param($s, $e) $e.Handled = $true; Show-RowMenu $s $s.Tag })

  # chevron (only when there is something to open)
  $chevGlyph = New-Object System.Windows.Controls.TextBlock
  $chevGlyph.FontFamily = $MDL2; $chevGlyph.FontSize = 8; $chevGlyph.Foreground = $Faint; $chevGlyph.TextAlignment = 'Center'
  if ($hasKids -or $it.Notes) {
    $chev = New-Control 'button' $(if ($open) { T 'win.a11y.collapseRow' } else { T 'win.a11y.expandRow' }) '' { param($s, $e) Toggle-RowOpen $s }
    [System.Windows.Input.KeyboardNavigation]::SetIsTabStop($chev, $false)   # Right / Left on the row
    $chevGlyph.Text = $(if ($open) { G 0xE70D } else { G 0xE76C })
    $chev.Cursor = 'Hand'; $chev.ToolTip = $(if ($open) { T 'win.row.collapse' } else { T 'win.row.expand' })
    $chev.Tag = @{ Item = $it; Open = $open }
    $chev.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; Toggle-RowOpen $s })
    $chev.Child = $chevGlyph; $chev.CornerRadius = New-Object System.Windows.CornerRadius($Tokens.Radius.chip); Set-Press $chev 0.9 $GroupPress
  } else { $chev = New-Object System.Windows.Controls.Border }
  $chev.VerticalAlignment = 'Top'; $chev.Margin = '0,4,0,0'; $chev.Padding = '2,3,2,3'; $chev.Background = $Clear
  [System.Windows.Controls.Grid]::SetColumn($chev, 1); [void]$g.Children.Add($chev)

  # 1: status chip
  $chip = New-Control 'button' (T 'win.a11y.status' @{ status = $st.Name }) (T 'win.a11y.changeStatus') { param($s, $e) Show-StatusMenu $s }
  [System.Windows.Input.KeyboardNavigation]::SetIsTabStop($chip, $false)   # Ctrl+M > Change status on the row
  $chip.Child = (New-Chip $st 17); $chip.Background = $Clear
  $chip.Margin = "0,2,$($Tokens.Row.chipGap),0"; $chip.VerticalAlignment = 'Top'; $chip.Cursor = $(if ($ro) { 'Arrow' } else { 'Hand' })
  $chip.Tag = $it; $chip.ToolTip = $st.Name
  if (-not $ro) { Set-Press $chip 0.86 }
  $chip.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; Show-StatusMenu $s })
  [System.Windows.Controls.Grid]::SetColumn($chip, 2); [void]$g.Children.Add($chip)

  # 2: text
  $tb = New-Object System.Windows.Controls.TextBlock
  $tb.Text = $it.Text; $tb.TextWrapping = 'Wrap'; $tb.FontFamily = $UI; $tb.FontSize = $TypeSize.body
  $tb.LineHeight = $Tokens.Type.body.Line; $tb.LineStackingStrategy = 'BlockLineHeight'
  $tb.Foreground = $(if ($st.Strike -and $it -eq $script:sel) { $Faint } else { Brush $st.Text }); $tb.Cursor = $(if ($ro) { 'Arrow' } else { 'IBeam' }); $tb.Tag = $it; $tb.Background = $Clear
  if ($st.Strike) { $tb.TextDecorations = [System.Windows.TextDecorations]::Strikethrough }
  if ($st.Italic) { $tb.FontStyle = 'Italic' }
  # (pressing the text, which edits it, tints the line until it is let go: press feedback)
  if (-not $ro) { $tb.Add_PreviewMouseLeftButtonDown({ param($s, $e) $r = $s.Parent.Parent; if ($r.Tag -ne $script:sel) { $r.Background = $GroupPress; $r.BorderBrush = $GroupPress } }) }
  $tb.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; $r = $s.Parent.Parent; if ($r) { Paint-TaskRow $r ($r.Tag -eq $script:sel) }; Begin-Edit $s })
  [System.Windows.Controls.Grid]::SetColumn($tb, 3); [void]$g.Children.Add($tb)

  # 3: on the right of the first line, the row's value: notes mark, subtask progress, deadline (rightmost)
  $meta = New-Object System.Windows.Controls.StackPanel
  $meta.Orientation = 'Horizontal'; $meta.VerticalAlignment = 'Top'; $meta.Height = $Tokens.Type.body.Line
  if ($node.List) {
    # For Today: the list it is in; a click opens the task there
    $ln = New-Object System.Windows.Controls.TextBlock
    $ln.Text = $node.List; $ln.FontFamily = $UI; $ln.FontSize = $TypeSize.meta; $ln.Foreground = $Faint; $ln.Margin = '10,0,0,0'
    $ln.MaxWidth = 130; $ln.TextTrimming = 'CharacterEllipsis'; $ln.TextWrapping = 'NoWrap'; $ln.VerticalAlignment = 'Center'; $ln.Cursor = 'Hand'
    $ln.ToolTip = T 'win.row.showIn' @{ list = $node.List }; $ln.Tag = $it; Set-Name $ln (T 'win.a11y.inList' @{ list = $node.List })
    $ln.Add_MouseEnter({ param($s, $e) $s.Foreground = $Accent; $s.TextDecorations = [System.Windows.TextDecorations]::Underline })
    $ln.Add_MouseLeave({ param($s, $e) $s.Foreground = $Faint; $s.TextDecorations = $null })
    $ln.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; Show-TaskInList $s.Tag })
    [void]$meta.Children.Add($ln)
  }
  if ($it.Notes -and -not $open) {
    $n = New-Object System.Windows.Controls.TextBlock
    $n.Text = G 0xE71B; $n.FontFamily = $MDL2; $n.FontSize = 11; $n.Foreground = $Faint; $n.Margin = '10,1,0,0'
    $n.ToolTip = T 'win.row.hasNotes'; $n.VerticalAlignment = 'Center'; Set-Name $n (T 'win.row.hasNotes')
    [void]$meta.Children.Add($n)
  }
  if ($hasKids) {
    $dn = @($node.Kids | Where-Object { (Rank $_.Item.Mark) -eq 2 }).Count
    $p = New-Object System.Windows.Controls.TextBlock
    $p.Text = "$dn/$($node.Kids.Count)"; $p.FontFamily = $UI; $p.FontSize = $TypeSize.meta; $p.Foreground = $Faint; $p.Margin = '10,0,0,0'
    $p.ToolTip = TN 'win.row.subtasksClosed' $node.Kids.Count @{ done = $dn }; $p.VerticalAlignment = 'Center'
    Set-Name $p $p.ToolTip
    Set-Tabular $p
    [void]$meta.Children.Add($p)
  }
  if ($it.Due) { try { [void]$meta.Children.Add((New-DuePill $it)) } catch {} }
  if ($meta.Children.Count -eq 0) { $meta.Visibility = 'Collapsed' }
  if ($script:metaBelow) {   # (a narrow window: under the text, so the text keeps its line)
    $meta.Margin = '-10,1,0,0'; $meta.Height = [double]::NaN
    [System.Windows.Controls.Grid]::SetColumn($meta, 3); [System.Windows.Controls.Grid]::SetRow($meta, 1)
  } else { [System.Windows.Controls.Grid]::SetColumn($meta, 4) }
  [void]$g.Children.Add($meta)

  # 4: hover actions
  $acts = New-Object System.Windows.Controls.StackPanel
  $acts.Orientation = 'Horizontal'; $acts.Visibility = 'Collapsed'; $acts.Opacity = 0.85; $acts.VerticalAlignment = 'Top'
  $acts.HorizontalAlignment = 'Right'; $acts.Background = $GroupHover; $acts.Margin = '6,1,0,0'
  # (shown on mouse hover; the same actions are in the row menu, Ctrl+M, for keyboards and screen readers)
  $cal = New-IconButton 0xE787 (T 'win.row.deadline') { param($s, $e) Show-DuePopup $s.Tag $s }; $cal.Tag = $it
  $cal.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; Show-DuePopup $s.Tag $s })
  $nt = New-IconButton 0xE70B (T 'win.row.notes') { param($s, $e) Begin-Notes $s.Tag }; $nt.Tag = $it
  $nt.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; Begin-Notes $s.Tag })
  $add = New-IconButton 0xE710 (T 'win.row.addSubtask') { param($s, $e) Add-Subtask $s.Tag }; $add.Tag = $it
  $add.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; Add-Subtask $s.Tag })
  $del = New-IconButton 0xE711 (T 'win.row.delete') { param($s, $e) Delete-Task $s.Tag }; $del.Tag = $it
  $del.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; Delete-Task $s.Tag })
  foreach ($x in @($cal, $nt, $add, $del)) { [System.Windows.Input.KeyboardNavigation]::SetIsTabStop($x, $false) }
  if (-not $ro) { foreach ($x in @($cal, $nt, $add, $del)) { if ($x -eq $add -and $node.List) { continue }; [void]$acts.Children.Add($x) } }   # (a subtask would not be due: it is added in the list)
  # floats over the end of the row on hover instead of reserving width
  [System.Windows.Controls.Grid]::SetColumn($acts, 3); [System.Windows.Controls.Grid]::SetColumnSpan($acts, 3); [void]$g.Children.Add($acts)

  # six-dot drag handle - only for manually ordered (active) tasks, not auto-sorted ones
  $grip = New-Object System.Windows.Controls.Border
  $grip.Background = $Clear; $grip.VerticalAlignment = 'Top'; $grip.Margin = '0,4,0,0'; $grip.Padding = '3,2,3,2'
  if ($script:renderSection -eq 'active' -and (Node-Rank $it) -eq 0 -and $it.Text -ne '' -and -not $ro) {
    $dots = New-Object System.Windows.Controls.Primitives.UniformGrid
    $dots.Columns = 2; $dots.Rows = 3; $dots.Width = 7; $dots.Height = 11
    for ($k = 0; $k -lt 6; $k++) {
      $el = New-Object System.Windows.Shapes.Ellipse; $el.Width = 2.6; $el.Height = 2.6; $el.Fill = $Faint
      [void]$dots.Children.Add($el)
    }
    $grip.Child = $dots; $grip.Opacity = 0.35; $grip.Cursor = 'SizeAll'; $grip.ToolTip = T 'win.row.drag'
    $grip.Tag = $it
    $grip.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true; Start-Drag $s })
    $grip.Add_MouseMove({ param($s, $e) if ($script:drag) { Drag-Move $e } })
    $grip.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; End-Drag $true })
    $grip.Add_LostMouseCapture({ param($s, $e) if ($script:drag) { End-Drag $false } })
  }
  [System.Windows.Controls.Grid]::SetColumn($grip, 0); [void]$g.Children.Add($grip)

  # on hover the tools take the place of the value on the right (the deadline is one of the tools too)
  $row.Add_MouseEnter({ param($s, $e)
    Paint-TaskRow $s ($s.Tag -eq $script:sel)
    $s.Child.Children[4].Background = $s.Background; $s.Child.Children[4].Visibility = 'Visible'
    if ($s.Child.Children[4].Children.Count -and [System.Windows.Controls.Grid]::GetColumn($s.Child.Children[3]) -eq 4) { $s.Child.Children[3].Visibility = 'Hidden' }
    if ($s.Child.Children[5].Child) { $s.Child.Children[5].Opacity = 0.9 } })
  $row.Add_MouseLeave({ param($s, $e)
    Paint-TaskRow $s ($s.Tag -eq $script:sel)
    if ($s.Child.Children[3].Visibility -eq 'Hidden') { $s.Child.Children[3].Visibility = 'Visible' }
    $s.Child.Children[4].Visibility = 'Collapsed'; $s.Child.Children[5].Opacity = 0.35 })
  return $row
}
# a task row's colours: the card's, a shade darker under the mouse, violet-tinted with the violet edge when selected.
# (The edge is the row's left border; at rest it has the row's own colour, so the card shows no seam.)
function Paint-TaskRow($row, [bool]$sel) {
  $bg = $(if ($sel) { $GroupSel } elseif ($row.IsMouseOver) { $GroupHover } else { $GroupBg })
  $row.Background = $bg
  $row.BorderBrush = $(if ($sel) { $Accent } else { $bg })
  # closed grey is under 4.5 : 1 on the selection tint (3.9 dark, 4.3 light): a selected closed task is drawn in smoke
  # (the strike-through still says closed), as in the phone app
  if ($row.Child -is [System.Windows.Controls.Grid] -and $row.Child.Children.Count -ge 3 -and $row.Tag -and (St $row.Tag.Mark).Strike) {
    $row.Child.Children[2].Foreground = $(if ($sel) { $Faint } else { Brush (St $row.Tag.Mark).Text })
  }
}

# ---------------------------------------------------------------- drag to reorder
$script:drag = $null
function Is-TaskRow($c) {
  return ($c -is [System.Windows.Controls.Border] -and $c.Child -is [System.Windows.Controls.Grid] -and $c.Child.Children.Count -ge 6)
}
function Start-Drag($grip) {
  Commit-Edit
  # Commit-Edit may have re-rendered; find the live grip for this item
  $it = $grip.Tag
  $live = $null
  foreach ($c in $list.Children) { if ((Is-TaskRow $c) -and $c.Tag -eq $it) { $live = $c; break } }
  if (-not $live) { return }
  # the drop line: 2 px of violet drawn over the hairline where the task would go. It takes no room (negative
  # margins, drawn on top), so the rows and the card stay where they are while dragging.
  $ph = New-Object System.Windows.Controls.Border
  $ph.Height = 2; $ph.Background = $Accent; $ph.Margin = "$RowTextX,-1,8,-1"; $ph.CornerRadius = 1; $ph.Visibility = 'Collapsed'
  $ph.IsHitTestVisible = $false; [System.Windows.Controls.Panel]::SetZIndex($ph, 10)
  [void]$list.Children.Add($ph)
  $live.Child.Opacity = 0.45
  $script:drag = @{ Item = $it; Row = $live; Ph = $ph; Target = $null; End = $false }
  [void]$live.Child.Children[5].CaptureMouse()
}
function Drag-Move($e) {
  $d = $script:drag; if (-not $d) { return }
  $y = $e.GetPosition($list).Y
  [void]$list.Children.Remove($d.Ph)
  $target = $null; $insertAt = -1; $lastActive = -1
  for ($i = 0; $i -lt $list.Children.Count; $i++) {
    $c = $list.Children[$i]
    if (-not (Is-TaskRow $c)) { continue }
    if (-not $c.Child.Children[5].Child) { continue }          # only drop among manually ordered rows
    $lastActive = $i
    $top = $c.TranslatePoint((New-Object System.Windows.Point(0, 0)), $list).Y
    if ($y -lt $top + $c.ActualHeight / 2) { $target = $c.Tag; $insertAt = $i; break }
  }
  if ($insertAt -lt 0) { $insertAt = $lastActive + 1; $d.End = $true } else { $d.End = $false }
  $d.Target = $target
  if ($insertAt -lt 0) { $insertAt = 0 }
  $lvl = $(if ($target) { $target.Level } else { 0 })
  $d.Ph.Margin = "$($RowTextX + $lvl * $Tokens.Row.indent),-1,8,-1"; $d.Ph.Visibility = 'Visible'
  $list.Children.Insert([Math]::Min($insertAt, $list.Children.Count), $d.Ph)
}
function End-Drag([bool]$apply) {
  $d = $script:drag; if (-not $d) { return }
  $script:drag = $null
  try { $d.Row.Child.Children[5].ReleaseMouseCapture() } catch {}
  if ($apply -and $d.Ph.Visibility -eq 'Visible') { Move-Task $d.Item $d.Target $d.End }
  Render
}
# move a task (with subtasks) to sit just before $target, adopting its level; $atEnd -> after the last task.
# A drop that cannot be done (sync-core.ps1 Move-ListBlock) changes nothing.
function Move-Task($it, $target, [bool]$atEnd) {
  if ($script:readOnly) { return }
  if (-not (Move-ListBlock $script:items $it $target $atEnd)) { return }
  $script:sel = $it
  Save-Items
}
# the delete button and menu: the task and its subtasks, to Recently deleted (Remove-Subtree); Undo is offered
function Delete-Task($it) {
  Enter-TodayList $it
  Commit-Edit
  if ($script:readOnly) { return }
  $i = $script:items.IndexOf($it); if ($i -lt 0) { return }
  $n = 0; for ($k = $i; $k -lt (Subtree-End $i); $k++) { if ($script:items[$k].Text) { $n++ } }
  $name = $it.Text
  Remove-Subtree $it; Save-Items; Render
  if ($script:saveFailed) { return }
  Show-Notice $(if ($n -ge 2) { TN 'win.notice.deletedWith' ($n - 1) @{ task = $name } } else { T 'win.notice.deleted' @{ task = $name } }) -Undo
}

# Ctrl+Z: puts back the files of the last change to a list (a move, a delete, an edit; a move to another list
# puts back both lists), as long as nothing else has changed them since (sync, an editor, an AI assistant).
function Undo-Last {
  Commit-Edit
  if (-not $script:undo.Count) { Show-Notice (T 'win.notice.nothingToUndo'); return }
  $u = $script:undo[$script:undo.Count - 1]
  $script:undo.RemoveAt($script:undo.Count - 1)
  foreach ($f in $u.Files) {
    $cur = $(if (Test-Path -LiteralPath $f.Path) { Read-TextFile $f.Path } else { $null })
    if ($cur -cne $f.After) { $script:undo.Clear(); Show-Notice (T 'win.notice.undoChanged'); return }
  }
  if ($u.Proj -ne $script:proj) { Switch-Project $u.Proj }
  $script:view = 'list'
  foreach ($f in $u.Files) { if ($f.Path -ne $script:todo) { try { [void](Write-TextFileIfUnchanged $f.Path ([string]$f.Before) $f.After) } catch {} } }
  $open = @($u.Files | Where-Object { $_.Path -eq $script:todo })
  if ($open.Count -and -not $script:listBusy) {
    $before = Read-Items $open[0].Before
    $keep = Get-TaskIdSet $before
    # tasks the undo takes out of the list (it undoes adding them) go to Recently deleted, like any delete
    for ($k = 0; $k -lt $script:items.Count; $k++) {
      $t = $script:items[$k]
      if ($t.Kind -ne 'task' -or -not $t.Text -or $keep.Contains([string]$t.Id)) { continue }
      $e = Subtree-End $k
      $blk = @($script:items.GetRange($k, $e - $k).ToArray() | Where-Object { -not $keep.Contains([string]$_.Id) })
      $parent = ''; for ($q = $k - 1; $q -ge 0; $q--) { if ($script:items[$q].Kind -eq 'task' -and $script:items[$q].Level -lt $t.Level) { $parent = [string]$script:items[$q].Id; break } }
      Add-DeletedEntry $blk $parent $script:proj
      foreach ($b in $blk) { if ($b.Id) { [void]$script:allowRemove.Add([string]$b.Id) } }
      $k = $e - 1
    }
    $script:items = $before
    $script:undoing = $true
    try { Save-Items } finally { $script:undoing = $false }
  }
  Render
  if (-not $script:saveFailed) { Show-Notice (T 'win.notice.undone') }
}

# ---------------------------------------------------------------- recently deleted
# Tasks and lists deleted here, and with sync on also those deleted on other devices, can be restored for 30 days.
# The widget's own deletes are kept in recently-deleted.json in the data folder (sync-core.ps1 Read-RecentlyDeleted).
# Restoring a task writes its lines back with their ids; sync sends them as not deleted. A list: see Get-DeletedLists.
$deletedFile = Join-Path $DataDir 'recently-deleted.json'
$TrashMs = [long]30 * 86400000
function Get-NowMs { return [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() }
function Read-DeletedJournal { Read-RecentlyDeleted $deletedFile }   # the entries, one by one
function Save-DeletedJournal($entries) { try { Write-TextFileAtomic $deletedFile (ConvertTo-JsonText @($entries)) } catch {} }
function Add-DeletedJournalEntry($entry) {
  $now = Get-NowMs
  $keep = @(Read-DeletedJournal | Where-Object { $now - [long]$_['at'] -lt $TrashMs } | Select-Object -Last 199)
  Save-DeletedJournal ($keep + ,$entry)
}
function Add-DeletedEntry($block, [string]$parent, [string]$listName) {
  $tasks = @($block | Where-Object { $_.Kind -eq 'task' -and $_.Text -ne '' })
  if (-not $tasks.Count) { return }
  Add-DeletedJournalEntry @{ key = (New-SaqmeId 10); list = $listName; at = (Get-NowMs); parent = $parent; text = (Serialize-Block $tasks); first = [string]$tasks[0].Text
                             count = $tasks.Count; ids = @($tasks | ForEach-Object { [string]$_.Id }) }
}
# the ids in every list (the open one as it is in memory)
function Get-AllListIds {
  $set = New-Object 'System.Collections.Generic.HashSet[string]'
  foreach ($n in @(Get-ProjectNames)) {
    $its = $(if ($n -eq $script:proj -and -not $script:listBusy) { $script:items } else { Read-Items (Read-TextFile (Proj-Path $n)) })
    foreach ($id in (Get-TaskIdSet $its)) { [void]$set.Add($id) }
  }
  return ,$set
}
# what can be restored, newest first: @{ Key; List; At (ms); Parent; Text (list lines with ids); First; Count }
function Get-DeletedEntries {
  $now = Get-NowMs
  $present = Get-AllListIds
  $seen = New-Object 'System.Collections.Generic.HashSet[string]'
  $out = New-Object System.Collections.ArrayList
  foreach ($e in (Read-DeletedJournal)) {
    if ($e['kind'] -eq 'list' -or $now - [long]$e['at'] -ge $TrashMs) { continue }   # (lists: Get-DeletedLists)
    $ids = @($e['ids'] | ForEach-Object { [string]$_ })
    foreach ($id in $ids) { [void]$seen.Add($id) }
    if (-not @($ids | Where-Object { -not $present.Contains($_) }).Count) { continue }   # all back already
    [void]$out.Add(@{ Key = [string]$e['key']; List = [string]$e['list']; At = [long]$e['at']; Parent = [string]$e['parent']; Text = [string]$e['text']; First = [string]$e['first']; Count = [int]$e['count'] })
  }
  if (Read-SyncConfigUi) { foreach ($t in (Get-SyncTombstones $present $seen $now)) { [void]$out.Add($t) } }
  $out | Sort-Object { $_.At } -Descending
}
# tasks deleted on any device, from the sync state (read only): each with the subtasks deleted along with it
function Get-SyncTombstones($present, $seen, [long]$now) {
  $out = New-Object System.Collections.ArrayList
  try { $st = Read-SyncState (Join-Path $syncDir 'state.json') } catch { return }
  $del = @{}
  foreach ($r in @($st.R.Values)) {
    if ($r['kind'] -ne 'task') { continue }
    $d = Get-Field $r 'deleted'
    if ($d -and $d['v'] -and ($now - [long]$d['ts']) -lt $TrashMs) { $del[[string]$r['id']] = $r }
  }
  $kids = @{}
  foreach ($r in $del.Values) {
    $p = [string](Get-PlaceOf $r)['parent']
    if ($p) { if (-not $kids.ContainsKey($p)) { $kids[$p] = New-Object System.Collections.ArrayList }; [void]$kids[$p].Add($r) }
  }
  foreach ($r in $del.Values) {
    $id = [string]$r['id']; $ts = [long](Get-Field $r 'deleted')['ts']; $p = [string](Get-PlaceOf $r)['parent']
    if ($p -and $del.ContainsKey($p) -and [Math]::Abs([long](Get-Field $del[$p] 'deleted')['ts'] - $ts) -le 5000) { continue }   # went with its parent
    if ($seen.Contains($id) -or $present.Contains($id)) { continue }
    $projId = [string](Get-PlaceOf $r)['project']
    $proj = $st.R["project:$projId"]
    if ($proj -and (Get-Field $proj 'deleted')['v']) { continue }   # its list is deleted: back with it (as on the phone)
    $its = New-Object System.Collections.ArrayList
    Add-TombstoneItems $its $r 0 $kids $ts $present
    $listName = $(if ($st.Files.ContainsKey($projId)) { [string]$st.Files[$projId] } elseif ($st.R.ContainsKey("project:$projId")) { [string](Get-Field $st.R["project:$projId"] 'name')['v'] } else { '' })
    [void]$out.Add(@{ Key = "sync:$id"; List = $listName; At = $ts; Parent = $p; Text = (ConvertTo-MarkdownText $its 0); First = [string]$its[0].Text; Count = $its.Count })
  }
  $out
}
function Add-TombstoneItems($its, $r, [int]$level, $kids, [long]$ts, $present) {
  $due = (Get-Field $r 'due')['v']
  [void]$its.Add([pscustomobject]@{ Kind = 'task'; Level = $level; Mark = [string](Get-Field $r 'status')['v']; MarkRaw = ''; Indent = 2 * $level
    Text = [string](Get-Field $r 'text')['v']; Due = $(if ($due) { [string]$due['date'] } else { '' }); DueTime = $(if ($due) { [string]$due['time'] } else { '' })
    Notes = [string](Get-Field $r 'notes')['v']; Raw = ''; Id = [string]$r['id'] })
  $mine = $kids[[string]$r['id']]
  if (-not $mine) { return }
  foreach ($k in (Sort-Ordinal $mine { param($x) [string](Get-PlaceOf $x)['pos'] })) {
    if ([Math]::Abs([long](Get-Field $k 'deleted')['ts'] - $ts) -gt 5000 -or $present.Contains([string]$k['id'])) { continue }
    Add-TombstoneItems $its $k ($level + 1) $kids $ts $present
  }
}
# puts an entry back into its list (the open one if that list is gone): under its parent when that is still
# there, else at the end. Ids already in some list are skipped, so a restore never duplicates a task.
function Restore-Deleted($en) {
  Commit-Edit
  $names = @(Get-ProjectNames)
  $target = $(if ($en.List -and $names -contains $en.List) { $en.List } else { $script:proj })
  if ($target -ne $script:proj) { Switch-Project $target }
  $script:view = 'list'
  if ($script:listBusy) { Render; Show-Notice (T 'win.notice.busyTryAgain' @{ list = $target }); return }
  $present = Get-AllListIds
  $block = @((Read-Items $en.Text) | Where-Object { $_.Kind -eq 'task' -and $_.Text -ne '' -and -not $present.Contains([string]$_.Id) })
  if ($block.Count) {
    $pi = -1
    if ($en.Parent) { for ($k = 0; $k -lt $script:items.Count; $k++) { if ($script:items[$k].Kind -eq 'task' -and [string]$script:items[$k].Id -ceq $en.Parent) { $pi = $k; break } } }
    if ($pi -ge 0) { $pos = Subtree-End $pi; $lv = $script:items[$pi].Level + 1 }
    else {
      $pos = $script:items.Count; $lv = 0
      for ($k = $script:items.Count - 1; $k -ge 0; $k--) { if ($script:items[$k].Kind -eq 'task' -and $script:items[$k].Level -eq 0) { $pos = Subtree-End $k; break } }
    }
    foreach ($b in $block) { $b.Level += $lv }
    # with sync: tell it this is a restore, not a stale copy of a list from before a delete on another device
    if ($script:sync) { foreach ($b in $block) { $script:sync.Queue.Enqueue(@{ kind = 'task'; id = [string]$b.Id; field = 'restore' }) } }
    $script:items.InsertRange($pos, [object[]]$block)
    Save-Items
    $script:sel = $block[0]
  }
  if (-not $en.Key.StartsWith('sync:')) { Save-DeletedJournal @(Read-DeletedJournal | Where-Object { [string]$_['key'] -ne $en.Key }) }
  Render
  if ($block.Count) { Show-Notice (T 'win.notice.restored' @{ task = $en.First; list = $target }) -Undo } else { Show-Notice (T 'win.notice.alreadyBack' @{ task = $en.First }) }
}
# Deleted lists, newest first: @{ Key; List; At; Count; Project } with sync, @{ Key; List; At; Count; File; Index } without.
# With sync every list deleted on any device (the AI connector's too) is in the sync state; Restore undeletes it on the
# server, as the phone does, and the next sync writes its file again (from its copy in lists\.trash: sync-core.ps1
# Get-TrashedListText). Without sync, the lists deleted here (Delete-Project's entries): Restore moves the file back
# from lists\.trash into its old place in the order.
$script:restoringLists = @{}   # project id -> when Restore was clicked (hidden until the sync state has it back)
function Get-DeletedLists {
  $now = Get-NowMs
  $out = New-Object System.Collections.ArrayList
  if ($script:sync) {
    try { $st = Read-SyncState (Join-Path $syncDir 'state.json') } catch { return }
    foreach ($r in @($st.R.Values)) {
      if ($r['kind'] -ne 'project') { continue }
      $id = [string]$r['id']; $d = Get-Field $r 'deleted'; $name = [string](Get-Field $r 'name')['v']
      if (-not $d['v'] -or -not $name -or $now - [long]$d['ts'] -ge $TrashMs) { continue }
      if ($script:restoringLists.ContainsKey($id) -and $now - [long]$script:restoringLists[$id] -lt 60000) { continue }
      [void]$out.Add(@{ Key = "list:$id"; List = $name; At = [long]$d['ts']; Count = (Get-LiveTaskIds $st.R $id).Count; Project = $id })
    }
  } else {
    foreach ($e in (Read-DeletedJournal)) {
      if ($e['kind'] -ne 'list' -or $now - [long]$e['at'] -ge $TrashMs) { continue }
      if (-not (Test-Path -LiteralPath (Join-Path (Join-Path $listsDir '.trash') ([string]$e['file'])))) { continue }   # back already, or removed by hand
      [void]$out.Add(@{ Key = [string]$e['key']; List = [string]$e['list']; At = [long]$e['at']; Count = [int]$e['count']; File = [string]$e['file']; Index = [int]$e['index'] })
    }
  }
  $out | Sort-Object { $_.At } -Descending
}
function Restore-DeletedList($en) {
  Commit-Edit
  if ($en.Project) {
    if (-not $script:sync) { Render; return }
    $script:restoringLists[$en.Project] = Get-NowMs
    $script:sync.Queue.Enqueue(@{ kind = 'project'; id = $en.Project; field = 'deleted'; value = $false })
    Request-Sync
    Render
    Show-Notice (T 'win.notice.listComingBack' @{ list = $en.List })
    return
  }
  $names = @(Get-ProjectNames)
  $reserved = @{}; foreach ($n in $names) { $reserved[$n] = $true }
  $name = Get-UniqueFileName $listsDir $en.List $reserved
  try { Move-Item -LiteralPath (Join-Path (Join-Path $listsDir '.trash') $en.File) -Destination (Proj-Path $name) -ErrorAction Stop }
  catch { Render; Show-Notice (T 'win.notice.listNotRestored' @{ list = $en.List }); return }
  $order = New-Object System.Collections.ArrayList
  foreach ($n in $names) { [void]$order.Add($n) }
  $order.Insert([Math]::Max(0, [Math]::Min($en.Index, $order.Count)), $name)
  Save-Order $order
  Save-DeletedJournal @(Read-DeletedJournal | Where-Object { [string]$_['key'] -ne $en.Key })
  $script:view = 'list'
  Switch-Project $name
  Show-Notice (T 'win.notice.listRestored' @{ list = $name })
}
function Format-Deleted([long]$ms) {
  $t = [DateTimeOffset]::FromUnixTimeMilliseconds($ms).LocalDateTime
  if ($t.Date -eq (Get-Date).Date) { return (T 'win.trash.today' @{ time = (Format-UiDate $t 'H:mm') }) }
  if ($t.Date -eq (Get-Date).Date.AddDays(-1)) { return (T 'win.trash.yesterday' @{ time = (Format-UiDate $t 'H:mm') }) }
  return (Format-UiDate $t 'd MMM H:mm')
}
# the deleted lists first (as on the phone), then one card per list, newest first; a row is the task (with its
# subtasks), when it was deleted, and Restore
function Render-TrashView {
  [void]$list.Children.Add((New-SettingsHeader (T 'win.trash.title')))
  $entries = @(Get-DeletedEntries)
  $gone = @(Get-DeletedLists)
  $about = $(if (Read-SyncConfigUi) { T 'win.trash.aboutListsSync' } else { T 'win.trash.aboutLists' })
  if (-not $entries.Count -and -not $gone.Count) { Add-Note (T 'win.trash.empty') $Ink; Add-Note $about; return }
  if ($gone.Count) {
    Add-Heading (T 'win.trash.lists')
    foreach ($en in $gone) {
      $v = @{ list = $en.List; when = (Format-Deleted $en.At) }
      $b = New-TextButton (T 'win.trash.restore') { param($x) Restore-DeletedList $x } $Accent $en
      Set-Name $b (T 'win.trash.restoreList' $v) (TN 'win.trash.listHelp' $en.Count $v)
      Add-CardRow (New-InfoRow $en.List $v.when $b -Tip (TN 'win.trash.listTip' $en.Count $v))
    }
  }
  $lists = New-Object System.Collections.ArrayList
  foreach ($en in $entries) { if (-not $lists.Contains($en.List)) { [void]$lists.Add($en.List) } }
  foreach ($ln in $lists) {
    Add-Heading $(if ($ln) { $ln } else { T 'win.trash.otherLists' })
    foreach ($en in @($entries | Where-Object { $_.List -eq $ln })) {
      $when = Format-Deleted $en.At
      $v = @{ task = $en.First; when = $when; list = $(if ($en.List) { $en.List } else { T 'win.trash.goneList' }) }
      $b = New-TextButton (T 'win.trash.restore') { param($x) Restore-Deleted $x } $Accent $en
      Set-Name $b (T 'win.trash.restoreName' @{ task = $en.First }) $(if ($en.Count -gt 1) { TN 'win.trash.helpWith' ($en.Count - 1) $v } else { T 'win.trash.help' $v })
      $label = $(if ($en.Count -gt 1) { TN 'win.trash.label' ($en.Count - 1) @{ task = $en.First } } else { $en.First })
      $tip = $(if ($en.Count -gt 1) { TN $(if ($en.List) { 'win.trash.tipWithFrom' } else { 'win.trash.tipWith' }) ($en.Count - 1) $v } else { T $(if ($en.List) { 'win.trash.tipFrom' } else { 'win.trash.tip' }) $v })
      Add-CardRow (New-InfoRow $label $when $b -Tip $tip)
    }
  }
  Add-Footnote $about
}

# Alt+Up / Alt+Down: swap with the previous / next sibling
function Nudge-Task($it, [int]$dir) {
  if ($script:readOnly) { return }
  if (-not (Step-ListBlock $script:items $it $dir)) { return }
  $script:sel = $it; Save-Items; Render
}

# ---------------------------------------------------------------- row menu (right-click / Ctrl+M) + move to list
function Show-RowMenu($target, $it) {
  Enter-TodayList $it
  Commit-Edit
  $script:sel = $it
  if ($script:readOnly) { return }   # a view-only shared list: nothing to change
  $m = New-Menu
  if ($script:todayView) {
    $e00 = New-MenuItem (T 'win.row.showIn' @{ list = $script:proj }); $e00.Tag = $it; $e00.Add_Click({ param($s, $e) Show-TaskInList $s.Tag })
    [void]$m.Items.Add($e00)
  }
  $e0 = New-MenuItem (T 'win.menu.changeStatus'); $e0.Tag = $target
  $e0.Add_Click({ param($s, $e) if (Is-TaskRow $s.Tag) { Show-StatusMenu $s.Tag.Child.Children[1] } })
  [void]$m.Items.Add($e0)
  $e1 = New-MenuItem (T 'win.menu.edit'); $e1.Tag = $it; $e1.Add_Click({ param($s, $e) Edit-Item $s.Tag })
  $e2 = New-MenuItem (T 'win.menu.deadline'); $e2.Tag = @{ It = $it; T = $target }; $e2.Add_Click({ param($s, $e) Show-DuePopup $s.Tag.It $s.Tag.T })
  $e3 = New-MenuItem (T 'win.row.notes'); $e3.Tag = $it; $e3.Add_Click({ param($s, $e) Begin-Notes $s.Tag })
  $e4 = New-MenuItem (T 'win.row.addSubtask'); $e4.Tag = $it; $e4.Add_Click({ param($s, $e) Add-Subtask $s.Tag })
  foreach ($x in @($e1, $e2, $e3, $e4)) { if ($x -eq $e4 -and $script:todayView) { continue }; [void]$m.Items.Add($x) }   # (a subtask would not be due: it is added in the list)
  # (not into a view-only shared list; into or out of an editable one it is a copy there and a delete here, which
  # each list's sync sends to its own server)
  $others = @(Get-ProjectNames | Where-Object { $_ -ne $script:proj } | Where-Object { $sb = Get-ShareOf $_; -not ($sb -and [string]$sb['access'] -ne 'edit') })
  if ($others.Count) {
    [void]$m.Items.Add((New-Separator))
    $mv = New-MenuItem (T 'win.menu.moveToList'); $mv.Tag = @{ It = $it; T = $target; Others = $others }
    $mv.Add_Click({ param($s, $e) Show-MoveMenu $s.Tag.T $s.Tag.It $s.Tag.Others })
    [void]$m.Items.Add($mv)
  }
  [void]$m.Items.Add((New-Separator))
  $del = New-MenuItem (T 'win.menu.delete'); $del.Tag = $it; $del.Add_Click({ param($s, $e) Delete-Task $s.Tag })
  [void]$m.Items.Add($del)
  $m.PlacementTarget = $target; $m.Placement = 'MousePoint'
  if ($target -ne $null -and -not $target.IsMouseOver) { $m.Placement = 'Bottom' }
  $m.IsOpen = $true
  $script:openPopup = $m
}
function Show-MoveMenu($target, $it, $lists) {
  $m = New-Menu
  foreach ($p in $lists) {
    $mi = New-MenuItem $p; $mi.Tag = @{ It = $it; P = $p }
    $mi.Add_Click({ param($s, $e) Move-ToProject $s.Tag.It $s.Tag.P })
    [void]$m.Items.Add($mi)
  }
  $m.PlacementTarget = $target; $m.Placement = 'Bottom'; $m.IsOpen = $true
  $script:openPopup = $m
}
function Serialize-Block($block, [string]$eol = "`n") { return (ConvertTo-MarkdownText $block $block[0].Level $eol) }   # ids move along
function Move-ToProject($it, [string]$proj) {
  Commit-Edit
  $i = $script:items.IndexOf($it); if ($i -lt 0) { return }
  $end = Subtree-End $i
  $block = $script:items.GetRange($i, $end - $i).ToArray()
  $dest = Proj-Path $proj
  try {
    $before = $(if (Test-Path -LiteralPath $dest) { [IO.File]::ReadAllText($dest, [Text.Encoding]::UTF8) } else { '' })
    $existing = $before
    $eol = Get-TextEol $existing
    $text = Serialize-Block $block $eol
    if ($existing -and -not $existing.EndsWith("`n")) { $existing += $eol }
    Write-TextFileAtomic $dest ($existing + $text)
  } catch { return }
  $script:undoExtra = @{ Path = $dest; Before = $before; After = $existing + $text }
  foreach ($b in $block) { if ($b.Id) { [void]$script:allowRemove.Add([string]$b.Id) } }
  $script:items.RemoveRange($i, $end - $i)
  $script:sel = $null
  Save-Items; Render
}

function Show-StatusMenu($chip) {
  Enter-TodayList $chip.Tag
  Commit-Edit
  if ($script:readOnly) { return }
  $it = $chip.Tag
  $m = New-Menu
  foreach ($st in $script:Statuses) {
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Orientation = 'Horizontal'
    $c = New-Chip $st 14; $c.Margin = '0,0,10,0'
    $tx = New-Object System.Windows.Controls.TextBlock; $tx.Text = $st.Name; $tx.VerticalAlignment = 'Center'
    if ($st.Mark -eq $it.Mark) { $tx.FontWeight = 'SemiBold' }
    [void]$sp.Children.Add($c); [void]$sp.Children.Add($tx)
    $mi = New-MenuItem $sp
    Set-Name $mi $(if ($st.Mark -eq $it.Mark) { T 'win.a11y.current' @{ name = $st.Name } } else { $st.Name })
    $mi.Tag = @{ Item = $it; Mark = $st.Mark }
    $mi.Add_Click({ param($s, $e) $s.Tag.Item.Mark = $s.Tag.Mark; Save-Items; Render })
    [void]$m.Items.Add($mi)
  }
  $m.PlacementTarget = $chip; $m.Placement = 'Bottom'; $m.IsOpen = $true
  $script:openPopup = $m
}

# ---------------------------------------------------------------- deadline popup
function New-PopupItem([string]$text, [string]$hint, [scriptblock]$onActivate = $null) {
  $b = New-Control 'button' $(if ($hint) { $text + (T 'win.a11y.sep') + $hint } else { $text }) '' $onActivate
  $b.CornerRadius = New-Object System.Windows.CornerRadius($Tokens.Radius.control); $b.Padding = '12,8,12,8'; $b.Cursor = 'Hand'; $b.Background = $Clear
  $g = New-Object System.Windows.Controls.Grid
  foreach ($wd in @('*', 'Auto')) { $cd = New-Object System.Windows.Controls.ColumnDefinition; $cd.Width = $wd; $g.ColumnDefinitions.Add($cd) }
  $a = New-Object System.Windows.Controls.TextBlock; $a.Text = $text; $a.FontFamily = $UI; $a.FontSize = $TypeSize.label; $a.Foreground = $Ink
  $h = New-Object System.Windows.Controls.TextBlock; $h.Text = $hint; $h.FontFamily = $UI; $h.FontSize = $TypeSize.meta; $h.Foreground = $Faint
  Set-Tabular $h
  [System.Windows.Controls.Grid]::SetColumn($h, 1)
  [void]$g.Children.Add($a); [void]$g.Children.Add($h)
  $b.Child = $g; Set-Press $b 1 $GroupPress
  $b.Add_MouseEnter({ param($s, $e) $s.Background = $MenuHover })
  $b.Add_MouseLeave({ param($s, $e) $s.Background = $Clear })
  return $b
}

# Pixel-snapped, hinted text for a window or popup root (inherited by everything inside): Display formatting and
# fixed hinting keep small UI text crisp (the default "Ideal" mode is for large or animated text), and layout
# rounding keeps edges and hairlines on whole device pixels at 125% / 150%.
function Set-CrispText($el) {
  [System.Windows.Media.TextOptions]::SetTextFormattingMode($el, 'Display')
  [System.Windows.Media.TextOptions]::SetTextHintingMode($el, 'Fixed')
  [System.Windows.Media.TextOptions]::SetTextRenderingMode($el, 'Auto')
  $el.UseLayoutRounding = $true; $el.SnapsToDevicePixels = $true
}

# A drop shadow on its own element behind the content: an Effect on the content's ancestor rasterises all the
# text inside it into a bitmap (soft text, worse at 125%/150%). The content keeps no Effect and stays sharp.
function New-ShadowHost($content, [double]$depth, [double]$opacity) {
  $sh = New-Object System.Windows.Controls.Border
  $sh.Background = [System.Windows.Media.Brushes]::Black; $sh.CornerRadius = $content.CornerRadius; $sh.Margin = $content.Margin; $sh.IsHitTestVisible = $false
  $sh.Effect = New-Object System.Windows.Media.Effects.DropShadowEffect -Property @{ BlurRadius = 14; ShadowDepth = $depth; Opacity = $opacity }
  $g = New-Object System.Windows.Controls.Grid
  Set-CrispText $g
  [void]$g.Children.Add($sh); [void]$g.Children.Add($content)
  # (the root of the window and of every popup: the last kind of input, for the focus ring; also input that something
  # inside already handled)
  $g.AddHandler([System.Windows.UIElement]::PreviewMouseDownEvent, [System.Windows.Input.MouseButtonEventHandler]{ Set-InputKind 'pointer' }, $true)
  $g.AddHandler([System.Windows.UIElement]::PreviewTouchDownEvent, [System.EventHandler[System.Windows.Input.TouchEventArgs]]{ Set-InputKind 'pointer' }, $true)
  $g.AddHandler([System.Windows.UIElement]::PreviewKeyDownEvent, [System.Windows.Input.KeyEventHandler]{ param($s, $e) Watch-KeyInput $e }, $true)
  return $g
}

function Show-DuePopup($it, $target) {
  Enter-TodayList $it
  Commit-Edit
  if ($script:readOnly) { return }
  $p = New-Object System.Windows.Controls.Primitives.Popup
  $p.AllowsTransparency = $true; $p.StaysOpen = $false; $p.PlacementTarget = $target; $p.Placement = 'Bottom'
  $b = New-Object System.Windows.Controls.Border
  $b.Background = $MenuBg; $b.BorderBrush = $Edge; $b.BorderThickness = '1'; $b.CornerRadius = 10; $b.Padding = '4'; $b.Margin = '0,0,10,10'
  $sp = New-Object System.Windows.Controls.StackPanel; $sp.Width = 250
  $today = (Get-Date).Date
  $nextMon = $today.AddDays(1); while ($nextMon.DayOfWeek -ne 'Monday') { $nextMon = $nextMon.AddDays(1) }
  $opts = @(@((T 'date.today'), $today), @((T 'date.tomorrow'), $today.AddDays(1)), @((T 'date.nextMonday'), $nextMon), @((T 'date.inAWeek'), $today.AddDays(7)))
  foreach ($o in $opts) {
    $row = New-PopupItem $o[0] (Format-UiDate $o[1] 'ddd d MMM') { param($s, $e) $s.Tag.Item.Due = $s.Tag.Date.ToString('yyyy-MM-dd'); $s.Tag.Popup.IsOpen = $false; Save-Items; Render }
    $row.Tag = @{ Item = $it; Date = $o[1]; Popup = $p }
    $row.Add_MouseLeftButtonUp({ param($s, $e)
      $s.Tag.Item.Due = $s.Tag.Date.ToString('yyyy-MM-dd'); $s.Tag.Popup.IsOpen = $false; Save-Items; Render })
    [void]$sp.Children.Add($row)
  }
  # free-form date entry
  $tg = New-Object System.Windows.Controls.Grid; $tg.Margin = '6,4,6,4'
  $box = New-Object System.Windows.Controls.TextBox
  Set-Name $box (T 'win.row.deadline') (T 'win.due.boxHelp')
  $box.FontFamily = $UI; $box.FontSize = $TypeSize.label; $box.Background = $Clear; $box.Foreground = $Ink; $box.CaretBrush = $Accent
  $box.BorderThickness = '0,0,0,1.5'; $box.BorderBrush = $Line; $box.Padding = '4,4,4,4'
  $hint = New-Object System.Windows.Controls.TextBlock
  $hint.Text = T 'win.due.hint'; $hint.FontFamily = $UI; $hint.FontSize = $TypeSize.meta; $hint.Foreground = $Faint
  $hint.Margin = '5,3,0,0'; $hint.IsHitTestVisible = $false
  $box.Tag = @{ Item = $it; Popup = $p; Hint = $hint }
  $box.Add_TextChanged({ param($s, $e) $s.Tag.Hint.Visibility = $(if ($s.Text) { 'Collapsed' } else { 'Visible' }); $s.BorderBrush = $Line })
  $box.Add_PreviewKeyDown({ param($s, $e)
    if ($e.Key -eq 'Return') {
      $e.Handled = $true
      $d = Parse-Due $s.Text
      if ($d) { $s.Tag.Item.Due = $d.Date.ToString('yyyy-MM-dd'); $s.Tag.Item.DueTime = $d.Time; $s.Tag.Popup.IsOpen = $false; Save-Items; Render }
      else { $s.BorderBrush = $Red }
    } elseif ($e.Key -eq 'Escape') { $e.Handled = $true; $s.Tag.Popup.IsOpen = $false } })
  [void]$tg.Children.Add($box); [void]$tg.Children.Add((Hide-Decoration $hint))
  [void]$sp.Children.Add($tg)
  if ($it.Due) {
    $sep = New-Object System.Windows.Controls.Border; $sep.Height = 1; $sep.Background = $Line; $sep.Margin = '8,4'
    [void]$sp.Children.Add($sep)
    $clr = New-PopupItem (T 'win.due.remove') '' { param($s, $e) $s.Tag.Item.Due = ''; $s.Tag.Item.DueTime = ''; $s.Tag.Popup.IsOpen = $false; Save-Items; Render }
    $clr.Tag = @{ Item = $it; Popup = $p }
    $clr.Add_MouseLeftButtonUp({ param($s, $e) $s.Tag.Item.Due = ''; $s.Tag.Item.DueTime = ''; $s.Tag.Popup.IsOpen = $false; Save-Items; Render })
    [void]$sp.Children.Add($clr)
  }
  $b.Child = $sp; $p.Child = (New-ShadowHost $b 3 0.3)
  $p.IsOpen = $true
  $script:openPopup = $p
  [void]$box.Focus()
}

# ---------------------------------------------------------------- notes / links
$script:notesEditing = $null; $script:notesBox = $null

# a task's notes when it is open: quiet text in the task's card, right under the task's text (no box of its own)
function New-Notes($it) {
  $wrap = New-Object System.Windows.Controls.Border
  $wrap.Background = $GroupBg; $wrap.Padding = "$((Get-RowLevel $it) * $Tokens.Row.indent + $RowTextX),0,12,10"
  $wrap.Tag = $it; $wrap.Add_PreviewMouseDown({ param($s, $e) Enter-TodayList $s.Tag })   # (For Today: the notes' list becomes the open one)
  if ($script:notesEditing -eq $it) {
    $gr = New-Object System.Windows.Controls.Grid
    $box = New-Object System.Windows.Controls.TextBox
    Set-Name $box (T 'win.notes.name') (T 'win.notes.help')
    $box.Text = $it.Notes; $box.Tag = $it; $box.AcceptsReturn = $true; $box.TextWrapping = 'Wrap'
    $box.FontFamily = $UI; $box.FontSize = $TypeSize.meta; $box.Background = $Clear; $box.Foreground = $Ink
    $box.BorderThickness = '0,0,0,1.5'; $box.BorderBrush = $Accent; $box.CaretBrush = $Accent; $box.MinHeight = 20; $box.Padding = '0,0,0,2'
    $hint = New-Object System.Windows.Controls.TextBlock
    $hint.Text = T 'win.notes.hint'; $hint.FontFamily = $UI; $hint.FontSize = $TypeSize.meta
    $hint.Foreground = $Faint; $hint.IsHitTestVisible = $false; $hint.Margin = '2,0,0,0'
    if ($it.Notes) { $hint.Visibility = 'Collapsed' }
    $box.Add_TextChanged({ param($s, $e) $s.Parent.Children[1].Visibility = $(if ($s.Text) { 'Collapsed' } else { 'Visible' }) })
    $box.Add_PreviewKeyDown({ param($s, $e)
      $ctrl = ([System.Windows.Input.Keyboard]::Modifiers -band [System.Windows.Input.ModifierKeys]::Control) -ne 0
      if ($e.Key -eq 'Escape') { $e.Handled = $true; Commit-Notes -Cancel }
      elseif ($e.Key -eq 'Return' -and $ctrl) { $e.Handled = $true; Commit-Notes } })
    $box.Add_LostKeyboardFocus({ param($s, $e) if ($script:notesBox -eq $s) { Commit-Notes } })
    [void]$gr.Children.Add($box); [void]$gr.Children.Add((Hide-Decoration $hint))
    $wrap.Child = $gr
    $script:notesBox = $box
  } else {
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.TextWrapping = 'Wrap'; $tb.FontFamily = $UI; $tb.FontSize = $TypeSize.meta; $tb.Foreground = $NoteInk
    $tb.LineHeight = 20; $tb.LineStackingStrategy = 'BlockLineHeight'
    $tb.Cursor = 'IBeam'; $tb.Tag = $it; $tb.Background = $Clear
    $lines = $it.Notes.Split("`n")
    for ($li = 0; $li -lt $lines.Count; $li++) {
      $pos = 0
      foreach ($m in [regex]::Matches($lines[$li], '(https?://[^\s<>"]+|www\.[^\s<>"]+)')) {
        if ($m.Index -gt $pos) { $tb.Inlines.Add((New-Object System.Windows.Documents.Run($lines[$li].Substring($pos, $m.Index - $pos)))) }
        $url = $m.Value; if ($url -notmatch '^https?://') { $url = 'https://' + $url }
        $hl = New-Object System.Windows.Documents.Hyperlink((New-Object System.Windows.Documents.Run($m.Value)))
        $hl.Foreground = $Accent; $hl.Cursor = 'Hand'; $hl.Tag = $url; $hl.ToolTip = $url
        $hl.Add_Click({ param($s, $e) try { Start-Process $s.Tag } catch {} })
        $tb.Inlines.Add($hl)
        $pos = $m.Index + $m.Length
      }
      if ($pos -lt $lines[$li].Length) { $tb.Inlines.Add((New-Object System.Windows.Documents.Run($lines[$li].Substring($pos)))) }
      if ($li -lt $lines.Count - 1) { $tb.Inlines.Add((New-Object System.Windows.Documents.LineBreak)) }
    }
    $tb.Add_MouseLeftButtonUp({ param($s, $e)
      $src = $e.OriginalSource
      while ($src -is [System.Windows.Documents.TextElement]) {
        if ($src -is [System.Windows.Documents.Hyperlink]) { return }
        $src = $src.Parent
      }
      $e.Handled = $true; Begin-Notes $s.Tag })
    $wrap.Child = $tb
  }
  return $wrap
}

function Begin-Notes($it) {
  Enter-TodayList $it
  Commit-Edit
  if ($script:readOnly) { return }
  $script:openState[(Open-Key $it)] = '1'; Save-State
  $script:notesEditing = $it
  Render
  if ($script:notesBox) {
    [void]$w.Activate(); [void]$script:notesBox.Focus(); $script:notesBox.CaretIndex = $script:notesBox.Text.Length
  }
}

function Commit-Notes([switch]$Cancel) {
  if (-not $script:notesBox) { return }
  $box = $script:notesBox; $it = $script:notesEditing
  $script:notesBox = $null; $script:notesEditing = $null
  if (-not $Cancel) { $it.Notes = ($box.Text -replace "`r", '').Trim(); Save-Items }
  Render
}

# ---------------------------------------------------------------- task editing
$script:editItem = $null; $script:editBox = $null; $script:tabEditing = $false
$script:sel = $null; $script:visible = New-Object System.Collections.ArrayList
$script:rows = New-Object System.Collections.ArrayList; $script:tabRow = $null   # the task rows Render made (Set-Sel)

function Begin-Edit($tb) {
  Enter-TodayList $tb.Tag
  Commit-Edit
  if ($script:readOnly) { return }
  $it = $tb.Tag; $grid = $tb.Parent
  if (-not $grid) { return }
  $box = New-Object System.Windows.Controls.TextBox
  Set-Name $box (T 'win.edit.name') (T 'win.edit.help')
  $box.Text = $it.Text; $box.Tag = $it; $box.FontFamily = $UI; $box.FontSize = $TypeSize.body
  $box.TextWrapping = 'Wrap'; $box.Background = $Clear; $box.Foreground = $Ink
  $box.BorderThickness = '0,0,0,1.5'; $box.BorderBrush = $Accent; $box.Padding = '0'; $box.CaretBrush = $Accent
  [System.Windows.Controls.Grid]::SetColumn($box, 3)
  $grid.Children.Remove($tb); $grid.Children.Insert(2, $box)
  $script:editItem = $it; $script:editBox = $box; $script:sel = $it
  $box.Add_PreviewKeyDown({ param($s, $e) Edit-Key $s $e })
  $box.Add_LostKeyboardFocus({ param($s, $e) if ($script:editBox -eq $s) { Commit-Edit } })
  [void]$w.Activate()
  [void]$box.Focus(); $box.CaretIndex = $box.Text.Length
}

function Edit-Item($it) {
  foreach ($row in $list.Children) {
    if ($row -is [System.Windows.Controls.Border] -and $row.Child -is [System.Windows.Controls.Grid] -and
        $row.Child.Children.Count -ge 3 -and $row.Child.Children[2].Tag -eq $it) {
      Begin-Edit $row.Child.Children[2]; return
    }
  }
}

function Rekey-State([string]$oldText, [string]$newText) {
  if ($oldText -eq $newText) { return }
  $k = "$($script:proj)`t$oldText"
  if ($script:openState.ContainsKey($k)) {
    $script:openState["$($script:proj)`t$newText"] = $script:openState[$k]; $script:openState.Remove($k); Save-State
  }
}

function Edit-Key($box, $e) {
  $it = $script:editItem
  $shift = ([System.Windows.Input.Keyboard]::Modifiers -band [System.Windows.Input.ModifierKeys]::Shift) -ne 0
  if ($script:todayView -and ($e.Key -eq 'Return' -or $e.Key -eq 'Tab')) {
    # (For Today has no place for a new task or a change of level: Enter saves, as in a list's last task)
    $e.Handled = $true; Commit-Edit; [void]$w.Focus(); return
  }
  if ($e.Key -eq 'Return') {
    $e.Handled = $true
    $text = $box.Text.Trim()
    if ($text -eq '') { Commit-Edit; return }
    $script:editItem = $null; $script:editBox = $null
    Rekey-State $it.Text $text
    $it.Text = $text
    $i = $script:items.IndexOf($it)
    if ($shift) {
      $pos = $i + 1; $lvl = $it.Level + 1
      $script:openState[(Open-Key $it)] = '1'; Save-State
    } else { $pos = Subtree-End $i; $lvl = $it.Level }
    $new = New-Task $lvl ' ' ''
    $script:items.Insert($pos, $new)
    Save-Items
    Render
    Edit-Item $new
  }
  elseif ($e.Key -eq 'Up' -or $e.Key -eq 'Down') {
    # outliner-style: arrows move the editor to the previous / next visible task
    $e.Handled = $true
    $vis = $script:visible; $i = $vis.IndexOf($it)
    $j = $(if ($e.Key -eq 'Up') { $i - 1 } else { $i + 1 })
    $target = $null; if ($i -ge 0 -and $j -ge 0 -and $j -lt $vis.Count) { $target = $vis[$j] }
    Commit-Edit
    if ($target -and $script:items.IndexOf($target) -ge 0) { $script:sel = $target; Edit-Item $target }
    elseif ($e.Key -eq 'Down') { [void]$addBox.Focus() }
  }
  elseif ($e.Key -eq 'Escape') { $e.Handled = $true; Commit-Edit -Cancel; [void]$w.Focus() }
  elseif ($e.Key -eq 'Tab') {
    $e.Handled = $true
    $text = $box.Text.Trim()
    $script:editItem = $null; $script:editBox = $null
    Rekey-State $it.Text $text
    $it.Text = $text
    if ($shift) { Shift-Level $it -1 } else { Shift-Level $it 1 }
    if ($text -ne '') { Save-Items }
    Render
    Edit-Item $it
  }
}

function Commit-Edit([switch]$Cancel) {
  Commit-Notes
  $it = $script:editItem; if (-not $it) { return }
  $box = $script:editBox
  $script:editItem = $null; $script:editBox = $null
  if ($Cancel) {
    if ($it.Text -eq '') { Remove-Subtree $it }
  } else {
    $t = $box.Text.Trim()
    $erased = $(if ($t -eq '' -and $it.Text -ne '') { $it.Text } else { '' })
    if ($t -eq '') { Remove-Subtree $it } else { Rekey-State $it.Text $t; $it.Text = $t }
    Save-Items
  }
  Render
  if ($erased -and -not $script:saveFailed) { Show-Notice (T 'win.notice.deleted' @{ task = $erased }) -Undo }
  if (-not [System.Windows.Input.Keyboard]::FocusedElement) { [void]$w.Focus() }
}

# ---------------------------------------------------------------- tabs
function Switch-Project([string]$name) {
  Commit-Edit
  if ($script:saveFailed) { Save-Items }
  if ($script:saveFailed) { Save-Recovery }   # leaving a list whose edits still cannot be written
  $script:todayView = $false
  $script:proj = $name
  $script:todo = Proj-Path $name
  Update-ReadOnly
  if (-not (Test-Path -LiteralPath $script:todo) -and -not (Get-ShareOf $name)) { Write-Utf8 $script:todo '' }   # (a shared list's file comes from its sync)
  $script:listBusy = $false
  [void](Use-Loaded (Load-Items))
  $script:cfg.active = $name; Save-Settings
  Render
}

# ---------------------------------------------------------------- For Today
# One more place in the lists menu, above the lists: the open tasks of EVERY list that are overdue, due today or due
# in the next 3 days, in the order of their deadlines (Get-ForToday, rules.ps1; shared/fixtures/today.json), each
# with the name of its list. It is not a list: nothing is added to it, and it has no order of its own to change.
# The rows are the very task objects of each list's parsed file, so changing one is changing it in its list: before a
# row is acted on, Enter-TodayList makes its list the open one ($script:proj, $script:items, ...) and every action
# (status, deadline, text, notes, delete, move) then runs and saves exactly as in that list, merging with the file
# if it changed on disk meanwhile (Save-Items). Tasks without an id yet (a list nobody has opened or synced since an
# editor added them) wait for one, so that every change is followed by sync.
$script:todayView = $false
$script:todayLists = @{}   # list name -> @{ Items; Text; Eol; Mtime }: what the rows on screen came from
function Get-TodayData {
  Update-Bindings
  $lists = @{}; $tasks = New-Object System.Collections.ArrayList
  $names = @(Get-ProjectNames)
  foreach ($n in $names) {
    if ($n -eq $script:proj -and -not $script:listBusy -and $null -ne $script:loadedText) {
      # the open list as it is in memory (edits not yet written included)
      $lists[$n] = @{ Items = $script:items; Text = $script:loadedText; Eol = $(if ($script:eol) { $script:eol } else { "`n" }); Mtime = $script:lastWrite }
    } else {
      $path = Proj-Path $n
      try { $mt = (Get-Item -LiteralPath $path -ErrorAction Stop).LastWriteTimeUtc } catch { continue }
      $text = Read-TextFile $path
      if ($null -eq $text) { continue }   # busy in another program: not in the view this time
      $lists[$n] = @{ Items = (Read-Items $text); Text = $text; Eol = (Get-TextEol $text); Mtime = $mt }
    }
    $b = Get-ShareOf $n
    $ro = [bool]($b -and [string]$b['access'] -ne 'edit')
    foreach ($it in $lists[$n].Items) {
      if ($it.Kind -ne 'task' -or -not $it.Id) { continue }
      [void]$tasks.Add(@{ Id = $it.Id; Text = $it.Text; Status = $it.Mark; Due = $it.Due; DueTime = $it.DueTime; Project = $n; Entry = $it; ReadOnly = $ro })
    }
  }
  return @{ Lists = $lists; Rows = @(Get-ForToday $tasks (Get-Date) $names) }
}
function Show-Today {
  if ($script:todayView) { return }
  Commit-Edit
  if ($script:saveFailed) { Save-Items }
  if ($script:saveFailed) { Save-Recovery }
  $script:todayView = $true; $script:sel = $null
  Render
}
function Get-TodayListOf($it) {
  foreach ($k in @($script:todayLists.Keys)) { if ($script:todayLists[$k].Items.IndexOf($it) -ge 0) { return [string]$k } }
  return $null
}
# makes the list of a For Today row the open one (no-op in a list, and for a task of the open list)
function Enter-TodayList($it) {
  if (-not $script:todayView -or $null -eq $it -or $script:items.IndexOf($it) -ge 0) { return }
  if ($script:editItem -or $script:notesBox) { Commit-Edit }   # (into the list it was typed in)
  if ($script:saveFailed) { Save-Items }
  if ($script:saveFailed) { Save-Recovery }
  $name = Get-TodayListOf $it
  if (-not $name) { return }   # (the view was drawn again meanwhile: this row is gone)
  $L = $script:todayLists[$name]
  $script:proj = $name; $script:todo = Proj-Path $name
  Update-ReadOnly
  $script:items = $L.Items; $script:loadedText = $L.Text; $script:eol = $L.Eol
  $script:listBusy = $false; $script:allowRemove.Clear(); $script:undoExtra = $null
  $script:lastWrite = $L.Mtime   # (a file that changed since is then read again by the timer)
}
# a task in its own list: the list opens with the task selected (and its parents open)
function Show-TaskInList($it) {
  $name = Get-TodayListOf $it
  $id = [string]$it.Id
  if (-not $name -or -not $id) { return }
  [void](Open-TaskIn $name $id)
}
# the task with this id in the list $name: the list opens with the task selected (and its parents open). False when
# the list has no such task (any more).
function Open-TaskIn([string]$name, [string]$id) {
  Switch-Project $name
  $at = -1; for ($k = 0; $k -lt $script:items.Count; $k++) { if ($script:items[$k].Kind -eq 'task' -and $script:items[$k].Id -ceq $id) { $at = $k; break } }
  if ($at -lt 0) { return $false }
  $found = $script:items[$at]
  $lvl = $found.Level
  for ($k = $at - 1; $k -ge 0 -and $lvl -gt 0; $k--) {   # its parents, nearest first, open
    $p = $script:items[$k]
    if ($p.Kind -eq 'task' -and $p.Level -lt $lvl) { $script:openState[(Open-Key $p)] = '1'; $lvl = $p.Level }
  }
  Save-State
  $script:sel = $found
  Render
  Set-Sel $found -Focus
  return $true
}
# A tap on a deadline reminder (saqme://task?id=..., or the balloon): the app shows the list that holds the task,
# scrolled to it and highlighted for a moment. Every list is searched, so a task moved meanwhile is found where it is
# now; one that is gone leaves the app as it is (no error).
function Open-TaskById([string]$id) {
  if ($id -cnotmatch '^[0-9a-z]{8,32}$') { return $false }
  foreach ($p in @(Get-ProjectNames)) {
    $has = $false
    foreach ($it in (Read-Items (Read-TextFile (Proj-Path $p)))) { if ($it.Kind -eq 'task' -and $it.Id -ceq $id) { $has = $true; break } }
    if (-not $has) { continue }
    if (-not (Open-TaskIn $p $id)) { return $false }
    Flash-Row (Sel-Row)
    return $true
  }
  return $false
}
$script:flashTimer = $null
function Flash-Row($row) {
  if (-not $row) { return }
  $c = $Accent.Color
  $row.Background = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(110, $c.R, $c.G, $c.B))
  if ($script:flashTimer) { $script:flashTimer.Stop() }
  $script:flashTimer = New-Object System.Windows.Threading.DispatcherTimer
  $script:flashTimer.Interval = [TimeSpan]::FromMilliseconds(1600)
  $script:flashTimer.Add_Tick({
    $script:flashTimer.Stop()
    $r = Sel-Row   # (the rows may have been drawn again meanwhile: the live one)
    if ($r) { Paint-TaskRow $r $true }
  })
  $script:flashTimer.Start()
}

# ---------------------------------------------------------------- the list switcher (docs/design.md, "The list switcher")
# The title at the top is the current list's name with a small chevron: one menu button that opens the lists menu
# (a popup under it: a row per list, then New list). A list's own menu (the old tab menu) is the right-click menu
# of a row, or of the title for the current list.
$script:listNames = @(); $script:listInfo = @{}; $script:titleBtn = $null; $script:titleChev = $null
$script:listsPopup = $null; $script:listsClosedAt = [datetime]::MinValue; $script:listsRefocus = $false
$script:listsRows = New-Object System.Collections.ArrayList

# open tasks of a list, how many of them are due today or earlier, and how many of those are overdue
function Get-ListInfo([string]$name) {
  $r = @{ Open = 0; Due = 0; Over = 0 }
  $now = Get-Date
  foreach ($l in (Read-Lines (Proj-Path $name))) {
    if ($l -notmatch '^\s*[-*]\s+\[[ /!]\]\s*\S') { continue }
    $r.Open++
    if ($l -match '(?i)\sdue:(\d{4}-\d{2}-\d{2})(?:T(\d{1,2}:\d{2}))?(?=\s|$)') {
      try {
        $d = [datetime]::ParseExact($matches[1], 'yyyy-MM-dd', $CI)
        if ((Get-DueTone $matches[1] $matches[2] $false $now) -eq 'over') { $r.Over++; $r.Due++ }
        elseif (($d - $now.Date).Days -le 0) { $r.Due++ }
      } catch {}
    }
  }
  return $r
}

# the little badge of a shared list (people; an eye for a list that is view-only here); its Tag says what it means
function New-ShareBadge([string]$name, $ink) {
  $share = Get-ShareOf $name
  if (-not $share -and -not (Test-SharedByMe $name)) { return $null }
  $bd = New-Object System.Windows.Controls.TextBlock
  $bd.Text = $(if ($share -and [string]$share['access'] -ne 'edit') { G 0xE7B3 } else { G 0xE716 }); $bd.FontFamily = $MDL2; $bd.FontSize = 10.5
  $bd.Foreground = $ink; $bd.VerticalAlignment = 'Center'
  $bd.ToolTip = $(if ($share) { T 'win.share.badgeFrom' @{ host = (Get-ShareHost $share); access = $script:AccessText[[string]$share['access']][2] } } else { T 'win.share.badgeByMe' })
  $bd.Tag = $(if ($share) { T 'win.a11y.sharedFrom' @{ host = (Get-ShareHost $share) } } else { T 'win.a11y.sharedByMe' })
  return $bd
}

function New-TitleButton {
  $name = $(if ($script:todayView) { T 'today.title' } else { [string]$script:proj })
  $open = [bool]($script:listsPopup -and $script:listsPopup.IsOpen)
  $other = @($script:listNames | Where-Object { -not $script:todayView -and $_ -ne $name -and $script:listInfo[$_] -and $script:listInfo[$_].Due -gt 0 })
  $b = New-Control 'disclosure' $name (T 'win.title.help') { param($s, $e) Toggle-ListsMenu }
  if ($script:HasA11y) { $b.IsExpanded = $open }
  $b.CornerRadius = New-Object System.Windows.CornerRadius($Tokens.Radius.control); $b.Padding = '8,4,8,4'; $b.Cursor = 'Hand'; $b.Background = $Clear
  $dp = New-Object System.Windows.Controls.DockPanel
  # (docked to the right, so the first one added is the rightmost: the violet dot, then the chevron, then the badge;
  # the phone reads name, badge, chevron, dot)
  $tip = $name; $help = T 'win.title.help'
  if ($other.Count) {
    $dot = New-Object System.Windows.Shapes.Ellipse; $dot.Width = 7; $dot.Height = 7; $dot.Fill = $Accent; $dot.VerticalAlignment = 'Center'; $dot.Margin = '8,2,0,0'
    [System.Windows.Controls.DockPanel]::SetDock($dot, 'Right'); [void]$dp.Children.Add($dot)
    $tip += "`n" + (T 'win.title.dueIn' @{ lists = ($other -join (T 'win.a11y.sep')) }); $help = T 'win.title.helpDue' @{ lists = ($other -join (T 'win.a11y.sep')) }
  }
  $chev = New-Object System.Windows.Controls.TextBlock
  $chev.Text = G 0xE70D; $chev.FontFamily = $MDL2; $chev.FontSize = 9; $chev.Foreground = $TabInk; $chev.VerticalAlignment = 'Center'; $chev.Margin = '8,2,0,0'
  $chev.RenderTransformOrigin = New-Object System.Windows.Point(0.5, 0.5)
  $chev.RenderTransform = New-Object System.Windows.Media.RotateTransform($(if ($open) { 180 } else { 0 }))
  [System.Windows.Controls.DockPanel]::SetDock($chev, 'Right'); [void]$dp.Children.Add($chev)
  $script:titleChev = $chev
  $label = $name
  $bd = $(if ($script:todayView) { $null } else { New-ShareBadge $name $Faint })
  if ($bd) { $bd.Margin = '8,2,0,0'; [System.Windows.Controls.DockPanel]::SetDock($bd, 'Right'); [void]$dp.Children.Add($bd); $label += (T 'win.a11y.sep') + [string]$bd.Tag }
  $t = New-Object System.Windows.Controls.TextBlock
  $t.Text = $name; $t.FontFamily = $UI; $t.FontSize = $TypeSize.title; $t.FontWeight = 'SemiBold'; $t.Foreground = $Ink
  $t.TextTrimming = 'CharacterEllipsis'; $t.TextWrapping = 'NoWrap'; $t.VerticalAlignment = 'Center'
  [void]$dp.Children.Add($t)
  $b.Child = $dp; $b.ToolTip = $tip; Set-Name $b $label $help; Set-Press $b 0.98
  $b.Add_MouseEnter({ param($s, $e) $s.Background = $TabHover })
  $b.Add_MouseLeave({ param($s, $e) $s.Background = $Clear })
  # opens on the release: a StaysOpen=false popup opened on the press takes the mouse capture and closes itself on
  # that same release (it lands outside the popup, on this title). A click on the title while the menu is open
  # closes it on the press (outside the popup); Toggle-ListsMenu's 250 ms guard ignores the release that follows.
  $b.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true })
  $b.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; Toggle-ListsMenu })
  if (-not $script:todayView) { $b.ContextMenu = New-ListContextMenu $name }   # (For Today is not a list: nothing to rename or share)
  return $b
}

# a list moved one place up or down (the same order file the old tab drag wrote); the lists menu then opens again
function Move-List([string]$name, [int]$by) {
  $names = @(Get-ProjectNames)
  $i = [array]::IndexOf($names, $name); $j = $i + $by
  if ($i -lt 0 -or $j -lt 0 -or $j -ge $names.Count) { return }
  $names[$i], $names[$j] = $names[$j], $names[$i]
  Save-Order $names
  Render-Tabs
  if (-not $SmokeTest) { [void]$w.Dispatcher.BeginInvoke([Action]{ Show-ListsMenu }, [System.Windows.Threading.DispatcherPriority]::Background) }
}
function New-MoveItems([string]$name) {
  $names = @(Get-ProjectNames); $i = [array]::IndexOf($names, $name); $out = @()
  if ($i -gt 0) { $u = New-MenuItem (T 'win.menu.moveUp'); $u.Tag = $name; $u.Add_Click({ param($s, $e) Move-List $s.Tag -1 }); $out += $u }
  if ($i -ge 0 -and $i -lt $names.Count - 1) { $d = New-MenuItem (T 'win.menu.moveDown'); $d.Tag = $name; $d.Add_Click({ param($s, $e) Move-List $s.Tag 1 }); $out += $d }
  return $out
}

# a list's own menu: share, rename, move up / down, delete; for a list shared with you, where it comes from, moving
# and leaving it
function New-ListContextMenu([string]$name) {
  $share = Get-ShareOf $name
  $m = New-Menu
  if ($share) {
    # someone else's list: its name and its deletion are theirs; leaving takes it off this PC only
    $info = New-MenuItem (T 'win.menu.sharedFrom' @{ host = (Get-ShareHost $share); access = $script:AccessText[[string]$share['access']][2] }); $info.IsEnabled = $false
    $mi1 = New-MenuItem (T 'win.menu.rename'); $mi1.IsEnabled = $false; $mi1.ToolTip = T 'win.menu.renameOwner'
    [System.Windows.Controls.ToolTipService]::SetShowOnDisabled($mi1, $true)
    $mi2 = New-MenuItem (T 'win.menu.leave'); $mi2.Tag = $name
    $mi2.Add_Click({ param($s, $e) Leave-SharedList $s.Tag })
    foreach ($x in @($info, (New-Separator), $mi1) + @(New-MoveItems $name) + @($mi2)) { [void]$m.Items.Add($x) }
  } else {
    $mi0 = New-MenuItem (T 'win.menu.share'); $mi0.Tag = $name
    $mi0.Add_Click({ param($s, $e) Show-Share $s.Tag })
    if (-not $script:ownSync) { $mi0.IsEnabled = $false; $mi0.ToolTip = $script:ShareNeedsSync; [System.Windows.Controls.ToolTipService]::SetShowOnDisabled($mi0, $true) }
    $mi1 = New-MenuItem (T 'win.menu.rename'); $mi1.Tag = $name
    $mi1.Add_Click({ param($s, $e) Begin-TabEdit $s.Tag })
    $mi2 = New-MenuItem (T 'win.menu.deleteList'); $mi2.Tag = $name
    $mi2.Add_Click({ param($s, $e) Delete-Project $s.Tag })
    foreach ($x in @($mi0, $mi1) + @(New-MoveItems $name) + @($mi2)) { [void]$m.Items.Add($x) }
  }
  return $m
}
function Show-ListMenu([string]$name, [bool]$below) {
  $m = New-ListContextMenu $name
  $m.PlacementTarget = $script:titleBtn; $m.Placement = $(if ($below) { 'Bottom' } else { 'MousePoint' })
  $m.IsOpen = $true
  $script:openPopup = $m
}

# the title after the menu closed (by a key or a choice at once, by a click outside when its Closed event comes)
function Reset-ListsTitle {
  $script:listsClosedAt = [datetime]::UtcNow
  if ($script:titleBtn) { if ($script:HasA11y) { $script:titleBtn.IsExpanded = $false }; if ($script:titleChev) { $script:titleChev.RenderTransform = New-Object System.Windows.Media.RotateTransform(0) } }
  if ($script:listsRefocus) { $script:listsRefocus = $false; if ($script:titleBtn) { [void]$script:titleBtn.Focus() } }
}
function Close-ListsMenu([bool]$refocus) {
  $script:listsRefocus = $refocus
  if ($script:listsPopup) { $script:listsPopup.IsOpen = $false }
  Reset-ListsTitle
}
function Toggle-ListsMenu {
  if ($script:listsPopup -and $script:listsPopup.IsOpen) { Close-ListsMenu $true; return }
  if (([datetime]::UtcNow - $script:listsClosedAt).TotalMilliseconds -lt 250) { return }   # the click that just closed it
  Show-ListsMenu
}
function Choose-List([string]$name) {
  Close-ListsMenu $true
  if ($name -ne $script:proj) { Switch-Project $name }
}

function Choose-Today {
  Close-ListsMenu $true
  Show-Today
}
# the For Today row of the lists menu: its name, a check when it is open, and how many tasks it shows (red when any is overdue)
function New-TodayRow {
  $rows = @((Get-TodayData).Rows)
  $over = @($rows | Where-Object { $_.Bucket -ceq 'over' }).Count
  $b = New-Control 'radio' (T 'today.title') '' { param($s, $e) Choose-Today }
  if ($script:HasA11y) { $b.IsSelected = $script:todayView }
  $b.CornerRadius = New-Object System.Windows.CornerRadius($Tokens.Radius.control); $b.Padding = '10,9,12,9'; $b.Cursor = 'Hand'; $b.Background = $Clear
  $b.ToolTip = T 'win.lists.todayTip'
  $g = New-Object System.Windows.Controls.Grid
  foreach ($wd in @('22', '*', 'Auto')) { $cd = New-Object System.Windows.Controls.ColumnDefinition; $cd.Width = $wd; $g.ColumnDefinitions.Add($cd) }
  if ($script:todayView) {
    $ck = New-Object System.Windows.Controls.TextBlock; $ck.Text = G 0xE73E; $ck.FontFamily = $MDL2; $ck.FontSize = 11; $ck.Foreground = $Accent
    $ck.VerticalAlignment = 'Top'; $ck.Margin = '0,4,0,0'
    [void]$g.Children.Add($ck)
  }
  $t = New-Object System.Windows.Controls.TextBlock
  $t.Text = T 'today.title'; $t.FontFamily = $UI; $t.FontSize = $TypeSize.label; $t.Foreground = $Ink; $t.TextWrapping = 'Wrap'
  if ($script:todayView) { $t.FontWeight = 'SemiBold' }
  [System.Windows.Controls.Grid]::SetColumn($t, 1); [void]$g.Children.Add($t)
  $label = T 'today.title'
  if ($rows.Count) {
    $vt = New-Object System.Windows.Controls.TextBlock
    $vt.Text = [string]$rows.Count; $vt.FontFamily = $UI; $vt.FontSize = $TypeSize.meta; $vt.Margin = '12,2,0,0'; $vt.VerticalAlignment = 'Top'; Set-Tabular $vt
    $vt.Foreground = $(if ($over) { $Red } else { $Faint })
    [System.Windows.Controls.Grid]::SetColumn($vt, 2); [void]$g.Children.Add($vt)
    $label += (T 'win.a11y.sep') + (TN 'win.a11y.nDueSoon' $rows.Count) + $(if ($over) { (T 'win.a11y.sep') + (TN 'win.a11y.nOverdue' $over) } else { '' })
  }
  $b.Child = $g; Set-Name $b $label; Set-Press $b 1 $GroupPress
  $b.Add_MouseEnter({ param($s, $e) $s.Background = $MenuHover })
  $b.Add_MouseLeave({ param($s, $e) $s.Background = $Clear })
  $b.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; Choose-Today })
  return $b
}

function New-ListRow([string]$name) {
  $cur = ($name -eq $script:proj -and -not $script:todayView)
  $info = $script:listInfo[$name]
  $label = $name
  $b = New-Control 'radio' $name '' { param($s, $e) Choose-List ([string]$s.Tag) }
  if ($script:HasA11y) { $b.IsSelected = $cur }
  $b.Tag = $name; $b.CornerRadius = New-Object System.Windows.CornerRadius($Tokens.Radius.control); $b.Padding = '10,9,12,9'; $b.Cursor = 'Hand'; $b.Background = $Clear
  $g = New-Object System.Windows.Controls.Grid
  foreach ($wd in @('22', '*', 'Auto', 'Auto')) { $cd = New-Object System.Windows.Controls.ColumnDefinition; $cd.Width = $wd; $g.ColumnDefinitions.Add($cd) }
  if ($cur) {
    $ck = New-Object System.Windows.Controls.TextBlock; $ck.Text = G 0xE73E; $ck.FontFamily = $MDL2; $ck.FontSize = 11; $ck.Foreground = $Accent
    $ck.VerticalAlignment = 'Top'; $ck.Margin = '0,4,0,0'
    [void]$g.Children.Add($ck)
  }
  $t = New-Object System.Windows.Controls.TextBlock
  $t.Text = $name; $t.FontFamily = $UI; $t.FontSize = $TypeSize.label; $t.Foreground = $Ink; $t.TextWrapping = 'Wrap'
  if ($cur) { $t.FontWeight = 'SemiBold' }
  [System.Windows.Controls.Grid]::SetColumn($t, 1); [void]$g.Children.Add($t)
  $bd = New-ShareBadge $name $Faint
  if ($bd) {
    $bd.Margin = '8,4,0,0'; $bd.VerticalAlignment = 'Top'; [System.Windows.Controls.Grid]::SetColumn($bd, 2); [void]$g.Children.Add($bd)
    $label += (T 'win.a11y.sep') + [string]$bd.Tag
  }
  $v = $null
  if ($info.Due -gt 0) {
    $v = TN 'win.lists.nDue' $info.Due; $ink = $(if ($info.Over -gt 0) { $Red } else { $Amber })
    $label += (T 'win.a11y.sep') + (TN 'win.a11y.nDue' $info.Due) + $(if ($info.Over -gt 0) { (T 'win.a11y.sep') + (TN 'win.a11y.nOverdue' $info.Over) })
  } elseif ($info.Open -gt 0) { $v = "$($info.Open)"; $ink = $Faint; $label += (T 'win.a11y.sep') + (TN 'win.a11y.nOpen' $info.Open) }
  if ($v) {
    $vt = New-Object System.Windows.Controls.TextBlock
    $vt.Text = $v; $vt.FontFamily = $UI; $vt.FontSize = $TypeSize.meta; $vt.Foreground = $ink; $vt.Margin = '12,2,0,0'; $vt.VerticalAlignment = 'Top'; Set-Tabular $vt
    [System.Windows.Controls.Grid]::SetColumn($vt, 3); [void]$g.Children.Add($vt)
  }
  $b.Child = $g; Set-Name $b $label; Set-Press $b 1 $GroupPress
  $b.Add_MouseEnter({ param($s, $e) $s.Background = $MenuHover })
  $b.Add_MouseLeave({ param($s, $e) $s.Background = $Clear })
  $b.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; Choose-List ([string]$s.Tag) })
  $b.Add_MouseRightButtonUp({ param($s, $e) $e.Handled = $true; $n = [string]$s.Tag; Close-ListsMenu $false; Show-ListMenu $n $false })
  return $b
}

function Show-ListsMenu {
  Commit-Edit
  if ($script:tabEditing) { return }
  $script:listNames = @(Get-ProjectNames)
  foreach ($n in $script:listNames) { $script:listInfo[$n] = Get-ListInfo $n }   # (fresh: the dot may be a minute old)
  $p = New-Object System.Windows.Controls.Primitives.Popup
  $p.AllowsTransparency = $true; $p.StaysOpen = $false; $p.PlacementTarget = $script:titleBtn; $p.Placement = 'Bottom'
  $outer = New-Object System.Windows.Controls.Border
  $outer.Background = $MenuBg; $outer.BorderBrush = $Edge; $outer.BorderThickness = '1'; $outer.CornerRadius = 10; $outer.Padding = '4'; $outer.Margin = '0,0,10,10'
  $col = New-Object System.Windows.Controls.StackPanel
  $col.Width = [math]::Min(320, [math]::Max(200, $w.ActualWidth - 50))
  $script:listsRows.Clear()
  # For Today: above the lists, a card of its own
  $tr = New-TodayRow
  $tc = New-Object System.Windows.Controls.Border
  $tc.Background = $GroupBg; $tc.CornerRadius = New-Object System.Windows.CornerRadius($CardRadius); $tc.Padding = '2'; $tc.Margin = '0,0,0,8'; $tc.Child = $tr
  [void]$col.Children.Add($tc); [void]$script:listsRows.Add($tr)
  $sp = New-Object System.Windows.Controls.StackPanel
  $first = $true
  foreach ($n in $script:listNames) {
    if (-not $first) {
      $hl = New-Object System.Windows.Controls.Border; $hl.Height = 1; $hl.Background = $GroupLine; $hl.Margin = '32,0,8,0'; [void]$sp.Children.Add($hl)
    }
    $first = $false
    $row = New-ListRow $n
    [void]$script:listsRows.Add($row); [void]$sp.Children.Add($row)
  }
  $sv = New-Object System.Windows.Controls.ScrollViewer
  $sv.VerticalScrollBarVisibility = 'Auto'; $sv.HorizontalScrollBarVisibility = 'Disabled'; $sv.Focusable = $false
  $sv.MaxHeight = [math]::Max(120, $w.ActualHeight - 150); $sv.Content = $sp
  $card = New-Object System.Windows.Controls.Border
  $card.Background = $GroupBg; $card.CornerRadius = New-Object System.Windows.CornerRadius($CardRadius); $card.Padding = '2'; $card.Child = $sv
  [void]$col.Children.Add($card)
  # New list: a card of its own after a small gap, in the accent colour
  $nb = New-Control 'button' (T 'win.lists.new') '' { param($s, $e) Close-ListsMenu $false; Begin-TabEdit $null }
  $nb.CornerRadius = New-Object System.Windows.CornerRadius($Tokens.Radius.control); $nb.Padding = '10,9,12,9'; $nb.Cursor = 'Hand'; $nb.Background = $Clear
  $ng = New-Object System.Windows.Controls.StackPanel; $ng.Orientation = 'Horizontal'
  $np = New-Object System.Windows.Controls.TextBlock; $np.Text = G 0xE710; $np.FontFamily = $MDL2; $np.FontSize = 11; $np.Foreground = $Accent; $np.Width = 22; $np.VerticalAlignment = 'Center'
  $nt = New-Object System.Windows.Controls.TextBlock; $nt.Text = T 'win.lists.new'; $nt.FontFamily = $UI; $nt.FontSize = $TypeSize.label; $nt.FontWeight = 'Medium'; $nt.Foreground = $Accent; $nt.VerticalAlignment = 'Center'
  [void]$ng.Children.Add($np); [void]$ng.Children.Add($nt); $nb.Child = $ng; Set-Press $nb 1 $GroupPress
  $nb.Add_MouseEnter({ param($s, $e) $s.Background = $MenuHover })
  $nb.Add_MouseLeave({ param($s, $e) $s.Background = $Clear })
  $nb.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; Close-ListsMenu $false; Begin-TabEdit $null })
  $nc = New-Object System.Windows.Controls.Border
  $nc.Background = $GroupBg; $nc.CornerRadius = New-Object System.Windows.CornerRadius($CardRadius); $nc.Padding = '2'; $nc.Margin = '0,8,0,0'; $nc.Child = $nb
  [void]$col.Children.Add($nc)
  [void]$script:listsRows.Add($nb)
  $outer.Child = $col
  $outer.Add_PreviewKeyDown({ param($s, $e)
    $k = "$($(if ($e.Key -eq 'System') { $e.SystemKey } else { $e.Key }))"
    $shift = ([System.Windows.Input.Keyboard]::Modifiers -band [System.Windows.Input.ModifierKeys]::Shift) -ne 0
    $rows = $script:listsRows; $f = [System.Windows.Input.Keyboard]::FocusedElement; $i = $rows.IndexOf($f)
    if ($k -eq 'Down') { $e.Handled = $true; [void]$rows[($i + 1) % $rows.Count].Focus() }
    elseif ($k -eq 'Up') { $e.Handled = $true; [void]$rows[$(if ($i -le 0) { $rows.Count - 1 } else { $i - 1 })].Focus() }
    elseif ($k -eq 'Home') { $e.Handled = $true; [void]$rows[0].Focus() }
    elseif ($k -eq 'End') { $e.Handled = $true; [void]$rows[$rows.Count - 1].Focus() }
    elseif ($k -eq 'Escape' -or $k -eq 'Tab') { $e.Handled = $true; Close-ListsMenu $true }
    elseif (($k -eq 'Apps' -or ($k -eq 'F10' -and $shift)) -and $i -ge 0 -and $f.Tag) { $e.Handled = $true; $n = [string]$f.Tag; Close-ListsMenu $false; Show-ListMenu $n $true }
  })
  $p.Child = (New-ShadowHost $outer 3 0.3)
  $p.Add_Closed({ param($s, $e) Reset-ListsTitle })
  $script:listsPopup = $p
  $script:listsRefocus = $false
  if ($script:HasA11y) { $script:titleBtn.IsExpanded = $true }
  $script:titleChev.RenderTransform = New-Object System.Windows.Media.RotateTransform(180)
  $p.IsOpen = $true
  $script:openPopup = $p
  $cur = $null; if (-not $script:todayView) { foreach ($r in $script:listsRows) { if ($r.Tag -eq $script:proj) { $cur = $r } } }
  if (-not $cur) { $cur = $script:listsRows[0] }
  [void]$cur.Focus()
}

function Render-Tabs {
  if ($script:tabEditing) { return }
  if ($script:listsPopup -and $script:listsPopup.IsOpen) { return }   # (the timer comes back for it when the menu is closed)
  Update-Bindings
  $script:ownSync = [bool](Read-SyncConfigUi)   # (sharing needs this PC's own sync)
  foreach ($n in @($script:leaving.Keys)) { if (-not (Test-Path -LiteralPath (Proj-Path $n))) { $script:leaving.Remove($n) } }
  $hadFocus = $titleHost.IsKeyboardFocusWithin
  $script:listNames = @(Get-ProjectNames)
  $script:listInfo = @{}
  foreach ($n in $script:listNames) { $script:listInfo[$n] = Get-ListInfo $n }
  $script:titleBtn = New-TitleButton
  $titleHost.Child = $script:titleBtn
  if ($hadFocus) { [void]$script:titleBtn.Focus() }   # keyboard users keep their place
  $script:tabSig = Tab-Signature
}
function Cycle-Project([int]$dir) {
  $names = @(Get-ProjectNames); if ($names.Count -lt 2 -and -not $script:todayView) { return }
  if ($script:todayView) { Switch-Project $(if ($dir -gt 0) { $names[0] } else { $names[$names.Count - 1] }); return }   # (from For Today: the first / last list)
  $i = [array]::IndexOf($names, $script:proj)
  Switch-Project $names[(($i + $dir) % $names.Count + $names.Count) % $names.Count]
}

function Begin-TabEdit($name) {   # a list's name (rename), or $null for a new list
  Commit-Edit
  if ($script:tabEditing) { return }
  if ($name -and (Get-ShareOf ([string]$name))) { Show-Notice (T 'win.notice.renameShared'); return }
  $script:tabEditing = $true
  $box = New-Object System.Windows.Controls.TextBox
  Set-Name $box $(if ($name) { T 'win.lists.nameBox' } else { T 'win.lists.newNameBox' }) (T 'win.lists.nameHelp')
  $box.FontFamily = $UI; $box.FontSize = $TypeSize.label; $box.MinWidth = 160; $box.Padding = '4,3,4,3'
  $box.VerticalAlignment = 'Center'; $box.Background = $StripBg; $box.Foreground = $Ink
  $box.BorderThickness = '0,0,0,1.5'; $box.BorderBrush = $Accent; $box.CaretBrush = $Accent
  $old = [string]$name; $box.Text = $old; $box.Tag = $old
  $hint = New-Object System.Windows.Controls.TextBlock
  $hint.Text = T 'win.lists.new'; $hint.FontFamily = $UI; $hint.FontSize = $TypeSize.label; $hint.Foreground = $Faint; $hint.IsHitTestVisible = $false
  $hint.VerticalAlignment = 'Center'; $hint.Margin = '5,0,0,0'; $hint.Visibility = $(if ($old) { 'Collapsed' } else { 'Visible' })
  $script:tabHint = $hint
  $box.Add_TextChanged({ param($s, $e) $script:tabHint.Visibility = $(if ($s.Text) { 'Collapsed' } else { 'Visible' }) })
  $g = New-Object System.Windows.Controls.Grid
  [void]$g.Children.Add($box); [void]$g.Children.Add((Hide-Decoration $hint))
  $titleHost.Child = $g
  $box.Add_PreviewKeyDown({ param($s, $e)
    if ($e.Key -eq 'Return') { $e.Handled = $true; Finish-TabEdit $s $true }
    elseif ($e.Key -eq 'Escape') { $e.Handled = $true; Finish-TabEdit $s $false } })
  $box.Add_LostKeyboardFocus({ param($s, $e) Finish-TabEdit $s $true })
  [void]$w.Activate(); [void]$box.Focus(); $box.SelectAll()
}

function Finish-TabEdit($box, [bool]$apply) {
  if (-not $script:tabEditing) { return }
  $script:tabEditing = $false
  $old = [string]$box.Tag
  $new = ConvertTo-ProjectName $box.Text   # the same rule as the phone app's (sync-core.ps1)
  if ($apply -and $new -and $new -cne $old) {
    $names = @(Get-ProjectNames)
    if (-not @($names | Where-Object { $_ -eq $new -and $_ -cne $old }).Count) {
      try {
        if ($old) {
          if ($new -eq $old) {   # only the letter case changes: go through a temporary name
            $mid = (Proj-Path $old) + '.renaming'
            [IO.File]::Move((Proj-Path $old), $mid); [IO.File]::Move($mid, (Proj-Path $new))
          } else { Rename-Item -LiteralPath (Proj-Path $old) -NewName "$new.md" -ErrorAction Stop }
          Save-Order @($names | ForEach-Object { if ($_ -eq $old) { $new } else { $_ } })
        } else {
          Write-Utf8 (Proj-Path $new) ''
          Save-Order (@($names) + $new)
        }
      } catch { Render-Tabs; return }
    }
    Switch-Project $new
    return
  }
  Render-Tabs
}

function Delete-Project([string]$name, [switch]$Confirmed) {   # (-Confirmed: the self-check, without the question)
  Commit-Edit
  if (Get-ShareOf $name) { Leave-SharedList $name; return }   # someone else's list: leave it instead
  $names = @(Get-ProjectNames)
  if ($names.Count -le 1) { return }
  if (-not $Confirmed) {
    $r = [System.Windows.MessageBox]::Show($w, (T 'win.ask.deleteListRestorable' @{ list = $name }), 'Saqme To Do', 'YesNo', 'Warning')
    if ("$r" -ne 'Yes') { return }
  }
  $trash = Join-Path $listsDir '.trash'
  if (-not (Test-Path -LiteralPath $trash)) { [void](New-Item -ItemType Directory -Path $trash) }
  $file = "{0}-{1}.md" -f $name, (Get-Date -Format 'yyyyMMdd-HHmmss')
  $count = (Get-TaskIdSet (Read-Items (Read-TextFile (Proj-Path $name)))).Count
  try { Move-Item -LiteralPath (Proj-Path $name) -Destination (Join-Path $trash $file) -ErrorAction Stop } catch { return }
  # into Recently deleted (shown when there is no sync; with sync, Get-DeletedLists takes it from the sync state)
  Add-DeletedJournalEntry @{ key = (New-SaqmeId 10); kind = 'list'; list = $name; at = (Get-NowMs); file = $file; index = [array]::IndexOf($names, $name); count = $count }
  $names = @($names | Where-Object { $_ -ne $name })
  Save-Order $names
  if ($script:proj -eq $name) { Switch-Project $names[0] } else { Render-Tabs }
}

# ---------------------------------------------------------------- window
$w = New-Object System.Windows.Window
$w.WindowStyle = 'None'; $w.AllowsTransparency = $true; $w.Background = $Clear
Set-CrispText $w
$w.Topmost = $false; $w.ShowInTaskbar = $true; $w.ResizeMode = 'CanResize'
$w.Width = 420; $w.MinWidth = 300; $w.MinHeight = 160; $w.Title = 'Saqme To Do'
foreach ($k in $script:Styles.Keys) { $w.Resources[$k] = $script:Styles[$k] }   # tooltips + scrollbar pick these up
$wa = [System.Windows.SystemParameters]::WorkArea
$w.MaxHeight = $wa.Height + 14

$chrome = New-Object System.Windows.Shell.WindowChrome
$chrome.CaptionHeight = 42
$chrome.ResizeBorderThickness = New-Object System.Windows.Thickness(7)
$chrome.GlassFrameThickness = New-Object System.Windows.Thickness(0)
$chrome.CornerRadius = New-Object System.Windows.CornerRadius(0)
$chrome.UseAeroCaptionButtons = $false
[System.Windows.Shell.WindowChrome]::SetWindowChrome($w, $chrome)

if ($script:cfg.width -match '^\d+$')  { $w.Width = [double]$script:cfg.width }
$w.SizeToContent = 'Manual'   # fixed height: the task list scrolls, the add-task footer stays put
$w.Height = $(if ($script:cfg.height -match '^\d+$') { [double]$script:cfg.height } else { 520 })

# window icon (taskbar, Alt+Tab): decoded large, so Windows scales it down to the device size instead of up from 64 px
if (Test-Path -LiteralPath $iconFile) {
  try {
    $ico = New-Object System.Windows.Media.Imaging.BitmapImage
    $ico.BeginInit(); $ico.UriSource = New-Object System.Uri($iconFile); $ico.DecodePixelHeight = 256
    $ico.CacheOption = 'OnLoad'; $ico.EndInit(); $ico.Freeze(); $w.Icon = $ico
  } catch {}
}

$outer = New-Object System.Windows.Controls.Border
$outer.Background = $Card; $outer.BorderBrush = $Edge; $outer.BorderThickness = '1'
$outer.CornerRadius = $Tokens.Radius.container; $outer.Margin = '7'
$dock = New-Object System.Windows.Controls.DockPanel
$outer.Child = $dock; $w.Content = (New-ShadowHost $outer 2 0.35)

# tab strip (drag empty space to move the widget)
$strip = New-Object System.Windows.Controls.Border
$strip.Background = $StripBg; $strip.CornerRadius = New-Object System.Windows.CornerRadius(($Tokens.Radius.container - 1), ($Tokens.Radius.container - 1), 0, 0); $strip.Padding = '8,8,6,0'
$strip.BorderBrush = $Line; $strip.BorderThickness = '0,0,0,1'
$stripGrid = New-Object System.Windows.Controls.Grid
foreach ($wd in @('Auto', '*', 'Auto', 'Auto', 'Auto', 'Auto', 'Auto')) { $cd = New-Object System.Windows.Controls.ColumnDefinition; $cd.Width = $wd; $stripGrid.ColumnDefinitions.Add($cd) }
# Settings: a menu icon (Lucide "menu", three lines; 24-unit grid, 1.75 stroke, round caps) in the tab-ink colour; the hover wash is the tabs'
$menuPath = New-Object System.Windows.Shapes.Path
$menuPath.Data = [System.Windows.Media.Geometry]::Parse('M 4 12 h 16 M 4 6 h 16 M 4 18 h 16')
$menuPath.Stroke = $TabInk; $menuPath.StrokeThickness = 1.75
$menuPath.StrokeLineJoin = 'Round'; $menuPath.StrokeStartLineCap = 'Round'; $menuPath.StrokeEndLineCap = 'Round'
$menuPath.Width = 24; $menuPath.Height = 24; $menuPath.Fill = $Clear
$menuBox = New-Object System.Windows.Controls.Viewbox
$menuBox.Width = 21; $menuBox.Height = 21; $menuBox.Child = $menuPath
# (a toggle button: pressed while Settings is open, and then it closes them; Update-Header)
$logo = New-Control 'togglebutton' '' '' { param($s, $e) Toggle-Settings }
$logo.Child = $menuBox; $logo.Background = $Clear; $logo.Margin = '3,0,9,6'; $logo.VerticalAlignment = 'Center'
$logo.Padding = '3'; $logo.CornerRadius = New-Object System.Windows.CornerRadius($Tokens.Radius.control)
$logo.Cursor = 'Hand'; Set-Press $logo 0.92
Register-Words { Set-Name $script:logo (T 'win.header.settings') (T 'win.header.settingsKeys'); $script:logo.ToolTip = T 'win.header.settings' }
if ($script:HasA11y) { $logo.IsChecked = $false }
[System.Windows.Shell.WindowChrome]::SetIsHitTestVisibleInChrome($logo, $true)
$logo.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true; Toggle-Settings })
$logo.Add_MouseEnter({ param($s, $e) if ($script:view -eq 'list') { $s.Background = $TabHover } })
$logo.Add_MouseLeave({ param($s, $e) $s.Background = $(if ($script:view -eq 'list') { $Clear } else { $Selected }) })
[void]$stripGrid.Children.Add($logo)
# the title: the current list's name, which opens the lists menu (Render-Tabs fills it); it takes the room the
# buttons on its right leave, and a long name ends in an ellipsis
$titleHost = New-Object System.Windows.Controls.Border
$titleHost.VerticalAlignment = 'Center'; $titleHost.HorizontalAlignment = 'Left'; $titleHost.Margin = '0,0,4,6'
[System.Windows.Shell.WindowChrome]::SetIsHitTestVisibleInChrome($titleHost, $true)
[System.Windows.Controls.Grid]::SetColumn($titleHost, 1); [void]$stripGrid.Children.Add($titleHost)
$countText = New-Object System.Windows.Controls.TextBlock
$countText.FontFamily = $UI; $countText.FontSize = $TypeSize.small; $countText.Foreground = $Faint; Set-Tabular $countText
$countText.VerticalAlignment = 'Center'; $countText.Margin = '6,0,4,5'
$countText.Visibility = 'Collapsed'   # per-tab counts already show open tasks
[System.Windows.Controls.Grid]::SetColumn($countText, 2)   # (not shown: the tabs show open counts)

# sync status (hidden while sync is off) and a badge when edits on two devices collided
$syncBox = New-Object System.Windows.Controls.StackPanel
$syncBox.Orientation = 'Horizontal'; $syncBox.VerticalAlignment = 'Center'; $syncBox.Margin = '4,0,2,5'
$conflictBadge = New-Control 'button' '' '' { param($s, $e) Show-View 'conflicts' }
$conflictBadge.CornerRadius = New-Object System.Windows.CornerRadius($Tokens.Radius.control); $conflictBadge.Padding = '8,2,8,3'; $conflictBadge.Cursor = 'Hand'
$conflictBadge.Background = $AmberSoft; $conflictBadge.Visibility = 'Collapsed'; $conflictBadge.Margin = '0,0,3,0'; $conflictBadge.VerticalAlignment = 'Center'
Register-Words {
  # (its name is how many there are, once there are any: Update-SyncIndicator)
  Set-Name $script:conflictBadge (T 'win.conflicts.title') (T 'win.header.conflictsHelp'); $script:conflictBadge.ToolTip = T 'win.header.conflictsTip'
}
$cbText = New-Object System.Windows.Controls.TextBlock; $cbText.FontFamily = $UI; $cbText.FontSize = $TypeSize.small; $cbText.FontWeight = 'Medium'; $cbText.Foreground = $Amber
$conflictBadge.Child = $cbText; Set-Press $conflictBadge 0.94
$conflictBadge.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true; Show-View 'conflicts' })
# the cloud glyph is a button whose name says the sync state in words (the glyph and its colour are extra)
$syncButton = New-Control 'button' '' '' { param($s, $e) Request-Sync; Show-View 'sync' }
# (its name is the sync state in words, its tooltip too: Update-SyncIndicator)
Register-Words { Set-Name $script:syncButton (T 'win.header.sync') (T 'win.header.syncHelp') }
$syncGlyph = New-Object System.Windows.Controls.TextBlock
$syncGlyph.FontFamily = $MDL2; $syncGlyph.FontSize = 13
$syncButton.Child = $syncGlyph; $syncButton.Padding = '5,4,5,3'; $syncButton.Cursor = 'Hand'; Set-Press $syncButton 0.92
$syncButton.Background = $Clear; $syncButton.Visibility = 'Collapsed'; $syncButton.VerticalAlignment = 'Center'
$syncButton.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true; Request-Sync; Show-View 'sync' })
foreach ($x in @($conflictBadge, $syncButton)) { [System.Windows.Shell.WindowChrome]::SetIsHitTestVisibleInChrome($x, $true); [void]$syncBox.Children.Add($x) }
[System.Windows.Controls.Grid]::SetColumn($syncBox, 2); [void]$stripGrid.Children.Add($syncBox)

function New-WinButton([int]$code, [string]$tip, [bool]$danger, [scriptblock]$onActivate) {
  $b = New-Control 'button' $tip '' $onActivate
  $b.Width = 28; $b.Height = 26; $b.CornerRadius = New-Object System.Windows.CornerRadius($Tokens.Radius.control)
  $b.Background = $Clear; $b.Cursor = 'Hand'; $b.ToolTip = $tip; $b.Margin = '1,0,0,5'; $b.VerticalAlignment = 'Center'
  $b.Tag = $danger
  [System.Windows.Shell.WindowChrome]::SetIsHitTestVisibleInChrome($b, $true)
  $t = New-Object System.Windows.Controls.TextBlock
  $t.Text = G $code; $t.FontFamily = $MDL2; $t.FontSize = 9.5; $t.Foreground = $TabInk
  $t.HorizontalAlignment = 'Center'; $t.VerticalAlignment = 'Center'
  $b.Child = $t; Set-Press $b 0.92
  $b.Add_MouseEnter({ param($s, $e) if ($s.Tag) { $s.Background = $CloseHover; $s.Child.Foreground = $CloseGlyph } else { $s.Background = $TabHover } })
  $b.Add_MouseLeave({ param($s, $e) $s.Background = $Clear; $s.Child.Foreground = $TabInk })
  return $b
}
$menuBtn = New-WinButton 0xE712 '' $false { param($s, $e) Show-AppMenu $s }
$minBtn  = New-WinButton 0xE921 '' $false { param($s, $e) Commit-Edit; $w.WindowState = 'Minimized' }
$maxBtn  = New-WinButton 0xE922 '' $false { param($s, $e) Commit-Edit; Toggle-Max }
$clsBtn  = New-WinButton 0xE8BB '' $true { param($s, $e) Commit-Edit; $w.Close() }
Register-Words {
  foreach ($x in @(@($script:menuBtn, 'win.header.options'), @($script:minBtn, 'win.header.minimize'), @($script:maxBtn, 'win.header.fullscreen'), @($script:clsBtn, 'win.header.close'))) {
    $words = T $x[1]; Set-Name $x[0] $words; $x[0].ToolTip = $words
  }
  if ($script:maxed) { $script:maxBtn.ToolTip = T 'win.header.restore' }
}
$col = 3
foreach ($x in @($menuBtn, $minBtn, $maxBtn, $clsBtn)) { [System.Windows.Controls.Grid]::SetColumn($x, $col); [void]$stripGrid.Children.Add($x); $col++ }
$strip.Child = $stripGrid
[System.Windows.Controls.DockPanel]::SetDock($strip, 'Top'); [void]$dock.Children.Add($strip)

$strip.Add_MouseLeftButtonDown({
  param($s, $e)
  Commit-Edit
  if ($e.ClickCount -ge 2) { Toggle-Max; return }
  if ($script:maxed) { return }
  try { $w.DragMove() } catch {}
  try { Set-Content -Path $posFile -Value ("{0},{1}" -f [int]$w.Left, [int]$w.Top) } catch {}
})

$script:maxed = $false
function Toggle-Max {
  if (-not $script:maxed) {
    $script:restore = @{ L = $w.Left; T = $w.Top; W = $w.ActualWidth; H = $w.ActualHeight; S = $w.SizeToContent }
    $w.SizeToContent = 'Manual'
    $w.Left = $wa.Left - 7; $w.Top = $wa.Top - 7; $w.Width = $wa.Width + 14; $w.Height = $wa.Height + 14
    $script:maxed = $true; $maxBtn.Child.Text = G 0xE923; $maxBtn.ToolTip = T 'win.header.restore'
  } else {
    $r = $script:restore
    $w.Left = $r.L; $w.Top = $r.T; $w.Width = $r.W
    if ($r.S -eq 'Height') { $w.SizeToContent = 'Height' } else { $w.Height = $r.H }
    $script:maxed = $false; $maxBtn.Child.Text = G 0xE922; $maxBtn.ToolTip = T 'win.header.fullscreen'
  }
}
# double-clicking the title bar maximizes natively; route that to our own fullscreen toggle
$w.Add_StateChanged({ if ($w.WindowState -eq 'Maximized') { $w.WindowState = 'Normal'; if (-not $script:maxed) { Toggle-Max } } })
$script:posDirty = $false
$w.Add_LocationChanged({ $script:posDirty = $true })
$minBtn.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true; Commit-Edit; $w.WindowState = 'Minimized' })
$maxBtn.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true; Commit-Edit; Toggle-Max })
$clsBtn.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true; Commit-Edit; $w.Close() })

function Restart-Widget {
  Commit-Edit
  if ($script:mutexHeld) { $mutex.ReleaseMutex(); $script:mutexHeld = $false }
  Start-Process wscript.exe -ArgumentList "`"$Launcher`""
  Quit-App
}

$menuBtn.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true; Show-AppMenu $s })
function Show-AppMenu($s) {
  Commit-Edit
  $m = New-Menu
  $open = New-MenuItem (T 'win.app.notepad')
  $open.Add_Click({ Start-Process notepad.exe -ArgumentList "`"$($script:todo)`"" })
  $folder = New-MenuItem (T 'win.app.folder')
  $folder.Add_Click({ Start-Process explorer.exe -ArgumentList "`"$listsDir`"" })
  $fit = New-MenuItem (T 'win.app.fit')
  $fit.Add_Click({ if ($script:maxed) { Toggle-Max }; $w.SizeToContent = 'Height'; $w.UpdateLayout(); $fh = [math]::Min($w.ActualHeight, $wa.Height * 0.85); $w.SizeToContent = 'Manual'; $w.Height = $fh; $script:sizeDirty = $true })
  $theme = New-MenuItem (T 'win.header.settings')
  $theme.Add_Click({ Toggle-Settings })
  $test = New-MenuItem (T 'win.notif.test')
  $test.Add_Click({ Show-Toast 'Saqme To Do' (T 'remind.test') $script:proj })
  $reload = New-MenuItem (T 'win.app.reload')
  $reload.Add_Click({ [void](Use-Loaded (Load-Items)); Render })
  $trashItem = New-MenuItem (T 'win.trash.title')
  $trashItem.Add_Click({ Show-View 'trash' })
  foreach ($x in @($theme, $trashItem, $open, $folder, $fit, $test, $reload)) { [void]$m.Items.Add($x) }
  if ($script:sync) {
    $sn = New-MenuItem (T 'win.sync.now')
    $sn.Add_Click({ Request-Sync })
    [void]$m.Items.Insert(1, $sn)
  }
  $m.PlacementTarget = $s; $m.Placement = 'Bottom'; $m.IsOpen = $true
}

# add-task line: a card of its own at the bottom, drawn like one more row of the list ("+" in the chip column)
$addGrid = New-Object System.Windows.Controls.Grid
$addBorder = New-Object System.Windows.Controls.Border
$addBorder.Background = $GroupBg; $addBorder.CornerRadius = New-Object System.Windows.CornerRadius($CardRadius)
$addBorder.Padding = '0,10,8,10'; $addBorder.Margin = "$CardInset,8,$CardInset,$CardInset"
$addBox = New-Object System.Windows.Controls.TextBox
Register-Words { Set-Name $script:addBox (T 'win.add.name') (T 'win.add.help') }
$addBox.FontFamily = $UI; $addBox.FontSize = $TypeSize.body; $addBox.Background = $Clear; $addBox.Foreground = $Ink
$addBox.BorderThickness = '0'; $addBox.Padding = "$($RowTextX - 2),0,0,0"; $addBox.CaretBrush = $Accent
$ph = New-Object System.Windows.Controls.TextBlock
$ph.Text = (G 0xE710); $ph.FontFamily = $MDL2; $ph.FontSize = 11; $ph.Foreground = $Accent
$ph.IsHitTestVisible = $false; $ph.VerticalAlignment = 'Center'; $ph.Margin = "$(2 + $RowChipX + 3),0,0,0"
$phText = New-Object System.Windows.Controls.TextBlock
$phText.FontFamily = $UI; $phText.FontSize = $TypeSize.body; $phText.Foreground = $Faint
$phText.IsHitTestVisible = $false; $phText.VerticalAlignment = 'Center'; $phText.Margin = "$RowTextX,0,0,0"
[void]$addGrid.Children.Add($addBox); [void]$addGrid.Children.Add((Hide-Decoration $ph)); [void]$addGrid.Children.Add((Hide-Decoration $phText))
Register-Words { $script:phText.Text = T 'win.add.name' }
$addBorder.Child = $addGrid
[System.Windows.Controls.DockPanel]::SetDock($addBorder, 'Bottom'); [void]$dock.Children.Add($addBorder)
# the Settings views' bottom line, where the add-task line is in the list: the version (Update-VersionDisplay)
$verBar = New-Object System.Windows.Controls.Border
$verBar.Margin = "$CardInset,2,$CardInset,10"; $verBar.Visibility = 'Collapsed'
[System.Windows.Controls.DockPanel]::SetDock($verBar, 'Bottom'); [void]$dock.Children.Add($verBar)

# a short message above the add line ("Deleted ...  Undo", "Not saved ..."); it goes away by itself
$notice = New-Object System.Windows.Controls.Border
$notice.Margin = "$CardInset,8,$CardInset,0"; $notice.Padding = "$CardPad,8,8,8"; $notice.Visibility = 'Collapsed'
$notice.CornerRadius = New-Object System.Windows.CornerRadius($CardRadius)
$noticeGrid = New-Object System.Windows.Controls.Grid
foreach ($wd in @('*', 'Auto')) { $cd = New-Object System.Windows.Controls.ColumnDefinition; $cd.Width = $wd; $noticeGrid.ColumnDefinitions.Add($cd) }
$noticeText = New-Object System.Windows.Controls.TextBlock
$noticeText.FontFamily = $UI; $noticeText.FontSize = $TypeSize.meta; $noticeText.TextWrapping = 'Wrap'; $noticeText.VerticalAlignment = 'Center'
try { [System.Windows.Automation.AutomationProperties]::SetLiveSetting($noticeText, 'Polite') } catch {}   # read out (.NET 4.7.1+)
[void]$noticeGrid.Children.Add($noticeText)
$notice.Child = $noticeGrid
[System.Windows.Controls.DockPanel]::SetDock($notice, 'Bottom'); [void]$dock.Children.Add($notice)
$noticeTimer = New-Object System.Windows.Threading.DispatcherTimer
$noticeTimer.Interval = [TimeSpan]::FromSeconds(8)
$noticeTimer.Add_Tick({ $noticeTimer.Stop(); $notice.Visibility = 'Collapsed' })
function Update-NoticeColors {
  $notice.Background = $ButtonBg; $noticeText.Foreground = $Ink
  if ($noticeGrid.Children.Count -gt 1) { $noticeGrid.Children[1].Child.Foreground = $Accent }
}
function Show-Notice([string]$text, [switch]$Undo) {
  $noticeText.Text = $text
  if ($noticeGrid.Children.Count -gt 1) { $noticeGrid.Children.RemoveAt(1) }
  if ($Undo) {
    $b = New-TextButton (T 'win.notice.undo') { $notice.Visibility = 'Collapsed'; Undo-Last }
    $b.ToolTip = 'Ctrl+Z'; $b.Margin = '8,-4,0,-4'; [System.Windows.Controls.Grid]::SetColumn($b, 1); [void]$noticeGrid.Children.Add($b)
  }
  Update-NoticeColors
  $notice.Visibility = 'Visible'
  $noticeTimer.Stop(); $noticeTimer.Start()
}

$addBox.Add_GotKeyboardFocus({ Commit-Edit })
$addBox.Add_TextChanged({ $phText.Visibility = $(if ($addBox.Text) { 'Collapsed' } else { 'Visible' }) })
$addBox.Add_PreviewKeyDown({
  param($s, $e)
  if ($e.Key -eq 'Return') {
    $e.Handled = $true
    $t = $s.Text.Trim()
    if ($t) { $s.Text = ''; Add-Task $t }
  } elseif ($e.Key -eq 'Escape') {
    $e.Handled = $true; $s.Text = ''; [System.Windows.Input.Keyboard]::ClearFocus(); [void]$w.Focus()
  }
})

# task list (and the Settings views): the cards are inset from the window by the list's margin; the scrollbar is
# drawn over that margin instead of taking a column of its own, so the cards stay centred whether it shows or not
$scroll = New-Object System.Windows.Controls.ScrollViewer
$scroll.VerticalScrollBarVisibility = 'Auto'; $scroll.HorizontalScrollBarVisibility = 'Disabled'; $scroll.Margin = '0,4,0,0'
$scroll.Focusable = $false   # not a Tab stop of its own (the rows are)
$scroll.Template = [Windows.Markup.XamlReader]::Parse(@'
<ControlTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" TargetType="ScrollViewer">
  <Grid Background="{TemplateBinding Background}">
    <ScrollContentPresenter x:Name="PART_ScrollContentPresenter" Margin="{TemplateBinding Padding}" CanContentScroll="{TemplateBinding CanContentScroll}"/>
    <ScrollBar x:Name="PART_VerticalScrollBar" HorizontalAlignment="Right" Margin="0,2,3,4" Cursor="Arrow"
               Maximum="{TemplateBinding ScrollableHeight}" ViewportSize="{TemplateBinding ViewportHeight}"
               Value="{Binding VerticalOffset, Mode=OneWay, RelativeSource={RelativeSource TemplatedParent}}"
               Visibility="{TemplateBinding ComputedVerticalScrollBarVisibility}"/>
  </Grid>
</ControlTemplate>
'@)
$list = New-AccessibleList 'list' ''   # (named by Render: the list's tasks, or the Settings view)
$list.Margin = "$CardInset,0,$CardInset,4"
$list.UseLayoutRounding = $true   # (the hairlines stay one crisp pixel)
$scroll.Content = $list
$tabGroup = 0
foreach ($area in @($strip, $scroll, $addBorder, $verBar)) {
  [System.Windows.Input.KeyboardNavigation]::SetTabNavigation($area, 'Local'); [System.Windows.Input.KeyboardNavigation]::SetTabIndex($area, $tabGroup); $tabGroup++
}

# ---------------------------------------------------------------- moving between views (docs/design.md, "Motion")
# Settings moves as on an iPhone: a page that opens slides in from the right over the one it came from, which moves a
# little to the left and dims; Back does the reverse. Opening Settings from the list, and going back to it, is a quick
# fade (the header's list name, sync and Options fade with it). The view left behind is its own elements, moved to
# $ghost, over or under the new view and taking no clicks, Tab or focus; they go when the move ends. The new view takes
# clicks and keys at once, keyboard focus included. A move while one runs ends that one first, so quick clicks never
# leave two views or one half moved. With Windows' animation effects off, or the window not on screen, nothing moves.
$ghostHost = New-Object System.Windows.Controls.Border
$ghostHost.Margin = $scroll.Margin; $ghostHost.ClipToBounds = $true; $ghostHost.IsHitTestVisible = $false; $ghostHost.Visibility = 'Collapsed'
[System.Windows.Input.KeyboardNavigation]::SetTabNavigation($ghostHost, 'None')
$ghost = New-Object System.Windows.Controls.StackPanel
$ghostHost.Child = $ghost
$stage = New-Object System.Windows.Controls.Grid   # where the view is: the view, and the one leaving
$stage.ClipToBounds = $true
[void]$stage.Children.Add($scroll); [void]$stage.Children.Add($ghostHost)
[void]$dock.Children.Add($stage)
$scrollShift = New-Object System.Windows.Media.TranslateTransform; $scroll.RenderTransform = $scrollShift
$ghostShift = New-Object System.Windows.Media.TranslateTransform; $ghostHost.RenderTransform = $ghostShift
# the phone app's numbers (app.js), ease-out cubic: a page 280 ms; Settings from the list and back a fade through (the
# view left behind out in 90 ms, the new one in from 60 ms on, in 160 ms, so the two never show at once); the header's
# parts out in 120 ms, in like the view
$MoveMs = 280; $FadeOutMs = 90; $FadeDelay = 60; $FadeMs = 160; $HeadOutMs = 120
$moveEase = New-Object System.Windows.Media.Animation.CubicEase; $moveEase.EasingMode = 'EaseOut'; $moveEase.Freeze()
$script:move = $null   # the move that runs: @{ Kind; Tracks (what goes from where to where, in how long); Header }
$script:shownView = $null; $script:movedAt = [datetime]::MinValue; $script:swallowUp = $false
# '' = as Windows says; 'off' = never (renders of a view at rest); 'on' = always, also off screen (the self-check);
# 'hold' = a move is set up but waits at its first frame (renders of frames: Show-ViewMoveAt)
$script:motion = ''
$moveTimer = New-Object System.Windows.Threading.DispatcherTimer
$moveTimer.Add_Tick({ Finish-ViewMove })
function Test-Motion {
  if ($script:motion) { return $script:motion -ne 'off' }
  return ([System.Windows.SystemParameters]::ClientAreaAnimation -and [System.Windows.SystemParameters]::UIEffects -and $w.IsVisible -and $w.WindowState -ne 'Minimized')
}
function Get-ViewDepth([string]$v) { $d = 0; while ($v -ne 'list' -and $d -lt 9) { $v = Get-ViewParent $v; $d++ }; return $d }
function New-Track($target, $prop, [double]$from, [double]$to, [double]$ms, [double]$rest, [double]$delay = 0) { return @{ T = $target; P = $prop; From = $from; To = $to; Ms = $ms; Rest = $rest; Delay = $delay } }
# Instead of $list.Children.Clear() in Render: the view's elements go away, or, when another view comes and things may
# move, to the ghost (scrolled as they were) while the new view moves in. Then the header follows the view.
function Clear-View {
  $from = $script:shownView; $to = $script:view
  $script:shownView = $to
  if ($from -eq $to) { $list.Children.Clear(); Update-Header; return }
  $script:movedAt = [datetime]::UtcNow
  Finish-ViewMove
  if ($null -eq $from -or -not $list.Children.Count -or -not (Test-Motion)) {
    $list.Children.Clear(); $scroll.ScrollToTop(); Update-Header; return
  }
  # (keyboard focus in the view that leaves goes to the window meanwhile; Render puts it where it belongs)
  if ($list.IsKeyboardFocusWithin) { [void]$w.Focus() }
  $top = $scroll.VerticalOffset
  $old = @($list.Children); $list.Children.Clear()
  foreach ($c in $old) { [void]$ghost.Children.Add($c) }
  $ghost.Margin = New-Object System.Windows.Thickness($list.Margin.Left, ($list.Margin.Top - $top), $list.Margin.Right, 0)
  # (both opaque while they move: the window's surface; not $Card, which the grouped lists' $script:card is too)
  $ghostHost.Background = $outer.Background; $scroll.Background = $outer.Background
  $ghostHost.Visibility = 'Visible'
  $scroll.ScrollToTop()
  $wd = $(if ($stage.ActualWidth -gt 0) { $stage.ActualWidth } else { $w.Width })
  $PX = [System.Windows.Media.TranslateTransform]::XProperty; $PY = [System.Windows.Media.TranslateTransform]::YProperty; $PO = [System.Windows.UIElement]::OpacityProperty
  $kind = $(if ($from -eq 'list' -or $to -eq 'list') { 'fade' } elseif ((Get-ViewDepth $to) -lt (Get-ViewDepth $from)) { 'back' } else { 'push' })
  $tracks = New-Object System.Collections.ArrayList
  if ($kind -eq 'push') {
    [System.Windows.Controls.Panel]::SetZIndex($ghostHost, 0); [System.Windows.Controls.Panel]::SetZIndex($scroll, 1)
    [void]$tracks.Add((New-Track $ghostShift $PX 0 (-0.3 * $wd) $MoveMs 0)); [void]$tracks.Add((New-Track $ghostHost $PO 1 0.5 $MoveMs 1))
    [void]$tracks.Add((New-Track $scrollShift $PX $wd 0 $MoveMs 0))
  } elseif ($kind -eq 'back') {
    [System.Windows.Controls.Panel]::SetZIndex($ghostHost, 2); [System.Windows.Controls.Panel]::SetZIndex($scroll, 1)
    [void]$tracks.Add((New-Track $ghostShift $PX 0 $wd $MoveMs 0))
    [void]$tracks.Add((New-Track $scrollShift $PX (-0.3 * $wd) 0 $MoveMs 0)); [void]$tracks.Add((New-Track $scroll $PO 0.5 1 $MoveMs 1))
  } else {
    [System.Windows.Controls.Panel]::SetZIndex($ghostHost, 2); [System.Windows.Controls.Panel]::SetZIndex($scroll, 1)
    [void]$tracks.Add((New-Track $ghostHost $PO 1 0 $FadeOutMs 1))
    [void]$tracks.Add((New-Track $scroll $PO 0 1 $FadeMs 1 $FadeDelay)); [void]$tracks.Add((New-Track $scrollShift $PY 8 0 $FadeMs 0 $FadeDelay))
  }
  $script:move = @{ Kind = $kind; Tracks = $tracks; Header = $false }
  if (($from -eq 'list') -ne ($to -eq 'list')) {
    # the header's list name, sync and Options fade out into Settings, in out of them (Update-Header ends it)
    $script:move.Header = $true
    foreach ($x in @($titleHost, $syncBox, $menuBtn)) {
      $x.Visibility = 'Visible'
      if ($to -eq 'list') { [void]$tracks.Add((New-Track $x $PO 0 1 $FadeMs 1 $FadeDelay)) } else { [void]$tracks.Add((New-Track $x $PO 1 0 $HeadOutMs 1)) }
    }
  }
  Update-Header
  if ($script:motion -eq 'hold') { Show-ViewMoveAt 0; return }
  $longest = 0
  foreach ($t in $tracks) {
    $a = New-Object System.Windows.Media.Animation.DoubleAnimation($t.From, $t.To, (New-Object System.Windows.Duration([TimeSpan]::FromMilliseconds($t.Ms))))
    $a.EasingFunction = $moveEase; $a.BeginTime = [TimeSpan]::FromMilliseconds($t.Delay)
    $t.T.SetValue($t.P, [double]$t.From)   # (where it waits until it begins)
    $t.T.BeginAnimation($t.P, $a)
    $longest = [math]::Max($longest, $t.Delay + $t.Ms)
  }
  $moveTimer.Interval = [TimeSpan]::FromMilliseconds($longest + 40); $moveTimer.Start()
}
# the move as it stands $ms into it (renders of its frames; the first frame of a move that waits)
function Show-ViewMoveAt([double]$ms) {
  if (-not $script:move) { return }
  foreach ($t in $script:move.Tracks) {
    $p = ($ms - $t.Delay) / $t.Ms; if ($p -lt 0) { $p = 0.0 } elseif ($p -gt 1) { $p = 1.0 }
    $p = $moveEase.Ease($p)
    $t.T.BeginAnimation($t.P, $null); $t.T.SetValue($t.P, [double]($t.From + ($t.To - $t.From) * $p))
  }
}
# the move that runs ends now: the ghost goes, the view and the header are as they are at rest
function Finish-ViewMove {
  $moveTimer.Stop()
  $m = $script:move
  if (-not $m) { return }
  $script:move = $null
  foreach ($t in $m.Tracks) { $t.T.BeginAnimation($t.P, $null); $t.T.SetValue($t.P, [double]$t.Rest) }
  $ghost.Children.Clear(); $ghostHost.Visibility = 'Collapsed'
  $scroll.Background = $null
  [System.Windows.Controls.Panel]::SetZIndex($ghostHost, 0); [System.Windows.Controls.Panel]::SetZIndex($scroll, 0)
  Update-Header
}
# The header in Settings (any view but the list): only ☰, pressed (the selected tint, ink), and the window buttons. The
# list's name, sync and conflicts, and Options step aside, keeping their room (Hidden: nothing moves, the strip still
# drags the window); while a move fades them, it sets their visibility when it ends.
function Update-Header {
  $in = $script:view -ne 'list'
  $logo.Background = $(if ($in) { $Selected } elseif ($logo.IsMouseOver) { $TabHover } else { $Clear })
  $menuPath.Stroke = $(if ($in) { $Ink } else { $TabInk })
  if ($script:HasA11y) { $logo.IsChecked = $in }
  $fading = $script:move -and $script:move.Header
  foreach ($x in @($titleHost, $syncBox, $menuBtn)) {
    $x.IsHitTestVisible = -not $in
    if (-not $fading) { $x.Visibility = $(if ($in) { 'Hidden' } else { 'Visible' }) }
  }
}
# a double click whose first click opened a view is one click: its second press, landing on that view, does nothing
$script:pressAt = [datetime]::MinValue
$w.Add_PreviewMouseLeftButtonDown({ param($s, $e)
  $now = [datetime]::UtcNow
  $second = $e.ClickCount -ge 2 -and $script:movedAt -gt $script:pressAt -and ($now - $script:movedAt).TotalMilliseconds -lt 500
  $script:pressAt = $now
  if ($second) { $e.Handled = $true; $script:swallowUp = $true } })
$w.Add_PreviewMouseLeftButtonUp({ param($s, $e) if ($script:swallowUp) { $script:swallowUp = $false; $e.Handled = $true } })
# (keys anywhere in the window, also with keyboard focus on the window itself: the focus ring, Set-InputKind)
$w.AddHandler([System.Windows.UIElement]::PreviewKeyDownEvent, [System.Windows.Input.KeyEventHandler]{ param($s, $e) Watch-KeyInput $e }, $true)

# ---------------------------------------------------------------- render
function Build-Tree {
  $roots = New-Object System.Collections.ArrayList
  $stack = New-Object System.Collections.ArrayList
  foreach ($it in $script:items) {
    $node = [pscustomobject]@{ Item = $it; Kids = (New-Object System.Collections.ArrayList) }
    if ($it.Kind -eq 'raw') { [void]$roots.Add($node); $stack.Clear(); continue }
    while ($stack.Count -gt 0 -and $stack[$stack.Count - 1].Item.Level -ge $it.Level) { $stack.RemoveAt($stack.Count - 1) }
    if ($stack.Count -eq 0) { [void]$roots.Add($node) } else { [void]$stack[$stack.Count - 1].Kids.Add($node) }
    [void]$stack.Add($node)
  }
  return ,$roots
}

function Node-Rank($it) { if ($it.Text -eq '') { return 0 } else { return (Rank $it.Mark) } }

# a task, then (when open) its notes and subtasks: active first, then postponed, then closed. All in the open card;
# the hairline above a row starts at its text, so a subtask's hairlines are indented with it.
function Render-Node($node) {
  [void]$script:visible.Add($node.Item)
  $row = New-Row $node; [void]$script:rows.Add($row)
  Add-CardRow $row ($RowTextX + $node.Item.Level * $Tokens.Row.indent)
  $open = Is-Open $node
  if ($script:notesEditing -eq $node.Item) { $open = $true }
  if (-not $open) { return }
  if ($node.Item.Notes -or $script:notesEditing -eq $node.Item) { Add-CardRow (New-Notes $node.Item) -Joined }
  foreach ($r in 0, 1, 2) {
    foreach ($c in $node.Kids) { if ((Node-Rank $c.Item) -eq $r) { Render-Node $c } }
  }
}

# the headings of the list's cards line up with the status chips
$ListHeadX = 2 + $RowChipX

function Toggle-Completed {
  Commit-Edit
  $script:cfg.showCompleted = $(if ($script:cfg.showCompleted -eq '1') { '0' } else { '1' })
  Save-Settings; Render
}
# the Completed heading: "Completed · 2" with a chevron at the right end; it shows or hides the card under it
function New-CompletedHeading([int]$count, [bool]$show) {
  $h = New-Control 'disclosure' (TN 'win.list.completedName' $count) (T 'win.list.completedHelp') { param($s, $e) Toggle-Completed }
  if ($script:HasA11y) { $h.IsExpanded = $show }
  $h.Padding = "$ListHeadX,3,$($CardPad - 2),3"; $h.Cursor = 'Hand'; $h.Background = $Clear
  $h.CornerRadius = New-Object System.Windows.CornerRadius($Tokens.Radius.control)
  $g = New-Object System.Windows.Controls.Grid
  foreach ($wd in @('Auto', 'Auto', '*', 'Auto')) { $cd = New-Object System.Windows.Controls.ColumnDefinition; $cd.Width = $wd; $g.ColumnDefinitions.Add($cd) }
  $lbl = New-Text (T 'win.list.completed') $TypeSize.small $Faint; $lbl.FontWeight = 'Medium'; $lbl.VerticalAlignment = 'Center'
  $num = New-Text " $([char]0x00B7) $count" $TypeSize.small $Faint; $num.VerticalAlignment = 'Center'; Set-Tabular $num
  $chev = New-Text $(if ($show) { G 0xE70D } else { G 0xE76C }) 9 $Faint; $chev.FontFamily = $MDL2; $chev.VerticalAlignment = 'Center'
  [System.Windows.Controls.Grid]::SetColumn($num, 1); [System.Windows.Controls.Grid]::SetColumn($chev, 3)
  foreach ($x in @($lbl, $num, $chev)) { [void]$g.Children.Add($x) }
  $h.Child = $g
  $h.Add_MouseEnter({ param($s, $e) $s.Child.Children[0].Foreground = $Ink })
  $h.Add_MouseLeave({ param($s, $e) $s.Child.Children[0].Foreground = $Faint })
  $h.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; Toggle-Completed })
  return $h
}

# The list: its tasks in a card (a heading line or a blank line in the file starts a new one), then Postponed and
# Completed, each a card under its own heading. Done, postponed and the other states look as they always did.
# Below this window width a task's deadline, subtask count and notes mark go under its text rather than beside it:
# the text column would get too narrow for one line otherwise.
$MetaBelowW = 380; $script:metaBelow = $false

# For Today (see its section above): Overdue, Today and Next 3 days, a card each, every row with its list's name
function Render-Today([bool]$fromSettings, [bool]$hadFocus) {
  Set-Name $list (T 'win.today.listName')
  $data = Get-TodayData
  $script:todayLists = $data.Lists
  $script:visible = New-Object System.Collections.ArrayList; $script:rows = New-Object System.Collections.ArrayList
  $heads = @{ over = (T 'today.over'); today = (T 'today.today'); soon = (T 'today.soon') }
  foreach ($bucket in 'over', 'today', 'soon') {
    $in = @($data.Rows | Where-Object { $_.Bucket -ceq $bucket })
    if (-not $in.Count) { continue }
    Add-Heading $heads[$bucket] $ListHeadX
    foreach ($r in $in) {
      $it = $r.Task.Entry
      # (a flat list: the task by itself; its subtasks are in its own list)
      $node = [pscustomobject]@{ Item = $it; Kids = (New-Object System.Collections.ArrayList); ReadOnly = [bool]$r.Task.ReadOnly; List = [string]$r.Task.Project }
      [void]$script:visible.Add($it)
      $row = New-Row $node; [void]$script:rows.Add($row)
      Add-CardRow $row $RowTextX
      if (($it.Notes -and (Is-Open $node)) -or $script:notesEditing -eq $it) { Add-CardRow (New-Notes $it) -Joined }
    }
  }
  Close-Card
  if (-not $script:visible.Count) {
    $e = New-Text (T 'win.today.empty') $TypeSize.body $Faint
    $e.Margin = "$ListHeadX,24,$CardPad,8"
    [void]$list.Children.Add($e)
  }
  $countText.Text = ''
  if ($script:sel -and $script:visible.IndexOf($script:sel) -lt 0) { $script:sel = $null }
  $f = [System.Windows.Input.Keyboard]::FocusedElement
  Set-Sel $script:sel -Focus:($hadFocus -and ($null -eq $f -or $f -eq $w -or -not $f.IsVisible))
  if ($fromSettings -and $hadFocus -and -not $script:sel -and $logo) { [void]$logo.Focus() }
}

function Render {
  if ($script:editItem -or $script:notesBox) { return }
  $script:metaBelow = $w.Width -lt $MetaBelowW
  Render-Tabs
  Update-ReadOnly
  if ($script:view -ne 'list') { Render-Settings; return }
  $addBorder.Visibility = $(if ($script:readOnly -or $script:todayView) { 'Collapsed' } else { 'Visible' })
  $fromSettings = $script:renderedView -ne 'list'; $script:renderedView = 'list'
  $hadFocus = $list.IsKeyboardFocusWithin -or ($fromSettings -and $verBar.IsKeyboardFocusWithin)
  $verBar.Visibility = 'Collapsed'
  Clear-View; Reset-Groups
  if ($script:HasA11y) { $list.Role = 'list' }
  if ($script:todayView) { Render-Today $fromSettings $hadFocus; return }
  Set-Name $list (T 'win.list.name' @{ list = $script:proj })
  $share = Get-ShareOf $script:proj
  if ($share) {
    # a list someone shares with this PC: where it comes from; for a view-only one also that it can't be changed
    $sst = $(if ($script:sync -and $script:sync.Shares) { @($script:sync.Shares | Where-Object { $_.Id -eq [string]$share['id'] })[0] } else { $null })
    $trouble = $(if ($sst -and @('offline', 'error') -contains $sst.State) { T 'win.list.notSynced' @{ why = (Convert-KnownText $sst.Message) } } else { '' })
    if ($script:readOnly -or $trouble) {
      $txt = $(if ($script:readOnly) { T 'win.list.viewOnly' @{ host = (Get-ShareHost $share) } } else { T 'win.list.sharedFrom' @{ host = (Get-ShareHost $share) } }) + $(if ($trouble) { ' ' + $trouble } else { '' })
      $note = New-Text $txt $TypeSize.meta $(if ($trouble) { $Ink } else { $Faint }); $note.Margin = "$ListHeadX,2,$CardPad,2"
      [void]$list.Children.Add($note)
    }
  }
  $before = $list.Children.Count
  $script:visible = New-Object System.Collections.ArrayList; $script:rows = New-Object System.Collections.ArrayList
  $titleTaken = $false; $total = 0; $done = 0
  foreach ($it in $script:items) {
    if ($it.Kind -eq 'task' -and $it.Text -ne '' -and $it.Mark -ne '-' -and $it.Mark -ne '~') { $total++; if ($it.Mark -eq 'x') { $done++ } }
  }
  $postponed = New-Object System.Collections.ArrayList
  $closed    = New-Object System.Collections.ArrayList
  foreach ($n in (Build-Tree)) {
    $it = $n.Item
    if ($it.Kind -eq 'raw') {
      if (-not $titleTaken -and $it.Raw -match '^#\s+(.*)$') { $titleTaken = $true; continue }
      if ($it.Raw -match '^\s*$') { Close-Card; continue }   # a blank line ends a card
      if ($it.Raw -match '^#+\s*(.*)$') { Add-Heading $matches[1] $ListHeadX; continue }
      Add-Footnote $it.Raw $Ink $ListHeadX
      continue
    }
    $r = Node-Rank $it
    if ($r -eq 1) { [void]$postponed.Add($n); continue }
    if ($r -eq 2) { [void]$closed.Add($n); continue }
    $script:renderSection = 'active'; Render-Node $n
  }

  if ($postponed.Count) {
    Add-Heading (T 'win.list.postponed') $ListHeadX
    $script:renderSection = 'postponed'; foreach ($n in $postponed) { Render-Node $n }
  }

  if ($closed.Count) {
    $show = $script:cfg.showCompleted -eq '1'
    Add-Heading (New-CompletedHeading $closed.Count $show)
    $script:renderSection = 'closed'; if ($show) { foreach ($n in $closed) { Render-Node $n } }
  }
  Close-Card

  if ($script:listBusy) { $addBorder.Visibility = 'Collapsed' }
  if ($list.Children.Count -eq $before) {   # (nothing but the shared-list note)
    $e = New-Text $(if ($script:listBusy) { T 'win.list.busy' @{ list = $script:proj } }
                    elseif ($share -and -not (Test-Path -LiteralPath $script:todo)) { T 'win.list.gettingIt' }
                    elseif ($script:readOnly) { T 'win.list.emptyViewOnly' } else { T 'win.list.empty' }) $TypeSize.body $Faint
    $e.Margin = "$ListHeadX,24,$CardPad,8"
    [void]$list.Children.Add($e)
  }

  $countText.Text = $(if ($total) { "$done/$total" } else { '' })
  if ($script:sel -and $script:visible.IndexOf($script:sel) -lt 0) { $script:sel = $null }
  # the rows were rebuilt: keep a keyboard user on the selected task (one Tab stop for the list either way)
  $f = [System.Windows.Input.Keyboard]::FocusedElement
  Set-Sel $script:sel -Focus:($hadFocus -and ($null -eq $f -or $f -eq $w -or -not $f.IsVisible))
  # back from Settings with the keyboard and no task selected: focus goes back to the Settings button that opened it
  if ($fromSettings -and $hadFocus -and -not $script:sel -and $logo) { [void]$logo.Focus() }
}

# ---------------------------------------------------------------- settings view (logo / ... > Settings / Ctrl+,)
# Settings is a short list of sections, each a page of its own, so a narrow window stays easy to scan (docs/setup.md
# names them). Every view is a grouped list (docs/design.md): cards of one-line rows, where places to go have a
# chevron, actions are rows in violet (red when risky) and explanations are footnotes under the card. Rare and risky
# actions sit at the bottom, under Advanced. A quiet line under every Settings view says the version, with a dot when
# an update needs a look (it opens Updates); the tray icon's tooltip says it too.
$script:view = 'list'
# (in this order; the last two are a card of their own, "App")
# (their names: Register-Words below)
$script:SettingsPages = [ordered]@{ general = ''; notifications = ''; sync = ''; yourlists = ''; ai = ''; updates = ''; about = '' }
# where Back (the header, Esc) goes from each view
$script:ViewParent = @{ settings = 'list'; share = 'list'; keys = 'general'; language = 'general'; pair = 'sync'; conflicts = 'sync'; trash = 'yourlists'; backups = 'yourlists' }
foreach ($k in @($script:SettingsPages.Keys)) { $script:ViewParent[$k] = 'settings' }
Register-Words {
  $p = $script:SettingsPages
  $p.general = T 'win.settings.general'; $p.notifications = T 'win.settings.notifications'; $p.sync = T 'win.settings.sync'; $p.yourlists = T 'win.settings.yourlists'
  $p.ai = T 'win.settings.ai'; $p.updates = T 'win.settings.updates'; $p.about = T 'win.settings.about'
  # (list: "General - back to the list" is what a screen reader hears on a view's header)
  $script:ViewTitles = @{ list = (T 'win.view.list'); settings = (T 'win.header.settings'); keys = (T 'win.keys.title'); language = (T 'language.title'); pair = (T 'win.pair.title')
                          conflicts = (T 'win.conflicts.title'); trash = (T 'win.trash.title'); backups = (T 'win.backups.title'); share = (T 'win.share.title') }
  foreach ($k in @($p.Keys)) { $script:ViewTitles[$k] = $p[$k] }
}
$script:advancedOpen = $false; $script:focusKey = ''; $script:renderedView = 'list'
function Get-ViewParent([string]$v) { if ($script:ViewParent.ContainsKey($v)) { return $script:ViewParent[$v] }; return 'settings' }
# opens a view; keyboard focus goes to the control whose key (Get-FocusKey) is $focus, else to the view's header
function Show-View([string]$v, [string]$focus = '') {
  Commit-Edit
  $script:view = $v; $script:focusKey = $focus
  Render
}
# Back (the header, Esc): one level up, with focus on what opened the view just left
function Go-Back {
  $from = $script:view
  Show-View (Get-ViewParent $from) "open-$from"
}
# the controls inside an element, depth first (the logical tree, which a view is built of)
function Get-Controls($root, $acc = $null) {
  if ($null -eq $acc) { $acc = New-Object System.Collections.ArrayList }
  foreach ($c in [System.Windows.LogicalTreeHelper]::GetChildren($root)) {
    if ($c -is [System.Windows.UIElement]) { [void]$acc.Add($c); [void](Get-Controls $c $acc) }
  }
  return ,$acc
}
# what finds a control again after a view is rebuilt: its AutomationId, else its name
function Get-FocusKey($el) {
  $id = [System.Windows.Automation.AutomationProperties]::GetAutomationId($el)
  if ($id) { return $id }
  return [System.Windows.Automation.AutomationProperties]::GetName($el)
}
function Find-Control($root, [string]$key) {
  foreach ($c in (Get-Controls $root)) { if ($c.Focusable -and (Get-FocusKey $c) -eq $key) { return $c } }
  return $null
}
# a path under %APPDATA% and friends written that way (shorter, and without the account name)
function Format-Path([string]$p) {
  foreach ($v in 'LOCALAPPDATA', 'APPDATA', 'USERPROFILE') {
    $base = ([string][Environment]::GetEnvironmentVariable($v)).TrimEnd('\')
    if ($base -and $p.StartsWith($base + '\', [StringComparison]::OrdinalIgnoreCase)) { return "%$v%" + $p.Substring($base.Length) }
  }
  return $p
}
$startupLnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'Saqme To Do.lnk'
function Set-StartWithWindows([bool]$on) {
  if ($on) {
    $sh = New-Object -ComObject WScript.Shell
    $l = $sh.CreateShortcut($startupLnk)
    $l.TargetPath = Join-Path $env:WINDIR 'System32\wscript.exe'
    $l.Arguments = '"' + $Launcher + '"'
    $appHome = Split-Path -Parent $Launcher   # (the install's folder: it stays when the version changes)
    $l.WorkingDirectory = $appHome; $l.IconLocation = (Join-Path $appHome 'assets\saqme.ico') + ',0'; $l.Description = 'Saqme To Do'
    $l.Save()
  } elseif (Test-Path -LiteralPath $startupLnk) { Remove-Item -LiteralPath $startupLnk -Force }
}
# Keyboard shortcuts: @('', heading) starts a card, @(keys, what it does) is a row, @('#', text) the card's footnote. The
# keys as printed on them (Enter, Esc, Ctrl...); the arrows' names are words (Up, Down, Left, Right: win.key.*)
Register-Words {
  $arrows = { param([string]$keys) foreach ($a in 'Up', 'Down', 'Left', 'Right') { $keys = $keys -creplace "\b$a\b", (T "win.key.$($a.ToLowerInvariant())") }; $keys }
  $script:Keybinds = @(
    @('', (T 'win.keys.tasks')),
    @((& $arrows 'Up / Down'), (T 'win.keys.prevNext')),
    @('Enter', (T 'win.keys.edit')),
    @('Space', (T 'win.keys.done')),
    @((& $arrows 'Right / Left'), (T 'win.keys.openClose')),
    @((& $arrows 'Alt+Up / Alt+Down'), (T 'win.keys.move')),
    @('Ctrl+Z', (T 'win.keys.undo')),
    @('Ctrl+D', (T 'win.row.deadline')),
    @('Ctrl+I', (T 'win.row.notes')),
    @('Ctrl+M', (T 'win.keys.taskMenu')),
    @('Ctrl+N', (T 'win.keys.newTask')),
    @('Esc', (T 'win.keys.clearSel')),
    @('#', (T 'win.keys.tasksNote')),
    @('', (T 'win.keys.editing')),
    @('Enter', (T 'win.keys.saveNew')),
    @('Shift+Enter', (T 'win.keys.saveSub')),
    @('Enter', (T 'win.keys.stop')),
    @((& $arrows 'Up / Down'), (T 'win.keys.editPrevNext')),
    @('Tab / Shift+Tab', (T 'win.keys.indent')),
    @('Esc', (T 'win.keys.cancel')),
    @('Ctrl+Enter', (T 'win.keys.saveNotes')),
    @('', (T 'win.keys.app')),
    @('Tab / Shift+Tab', (T 'win.keys.moveAround')),
    @((& $arrows 'Left / Right'), (T 'win.keys.switchLists')),
    @((& $arrows 'Down'), (T 'win.keys.openMenu')),
    @('Enter / Space', (T 'win.keys.useButton')),
    @('Shift+F10', (T 'win.keys.menu')),
    @('Ctrl+Tab / Ctrl+Shift+Tab', (T 'win.keys.nextList')),
    @((& $arrows 'Up / Down / Home / End'), (T 'win.keys.moveInMenu')),
    @('Ctrl+,', (T 'win.keys.settings')),
    @('Esc', (T 'win.keys.back')),
    @('#', (T 'win.keys.appNote'))
  )
}

function Toggle-Settings {
  Show-View $(if ($script:view -eq 'list') { 'settings' } else { 'list' })
}
function Set-Theme([string]$pref) {
  $script:cfg.theme = $pref; Save-Settings
  Apply-Theme (Resolve-Theme $pref)
}
function New-Text([string]$text, [double]$size, $brush) {
  $t = New-Object System.Windows.Controls.TextBlock
  $t.Text = $text; $t.FontFamily = $UI; $t.FontSize = $size; $t.Foreground = $brush; $t.TextWrapping = 'Wrap'
  return $t
}
# the "needs a look" mark: a small violet dot (always next to words that say what it is about)
function New-Dot {
  $d = New-Object System.Windows.Shapes.Ellipse; $d.Width = 7; $d.Height = 7; $d.Fill = $Accent
  return $d
}

# ---------------------------------------------------------------- grouped lists (docs/design.md, "Grouped lists")
# The task list and every Settings view are built the same way, top to bottom in $list: an optional heading, a card
# of one-line rows, an optional footnote under the card, then the next card. A card is not a container: its rows are
# siblings in $list (selection, editing and drag and drop find the task rows there). Each row has the card's colour,
# the first and the last carry its rounded corners, and the hairline between two rows starts where the lower row's
# text starts. A row says one thing: what is said under a setting elsewhere goes to the footnote, the value on the
# right, the tooltip, or the description a screen reader reads.
$script:card = $null; $script:blocks = 0; $script:headed = $false
function Reset-Groups { $script:card = $null; $script:blocks = 0; $script:headed = $false }
# the room above a new heading or card: none under its heading, the gap between cards, a little at the top of a view
function Get-BlockGap { if ($script:headed) { return 0 } elseif ($script:blocks) { return $CardGap } else { return 6 } }
function Set-Top($el, [double]$top) { $m = $el.Margin; $el.Margin = New-Object System.Windows.Thickness($m.Left, $top, $m.Right, $m.Bottom) }
# a heading over the next card: small, quiet, sentence case. $el: its text, or a control (the Completed disclosure)
function Add-Heading($el, [double]$x = $CardPad) {
  Close-Card
  if ($el -is [string]) {
    $t = New-Text $el $TypeSize.small $Faint; $t.FontWeight = 'Medium'; $t.TextWrapping = 'NoWrap'; $t.TextTrimming = 'CharacterEllipsis'
    $t.Margin = "$x,0,$CardPad,6"; $el = $t
  } else { $el.Margin = '0,0,0,3' }
  Set-Top $el (Get-BlockGap)
  [void]$list.Children.Add($el); $script:blocks++; $script:headed = $true
}
# a row of the open card (the first row opens one). $lineX: where the hairline above it starts (its text);
# -Joined: it continues the row above (a task's notes), with no hairline between them
function Add-CardRow($row, [double]$lineX = $CardPad, [switch]$Joined) {
  if (-not $script:card) {
    $script:card = New-Object System.Collections.ArrayList
    $row.Margin = "0,$(Get-BlockGap),0,0"; $script:blocks++; $script:headed = $false
    $row.CornerRadius = New-Object System.Windows.CornerRadius($CardRadius, $CardRadius, 0, 0)
  } else {
    $row.Margin = $NoMargin
    if (-not $Joined) {
      $l = New-Object System.Windows.Controls.Border; $l.Height = 1; $l.Background = (Get-HairlineBrush $lineX); $l.Tag = $lineX
      $l.IsHitTestVisible = $false; $l.SnapsToDevicePixels = $true
      [void]$list.Children.Add($l)
    }
  }
  [void]$script:card.Add($row)
  [void]$list.Children.Add($row)
}
$NoMargin = New-Object System.Windows.Thickness(0)
# a hairline's brush: the card's colour up to x, the hairline colour from there (one per x and theme, frozen)
$script:hairlineBrushes = @{}
function Get-HairlineBrush([double]$x) {
  $k = "$($script:themeName)|$x"
  $b = $script:hairlineBrushes[$k]
  if (-not $b) {
    $b = New-Object System.Windows.Media.LinearGradientBrush
    $b.MappingMode = 'Absolute'; $b.StartPoint = New-Object System.Windows.Point($x, 0); $b.EndPoint = New-Object System.Windows.Point(($x + 1), 0)
    $b.GradientStops.Add((New-Object System.Windows.Media.GradientStop($GroupBg.Color, 0)))
    $b.GradientStops.Add((New-Object System.Windows.Media.GradientStop($GroupLine.Color, 1)))
    $b.Freeze(); $script:hairlineBrushes[$k] = $b
  }
  return $b
}
# ends the open card: its last row gets the bottom corners
function Close-Card {
  $c = $script:card; $script:card = $null
  if (-not $c -or -not $c.Count) { return }
  $top = $(if ($c.Count -eq 1) { $CardRadius } else { 0 })
  $c[$c.Count - 1].CornerRadius = New-Object System.Windows.CornerRadius($top, $top, $CardRadius, $CardRadius)
}
# the footnote under a card: what its rows mean, when that is not obvious (iOS group footers)
function Add-Footnote([string]$text, $brush = $Faint, [double]$x = $CardPad) {
  Close-Card
  $t = New-Text $text $TypeSize.meta $brush; $t.Margin = "$x,6,$CardPad,0"
  [void]$list.Children.Add($t)
}
# a quiet paragraph of its own, between cards; and something that is not a card (a QR code), with the same spacing
function Add-Note([string]$text, $brush = $Faint) {
  $t = New-Text $text $TypeSize.meta $brush; $t.Margin = "$CardPad,0,$CardPad,0"
  Add-Loose $t
}
function Add-Loose($el) {
  Close-Card
  Set-Top $el (Get-BlockGap)
  [void]$list.Children.Add($el); $script:blocks++; $script:headed = $false
}

# A row's content, all on one line: [icon] label ...... [dot] value [trailing]. The label is cut with "..." if the
# row is too narrow (callers put the whole text in the tooltip where that can happen); the value is short and muted.
#   -LongValue: the value may be long (a version of a task's text): it takes the room and is the one cut short
#   -Icon: a glyph before the label; -Lead: a short text there instead (a step's number)
function New-RowGrid([string]$label, [string]$value = '', $trailing = $null, [switch]$Dot, $LabelBrush = $null, [int]$Icon = 0, [switch]$LongValue, [string]$Lead = '') {
  $g = New-Object System.Windows.Controls.Grid; $g.VerticalAlignment = 'Center'
  foreach ($wd in @('Auto', $(if ($LongValue) { 'Auto' } else { '*' }), $(if ($LongValue) { '*' } else { 'Auto' }), 'Auto')) {
    $cd = New-Object System.Windows.Controls.ColumnDefinition; $cd.Width = $wd; $g.ColumnDefinitions.Add($cd)
  }
  if ($Icon) {
    $ic = New-Text (G $Icon) 14 $TabInk; $ic.FontFamily = $MDL2; $ic.TextWrapping = 'NoWrap'; $ic.Width = 16; $ic.TextAlignment = 'Center'; $ic.VerticalAlignment = 'Center'; $ic.Margin = '0,1,12,0'
    [void]$g.Children.Add((Hide-Decoration $ic))
  } elseif ($Lead) {
    $ld = New-Text $Lead $TypeSize.body $TabInk; $ld.TextWrapping = 'NoWrap'; $ld.Width = 16; $ld.TextAlignment = 'Center'; $ld.VerticalAlignment = 'Center'; $ld.Margin = '0,0,12,0'; Set-Tabular $ld
    [void]$g.Children.Add($ld)
  }
  $l = New-Text $label $TypeSize.body $(if ($LabelBrush) { $LabelBrush } else { $Ink })
  $l.TextWrapping = 'NoWrap'; $l.TextTrimming = 'CharacterEllipsis'; $l.VerticalAlignment = 'Center'
  [System.Windows.Controls.Grid]::SetColumn($l, 1); [void]$g.Children.Add($l)
  if ($value -or $Dot) {
    # (a long value fills the room left of the trailing part, right-aligned, and is the one cut short)
    if ($LongValue) { $vp = New-Object System.Windows.Controls.DockPanel; $vp.LastChildFill = $true; $vp.HorizontalAlignment = 'Right' }   # (its dot stays next to it)
    else { $vp = New-Object System.Windows.Controls.StackPanel; $vp.Orientation = 'Horizontal' }
    $vp.VerticalAlignment = 'Center'; $vp.Margin = '12,0,0,0'
    if ($Dot) { $d = New-Dot; $d.VerticalAlignment = 'Center'; $d.Margin = '0,1,8,0'; [void]$vp.Children.Add($d) }
    if ($value) {
      $v = New-Text $value $TypeSize.body $Faint; $v.TextWrapping = 'NoWrap'; $v.VerticalAlignment = 'Center'; Set-Tabular $v
      if ($LongValue) { $v.TextTrimming = 'CharacterEllipsis'; $v.TextAlignment = 'Right' }
      [void]$vp.Children.Add($v)
    }
    [System.Windows.Controls.Grid]::SetColumn($vp, 2); [void]$g.Children.Add($vp)
  }
  if ($trailing) {
    $trailing.VerticalAlignment = 'Center'; $m = $trailing.Margin
    $trailing.Margin = New-Object System.Windows.Thickness(($m.Left + 10), $m.Top, $m.Right, $m.Bottom)
    [System.Windows.Controls.Grid]::SetColumn($trailing, 3); [void]$g.Children.Add($trailing)
  }
  return $g
}
function Set-RowBox($b, $content) {
  $b.Background = $GroupBg; $b.Padding = "$CardPad,6,$($CardPad - 2),6"; $b.MinHeight = $RowMinH; $b.Child = $content
}
# a row that does nothing by itself: a value, or a control at its end (a switch, a choice, a box, a small button)
function New-InfoRow([string]$label, [string]$value = '', $trailing = $null, [switch]$Dot, [string]$Tip = '', [int]$Icon = 0, [switch]$LongValue, [string]$Lead = '') {
  $b = New-Object System.Windows.Controls.Border
  Set-RowBox $b (New-RowGrid $label $value $trailing -Dot:$Dot -Icon $Icon -LongValue:$LongValue -Lead $Lead)
  if ($Tip) { $b.ToolTip = $Tip }
  return $b
}
# a row that is one button: the whole row reacts to the mouse (hover, pressed) and to Enter / Space. $do gets $arg.
# $id: its AutomationId, the key Get-FocusKey finds it by again after the view is rebuilt
function New-RowButton([string]$name, [string]$help, $content, [scriptblock]$do, $arg = $null, [string]$id = '', [string]$role = 'button') {
  $b = New-Control $role $name $help { param($s, $e) & $s.Tag.Do $s.Tag.Arg }
  if ($id) { [System.Windows.Automation.AutomationProperties]::SetAutomationId($b, $id) }
  Set-RowBox $b $content
  $b.Cursor = 'Hand'; $b.Tag = @{ Do = $do; Arg = $arg }
  if ($help) { $b.ToolTip = $help }
  $b.Add_MouseEnter({ param($s, $e) $s.Background = $GroupHover })
  $b.Add_MouseLeave({ param($s, $e) $s.Background = $GroupBg })
  # pressed: the row tints (Set-Press: and fades back when let go); without a11y.cs, here
  if ($script:HasA11y) { Set-Press $b 1 $GroupPress } else { $b.Add_PreviewMouseLeftButtonDown({ param($s, $e) $s.Background = $GroupPress }) }
  $b.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; if (-not $script:HasA11y) { $s.Background = $GroupHover }; & $s.Tag.Do $s.Tag.Arg })
  return $b
}
function New-Chevron { $c = New-Text (G 0xE76C) 11 $TabInk; $c.FontFamily = $MDL2; $c.TextWrapping = 'NoWrap'; $c.Margin = '0,1,0,0'; return (Hide-Decoration $c) }
# a row that opens another view (a Settings page, Keyboard shortcuts, Pair phone, ...): label, value, chevron. Its key
# is "open-<view>", so Back puts keyboard focus on it again. -Name / -Help: what a screen reader says (and the tooltip)
function New-LinkRow([string]$label, [string]$value, [string]$view, [switch]$Dot, [string]$Name = '', [string]$Help = '', [int]$Icon = 0) {
  # (the page's name stays whole and its status is the one cut short: Georgian and German names run long)
  $g = New-RowGrid $label $value (New-Chevron) -Dot:$Dot -Icon $Icon -LongValue
  return (New-RowButton $(if ($Name) { $Name } else { $label }) $Help $g { param($v) Show-View $v } $view "open-$view")
}
# a row that does something: its label in violet, or red when it is risky (-Danger). -Name: when the label alone
# does not say enough to a screen reader
function New-ActionRow([string]$label, [scriptblock]$do, $arg = $null, [switch]$Danger, [string]$Name = '', [string]$Help = '', [string]$Value = '', [switch]$Dot) {
  $g = New-RowGrid $label $Value $null -Dot:$Dot -LabelBrush $(if ($Danger) { $Red } else { $Accent })
  return (New-RowButton $(if ($Name) { $Name } else { $label }) $Help $g $do $arg)
}
# a switch row: the switch at the end; a click anywhere on the row flips it too
function New-SwitchRow([string]$label, [bool]$on, [scriptblock]$onToggle, [string]$help = '') {
  $tg = New-Toggle $on $onToggle $label
  if ($help) { Set-Name $tg $label $help }
  $r = New-InfoRow $label '' $tg
  $r.Tag = $tg; $r.Cursor = 'Hand'
  # (the whole row is the switch: pressed, it tints like a row that is a button)
  $r.Add_PreviewMouseLeftButtonDown({ param($s, $e) $s.Background = $GroupPress })
  $r.Add_PreviewMouseLeftButtonUp({ param($s, $e) $s.Background = $GroupBg })   # (before the switch takes the release)
  $r.Add_MouseLeave({ param($s, $e) $s.Background = $GroupBg })
  $r.Add_MouseLeftButtonUp({ param($s, $e) if (-not $e.Handled) { $e.Handled = $true; & $s.Tag.Tag.F (-not $s.Tag.Tag.On) } })
  return $r
}
# a small button at the end of a row (Restore, Leave, Connect): text only, violet or red
function New-TextButton([string]$text, [scriptblock]$onClick, $fg = $null, $arg = $null) {
  $b = New-Control 'button' $text '' { param($s, $e) & $s.Tag.F $s.Tag.A }
  $b.Background = $Clear; $b.CornerRadius = New-Object System.Windows.CornerRadius($Tokens.Radius.control); $b.Padding = '8,3,8,4'; $b.Margin = '0,-3,-6,-3'; $b.Cursor = 'Hand'
  $b.Child = (New-Text $text $TypeSize.body $(if ($fg) { $fg } else { $Accent })); $b.Child.TextWrapping = 'NoWrap'
  $b.Tag = @{ F = $onClick; A = $arg }; Set-Press $b 0.96
  $b.Add_MouseEnter({ param($s, $e) $s.Background = $GroupPress })
  $b.Add_MouseLeave({ param($s, $e) $s.Background = $Clear })
  $b.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; & $s.Tag.F $s.Tag.A })
  return $b
}
# a text box that is a whole row (a link to paste), with an optional button at its end; $hint: shown while it is empty
function New-InputRow($box, [string]$hint, $button = $null) {
  $box.FontFamily = $UI; $box.FontSize = $TypeSize.body; $box.Background = $Clear; $box.Foreground = $Ink; $box.CaretBrush = $Accent
  $box.BorderThickness = '0'; $box.BorderBrush = $Red; $box.Padding = '0,2,0,2'; $box.VerticalContentAlignment = 'Center'
  $g = New-Object System.Windows.Controls.Grid; $g.VerticalAlignment = 'Center'
  foreach ($wd in @('*', 'Auto')) { $cd = New-Object System.Windows.Controls.ColumnDefinition; $cd.Width = $wd; $g.ColumnDefinitions.Add($cd) }
  $h = New-Text $hint $TypeSize.body $Faint; $h.IsHitTestVisible = $false; $h.TextWrapping = 'NoWrap'; $h.TextTrimming = 'CharacterEllipsis'
  $h.Margin = '2,0,0,0'; $h.VerticalAlignment = 'Center'
  $hw = Hide-Decoration $h; $hw.Visibility = $(if ($box.Text) { 'Collapsed' } else { 'Visible' })
  $box.Add_TextChanged({ param($s, $e) $s.Parent.Children[1].Visibility = $(if ($s.Text) { 'Collapsed' } else { 'Visible' }); $s.BorderThickness = '0' })
  [void]$g.Children.Add($box); [void]$g.Children.Add($hw)
  if ($button) { $button.VerticalAlignment = 'Center'; $button.Margin = '10,-3,-6,-3'; [System.Windows.Controls.Grid]::SetColumn($button, 1); [void]$g.Children.Add($button) }
  $r = New-Object System.Windows.Controls.Border; Set-RowBox $r $g
  return $r
}
# a box of an input row that does not take what was typed: a red line under it until it changes
function Set-BoxError($box) { $box.BorderThickness = '0,0,0,1.5'; $box.BorderBrush = $Red }
# a choice of a few (the theme, an access level): segments on a quiet track, the current one violet. $options:
# @(value, label[, what it means: tooltip and screen-reader description])
function New-Segmented($options, [string]$current, [scriptblock]$onPick, [string]$group = '') {
  $wrap = New-Object System.Windows.Controls.Border
  $wrap.Background = $GroupPress; $wrap.CornerRadius = New-Object System.Windows.CornerRadius($Tokens.Radius.control); $wrap.Padding = '2'
  $sp = New-Object System.Windows.Controls.StackPanel; $sp.Orientation = 'Horizontal'
  foreach ($o in $options) {
    $b = New-Control 'radio' $o[1] $(if ($o.Count -gt 2) { $o[2] } else { $group }) { param($s, $e) & $s.Tag.F $s.Tag.V }
    if ($script:HasA11y) { $b.IsSelected = ($o[0] -eq $current) }
    if ($o.Count -gt 2) { $b.ToolTip = $o[2] }
    $b.CornerRadius = New-Object System.Windows.CornerRadius($Tokens.Radius.chip); $b.Padding = '11,3,11,4'; $b.Cursor = 'Hand'
    $t = New-Text $o[1] $TypeSize.label $TabInk; $t.FontWeight = 'Medium'; $t.TextWrapping = 'NoWrap'
    if ($o[0] -eq $current) { $b.Background = $Accent; $t.Foreground = $OnAccent; $t.FontWeight = 'SemiBold' } else { $b.Background = $Clear }
    $b.Child = $t; $b.Tag = @{ V = $o[0]; F = $onPick }; Set-Press $b 0.96
    $b.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; & $s.Tag.F $s.Tag.V })
    [void]$sp.Children.Add($b)
  }
  $wrap.Child = $sp
  return $wrap
}
function New-Toggle([bool]$on, [scriptblock]$onToggle, [string]$name = '') {
  $b = New-Control 'toggle' $name '' { param($s, $e) & $s.Tag.F (-not $s.Tag.On) }
  if ($script:HasA11y) { $b.IsChecked = $on }
  $b.Width = 36; $b.Height = 20; $b.CornerRadius = New-Object System.Windows.CornerRadius(10); $b.Cursor = 'Hand'
  $b.Background = $(if ($on) { $Accent } else { $GroupLine })
  $k = New-Object System.Windows.Shapes.Ellipse; $k.Width = 14; $k.Height = 14; $k.Fill = $(if ($on) { $OnAccent } else { $Paper })
  $k.HorizontalAlignment = $(if ($on) { 'Right' } else { 'Left' }); $k.Margin = '3,0,3,0'
  $b.Child = $k; $b.Tag = @{ On = $on; F = $onToggle }; Set-Press $b 0.94
  $b.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; & $s.Tag.F (-not $s.Tag.On) })
  return $b
}
# a view's title, which is also its Back button (to where Get-ViewParent says)
function New-SettingsHeader([string]$title) {
  $h = New-Control 'button' (T 'win.header.backName' @{ title = $title; parent = $script:ViewTitles[(Get-ViewParent $script:view)] }) (T 'win.header.escBack') { param($s, $e) Go-Back }
  [System.Windows.Automation.AutomationProperties]::SetAutomationId($h, 'back')
  $h.Padding = '6,4,8,6'; $h.Margin = '0,0,0,2'; $h.Cursor = 'Hand'; $h.Background = $Clear; $h.HorizontalAlignment = 'Left'
  $h.CornerRadius = New-Object System.Windows.CornerRadius($Tokens.Radius.control)
  $sp = New-Object System.Windows.Controls.StackPanel; $sp.Orientation = 'Horizontal'
  $c = New-Object System.Windows.Controls.TextBlock; $c.Text = G 0xE76B; $c.FontFamily = $MDL2; $c.FontSize = 10
  $c.Foreground = $TabInk; $c.VerticalAlignment = 'Center'; $c.Margin = '0,1,10,0'
  $t = New-Text $title $TypeSize.title $Ink; $t.FontWeight = 'SemiBold'
  [void]$sp.Children.Add($c); [void]$sp.Children.Add($t)
  $h.Child = $sp; Set-Press $h 0.97
  $h.Add_MouseEnter({ param($s, $e) $s.Background = $Hover })
  $h.Add_MouseLeave({ param($s, $e) $s.Background = $Clear })
  $h.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; Go-Back })
  return $h
}
# every view but the list: Settings and its pages, and the views they open (also Share and Conflicts)
function Render-Settings {
  if ($script:view -eq 'share' -and -not $script:shareView) { $script:view = 'list'; Render; return }
  $addBorder.Visibility = 'Collapsed'
  # keyboard focus: on the same control when a view is rebuilt in place (a sync update, a switch flipped), else on
  # what Show-View asked for or on the new view's header, so keyboard and screen reader users land on the new page
  $changed = $script:view -ne $script:renderedView
  $f = [System.Windows.Input.Keyboard]::FocusedElement
  $keep = $(if (-not $changed -and $f -is [System.Windows.DependencyObject] -and $list.IsKeyboardFocusWithin) { Get-FocusKey $f } else { '' })
  Clear-View; Reset-Groups
  if ($script:HasA11y) { $list.Role = 'group' }
  Set-Name $list $(if ($script:view -eq 'share') { 'Share' } elseif ($script:ViewTitles.ContainsKey($script:view)) { $script:ViewTitles[$script:view] } else { 'Settings' })
  $script:visible = New-Object System.Collections.ArrayList; $script:rows = New-Object System.Collections.ArrayList
  Render-SettingsView
  $script:shownView = $script:view   # (a view that cannot show here is Settings: Render-SettingsView)
  Close-Card
  $verBar.Visibility = 'Visible'; Update-VersionDisplay
  $want = $(if ($script:focusKey) { $script:focusKey } elseif ($changed) { 'back' } else { $keep })
  $script:focusKey = ''; $script:renderedView = $script:view
  if ($want) {
    $el = Find-Control $list $want
    if (-not $el -and $changed) { $el = Find-Control $list 'back' }
    if ($el) { [void]$el.Focus() }
  }
}
function Render-SettingsView {
  switch ($script:view) {
    'pair' { Render-PairView; return }
    'share' { Render-ShareView; return }
    'trash' { Render-TrashView; return }
    'backups' { Render-BackupsView; return }
    'conflicts' { Render-ConflictsView; return }
    'keys' { Render-KeysView; return }
    'language' { Render-LanguageView; return }
    'general' { Render-GeneralPage; return }
    'notifications' { Render-NotificationsPage; return }
    'sync' { Render-SyncPage; return }
    'updates' { [void]$list.Children.Add((New-SettingsHeader $script:SettingsPages.updates)); Render-UpdateSettings; return }
    'yourlists' { Render-YourListsPage; return }
    'ai' { Render-AiPage; return }
    'about' { Render-AboutPage; return }
  }
  $script:view = 'settings'
  Render-SettingsHome
}
# what it does on the left, its keys on the right (each a small key cap)
function Render-KeysView {
  [void]$list.Children.Add((New-SettingsHeader (T 'win.keys.title')))
  foreach ($kb in $script:Keybinds) {
    if (-not $kb[0]) { Add-Heading $kb[1]; continue }
    if ($kb[0] -eq '#') { Add-Footnote $kb[1]; continue }
    $keys = New-Object System.Windows.Controls.StackPanel; $keys.Orientation = 'Horizontal'
    foreach ($part in ($kb[0] -split ' / ')) {
      $chip = New-Object System.Windows.Controls.Border
      $chip.Background = $GroupPress; $chip.CornerRadius = New-Object System.Windows.CornerRadius($Tokens.Radius.chip); $chip.Padding = '6,1,6,2'; $chip.Margin = '4,0,0,0'
      $chip.Child = (New-Text $part $TypeSize.small $Ink); $chip.Child.TextWrapping = 'NoWrap'
      [void]$keys.Children.Add($chip)
    }
    Add-CardRow (New-InfoRow $kb[1] '' $keys -Tip (T 'win.keys.tip' @{ what = $kb[1]; keys = $kb[0] }))
  }
  Close-Card
}

# Settings: two cards of pages (the app's own things last), each row with what it stands at on the right
function Render-SettingsHome {
  [void]$list.Children.Add((New-SettingsHeader (T 'win.header.settings')))
  $page = {
    param([string]$id, [string]$value, [string]$name, [string]$help, [int]$icon, [bool]$dot = $false)
    Add-CardRow (New-LinkRow $script:SettingsPages[$id] $value $id -Dot:$dot -Name ($script:SettingsPages[$id] + (T 'win.a11y.sep') + $name) -Help $help -Icon $icon) ($CardPad + 28)
  }
  $th = [string]$script:cfg.theme
  & $page 'general' (T "win.theme.$th") (T "win.settings.theme.$th") (T 'win.settings.generalHelp') 0xE713
  & $page 'notifications' $script:cfg.notifyAt (T 'win.settings.summaryAt' @{ time = $script:cfg.notifyAt }) (T 'win.settings.notificationsHelp') 0xEA8F
  $sync = Get-SyncSummary
  & $page 'sync' $sync.Short $sync.Text (T 'win.settings.syncHelp') 0xE753 $sync.Dot
  $nl = TN 'win.settings.nLists' @(Get-ProjectNames).Count
  & $page 'yourlists' $nl $nl (T 'win.settings.yourlistsHelp') 0xE8FD
  $ai = Get-AiSummary
  & $page 'ai' $ai.Short $ai.Text (T 'win.settings.aiHelp') 0xE8F2
  Add-Heading (T 'win.settings.app')
  $badge = Get-UpdateBadge
  $upd = $(if ($badge) { $badge } else { Get-UpdateSummary })
  & $page 'updates' $upd.Short $upd.Text (T 'win.settings.updatesHelp') 0xE777 ([bool]($badge -and $badge.Dot))
  & $page 'about' $script:Release.Version (T 'win.settings.version' @{ version = $script:Release.Version }) (T 'win.settings.aboutHelp') 0xE946
}
# the Sync & sharing row: own sync (off, setting up, its state), conflicts, lists shared with this PC, paused deletes.
# Text says all of it (for screen readers); Short is the value on the right, what needs a look first
function Get-SyncSummary {
  $parts = New-Object System.Collections.ArrayList
  $own = Read-SyncConfigUi
  if ($script:setupRun) { [void]$parts.Add((T 'win.sync.settingUpSync')) }
  elseif ($own) { [void]$parts.Add((Get-SyncStatusLine)) }
  else { [void]$parts.Add((T 'win.sync.isOff')) }
  $n = @(Get-OpenConflictList).Count + @(Get-NoticeList).Count
  $nc = TN 'win.sync.nConflicts' $n
  if ($n) { [void]$parts.Add($nc) }
  $sh = @($script:bindings).Count
  $ns = TN 'win.sync.nShared' $sh
  if ($sh) { [void]$parts.Add($ns) }
  $guarded = $script:sync -and $script:sync.Guarded
  if ($guarded) { [void]$parts.Add((T 'win.sync.pausedInline')) }
  $short = $(if ($n) { $nc } elseif ($guarded) { T 'win.sync.paused' } elseif ($script:setupRun) { T 'win.sync.settingUp' }
             elseif ($own) { Get-SyncStatusLine } elseif ($sh) { $ns } else { T 'win.value.off' })
  return @{ Text = ($parts -join (T 'win.a11y.sep')); Short = $short; Dot = [bool]($n -or $guarded) }
}

function Render-GeneralPage {
  [void]$list.Children.Add((New-SettingsHeader $script:SettingsPages.general))
  $seg = New-Segmented @(@('dark', (T 'win.theme.dark')), @('light', (T 'win.theme.light')), @('auto', (T 'win.theme.auto'), (T 'win.theme.autoHelp'))) $script:cfg.theme { param($v) Set-Theme $v } (T 'win.theme.title')
  Add-CardRow (New-InfoRow (T 'win.theme.title') '' $seg)
  # the language: a row with the one in use, which opens the list of them (Render-LanguageView)
  $ln = Get-LanguageChoiceName $script:cfg.lang
  Add-CardRow (New-LinkRow (T 'language.title') $ln 'language' -Name ((T 'language.title') + (T 'win.a11y.sep') + $ln) -Help (T 'win.general.languageHelp'))
  Add-CardRow (New-SwitchRow (T 'win.general.startWithWindows') (Test-Path -LiteralPath $startupLnk) {
    param($on)
    try { Set-StartWithWindows $on } catch {}
    Render
  } (T 'win.general.startHelp'))
  Add-CardRow (New-LinkRow (T 'win.keys.title') '' 'keys' -Help (T 'win.general.keysHelp'))
}
# '' (System: the language Windows shows, in brackets) or a language's code -> how the language picker names it
function Get-LanguageChoiceName([string]$code) {
  if ($script:Langs -ccontains $code) { return (Get-LanguageName $code) }
  return (T 'language.system' @{ name = (Get-LanguageName (Get-SystemLanguage)) })
}
# Settings > General > Language: System, then each language by its own name; the one in use has the check mark
function Render-LanguageView {
  [void]$list.Children.Add((New-SettingsHeader (T 'language.title')))
  foreach ($code in @('') + @($script:Langs)) {
    $name = Get-LanguageChoiceName $code
    $cur = ([string]$script:cfg.lang -ceq $code)
    $ck = $null
    if ($cur) { $ck = New-Text (G 0xE73E) 12 $Accent; $ck.FontFamily = $MDL2; $ck.TextWrapping = 'NoWrap'; $ck.Margin = '0,1,0,0'; $ck = Hide-Decoration $ck }
    $r = New-RowButton $name '' (New-RowGrid $name '' $ck) { param($c) Set-Language $c } $code "lang-$(if ($code) { $code } else { 'system' })" 'radio'
    if ($script:HasA11y) { $r.IsSelected = $cur }
    Add-CardRow $r
  }
  Add-Footnote (T 'language.help')
}
# a language picked in Settings: saved like the theme, and every word on screen changes at once (Update-Words, Render)
function Set-Language([string]$code) {
  if (-not ($script:Langs -ccontains $code)) { $code = '' }
  $script:cfg.lang = $code; Save-Settings
  [void](Set-WidgetLanguage $code)
  Update-Words
  Render
}

function Render-NotificationsPage {
  [void]$list.Children.Add((New-SettingsHeader $script:SettingsPages.notifications))
  $tb = New-Object System.Windows.Controls.TextBox
  Set-Name $tb (T 'win.notif.timeName') (T 'win.notif.timeHelp')
  $tb.Text = $script:cfg.notifyAt; $tb.Width = 58; $tb.FontFamily = $UI; $tb.FontSize = $TypeSize.body; $tb.TextAlignment = 'Center'; Set-Tabular $tb
  $tb.Background = $Clear; $tb.Foreground = $Ink; $tb.CaretBrush = $Accent; $tb.BorderThickness = '0'; $tb.BorderBrush = $Red; $tb.Padding = '0,2,0,2'
  $save = {
    param($s)
    if ($s.Text.Trim() -match '^(\d{1,2}):(\d{2})$' -and [int]$matches[1] -lt 24 -and [int]$matches[2] -lt 60) {
      $script:cfg.notifyAt = '{0}:{1}' -f [int]$matches[1], $matches[2]; Save-Settings; $s.BorderThickness = '0'
      if ($script:sync) { $script:sync.NotifyAt = $script:cfg.notifyAt; Request-Sync }
    } else { Set-BoxError $s }
  }
  $tb.Tag = $save
  $tb.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'Return') { $e.Handled = $true; & $s.Tag $s; [void]$w.Focus() } })
  $tb.Add_LostKeyboardFocus({ param($s, $e) & $s.Tag $s })
  # the time sits in a small pill, like a value you can change
  $pill = New-Object System.Windows.Controls.Border
  $pill.Background = $GroupPress; $pill.CornerRadius = New-Object System.Windows.CornerRadius($Tokens.Radius.control); $pill.Padding = '4,1,4,1'; $pill.Child = $tb
  Add-CardRow (New-InfoRow (T 'win.notif.summary') '' $pill)
  Add-Footnote (T 'win.notif.summaryNote')
  Add-CardRow (New-ActionRow (T 'win.notif.test') { Show-Toast 'Saqme To Do' (T 'remind.test') $script:proj })
  Add-Footnote (T 'win.notif.testNote')
}

function Render-SyncPage {
  [void]$list.Children.Add((New-SettingsHeader $script:SettingsPages.sync))
  Render-SyncSettings
  Render-SharedListSettings
  # a pending decision: shown whenever it is there, below the everyday rows
  if ($script:sync -and $script:sync.Guarded) {
    $g = $script:sync.Guarded
    $msg = $(if (Read-SyncConfigUi) { TN 'win.sync.pausedOwn' $g } else { TN 'win.sync.pausedShared' $g })
    Add-Heading (T 'win.sync.paused')
    Add-CardRow (New-InfoRow (T 'win.sync.waiting') $(if ($script:sync.RestoreHeld) { T 'win.sync.restoring' } else { TN 'win.sync.nTasks' $g }) -Dot -Tip $msg)
    Add-CardRow (New-ActionRow (T 'win.sync.restoreThem') { $script:sync.AllowMassDelete = $false; $script:sync.RestoreHeld = $true; Request-Sync; Render } -Help (T 'win.sync.restoreThemHelp'))
    Add-CardRow (New-ActionRow (T 'win.sync.deleteThem') { [void](New-ListsBackup $DataDir 'delete'); $script:sync.RestoreHeld = $false; $script:sync.AllowMassDelete = $true; Request-Sync; Render } -Danger -Help (T 'win.sync.deleteThemHelp'))
    Add-Footnote $msg
  }
  if ($script:rewritten.Count) { Render-RewrittenLists }
  Render-SyncAdvanced
}
# Lists whose file vanished from the lists folder without being deleted in an app (another program, a sync client, a
# copy of the folder in another app's private storage): the sync wrote them again from the last sync (docs/sync.md)
function Render-RewrittenLists {
  Add-Heading (T 'win.sync.rewritten')
  foreach ($x in $script:rewritten) {
    Add-CardRow (New-InfoRow ([string]$x.Name) (TN 'win.sync.rewrittenValue' $x.Count @{ time = (Format-UiDate $x.At 'HH:mm') }))
  }
  Add-CardRow (New-ActionRow (T 'win.sync.ok') { $script:rewritten.Clear(); Render } -Name (T 'win.sync.rewrittenDismiss') -Help (T 'win.sync.rewrittenDismissHelp'))
  Add-Footnote (T 'win.sync.rewrittenNote')
}
# Sync & sharing > Advanced: turning sync off, a new key, the sync log (a row that opens the rest of its card)
function Render-SyncAdvanced {
  $own = Read-SyncConfigUi
  $log = Join-Path $syncDir 'sync.log'
  $hasLog = Test-Path -LiteralPath $log
  if (-not $own -and -not $hasLog) { return }
  $inside = $(if ($own -and $hasLog) { T 'win.sync.advancedAll' } elseif ($own) { T 'win.sync.advancedOwn' } else { T 'win.sync.advancedLog' })
  $open = $script:advancedOpen
  $chev = New-Text $(if ($open) { G 0xE70D } else { G 0xE76C }) 11 $TabInk; $chev.FontFamily = $MDL2; $chev.TextWrapping = 'NoWrap'; $chev.Margin = '0,1,0,0'
  $adv = New-RowButton (T 'win.sync.advanced') $inside (New-RowGrid (T 'win.sync.advanced') '' (Hide-Decoration $chev)) { $script:advancedOpen = -not $script:advancedOpen; Render } $null 'advanced' 'disclosure'
  if ($script:HasA11y) { $adv.IsExpanded = $open }
  Add-CardRow $adv
  if (-not $open) { return }
  $notes = @()
  if ($own) {
    Add-CardRow (New-ActionRow (T 'win.sync.turnOff') {
            $r = [System.Windows.MessageBox]::Show($w, (T 'win.ask.turnOff' @{ help = $script:TurnOffHelp }), 'Saqme To Do', 'YesNo', 'Question')
            if ("$r" -eq 'Yes') { Disable-Sync; Render } } -Danger -Help $script:TurnOffHelp)
    $notes += $script:TurnOffHelp, (T 'win.sync.newKeyNote' @{ flag = "$([char]0x2011)RotateToken" })
  }
  if ($hasLog) {
    Add-CardRow (New-ActionRow (T 'win.sync.openLog') { Start-Process notepad.exe -ArgumentList "`"$(Join-Path $syncDir 'sync.log')`"" } -Help (T 'win.sync.openLogHelp'))
    $notes += (T 'win.sync.logNote' @{ file = 'sync\sync.log' })
  }
  Add-Footnote ($notes -join ' ')
}

# "Use with AI": the instructions for an AI assistant (Get-AiPrompt, rules.ps1) with this PC's real lists folder
function Get-ThisAiPrompt { return (Get-AiPrompt ([IO.Path]::GetFullPath($listsDir))) }
function Copy-AiPrompt {
  try { [System.Windows.Clipboard]::SetText((Get-ThisAiPrompt)); Show-Notice (T 'win.ai.copied') }
  catch { Show-Notice (T 'win.notice.clipboardBusy') }
}
# writes the instructions to $path (UTF-8). Returns why not, or '' when saved. Not into the lists folder: the app would show the file as a list
function Save-AiPromptFile([string]$path) {
  $full = [IO.Path]::GetFullPath($path)
  $in = ([IO.Path]::GetFullPath($listsDir)).TrimEnd('\') + '\'
  if (([IO.Path]::GetDirectoryName($full) + '\').StartsWith($in, [StringComparison]::OrdinalIgnoreCase)) { return (T 'win.ai.notInLists') }
  try { Write-TextFileAtomic $full (Get-ThisAiPrompt) } catch { return (T 'win.ai.saveFailed' @{ why = $_.Exception.Message }) }
  return ''
}
function Save-AiPromptAs {
  $dlg = New-Object Microsoft.Win32.SaveFileDialog
  $dlg.Title = T 'win.ai.saveTitle'; $dlg.FileName = 'SAQME.md'; $dlg.DefaultExt = '.md'
  $dlg.Filter = "$(T 'win.ai.filterMd')|*.md|$(T 'win.ai.filterAll')|*.*"; $dlg.InitialDirectory = [Environment]::GetFolderPath('MyDocuments')
  if ($dlg.ShowDialog($w) -ne $true) { return }
  $err = Save-AiPromptFile $dlg.FileName
  Show-Notice $(if ($err) { $err } else { T 'win.ai.saved' @{ file = [IO.Path]::GetFileName($dlg.FileName) } })
}

# Another app's private copy of the data folder (sync-core.ps1 Find-PrivateCopies: the app ran inside that app's container
# before 1.2.3) with lists or tasks the real folder lacks: offered here, read only. Checked at the start and on this page.
$script:copyFindings = @()
function Update-CopyFindings {
  $found = @()
  foreach ($c in (Find-PrivateCopies $DataDir)) {
    $r = Get-BackupRestorePlan (Read-LocalLists $listsDir 1500) $c.Lists $listsDir (Get-SharedFileSet $listsDir)
    if ($r.Plan -and $r.Plan.Ops.Count) { $found += @{ App = $c.App; Name = $c.Name; Path = $c.Lists; Lists = @($r.Lists); Tasks = $r.Tasks } }
  }
  $script:copyFindings = $found
}
function Render-CopyFindings {
  Add-Heading (T 'win.copies.heading')
  foreach ($c in $script:copyFindings) {
    Add-CardRow (New-ActionRow (T 'win.copies.bringBack' @{ app = $c.Name }) { param($x) if (Restore-Missing $x.Path (T 'win.copies.source' @{ app = $x.Name })) { Update-CopyFindings; Render } } $c -Value (Format-Missing $c) -Help (Format-Missing $c))
    Add-CardRow (New-ActionRow (T 'win.copies.open' @{ app = $c.Name }) { param($x) Start-Process explorer.exe -ArgumentList "`"$($x.Path)`"" } $c -Help (Format-Path $c.Path))
  }
  Add-Footnote (T 'win.copies.note' @{ file = 'cloud.json' })
}

function Render-YourListsPage {
  [void]$list.Children.Add((New-SettingsHeader $script:SettingsPages.yourlists))
  if ($script:view -eq 'yourlists' -and -not $SmokeTest) { Update-CopyFindings }
  if ($script:copyFindings.Count) { Render-CopyFindings }
  Add-Heading (T 'win.yourlists.lists')
  Add-CardRow (New-ActionRow (T 'win.yourlists.openFolder') { Start-Process explorer.exe -ArgumentList "`"$listsDir`"" } -Help (Format-Path $listsDir))
  Add-CardRow (New-LinkRow (T 'win.trash.title') '' 'trash' -Help (T 'win.yourlists.trashListsHelp'))
  Add-CardRow (New-LinkRow (T 'win.backups.title') '' 'backups' -Help (T 'win.yourlists.backupsHelp'))
  Add-Footnote (T 'win.yourlists.note' @{ path = (Format-Path $listsDir) })
}

# ---------------------------------------------------------------- Settings > Use with AI
# The ways to connect an AI app, best first (claude-desktop.ps1 Get-AiOptions): with sync, the link from this PC's sync
# service (worker/src/connector.js, src/mcp.js: Claude and ChatGPT on the web and the phone), asked off the UI thread
# (Start-OwnApi) when the page opens, then every minute; Claude Desktop on this PC (claude-desktop.ps1: Saqme in its
# settings, mcp-server.ps1 on the list files, no sync needed); the instructions for an AI app that edits the files.
# Plain words only, the same as docs/ai.md and the phone app (worker/public/js/app.js).
$script:conn = @{ Status = $null; Error = ''; Asking = $false; At = 0; Busy = $false; Done = '' }
$script:AiLinks = @{ Claude = 'https://claude.ai/customize/connectors'; ChatGPT = 'https://chatgpt.com/#settings/Connectors'; Download = $script:ClaudeDownload }   # (worker/public/js/ai.js)
# where Claude Desktop is looked for: this user's AppData (the self-check gets a scratch one in its temp data folder)
$script:claudeRoots = $(if ($SmokeTest) { @{ AppData = (Join-Path $DataDir 'claude-roaming'); Local = (Join-Path $DataDir 'claude-local') } } else { @{ AppData = $env:APPDATA; Local = $env:LOCALAPPDATA } })
$script:desk = @{ Status = $null; At = 0 }
function Test-ConnectorTooOld { return [bool]($script:sync -and $script:sync.WorkerApi -and $script:sync.WorkerApi -lt $script:ConnectorApi) }
function Step-ConnectorStatus {
  $c = $script:conn
  if ($c.Asking -or -not (Read-SyncConfigUi) -or (Test-ConnectorTooOld)) { return }
  if ((Get-NowMs) - $c.At -lt 60000) { return }
  $c.Asking = $true; $c.At = Get-NowMs
  Start-OwnApi 'GET' 'connector' $null {
    param($r)
    $c = $script:conn; $c.Asking = $false
    if ($r.Status -eq 200 -and $r.Data) { $c.Status = $r.Data; $c.Error = '' } else { $c.Error = Get-ApiError $r }
    if ($script:view -eq 'ai' -or $script:view -eq 'settings') { Render }
  }
}
# rotate (also how it is switched on again) or disconnect. $done: what to say when it worked
function Send-Connector([string]$kind, [string]$done) {
  $c = $script:conn
  $c.Busy = $true; $c.Done = $done; Render
  Start-OwnApi 'POST' "connector/$kind" @{} {
    param($r)
    $c = $script:conn; $c.Busy = $false; $c.At = Get-NowMs
    if ($r.Status -eq 200 -and $r.Data) { $c.Status = $r.Data; $c.Error = ''; Show-Notice $c.Done } else { Show-Notice (T 'win.notice.notDone' @{ why = (Get-ApiError $r) }) }
    if ($script:view -eq 'ai') { Render }
  }
}
function Copy-ConnectorUrl([string]$done = '') {
  if (-not $done) { $done = T 'win.ai.linkCopied' }
  try { [System.Windows.Clipboard]::SetText([string]$script:conn.Status['url']); Show-Notice $done; return $true }
  catch { Show-Notice (T 'win.notice.clipboardBusy'); return $false }
}
# Connect Claude / Connect ChatGPT: the link on the clipboard, and the place to paste it open in the browser
function Connect-Assistant([string]$app) {
  if (-not (Copy-ConnectorUrl (T 'win.ai.linkCopiedPage' @{ app = $app }))) { return }
  if (-not $SmokeTest) { try { Start-Process $script:AiLinks[$app] } catch { Show-Notice (T 'win.ai.linkCopiedOpen' @{ url = $script:AiLinks[$app] }) } }
}
function Get-AiSummary {
  $desk = ($script:desk.Status -and $script:desk.Status.State -eq 'connected')
  if (-not (Read-SyncConfigUi)) {
    if ($desk) { return @{ Short = (T 'win.value.on'); Text = (T 'win.ai.sumDesk') } }
    return @{ Short = ''; Text = (T 'win.ai.sumNoSync') }
  }
  $s = $script:conn.Status
  if (-not $s -or (Test-ConnectorTooOld)) { return @{ Short = ''; Text = (T 'win.ai.sumConnect') } }
  if ($s['enabled']) { return @{ Short = (T 'win.value.on'); Text = (T 'win.ai.sumOn') } }
  if ($desk) { return @{ Short = (T 'win.value.on'); Text = (T 'win.ai.sumDesk') } }
  return @{ Short = (T 'win.value.off'); Text = (T 'win.ai.sumOff') }
}
# what to do in the page the Connect button opened, in the same plain words as docs/ai.md and the phone app
# (Claude's and ChatGPT's own button names in them are as those apps show them)
Register-Words {
  $script:AiSteps = [ordered]@{
    Claude  = @((T 'win.ai.claude0'), (T 'win.ai.claude1'), (T 'win.ai.claude2'), (T 'win.ai.claude3'), (T 'win.ai.claude4'))
    ChatGPT = @((T 'win.ai.gpt0'), (T 'win.ai.gpt1'), (T 'win.ai.gpt2'), (T 'win.ai.gpt3'), (T 'win.ai.gpt4'), (T 'win.ai.gpt5'))
  }
  $script:DeskSteps = @((T 'win.ai.desk1'), (T 'win.ai.desk2'), (T 'win.ai.desk3'))
}

# Claude Desktop on this PC: what its settings run for Saqme (the launcher next to versions\ when installed, which
# follows updates), whether it is there and has it
function Get-ThisClaudeEntry {
  $s = $(if ($InstallRoot -and (Test-Path -LiteralPath (Join-Path $InstallRoot 'saqme-mcp.ps1'))) { Join-Path $InstallRoot 'saqme-mcp.ps1' } else { Join-Path $dir 'mcp-server.ps1' })
  return (Get-ClaudeEntry $s ([IO.Path]::GetFullPath($DataDir)))
}
function Update-ClaudeDesktopStatus {
  $script:desk.Status = Get-ClaudeDesktopStatus (Get-ThisClaudeEntry) $script:claudeRoots.AppData $script:claudeRoots.Local
  $script:desk.At = Get-NowMs
}
function Connect-ClaudeDesktopUi([switch]$Off) {
  $r = $(if ($Off) { Disconnect-ClaudeDesktop $script:claudeRoots.AppData $script:claudeRoots.Local } else { Connect-ClaudeDesktop (Get-ThisClaudeEntry) $script:claudeRoots.AppData $script:claudeRoots.Local })
  Update-ClaudeDesktopStatus
  if (-not $r.Ok) { Show-Notice (T 'win.notice.notDone' @{ why = (Convert-KnownText $r.Error) }) }
  elseif ($Off) { Show-Notice $(if ($r.Changed) { T 'win.ai.deskOut' } else { T 'win.ai.deskHadNot' }) }
  else { Show-Notice (T 'win.ai.deskConnected') }
  Render
}

function Render-AiPage {
  [void]$list.Children.Add((New-SettingsHeader $script:SettingsPages.ai))
  if ($script:view -eq 'ai' -and -not $SmokeTest) { Step-ConnectorStatus }
  if ($script:view -eq 'ai' -and ((Get-NowMs) - $script:desk.At -gt 5000 -or -not $script:desk.Status)) { Update-ClaudeDesktopStatus }
  $order = @(Get-AiOptions ([bool](Read-SyncConfigUi)))
  for ($i = 0; $i -lt $order.Count; $i++) {
    switch ($order[$i]) { 'link' { Render-AiLink } 'desktop' { Render-AiDesktop ($i -eq 0) } 'files' { Render-AiFiles } }
  }
}
function Render-AiLink {
  Add-Heading (T 'win.ai.connectYour')
  $c = $script:conn; $s = $c.Status
  if (-not (Read-SyncConfigUi)) {
    Add-CardRow (New-InfoRow (T 'win.ai.connectYour') (T 'win.ai.needsSync'))
    Add-CardRow (New-LinkRow $script:SettingsPages.sync (T 'win.value.off') 'sync' -Help (T 'win.sync.setUp'))
    Add-Footnote (T 'win.ai.needsSyncNote')
  } elseif (Test-ConnectorTooOld) {
    Add-CardRow (New-InfoRow (T 'win.ai.connectYour') (T 'win.ai.notYet'))
    Add-Footnote (T 'win.ai.tooOldNote')
  } elseif (-not $s) {
    Add-CardRow (New-InfoRow (T 'win.ai.connectYour') $(if ($c.Error) { T 'win.ai.notReachable' } else { T 'win.value.checking' }))
    if ($c.Error) { Add-Footnote (T 'win.ai.reachFailed' @{ why = $c.Error }) $Red }
  } elseif (-not $s['enabled']) {
    Add-CardRow (New-ActionRow (T 'win.ai.connectYour') { Send-Connector 'rotate' (T 'win.ai.connected') } -Help (T 'win.ai.connectYourHelp'))
    Add-Footnote (T 'win.ai.offNote')
  } else {
    Add-CardRow (New-ActionRow (T 'win.ai.connectApp' @{ app = 'Claude' }) { Connect-Assistant 'Claude' } -Help (T 'win.ai.connectAppHelp' @{ app = 'Claude' }))
    Add-CardRow (New-ActionRow (T 'win.ai.connectApp' @{ app = 'ChatGPT' }) { Connect-Assistant 'ChatGPT' } -Help (T 'win.ai.connectAppHelp' @{ app = 'ChatGPT' }))
    Add-CardRow (New-ActionRow (T 'win.ai.copyLink') { [void](Copy-ConnectorUrl) } -Name (T 'win.ai.copyLinkName') -Help (T 'win.ai.copyLinkHelp'))
    Add-Footnote (T 'win.ai.onNoteLists')
    foreach ($app in $script:AiSteps.Keys) {
      Add-Heading (T 'win.ai.connectApp' @{ app = $app })
      Add-Footnote ($script:AiSteps[$app] -join "`n")
    }
    Add-Heading (T 'win.ai.yourLink')
    Add-CardRow (New-ActionRow (T 'win.ai.newLink') {
        $q = [System.Windows.MessageBox]::Show($w, (T 'win.ask.newLink'), 'Saqme To Do', 'YesNo', 'Question')
        if ("$q" -eq 'Yes') { Send-Connector 'rotate' (T 'win.ai.newLinkDone') } } -Help (T 'win.ai.newLinkHelp'))
    Add-CardRow (New-ActionRow (T 'win.ai.disconnect') {
        $q = [System.Windows.MessageBox]::Show($w, (T 'win.ask.disconnect'), 'Saqme To Do', 'YesNo', 'Question')
        if ("$q" -eq 'Yes') { Send-Connector 'disconnect' (T 'win.ai.disconnected') } } -Danger -Name (T 'win.ai.disconnectName') -Help (T 'win.ai.disconnectHelp'))
    Add-Footnote (T 'win.ai.privateNote')
  }
}
function Render-AiDesktop([bool]$first) {
  Add-Heading (T 'win.ai.deskHeading')
  $d = $script:desk.Status
  if (-not $d.Installed) {
    Add-CardRow (New-ActionRow (T 'win.ai.deskInstall') { Start-Process $script:AiLinks.Download } -Help (T 'win.ai.deskInstallHelp'))
    Add-Footnote $(if ($first) { T 'win.ai.deskInstallNoteFirst' } else { T 'win.ai.deskInstallNote' })
  } elseif ($d.State -eq 'connected') {
    Add-CardRow (New-InfoRow 'Claude Desktop' (T 'win.ai.deskIsConnected'))
    Add-CardRow (New-ActionRow (T 'win.ai.deskDisconnect') { Connect-ClaudeDesktopUi -Off } -Danger -Help (T 'win.ai.deskDisconnectHelp'))
    Add-Footnote ((@((T 'win.ai.deskJustConnected')) + $script:DeskSteps) -join "`n")
  } elseif ($d.State -eq 'unreadable') {
    Add-CardRow (New-InfoRow 'Claude Desktop' (T 'win.ai.deskNotConnected'))
    Add-Footnote (Convert-KnownText $d.Error) $Red
  } else {
    Add-CardRow (New-ActionRow (T 'win.ai.deskConnect') { Connect-ClaudeDesktopUi } -Help (T 'win.ai.deskConnectHelp'))
    Add-Footnote (T 'win.ai.deskConnectNote')
  }
}
function Render-AiFiles {
  Add-Heading (T 'win.ai.otherWays')
  Add-CardRow (New-ActionRow (T 'win.ai.copyInstructions') { Copy-AiPrompt } -Help (T 'win.ai.copyInstructionsHelp'))
  Add-CardRow (New-ActionRow (T 'win.ai.saveFile') { Save-AiPromptAs } -Name (T 'win.ai.saveFileName') -Help (T 'win.ai.saveFileHelp' @{ file = 'SAQME.md' }))
  Add-Footnote (T 'win.ai.filesNote')
}

# ---------------------------------------------------------------- Settings > Your lists > Backups (sync-core.ps1 New-ListsBackup)
# Copies of the lists the app makes by itself (when it starts, once a day, before an update, before deletions the user
# confirms); bringing one back only adds what is missing now (Get-BackupRestorePlan) and changes nothing else.
$backupsDir = Join-Path $DataDir 'backups'
function Format-BackupReason([string]$r) {
  if (@('start', 'daily', 'update', 'delete', 'restore') -ccontains $r) { return (T "win.backups.reason.$r") }
  return $r
}
function Render-BackupsView {
  [void]$list.Children.Add((New-SettingsHeader (T 'win.backups.title')))
  $all = @((Get-ListsBackups $DataDir) | Select-Object -First 20)
  $about = T 'win.backups.about'
  if (-not $all.Count) { Add-Note (T 'win.backups.none') $Ink }
  else {
    Add-Heading (T 'win.backups.heading')
    foreach ($b in $all) {
      $when = Format-UiDate $b.At 'd MMM H:mm'
      $what = TN 'win.backups.value' $b.Lists @{ reason = (Format-BackupReason $b.Reason) }
      Add-CardRow (New-ActionRow $when { param($x) [void](Restore-Backup $x) } $b -Value $what -Name (T 'win.backups.bringBack' @{ when = $when }) -Help $what)
    }
  }
  Add-Footnote $about
  Add-CardRow (New-ActionRow (T 'win.backups.openFolder') { if (-not (Test-Path -LiteralPath $backupsDir)) { [void](New-Item -ItemType Directory -Path $backupsDir -Force) }; Start-Process explorer.exe -ArgumentList "`"$backupsDir`"" } -Help (Format-Path $backupsDir))
}
# what a backup has that the lists lack now comes back, after a yes (-Confirmed: the self-check); -> what was done ('' = nothing)
function Restore-Backup($b, [switch]$Confirmed) { return (Restore-Missing $b.Path (T 'win.backups.source' @{ when = (Format-UiDate $b.At 'd MMM H:mm') }) -Confirmed:$Confirmed) }
# "the list(s) X, N tasks in all"
function Format-Missing($r) {
  $tasks = TN 'win.missing.tasks' $r.Tasks
  if (-not @($r.Lists).Count) { return $tasks }
  return (T 'win.missing.both' @{ lists = (TN 'win.missing.lists' @($r.Lists).Count @{ names = (@($r.Lists) -join (T 'win.a11y.sep')) }); tasks = $tasks })
}
# what the lists folder $source has (a backup, another app's copy) and the lists lack now comes back (Get-BackupRestorePlan)
function Restore-Missing([string]$source, [string]$from, [switch]$Confirmed) {
  Commit-Edit
  if ($script:saveFailed) { Save-Items }
  $r = Get-BackupRestorePlan (Read-LocalLists $listsDir 1500) $source $listsDir (Get-SharedFileSet $listsDir)
  if (-not $r.Plan) { Show-Notice (T 'win.notice.listBeingWritten'); return '' }
  if (-not $r.Plan.Ops.Count) { Show-Notice (T 'win.notice.nothingMissing' @{ from = $from }); return '' }
  $what = Format-Missing $r
  if (-not $Confirmed) {
    $ans = [System.Windows.MessageBox]::Show($w, (T 'win.ask.bringBack' @{ from = $from; what = $what }), 'Saqme To Do', 'OKCancel', 'Question')
    if ("$ans" -ne 'OK') { return '' }
  }
  [void](New-ListsBackup $DataDir 'restore')
  $done = $(try { Invoke-PlanOps $r.Plan.Ops $listsDir } catch { -1 })
  if ($done -ne @($r.Plan.Ops).Count) { Show-Notice (T 'win.notice.bringBackFailed'); return '' }
  if ($script:sync) { Request-Sync }
  [void](Use-Loaded (Load-Items)); Render
  Show-Notice (T 'win.notice.broughtBack' @{ what = $what })
  return $what
}

function Render-AboutPage {
  [void]$list.Children.Add((New-SettingsHeader $script:SettingsPages.about))
  Add-CardRow (New-InfoRow (T 'win.about.version') $script:Release.Version -Tip (Get-VersionText))
  $badge = Get-UpdateBadge
  if ($badge) { Add-CardRow (New-LinkRow $script:SettingsPages.updates $badge.Short 'updates' -Dot:$badge.Dot -Name ($script:SettingsPages.updates + (T 'win.a11y.sep') + $badge.Text) -Help $badge.Text) }
  Add-CardRow (New-ActionRow (T 'win.about.openData') { Start-Process explorer.exe -ArgumentList "`"$DataDir`"" } -Help (Format-Path $DataDir))
  Add-Footnote ($(if ($InstallRoot) { T 'win.about.installed' @{ path = (Format-Path $InstallRoot) } }
                         else { T 'win.about.runsFrom' @{ path = (Format-Path $dir); setup = 'setup.cmd' } }) +
                       ' ' + (T 'win.about.data' @{ path = (Format-Path $DataDir) }))
  Add-Note (T 'win.about.note')
}

# ---------------------------------------------------------------- sync (cloud): UI side
# The sync loop (sync-worker.ps1) runs in its own runspace and never touches WPF; it reports through
# $script:sync and hands file changes over as plans, which Apply-SyncPlan executes here on the UI thread
# between edits (never while you are typing).
$script:sync = $null; $script:resolving = @{}; $script:syncShown = ''
$script:rewritten = New-Object System.Collections.ArrayList   # lists written again this session (Settings > Sync & sharing)

function Start-SyncLoop {
  if ($script:sync) { return }
  $shared = [hashtable]::Synchronized(@{})
  $shared.AppDir = $dir; $shared.ListsDir = $listsDir; $shared.SyncDir = $syncDir
  $shared.Wake = New-Object System.Threading.AutoResetEvent($true)
  $shared.PlanDone = New-Object System.Threading.ManualResetEvent($false)
  $shared.Lock = New-Object Object
  $shared.Queue = [System.Collections.Queue]::Synchronized((New-Object System.Collections.Queue))
  $shared.Stop = $false; $shared.Status = 'syncing'; $shared.StatusText = 'Starting...'; $shared.Conflicts = @()
  $shared.Guarded = 0; $shared.AllowMassDelete = $false; $shared.RestoreHeld = $false; $shared.NotifyAt = $script:cfg.notifyAt; $shared.Plan = $null
  # shared lists (sync-worker.ps1): what it reports, and what it hands back
  $shared.Shares = @(); $shared.Notices = @(); $shared.SharedByMe = @{}; $shared.ProjectIds = @{}
  $shared.Ended = [System.Collections.Queue]::Synchronized((New-Object System.Collections.Queue))
  $shared.JoinResults = [hashtable]::Synchronized(@{})
  # deletes made here (never held back as vanished), and lists whose file was gone and came back (sync-worker.ps1)
  $shared.Removed = [System.Collections.Queue]::Synchronized((New-Object System.Collections.Queue))
  $shared.Rewritten = [System.Collections.Queue]::Synchronized((New-Object System.Collections.Queue))
  $rs = [runspacefactory]::CreateRunspace()
  $rs.ApartmentState = 'MTA'; $rs.ThreadOptions = 'ReuseThread'
  $rs.Open()
  $rs.SessionStateProxy.SetVariable('shared', $shared)
  $ps = [powershell]::Create(); $ps.Runspace = $rs
  [void]$ps.AddScript([IO.File]::ReadAllText((Join-Path $dir 'sync-worker.ps1')))
  $shared.Handle = $ps.BeginInvoke()
  $script:sync = $shared; $script:syncPs = $ps; $script:syncRs = $rs
}

function Stop-SyncLoop {
  $s = $script:sync
  if (-not $s) { return }
  $s.Stop = $true; [void]$s.Wake.Set(); [void]$s.PlanDone.Set()
  try { [void]$s.Handle.AsyncWaitHandle.WaitOne(4000) } catch {}
  try { $script:syncPs.Stop(); $script:syncPs.Dispose(); $script:syncRs.Dispose() } catch {}
  $script:sync = $null
}

function Read-SyncConfigUi {
  $t = Read-TextFile $syncCfgFile
  if (-not $t) { return $null }
  try { $c = ConvertFrom-JsonText $t } catch { return $null }
  if (-not $c -or -not $c['url'] -or -not $c['token'] -or $c['enabled'] -eq $false) { return $null }
  return $c
}

# Messages that come in English from the other scripts (the sync runspace and sync-core.ps1, update.ps1 / update-core.ps1
# and setup.ps1's update results, claude-desktop.ps1), which keep them English for their logs and tests: shown in the
# app's language when they are known (a pattern each; its named groups are the {placeholders}, and a group named
# "why" is a message of its own, looked up too), else as they are (a server's words, Windows' own error texts).
$script:KnownTexts = @(
  # sync (sync-worker.ps1 Set-SyncStatus; the widget's own first state)
  @('^Starting\.\.\.$', 'win.msg.starting'),
  @('^Syncing\.\.\.$', 'win.sync.syncing'),
  @('^Synced$', 'win.sync.synced'),
  @('^(?<n>\d+) tasks disappeared from the lists folder at once\. Deleting them everywhere is paused: restore them or delete them in Settings > Sync & sharing\.$', 'win.msg.syncPaused'),
  @('^The server refused a change \((?<why>.*)\)\. Details in sync\\sync\.log\.$', 'win.msg.syncRefused'),
  @('^Offline - changes are kept and sent later \((?<why>.*)\)$', 'win.msg.syncOffline'),
  @('^Sync failed: (?<why>.*)$', 'win.msg.syncFailed'),
  # one sync cycle, a shared list's (sync-core.ps1 Invoke-SyncCycle, sync-worker.ps1 Invoke-ShareCycle)
  @('^The owner stopped sharing this list\.$', 'win.msg.ownerStopped'),
  @('^The server rejected the sync token\. Pair this PC again\.$', 'win.msg.tokenRejected'),
  @('^Server error (?<status>\d+)$', 'win.msg.serverError'),
  @('^no key for this shared list$', 'win.msg.noShareKey'),
  # joining a shared list (sync-core.ps1 Join-SharedList, Invoke-ShareClaim)
  @('^That is not an invite link \(it looks like https://\.\.\./join#code=\.\.\.\)\.$', 'win.msg.notInvite'),
  @('^Could not reach (?<host>\S+)\. Try again when you are online\.$', 'win.msg.joinOffline'),
  @('^The invite did not work \((?<status>\d+)\)\.$', 'win.msg.inviteFailed'),
  @("^'(?<list>.*)' is already here\.$", 'win.msg.alreadyHere'),
  # updates (update.ps1, update-core.ps1; setup.ps1 -Update / -WorkerUpdate: result.json's message and next)
  @('^Could not check for updates: (?<why>.*)$', 'win.msg.updCheckFailed'),
  @('^It is tried again later\.$', 'win.msg.updTriedLater'),
  @('^The update to (?<version>\S+) did not install: (?<why>.*)$', 'win.msg.updNotInstalled'),
  @('^Saqme (?<version>\S+) keeps running\. It is tried again later\.$', 'win.msg.updKeepsRunning'),
  @('^The update stopped: (?<why>.*)$', 'win.msg.updStopped'),
  @('^Saqme keeps running as it was\. It is tried again later\.$', 'win.msg.updKeepsAsItWas'),
  @('^it is not the release it says it is$', 'win.msg.updWrongRelease'),
  @('^its setup stopped without saying why$', 'win.msg.updSetupStopped'),
  @('^it could not be unpacked \((?<why>.*)\)$', 'win.msg.updUnpack'),
  @('^The download is missing\.$', 'win.msg.updNoDownload'),
  @('^The download has (?<got>\d+) bytes; the release says (?<want>\d+)\.$', 'win.msg.updSize'),
  @('^The download does not match the checksum of the release\.$', 'win.msg.updChecksum'),
  @('^Could not download the update \((?<why>.*)\)\.$', 'win.msg.updDownload'),
  @('^This copy does not say where it is published \(worker\\package\.json, "repository"\)\.$', 'win.msg.updNoRepo'),
  @('^Could not reach GitHub \((?<why>.*)\)\.$', 'win.msg.updGitHubOffline'),
  @('^GitHub answered (?<status>\d+)\.$', 'win.msg.updGitHubStatus'),
  @('^The release on GitHub has no valid manifest\.$', 'win.msg.updNoManifest'),
  @('^The check did not finish\.$', 'win.msg.updCheckUnfinished'),
  @('^Sign in to Cloudflare to finish the update to (?<version>\S+): it needs your sync service updated first\.$', 'win.msg.updHeldLogin'),
  @('^The update to (?<version>\S+) is waiting: it needs your sync service updated first, and that did not work \((?<why>.*)\)\.$', 'win.msg.updHeld'),
  @('^no reason given$', 'win.msg.noReason'),
  @('^Nothing changed\. It is tried again later, or now with Try again\.$', 'win.msg.updNothingChanged'),
  @('^Version (?<version>\S+) did not start, so Saqme went back to (?<from>\S+)\.$', 'win.msg.updRolledBack'),
  @('^Version (?<version>\S+) did not start, so Saqme went back to the version before\.$', 'win.msg.updRolledBackPrev'),
  @("^Please report it \(the widget's log is in (?<path>.+)\)\.$", 'win.msg.updReport'),
  @('^Updated to (?<version>\S+)\.$', 'win.msg.updated'),
  @('^Updated to (?<version>\S+)\. Sign in to Cloudflare to finish: your sync service still runs the version before\.$', 'win.msg.updatedLogin'),
  @('^Updated to (?<version>\S+)\. Your sync service could not be updated yet \((?<why>.*)\); it is tried again later\.$', 'win.msg.updatedWorkerLater'),
  @('^Updated to (?<version>\S+), your sync service too\.$', 'win.msg.updatedBoth'),
  @('^Sign in to Cloudflare to finish the update of your sync service\.$', 'win.msg.updWorkerLogin'),
  @('^Your sync service could not be updated yet \((?<why>.*)\)\.$', 'win.msg.updWorkerFailed'),
  @('^Sign in to Cloudflare to finish the update\.$', 'win.msg.updLogin'),
  # Claude Desktop's settings file (claude-desktop.ps1)
  @("^Claude Desktop's settings file is not plain JSON \(it may have a comment or a typo in it\), so Saqme left it alone\.$", 'win.msg.deskNotJson'),
  @("^Claude Desktop's settings file does not look as expected, so Saqme left it alone\.$", 'win.msg.deskOdd'),
  @("^Claude Desktop's settings file has an unexpected `"mcpServers`" part, so Saqme left it alone\.$", 'win.msg.deskServers'),
  @("^Claude Desktop's settings file is in use by another program\. Try again in a moment\.$", 'win.msg.deskBusy'),
  @('^Claude Desktop changed its settings at the same moment\. Try again\.$', 'win.msg.deskRace'),
  @('^Claude Desktop is not installed on this PC\.$', 'win.msg.deskMissing'),
  # (last: a shared list's message in the sync state, "Groceries: <one of the above>")
  @('^(?<list>[^:]+): (?<why>.+)$', 'win.msg.inList', 'why')
)
function Convert-KnownText([string]$text) {
  if (-not $text -or $script:Lang -ceq 'en') { return $text }   # (English: as it is)
  foreach ($k in $script:KnownTexts) {
    $m = [regex]::Match($text, $k[0])
    if (-not $m.Success) { continue }
    $vars = @{}
    foreach ($name in ([regex]$k[0]).GetGroupNames()) {
      if ($name -match '^\d+$') { continue }
      $vars[$name] = $(if ($name -ceq 'why') { Convert-KnownText $m.Groups[$name].Value } else { $m.Groups[$name].Value })
    }
    # (a pattern with a 3rd part only counts when that part is a known message: "Groceries: <a known message>")
    if ($k.Count -gt 2 -and $vars[$k[2]] -ceq $m.Groups[$k[2]].Value) { continue }
    if ($vars.ContainsKey('n')) { return (TN $k[1] ([long]$vars['n']) $vars) }   # (a count: key.one / key.other)
    return (T $k[1] $vars)
  }
  return $text
}

function Get-SyncStatusLine {
  $s = $script:sync
  if (-not $s -or $s.Status -eq 'off') { return (T 'win.sync.isOff') }
  switch ($s.Status) {
    'syncing' { return (T 'win.sync.syncing') }
    'synced' {
      if (-not $s.LastSync) { return (T 'win.sync.synced') }
      $sec = ((Get-Date) - $s.LastSync).TotalSeconds
      if ($sec -lt 45) { return (T 'win.sync.syncedNow') }
      if ($sec -lt 3600) { return (TN 'win.sync.syncedMin' ([int][Math]::Round($sec / 60))) }
      return (T 'win.sync.syncedAt' @{ time = (Format-UiDate $s.LastSync 'HH:mm') })
    }
    default { return (Convert-KnownText ([string]$s.StatusText)) }
  }
}

function Get-OpenConflictList {
  if (-not $script:sync -or -not $script:sync.Conflicts) { return @() }
  return @($script:sync.Conflicts | Where-Object { -not $script:resolving.ContainsKey($_.Id) })
}
# what a shared list's server did not take (the list is view-only here): shown with the conflicts
function Get-NoticeList {
  if (-not $script:sync -or -not $script:sync.Notices) { return @() }
  return @($script:sync.Notices | Where-Object { -not $script:resolving.ContainsKey($_.Id) })
}

# repaints the strip glyph + badge; returns $true when something changed
function Update-SyncIndicator([switch]$Force) {
  $s = $script:sync
  $status = $(if ($s) { [string]$s.Status } else { 'off' })
  $n = @(Get-OpenConflictList).Count + @(Get-NoticeList).Count
  $sig = "$status|$(if ($s) { $s.StatusText })|$n|$(if ($s) { $s.Guarded })|$(Get-SyncStatusLine)"
  if (-not $Force -and $sig -eq $script:syncShown) { return $false }
  $script:syncShown = $sig
  if ($status -eq 'off') { $syncButton.Visibility = 'Collapsed' }
  else {
    $syncButton.Visibility = 'Visible'
    switch ($status) {
      'syncing' { $syncGlyph.Text = G 0xE895; $syncGlyph.Foreground = $Accent; $syncGlyph.Opacity = 0.85 }
      'synced'  { $syncGlyph.Text = G 0xE753; $syncGlyph.Foreground = $TabInk; $syncGlyph.Opacity = 0.55 }
      'offline' { $syncGlyph.Text = G 0xE753; $syncGlyph.Foreground = $Faint; $syncGlyph.Opacity = 0.35 }
      default   { $syncGlyph.Text = G 0xE7BA; $syncGlyph.Foreground = $Red; $syncGlyph.Opacity = 1 }
    }
    $syncButton.ToolTip = Get-SyncStatusLine; Set-Name $syncButton (T 'win.a11y.syncState' @{ state = (Get-SyncStatusLine) })
  }
  if ($n -gt 0) { $conflictBadge.Visibility = 'Visible'; $cbText.Text = TN 'win.sync.nConflicts' $n; Set-Name $conflictBadge $cbText.Text }
  else { $conflictBadge.Visibility = 'Collapsed' }
  return $true
}

# executes a plan from the sync loop: all list rewrites at once, or nothing (then it is retried)
function Apply-SyncPlan {
  $s = $script:sync
  if (-not $s -or -not $s.Plan) { return }
  if ($script:editItem -or $script:tabEditing -or $script:notesBox -or $script:drag -or $script:saveFailed -or (Test-PopupOpen)) { return }   # later, between edits
  [System.Threading.Monitor]::Enter($s.Lock)
  try {
    $plan = $s.Plan
    if (-not $plan -or $s.PlanTaken) { return }
    $s.PlanTaken = $true
  } finally { [System.Threading.Monitor]::Exit($s.Lock) }
  $ok = $false
  $openPath = $script:todo
  try {
    $done = Invoke-PlanOps $plan.Ops $listsDir
    $ok = ($done -eq @($plan.Ops).Count)
    if ($ok -and $null -ne $plan.Setting -and $plan.Setting -and $plan.Setting -ne $script:cfg.notifyAt) { $script:cfg.notifyAt = $plan.Setting; Save-Settings; $s.NotifyAt = $plan.Setting }
  } catch { $ok = $false }
  [System.Threading.Monitor]::Enter($s.Lock)
  try { $s.PlanResult = $ok; $s.Plan = $null } finally { [System.Threading.Monitor]::Exit($s.Lock) }
  [void]$s.PlanDone.Set()
  # follow a rename / removal of the open list, then show the new content
  $target = $script:proj
  foreach ($o in @($plan.Ops)) {
    if ($o.type -eq 'rename' -and $o.from -eq $openPath) { $target = [IO.Path]::GetFileNameWithoutExtension($o.to) }
    if ($o.type -eq 'trash' -and $o.path -eq $openPath) { $target = $null }
  }
  $names = @(Get-ProjectNames)
  if (-not $target -or $names -notcontains $target) { $target = $(if ($names.Count) { $names[0] } else { 'General' }) }
  if ($target -ne $script:proj) { Switch-Project $target }
  else { [void](Use-Loaded (Load-Items)); Render }
}

# A pairing link from a device that already syncs (sync-core.ps1 Get-PairingLink: https only, no user name in
# the address). Says where this PC's lists go before uploading them. 'ok' | 'bad' (not a link) | 'cancel'
function Connect-Sync([string]$link) {
  $p = Get-PairingLink $link
  if (-not $p -or -not $p.Server) { return 'bad' }
  $srvHost = ([Uri]$p.Server).Host
  $n = @(Get-ProjectNames).Count
  $r = [System.Windows.MessageBox]::Show($w, (TN 'win.ask.connectSync' $n @{ host = $srvHost }), 'Saqme To Do', 'YesNo', 'Question')
  if ("$r" -ne 'Yes') { return 'cancel' }
  if (-not (Test-Path -LiteralPath $syncDir)) { [void](New-Item -ItemType Directory -Path $syncDir -Force) }
  Write-TextFileAtomic $syncCfgFile (ConvertTo-JsonText @{ url = $p.Server; token = $p.Key; deviceId = "pc-$(New-SaqmeId 10)"; enabled = $true })
  Start-SyncLoop
  Request-Sync
  return 'ok'
}

# ---------------------------------------------------------------- Settings > Sync & sharing > Set up sync
# Runs the cloud part of setup (what setup.cmd -Cloud does) in a console window of its own: Node.js, the
# Cloudflare sign-in in the browser and any questions happen there, while the app keeps running. Its result
# file says how it ended (Watch-SyncSetup); without one, the window was closed before it finished.
Register-Words { $script:SetupHelp = T 'win.sync.setUpHelp'; $script:TurnOffHelp = T 'win.sync.turnOffHelp' }
$script:setupRun = $null; $script:setupOutcome = $null
function Find-SetupScript {
  foreach ($p in @($env:SAQME_SETUP_SCRIPT, (Join-Path $dir 'setup.ps1'), (Join-Path $dir '..\scripts\setup.ps1'))) {
    if ($p -and (Test-Path -LiteralPath $p)) { return (Resolve-Path -LiteralPath $p).Path }
  }
  return $null
}
# Started from inside an MSIX-packaged app (e.g. by an AI assistant's shell in a desktop app), this process sees
# that app's private copy of AppData and the registry: setup run from here would write there, where Saqme
# started from the Start menu never looks. The package's name, or '' (SAQME_TEST_PACKAGE pretends, for tests).
function Get-PackageContext {
  if ($env:SAQME_TEST_PACKAGE) { return $env:SAQME_TEST_PACKAGE }
  $redirect = Get-AppDataRedirect   # (another app's copy of AppData without a package identity: sync-core.ps1)
  if ($redirect) { return $redirect }
  try {
    if (-not ('SaqmeApp.Package' -as [type])) {
      Add-Type -Namespace SaqmeApp -Name Package -ErrorAction Stop -MemberDefinition '[DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern int GetCurrentPackageFullName(ref int length, System.Text.StringBuilder name);'
    }
    $len = 0
    if ([SaqmeApp.Package]::GetCurrentPackageFullName([ref]$len, $null) -ne 122) { return '' }   # 15700: no package
    $name = New-Object System.Text.StringBuilder ($len + 1)
    [void][SaqmeApp.Package]::GetCurrentPackageFullName([ref]$len, $name)
    return $name.ToString()
  } catch { return '' }
}

function Start-SyncSetup {
  if ($script:setupRun) { return }
  $pkg = Get-PackageContext
  if ($pkg) {
    $script:setupOutcome = @{ message = (T 'win.sync.setupInPackage' @{ app = $pkg }); next = (T 'win.sync.setupInPackageNext') }
    Render; return
  }
  $setup = Find-SetupScript
  if (-not $setup) {
    $script:setupOutcome = @{ message = (T 'win.sync.setupMissing'); next = (T 'win.sync.setupMissingNext' @{ command = 'setup.cmd -Cloud' }) }
    Render; return
  }
  if (-not (Test-Path -LiteralPath $syncDir)) { [void](New-Item -ItemType Directory -Path $syncDir -Force) }
  $result = Join-Path $syncDir 'setup-result.json'
  if (Test-Path -LiteralPath $result) { Remove-Item -LiteralPath $result -Force }
  $ps = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
  $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$setup`"", '-FromApp', '-ResultFile', "`"$result`"", '-DataDir', "`"$DataDir`"")
  try { $p = Start-Process -FilePath $ps -ArgumentList $a -PassThru -ErrorAction Stop }
  catch { $script:setupOutcome = @{ message = (T 'win.sync.setupNoStart' @{ why = $_.Exception.Message }); next = '' }; Render; return }
  $script:setupRun = @{ Proc = $p; Result = $result }
  $script:setupOutcome = $null
  Render
}
function Watch-SyncSetup {
  $r = $script:setupRun
  if (-not $r) { return }
  $res = $null
  if (Test-Path -LiteralPath $r.Result) { try { $res = ConvertFrom-JsonText (Read-TextFile $r.Result) } catch { $res = $null } }
  if (-not $res -and -not $r.Proc.HasExited) { return }   # still running
  $script:setupRun = $null
  if ($res -and $res['ok'] -and (Read-SyncConfigUi)) {
    if (-not $script:sync) { Start-SyncLoop }
    Request-Sync
    $script:view = 'pair'   # what comes next: the phone
    Show-Main
  } elseif ($res -and -not $res['ok']) {
    $script:setupOutcome = @{ message = [string]$res['message']; next = [string]$res['next'] }
  } else {
    $script:setupOutcome = @{ message = (T 'win.sync.setupClosed'); next = (T 'win.sync.setupClosedNext') }
  }
  Render
}

function Disable-Sync {
  try { Remove-Item -LiteralPath $syncCfgFile -Force -ErrorAction Stop } catch {}
  Stop-SyncLoop
  if ((Read-ShareBindings $listsDir).Count) { Start-SyncLoop }   # lists shared with this PC keep syncing with their owners
  [void](Update-SyncIndicator -Force)
}

function Render-SyncSettings {
  $syncCfg = Read-SyncConfigUi
  Add-Heading (T 'win.header.sync')
  if (-not $syncCfg) {
    if ($script:setupRun) {
      Add-CardRow (New-InfoRow (T 'win.sync.withPhone') (T 'win.sync.settingUp'))
      Add-Footnote (T 'win.sync.followWindow')
    } else {
      Add-CardRow (New-InfoRow (T 'win.sync.withPhone') (T 'win.value.off'))
      Add-CardRow (New-ActionRow (T 'win.sync.setUp') { Start-SyncSetup } -Help $script:SetupHelp)
      Add-Footnote (T 'win.sync.setUpNote')
    }
    if ($script:setupOutcome) {
      Add-Footnote ((@((T 'win.sync.notSetUp'), (Convert-KnownText $script:setupOutcome.message), (Convert-KnownText $script:setupOutcome.next)) | Where-Object { $_ }) -join ' ') $Red
    }
    # a device that already syncs: its pairing link connects this PC to the same sync service
    Add-Heading (T 'win.sync.alreadySyncing')
    $box = New-Object System.Windows.Controls.TextBox
    Set-Name $box (T 'win.sync.pairingLink') (T 'win.sync.pairingLinkHelp')
    $script:pairBox = $box
    $box.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'Return') {
        $e.Handled = $true
        $r = Connect-Sync $s.Text
        if ($r -eq 'ok') { [void]$w.Focus(); Render } elseif ($r -eq 'bad') { Set-BoxError $s } } })
    $go = New-TextButton (T 'win.sync.connect') {
      $r = Connect-Sync $script:pairBox.Text
      if ($r -eq 'ok') { Render } elseif ($r -eq 'bad') { Set-BoxError $script:pairBox }
    }
    Add-CardRow (New-InputRow $box (T 'win.sync.pastePairing') $go)
    Add-Footnote (T 'win.sync.pairingNote')
    return
  }
  $srvHost = try { ([Uri][string]$syncCfg['url']).Host } catch { [string]$syncCfg['url'] }
  $service = $(if ($script:sync -and $script:sync.WorkerVersion) { T 'win.sync.serviceVersion' @{ host = $srvHost; version = $script:sync.WorkerVersion } }
                elseif ($script:sync -and $script:sync.WorkerApi) { T 'win.sync.serviceOlder' @{ host = $srvHost } } else { T 'win.sync.service' @{ host = $srvHost } })
  Add-CardRow (New-InfoRow (T 'win.value.status') (Get-SyncStatusLine) -Tip $service)
  Add-CardRow (New-ActionRow (T 'win.sync.now') { Request-Sync; if ($script:sync) { $script:sync.Status = 'syncing' }; [void](Update-SyncIndicator -Force); Render })
  Add-CardRow (New-LinkRow (T 'win.pair.title') '' 'pair' -Help (T 'win.sync.pairHelp'))
  # (Turn off sync is under Advanced, at the bottom of the page)
  $n = @(Get-OpenConflictList).Count + @(Get-NoticeList).Count
  if ($n) { Add-CardRow (New-LinkRow (T 'win.conflicts.title') "$n" 'conflicts' -Dot -Name ((T 'win.conflicts.title') + (T 'win.a11y.sep') + $n) -Help (T 'win.sync.conflictsHelp')) }
  Add-Footnote ($service + '.')
}

function New-QrImage([string]$text) {
  $m = Get-QrMatrix $text 'M'
  $n = $m.Count; $q = 4; $size = $n + 2 * $q
  $px = New-Object byte[] ($size * $size)
  for ($i = 0; $i -lt $px.Length; $i++) { $px[$i] = 255 }
  for ($r = 0; $r -lt $n; $r++) { $row = $m[$r]; for ($c = 0; $c -lt $n; $c++) { if ($row[$c]) { $px[($r + $q) * $size + $c + $q] = 0 } } }
  $bmp = [System.Windows.Media.Imaging.BitmapSource]::Create($size, $size, 96, 96, [System.Windows.Media.PixelFormats]::Gray8, $null, $px, $size)
  $img = New-Object System.Windows.Controls.Image
  $img.Source = $bmp; $img.Width = 228; $img.Height = 228; $img.Stretch = 'Fill'; $img.SnapsToDevicePixels = $true
  [System.Windows.Media.RenderOptions]::SetBitmapScalingMode($img, [System.Windows.Media.BitmapScalingMode]::NearestNeighbor)
  return $img
}

# A one-time pairing code for the phone app (the Worker's POST /api/pair/code). The app on an iPhone's Home
# Screen starts at the manifest's start_url with storage of its own, so it is paired by typing this code. It is
# fetched off the UI thread; the timer picks it up (Receive-PairCode) and the Pair phone view shows it.
$script:pairCode = $null; $script:pairReq = $null
function Request-PairCode($syncCfg) {
  if ($script:pairReq -or ($script:pairCode -and $script:pairCode.Until -gt (Get-Date))) { return }
  $ps = [powershell]::Create()
  [void]$ps.AddScript({
    param($core, $url, $token)
    . $core
    try { $r = Invoke-SaqmeApi $url $token 'POST' @{} 8000; if ($r.Status -eq 200 -and $r.Data) { return [string]$r.Data['code'] } } catch {}
    return ''
  }).AddArgument((Join-Path $dir 'sync-core.ps1')).AddArgument(([string]$syncCfg['url']).TrimEnd('/') + '/api/pair/code').AddArgument([string]$syncCfg['token'])
  $script:pairReq = @{ Ps = $ps; Handle = $ps.BeginInvoke() }
}
function Receive-PairCode {
  $q = $script:pairReq
  if (-not $q -or -not $q.Handle.IsCompleted) { return }
  $code = ''
  try { $code = [string](@($q.Ps.EndInvoke($q.Handle)) | Select-Object -Last 1) } catch {}
  try { $q.Ps.Dispose() } catch {}
  $script:pairReq = $null
  # valid for 10 minutes: shown for 9; no code (offline, or a sync service from before codes): ask again in a minute
  $script:pairCode = @{ Code = $code; Until = (Get-Date).AddMinutes($(if ($code) { 9 } else { 1 })) }
  if ($script:view -eq 'pair') { Render }
}

function Render-PairView {
  [void]$list.Children.Add((New-SettingsHeader (T 'win.pair.title')))
  $syncCfg = Read-SyncConfigUi
  if (-not $syncCfg) { Add-Note (T 'win.pair.noSync'); return }
  Request-PairCode $syncCfg
  $code = $(if ($script:pairCode -and $script:pairCode.Until -gt (Get-Date)) { $script:pairCode.Code } else { $null })
  $link = ([string]$syncCfg['url']).TrimEnd('/') + '/#pair=' + [string]$syncCfg['token']
  $frame = New-Object System.Windows.Controls.Border
  $frame.Background = $Paper; $frame.CornerRadius = New-Object System.Windows.CornerRadius($CardRadius); $frame.Padding = '8'
  $frame.HorizontalAlignment = 'Center'
  try { $frame.Child = New-QrImage $link } catch { $frame.Child = New-Text (T 'win.qr.failed' @{ why = $_.Exception.Message }) $TypeSize.meta $Red }
  Add-Loose $frame
  # the steps on the phone, one short line each
  Add-Heading (T 'win.pair.onIphone')
  $codeStep = $(if ($code) { T 'win.pair.stepCode' } elseif ($null -eq $code) { T 'win.pair.stepCodeSoon' } else { T 'win.pair.stepLink' })
  $steps = @((T 'win.pair.step1'), (T 'win.pair.step2'), (T 'win.pair.step3'), (T 'win.pair.step4'), $codeStep, (T 'win.pair.step6'))
  for ($k = 0; $k -lt $steps.Count; $k++) { Add-CardRow (New-InfoRow $steps[$k] -Lead "$($k + 1)" -Tip $steps[$k]) ($CardPad + 28) }
  if ($code) {
    Add-Heading (T 'win.pair.code')
    $ct = New-Text $code 26 $Ink; $ct.FontWeight = 'SemiBold'; $ct.TextWrapping = 'NoWrap'; $ct.HorizontalAlignment = 'Center'; Set-Tabular $ct
    Set-Name $ct (T 'win.pair.codeName' @{ code = (($code -replace '-', '').ToCharArray() -join ' ') })
    $r = New-Object System.Windows.Controls.Border; Set-RowBox $r $ct; $r.Padding = '8,10,8,10'
    Add-CardRow $r
    Add-Footnote (T 'win.pair.codeNote')
  } elseif ($code -eq '') { Add-Footnote (T 'win.pair.noCode') }
  Add-Heading (T 'win.sync.pairingLink')
  $box = New-Object System.Windows.Controls.TextBox
  Set-Name $box (T 'win.pair.linkName')
  $box.Text = $link; $box.IsReadOnly = $true
  $box.Add_GotKeyboardFocus({ param($s, $e) $s.SelectAll() })
  $copy = New-TextButton (T 'win.ai.copyLink') { try { [System.Windows.Clipboard]::SetText($script:pairLink); Show-Toast 'Saqme To Do' (T 'win.pair.copied') 'Saqme To Do' } catch {} }
  $script:pairLink = $link
  $row = New-InputRow $box '' $copy
  $box.Foreground = $Faint
  Add-CardRow $row
  Add-Footnote (T 'win.pair.keyNote' @{ flag = "$([char]0x2011)RotateToken" })
}

# ---------------------------------------------------------------- updates (Settings > Updates; docs/setup.md, "Updating")
# The app checks GitHub's newest release when it starts and about once a day, in the background. Installing it is
# desktop\update.ps1's job, hidden, in a process of its own that outlives this one: it downloads and checks the
# release, has it installed next to this version (with the user's own Worker updated first), restarts the app
# and goes back to this version if the new one does not come up. The widget starts it (Update now, or by itself
# when the app is idle) and shows what it says in <install>\update\status.json and result.json.
$script:upd = @{ Latest = $null; CheckedAt = [long]0; Error = ''; Checking = $null; Proc = $null; Watch = $false; Since = [long]0; Login = $null; LoginError = ''; Sig = ''; Tick = 0 }
$script:startedAt = Get-NowMs
$UpdateIdleMs = 10 * 60000
if (-not $SmokeTest) {
  try {
    Add-Type -Namespace SaqmeApp -Name Idle -ErrorAction Stop -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct LastInput { public uint Size; public uint Time; }
[DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LastInput info);
public static long Ms() { LastInput i = new LastInput(); i.Size = (uint)Marshal.SizeOf(i); if (!GetLastInputInfo(ref i)) return 0; return (long)unchecked((uint)Environment.TickCount - i.Time); }
'@
  } catch {}
}
# how long nobody touched the keyboard or mouse (0 when Windows does not say)
function Get-IdleMs { try { return [long][SaqmeApp.Idle]::Ms() } catch { return [long]0 } }

function Test-UpdateRunning {
  if ($SmokeTest) { return $false }   # (setup runs the self-check inside an update: that one is not this copy's)
  if ($script:upd.Proc -and -not $script:upd.Proc.HasExited) { return $true }
  $m = $null
  if ([System.Threading.Mutex]::TryOpenExisting('Local\SaqmeToDo.Update', [ref]$m)) { $m.Dispose(); return $true }
  return $false
}
function Start-UpdateCheck {
  if (-not $InstallRoot -or $script:upd.Checking) { return }
  $ps = [powershell]::Create()
  [void]$ps.AddScript({
    param($core, $upd, $repo)
    . $core; . $upd
    try { return (Get-LatestRelease $repo) } catch { return @{ Ok = $false; Error = $_.Exception.Message } }
  }).AddArgument((Join-Path $dir 'sync-core.ps1')).AddArgument((Join-Path $dir 'update-core.ps1')).AddArgument($script:Release.Repo)
  $script:upd.Checking = @{ Ps = $ps; Handle = $ps.BeginInvoke() }
}
function Receive-UpdateCheck {
  $c = $script:upd.Checking
  if (-not $c -or -not $c.Handle.IsCompleted) { return }
  $r = $null
  try { $r = @($c.Ps.EndInvoke($c.Handle)) | Select-Object -Last 1 } catch {}
  try { $c.Ps.Dispose() } catch {}
  $script:upd.Checking = $null
  $script:upd.CheckedAt = Get-NowMs
  if ($r -and $r.Ok) { $script:upd.Latest = $r.Manifest; $script:upd.Error = '' }
  else { $script:upd.Error = $(if ($r -and $r.Error) { [string]$r.Error } else { T 'win.upd.checkUnfinished' }) }
}
# the newest release when it is newer than this version, else $null
function Get-AvailableUpdate {
  $m = $script:upd.Latest
  if ($m -and (Compare-SaqmeVersion $m.version $script:Release.Version) -gt 0) { return $m }
  return $null
}
# how the last update ended, when it still matters: this version installed (its Worker may still be pending), or
# a newer one that did not install (failed, or held for the Worker); a check that failed. Else $null
function Get-UpdateResult {
  $r = Read-UpdateFile $InstallRoot 'result.json'
  if (-not $r) { return $null }
  $v = [string]$r['version']
  if ($r['ok']) { if ($v -eq $script:Release.Version) { return $r } else { return $null } }
  if (-not $v -or (Compare-SaqmeVersion $v $script:Release.Version) -gt 0) { return $r }
  return $null
}
# -WorkerOnly: only the Worker part of the update already installed (after signing in to Cloudflare)
function Start-Update([switch]$WorkerOnly) {
  if (-not $InstallRoot -or (Test-UpdateRunning)) { return }
  $ps = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
  $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$(Join-Path $dir 'update.ps1')`"", '-AppDir', "`"$InstallRoot`"", '-DataDir', "`"$DataDir`"")
  if (-not $w.IsVisible) { $a += '-Hidden' }   # (the new version starts in the tray as well)
  if ($WorkerOnly) { $a += '-WorkerOnly' }
  $script:upd.Since = Get-NowMs
  try { $script:upd.Proc = Start-Process -FilePath $ps -ArgumentList $a -WindowStyle Hidden -PassThru -ErrorAction Stop; $script:upd.Watch = $true }
  catch { $script:upd.Error = T 'win.upd.couldNotStart' @{ error = $_.Exception.Message } }
  Render-IfSettings
}
# the Cloudflare sign-in an update needs: the browser opens (wrangler), the Worker part runs once it is done
function Start-CloudLogin {
  if (-not $InstallRoot -or $script:upd.Login) { return }
  $setup = Join-Path $dir 'setup.ps1'
  $res = Join-Path $InstallRoot 'update\login.json'
  Remove-Item -LiteralPath $res -Force -ErrorAction SilentlyContinue
  $ps = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
  $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$setup`"", '-CloudLogin', '-Yes', '-DataDir', "`"$DataDir`"", '-ResultFile', "`"$res`"")
  try {
    $p = Start-Process -FilePath $ps -ArgumentList $a -WindowStyle Hidden -PassThru -ErrorAction Stop
    [void]$p.Handle   # (without it, ExitCode stays empty once the process is gone)
    $script:upd.Login = @{ Proc = $p; Result = $res }; $script:upd.LoginError = ''
  } catch { $script:upd.LoginError = T 'win.upd.signInCouldNotStart' @{ error = $_.Exception.Message } }
  Render-IfSettings
}
function Watch-CloudLogin {
  $l = $script:upd.Login
  if (-not $l -or -not $l.Proc.HasExited) { return }
  $script:upd.Login = $null
  $r = $null
  if (Test-Path -LiteralPath $l.Result) { try { $r = ConvertFrom-JsonText (Read-TextFile $l.Result) } catch {} }
  if (($r -and $r['ok']) -or (-not $r -and $l.Proc.ExitCode -eq 0)) {
    # signed in: a held update installs now (with its Worker); an installed one gets its Worker
    $held = Get-UpdateResult
    if ($held -and -not $held['ok']) { Start-Update } else { Start-Update -WorkerOnly }
  } else {
    $script:upd.LoginError = $(if ($r -and $r['message']) { [string]$r['message'] } else { T 'win.upd.signInUnfinished' })
  }
  Render-IfSettings
}
function Render-IfSettings {
  Update-VersionDisplay
  $typing = [System.Windows.Input.Keyboard]::FocusedElement -is [System.Windows.Controls.TextBox]
  if (@('settings', 'updates', 'about') -contains $script:view -and -not $typing) { Render }
}

# ---------------------------------------------------------------- the version: under every Settings view, in About, on the tray icon
function Get-VersionText { return "Saqme To Do $($script:Release.Version)" }
# when an update needs a look: what the version line adds (Dot: something to do or decide), else $null. Short: the
# value of the Updates row in Settings
function Get-UpdateBadge {
  if (-not $InstallRoot) { return $null }
  if (Test-UpdateRunning) { return @{ Text = (T 'win.upd.updating'); Short = (T 'win.upd.updating'); Dot = $false } }
  $res = Get-UpdateResult
  if ($res -and $res['needsLogin']) { return @{ Text = (T 'win.upd.signInBadge'); Short = (T 'win.upd.signInShort'); Dot = $true } }
  $avail = Get-AvailableUpdate
  if ($avail) { return @{ Text = (T 'win.upd.available' @{ version = $avail.version }); Short = (T 'win.upd.availableShort' @{ version = $avail.version }); Dot = $true } }
  if ($res -and -not $res['ok'] -and $res['version']) { return @{ Text = (T 'win.upd.waitingFor' @{ version = $res['version'] }); Short = (T 'win.upd.waiting'); Dot = $true } }
  return $null
}
# the Updates row in Settings when there is no badge: Text in words, Short for the row's value
function Get-UpdateSummary {
  if (-not $InstallRoot) { return @{ Text = (T 'win.upd.notInstalled'); Short = (T 'win.upd.off') } }
  if ($script:upd.Checking) { return @{ Text = (T 'win.upd.checkingLong'); Short = (T 'win.upd.checking') } }
  if ($script:upd.Error) { return @{ Text = (T 'win.upd.couldNotCheck'); Short = (T 'win.upd.couldNotCheckShort') } }
  if ($script:upd.CheckedAt) { return @{ Text = (T 'win.upd.upToDate'); Short = (T 'win.upd.upToDate') } }
  if ($script:cfg.autoUpdate -eq '1') { return @{ Text = (T 'win.upd.autoText'); Short = (T 'win.upd.auto') } }
  return @{ Text = (T 'win.upd.manualText'); Short = (T 'win.upd.manual') }
}

# the quiet line at the bottom of the Settings views, and the tray icon's tooltip. With a badge, the line is a link to Updates.
$script:versionShown = ''
function Update-VersionDisplay {
  $text = Get-VersionText
  $badge = Get-UpdateBadge
  if ($tray) {
    $tip = $text + $(if ($badge) { "`n" + $badge.Text } else { '' })
    $tray.Text = $(if ($tip.Length -gt 63) { $tip.Substring(0, 62) + [char]0x2026 } else { $tip })   # (NotifyIcon's limit)
  }
  $link = $badge -and $script:view -ne 'updates'
  $sig = "$text|$(if ($badge) { $badge.Text + $badge.Dot })|$link|$($script:themeName)"
  if ($sig -eq $script:versionShown -and $verBar.Child) { return }
  $script:versionShown = $sig
  $row = New-Object System.Windows.Controls.WrapPanel
  $v = New-Text $text $TypeSize.meta $Faint; Set-Tabular $v; [void]$row.Children.Add($v)
  if ($badge) {
    $more = New-Object System.Windows.Controls.StackPanel; $more.Orientation = 'Horizontal'; $more.Margin = '10,0,0,0'
    if ($badge.Dot) { $d = New-Dot; $d.VerticalAlignment = 'Center'; $d.Margin = '0,1,6,0'; [void]$more.Children.Add($d) }
    $bt = New-Text $badge.Text $TypeSize.meta $(if ($link) { $Accent } else { $Ink }); Set-Tabular $bt; [void]$more.Children.Add($bt)
    [void]$row.Children.Add($more)
  }
  if ($link) {
    $b = New-Control 'link' (T 'win.upd.versionLinkName' @{ version = $text; badge = $badge.Text }) (T 'win.upd.versionLinkHelp') { param($s, $e) Show-View 'updates' }
    [System.Windows.Automation.AutomationProperties]::SetAutomationId($b, 'version')
    $b.Child = $row; $b.Tag = 'updates'; $b.Cursor = 'Hand'; $b.Background = $Clear; $b.Padding = '6,3,6,3'; $b.Margin = "$($CardPad - 6),0,0,0"; $b.HorizontalAlignment = 'Left'
    $b.CornerRadius = New-Object System.Windows.CornerRadius($Tokens.Radius.control); $b.ToolTip = T 'win.upd.openUpdates'; Set-Press $b 0.97
    $b.Add_MouseEnter({ param($s, $e) $s.Background = $Hover })
    $b.Add_MouseLeave({ param($s, $e) $s.Background = $Clear })
    $b.Add_MouseLeftButtonUp({ param($s, $e) $e.Handled = $true; Show-View 'updates' })
    $verBar.Child = $b
  } else { $row.Margin = "$CardPad,3,$CardPad,3"; $verBar.Child = $row }
}
# the timer, every few seconds: the daily check, an idle update, what a running one says
function Step-Updates {
  if (-not $InstallRoot -or $SmokeTest) { return }
  $now = Get-NowMs
  Receive-UpdateCheck
  if ($script:upd.Login) { Watch-CloudLogin }
  $running = Test-UpdateRunning
  if ($script:upd.Watch -and -not $running) {
    # an update this app started ended without restarting it: say how (a Worker-only one, a failure, a hold)
    $script:upd.Watch = $false; $script:upd.Proc = $null
    $r = Get-UpdateResult
    if ($r -and $r['message'] -and [long]$r['at'] -ge $script:upd.Since) { Show-Notice ([string]$r['message']) }
  }
  # checks: two minutes after the start, then once a day (after a failed check: every 6 hours)
  $due = $(if (-not $script:upd.CheckedAt) { $script:startedAt + 120000 } elseif ($script:upd.Error) { $script:upd.CheckedAt + 6 * 3600000 } else { $script:upd.CheckedAt + 24 * 3600000 })
  if (-not $running -and -not $script:upd.Checking -and $now -ge $due) { Start-UpdateCheck }
  # Updated to X: once, when the window is up
  $res = Get-UpdateResult
  if ($w.IsVisible -and $res -and $res['ok'] -and $script:cfg.updatedSeen -ne $script:Release.Version) {
    $script:cfg.updatedSeen = $script:Release.Version; Save-Settings
    Show-Notice ([string]$res['message'])
  }
  # by itself: when the app is idle (window hidden, or nobody at the keyboard for 10 minutes), never mid-edit, and
  # not again soon after one that did not work (12 hours; 6 when it waits for the Worker)
  if ($script:cfg.autoUpdate -eq '1' -and -not $running -and -not $script:upd.Login -and -not $script:setupRun) {
    $busy = $script:editItem -or $script:tabEditing -or $script:notesBox -or $script:drag -or (Test-PopupOpen) -or $script:saveFailed
    $idle = (-not $w.IsVisible) -or ((Get-IdleMs) -ge $UpdateIdleMs)
    if (-not $busy -and $idle) {
      $wait = $(if ($res -and -not $res['ok'] -and $res['at']) { [long]$res['at'] + $(if ($res['held']) { 6 } else { 12 }) * 3600000 } else { 0 })
      if ((Get-AvailableUpdate) -and $now -ge $wait) { Start-Update }
      elseif ($res -and $res['ok'] -and $res['worker'] -eq 'pending' -and -not $res['needsLogin'] -and $now -ge [long]$res['at'] + 12 * 3600000) { Start-Update -WorkerOnly }
    }
  }
  $st = Read-UpdateFile $InstallRoot 'status.json'
  $sig = "$running|$(if ($st) { $st['state'] })|$(if ($res) { $res['at'] })|$($script:upd.CheckedAt)|$([bool]$script:upd.Checking)|$([bool]$script:upd.Login)|$($script:upd.LoginError)"
  if ($sig -ne $script:upd.Sig) { $script:upd.Sig = $sig; Render-IfSettings }   # (also the version line and the tray tooltip)
}

function Render-UpdateSettings {
  $cur = $script:Release.Version
  Add-CardRow (New-InfoRow (T 'win.upd.version') $cur -Tip (Get-VersionText))
  if (-not $InstallRoot) {
    Add-Footnote (T 'win.upd.portable')
    Render-ServiceUpdate
    return
  }
  $running = Test-UpdateRunning
  $avail = Get-AvailableUpdate
  $res = Get-UpdateResult
  if ($running) {
    $st = Read-UpdateFile $InstallRoot 'status.json'
    $v = $(if ($st -and $st['version']) { [string]$st['version'] } elseif ($avail) { $avail.version } else { '' })
    $what = $(switch ($(if ($st) { [string]$st['state'] } else { '' })) {
      'checking' { T 'win.upd.checking' }
      'downloading' { T 'win.upd.downloading' @{ version = $v } }
      'installing' { T 'win.upd.installing' @{ version = $v } }
      'worker' { T 'win.upd.updatingService' }
      'restarting' { T 'win.upd.restarting' }
      default { T 'win.upd.updating' } })
    Add-CardRow (New-InfoRow (T 'win.upd.status') $what -LongValue -Tip $what)
    Add-Footnote (T 'win.upd.restartsWhenDone')
  } elseif ($avail) {
    Add-CardRow (New-InfoRow (T 'win.upd.availableLabel') $avail.version -Dot)
    Add-CardRow (New-ActionRow (T 'win.upd.updateNow') { Start-Update } -Name (T 'win.upd.updateNowTo' @{ version = $avail.version }) -Help (T 'win.upd.restartsHelp'))
    Add-Footnote (T 'win.upd.youHave' @{ version = $cur })
  } else {
    $state = $(if ($script:upd.Checking) { T 'win.upd.checking' } elseif ($script:upd.Error) { T 'win.upd.couldNotCheckShort' } elseif ($script:upd.CheckedAt) { T 'win.upd.upToDate' } else { T 'win.upd.notChecked' })
    Add-CardRow (New-InfoRow (T 'win.upd.status') $state)
    Add-CardRow (New-ActionRow (T 'win.upd.checkNow') { Start-UpdateCheck; Render } -Name (T 'win.upd.checkNowName'))
    Add-Footnote $(if ($script:upd.Error) { [string]$script:upd.Error } elseif ($script:upd.CheckedAt) { T 'win.upd.checkedAt' @{ time = (Format-Ms $script:upd.CheckedAt 'H:mm') } } else { T 'win.upd.checkedSoon' })
  }
  # how the last one ended, when there is something to do about it
  if ($script:upd.Login) {
    Add-CardRow (New-InfoRow (T 'win.upd.signingIn'))
    Add-Footnote (T 'win.upd.allowInBrowser')
  } elseif (-not $running -and $res -and ($res['needsLogin'] -or -not $res['ok'] -or $res['worker'] -eq 'pending')) {
    $hint = (([string]$res['message']), ([string]$res['next']), $script:upd.LoginError | Where-Object { $_ }) -join ' '
    if ($res['needsLogin']) {
      Add-CardRow (New-ActionRow (T 'win.upd.signIn') { Start-CloudLogin } -Help (T 'win.upd.signInHelp'))
    } elseif ($res['ok']) {
      Add-CardRow (New-InfoRow (T 'win.svc.title') (T 'win.upd.notUpdated'))
      Add-CardRow (New-ActionRow (T 'win.upd.tryAgain') { Start-Update -WorkerOnly } -Name (T 'win.upd.tryServiceAgain'))
    } elseif ($res['version']) {
      Add-CardRow (New-InfoRow (T 'win.upd.updateTo' @{ version = $res['version'] }) $(if ($res['held']) { T 'win.upd.waiting' } else { T 'win.upd.didNotInstall' }) -Dot)
      Add-CardRow (New-ActionRow (T 'win.upd.tryAgain') { Start-Update } -Name (T 'win.upd.tryUpdateAgain' @{ version = $res['version'] }))
    } else {
      Add-CardRow (New-InfoRow (T 'win.upd.checkingLabel') (T 'win.upd.couldNotCheckShort'))
    }
    if ($hint) { Add-Footnote $hint }
  }
  Close-Card
  Add-CardRow (New-SwitchRow (T 'win.upd.autoInstall') ($script:cfg.autoUpdate -eq '1') {
    param($on)
    $script:cfg.autoUpdate = $(if ($on) { '1' } else { '0' }); Save-Settings
    Render
  } (T 'win.upd.autoInstallHelp'))
  Add-Footnote (T 'win.upd.autoInstallHelp')
  Render-ServiceUpdate
}

# Updates > Your sync service: with a Cloudflare API token it updates itself, also while this PC is off
# (worker/src/selfupdate.js; docs/sync.md, "The sync service updates itself"). What it says comes from the Worker
# (GET /api/update, off the UI thread: Start-OwnApi), asked when the page opens, then every minute, every few seconds
# while it updates. The token goes to the Worker, which checks it with Cloudflare and keeps it; this PC keeps nothing.
$script:svc = @{ Status = $null; Error = ''; Msg = ''; Done = ''; Busy = $false; Asking = $false; At = 0; Box = $null }
function Step-ServiceStatus {
  $sv = $script:svc
  if ($sv.Asking -or -not (Read-SyncConfigUi)) { return }
  if ($script:sync -and $script:sync.WorkerApi -and $script:sync.WorkerApi -lt $script:SelfUpdateApi) { return }
  $wait = $(if ($sv.Status -and $sv.Status['running']) { 3000 } else { 60000 })
  if ((Get-NowMs) - $sv.At -lt $wait) { return }
  $sv.Asking = $true; $sv.At = Get-NowMs
  Start-OwnApi 'GET' 'update' $null {
    param($r)
    $sv = $script:svc; $sv.Asking = $false
    if ($r.Status -eq 200 -and $r.Data) { $sv.Status = $r.Data; $sv.Error = '' } else { $sv.Error = Get-ApiError $r }
    if ($script:view -eq 'updates') { Render }
  }
}
# a change: the token, the switch, Update now. $done: what to say when it worked
function Send-ServiceUpdate([string]$path, $body, [string]$done = '') {
  $sv = $script:svc
  $sv.Busy = $true; $sv.Msg = ''; $sv.Done = $done; Render
  Start-OwnApi 'POST' $path $body {
    param($r)
    $sv = $script:svc; $sv.Busy = $false; $sv.At = Get-NowMs
    if ($r.Status -eq 200 -and $r.Data) {
      $sv.Status = $r.Data; $sv.Msg = ''
      if ($sv.Box) { $sv.Box.Text = '' }
      if ($sv.Done) { Show-Notice $sv.Done }
    } else { $sv.Msg = Get-ApiError $r }
    if ($script:view -eq 'updates') { Render }
  }
}
function Save-ServiceToken {
  $t = ([string]$script:svc.Box.Text).Trim()
  if (-not $t) { Set-BoxError $script:svc.Box; return }
  Send-ServiceUpdate 'update/token' @{ token = $t } (T 'win.svc.tokenSaved')
}
function Render-ServiceUpdate {
  if (-not (Read-SyncConfigUi)) { return }
  $sv = $script:svc; $s = $sv.Status
  Add-Heading (T 'win.svc.title')
  $wv = $(if ($script:sync -and $script:sync.WorkerVersion) { [string]$script:sync.WorkerVersion } else { '' })
  if ($script:sync -and $script:sync.WorkerApi -and $script:sync.WorkerApi -lt $script:SelfUpdateApi) {
    Add-CardRow (New-InfoRow (T 'win.upd.version') $(if ($wv) { $wv } else { T 'win.svc.older' }))
    Add-Footnote (T 'win.svc.olderHelp')
    return
  }
  if (-not $s) {
    Add-CardRow (New-InfoRow (T 'win.upd.version') $wv)
    Add-Footnote $(if ($sv.Error) { T 'win.svc.couldNotAsk' @{ error = $sv.Error } } else { T 'win.svc.asking' }) $(if ($sv.Error) { $Red } else { $Faint })
    return
  }
  Add-CardRow (New-InfoRow (T 'win.upd.version') ([string]$s['version']))
  if (-not $s['knowsItself']) {
    Add-Footnote (T 'win.svc.knowsNot')
    return
  }
  if (-not $s['token']) {
    # making the token is the one step only the user can do: Cloudflare's page, filled in; then paste it here
    Add-CardRow (New-ActionRow (T 'win.svc.openTokenPage') { try { Start-Process ([string]$script:svc.Status['tokenUrl']) } catch {} } -Help (T 'win.svc.openTokenHelp'))
    $box = New-Object System.Windows.Controls.TextBox
    Set-Name $box (T 'win.svc.tokenName') (T 'win.svc.tokenHelp')
    $sv.Box = $box
    $box.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'Return') { $e.Handled = $true; Save-ServiceToken } })
    Add-CardRow (New-InputRow $box (T 'win.svc.pasteToken') (New-TextButton (T 'win.svc.save') { Save-ServiceToken }))
    if ($sv.Busy) { Add-Footnote (T 'win.svc.checkingToken') }
    elseif ($sv.Msg) { Add-Footnote $sv.Msg $Red }
    Add-Footnote (T 'win.svc.tokenAbout')
    return
  }
  $steps = @{ checking = (T 'win.upd.checking'); downloading = (T 'win.svc.downloading'); uploading = (T 'win.svc.uploading'); switching = (T 'win.svc.switching') }
  $run = [string]$s['running']
  $newer = $(if (-not $run -and $s['latest'] -and [string]$s['latest'] -ne [string]$s['version']) { [string]$s['latest'] } else { '' })
  $state = $(if ($run) { $(if ($steps[$run]) { $steps[$run] } else { T 'win.upd.updating' }) } elseif ($newer) { T 'win.upd.availableShort' @{ version = $newer } } elseif ($s['checkedAt']) { T 'win.upd.upToDate' } else { T 'win.upd.notChecked' })
  Add-CardRow (New-InfoRow (T 'win.upd.status') $state -Dot:([bool]$newer) -LongValue -Tip $state)
  Add-CardRow (New-ActionRow (T 'win.upd.updateNow') { Send-ServiceUpdate 'update/now' @{} (T 'win.svc.looking') } -Name (T 'win.svc.updateNowName') -Help (T 'win.svc.updateNowHelp'))
  Add-CardRow (New-SwitchRow (T 'win.svc.auto') ([bool]$s['auto']) { param($on) Send-ServiceUpdate 'update/auto' @{ on = [bool]$on } } (T 'win.svc.autoHelp'))
  $last = $(if (-not $run -and $s['last']) { $s['last'] } else { $null })
  if ($sv.Msg) { Add-Footnote $sv.Msg $Red }
  elseif ($last -and -not $last['ok']) { Add-Footnote ([string]$last['message']) $Red }
  else {
    $how = $(if ($s['auto']) { 'Auto' } else { 'Manual' })
    $when = $(if ($s['checkedAt']) { T "win.svc.checked$how" @{ time = (Format-Ms ([long]$s['checkedAt']) 'H:mm') } } else { T "win.svc.looks$how" })
    Add-Footnote ("$(if ($last) { "$($last['message']) " })$when")
  }
  Add-CardRow (New-ActionRow (T 'win.svc.removeToken') {
      $r = [System.Windows.MessageBox]::Show($w, (T 'win.svc.removeTokenAsk'), 'Saqme To Do', 'YesNo', 'Question')
      if ("$r" -eq 'Yes') { Send-ServiceUpdate 'update/token' @{ token = '' } (T 'win.svc.tokenRemoved') } } -Danger -Help (T 'win.svc.removeTokenHelp'))
  $lines = @(@($s['log']) | Where-Object { $_ } | Select-Object -Last 5 | ForEach-Object { "$(Format-Ms ([long]$_['at']) 'd MMM H:mm')  $($_['text'])" })
  Add-Footnote ((@((T 'win.svc.tokenKept')) + $(if ($lines.Count) { @((T 'win.svc.whatItDid')) + $lines } else { @() })) -join "`n")
}

# ---------------------------------------------------------------- sharing a list (the owner's side)
# A view like Pair phone: invite someone with a one-time link (and its QR code), see who has the list, change
# their access, revoke them, cancel an invite. The calls to this PC's own sync service run off the UI thread
# (Start-OwnApi); the timer hands their answers back (Receive-OwnApi). See worker/src/shares.js.
$script:apiReqs = New-Object System.Collections.ArrayList
$script:shareView = $null
function Start-OwnApi([string]$method, [string]$path, $body, [scriptblock]$done) {
  $cfg = Read-SyncConfigUi
  if (-not $cfg) { & $done @{ Status = 0; Data = @{ error = $script:ShareNeedsSync } }; return }
  $ps = [powershell]::Create()
  [void]$ps.AddScript({
    param($core, $url, $token, $method, $body)
    . $core
    try { return (Invoke-SaqmeApi $url $token $method $body 15000) } catch { return @{ Status = 0; Data = @{ error = ($_.Exception.Message -replace '^offline: ', '') } } }
  }).AddArgument((Join-Path $dir 'sync-core.ps1')).AddArgument(([string]$cfg['url']).TrimEnd('/') + '/api/' + $path).AddArgument([string]$cfg['token']).AddArgument($method).AddArgument($body)
  [void]$script:apiReqs.Add(@{ Ps = $ps; Handle = $ps.BeginInvoke(); Done = $done })
}
function Receive-OwnApi {
  foreach ($q in @($script:apiReqs)) {
    if (-not $q.Handle.IsCompleted) { continue }
    $r = $null
    try { $r = @($q.Ps.EndInvoke($q.Handle)) | Select-Object -Last 1 } catch {}
    try { $q.Ps.Dispose() } catch {}
    $script:apiReqs.Remove($q)
    if (-not $r) { $r = @{ Status = 0; Data = @{ error = (T 'win.svc.noAnswer') } } }
    try { & $q.Done $r } catch {}
  }
}
function Get-ApiError($r) {
  if ($r.Data -and $r.Data['error']) { return [string]$r.Data['error'] }
  return (T 'win.svc.answered' @{ status = $r.Status })
}
# (for people: in the app's language, Format-UiDate)
function Format-Ms([long]$ms, [string]$fmt) { return (Format-UiDate ([DateTimeOffset]::FromUnixTimeMilliseconds($ms).LocalDateTime) $fmt) }

function Show-Share([string]$name) {
  Commit-Edit
  $pidOf = $(if ($script:sync -and $script:sync.ProjectIds) { $script:sync.ProjectIds[$name] } else { $null })
  $script:shareView = @{ Name = $name; ProjectId = $pidOf; People = $null; Error = ''; Invite = $null; Access = 'edit'; Alias = ''; Busy = $false }
  $script:view = 'share'
  Update-SharePeople
  Render
}
function Update-SharePeople {
  $sv = $script:shareView
  if (-not $sv -or -not $sv.ProjectId) { return }
  Start-OwnApi 'GET' "shares?project=$($sv.ProjectId)" $null {
    param($r)
    $sv = $script:shareView; if (-not $sv) { return }
    if ($r.Status -eq 200 -and $r.Data) { $sv.People = @($r.Data['shares']); $sv.Error = '' }
    else { if ($null -eq $sv.People) { $sv.People = @() }; $sv.Error = Get-ApiError $r }
    if ($script:view -eq 'share') { Render }
  }
}
# create an invite: its link is shown (and copied), with a QR code for a phone
function New-ShareInvite {
  $sv = $script:shareView
  $alias = ConvertTo-CleanText ([string]$sv.Alias)
  if (-not $alias) { $sv.Error = T 'win.share.needName'; Render; return }
  $sv.Busy = $true; $sv.Error = ''; Render
  Start-OwnApi 'POST' 'shares/invite' @{ projectId = $sv.ProjectId; alias = $alias; access = $sv.Access } {
    param($r)
    $sv = $script:shareView; if (-not $sv) { return }
    $sv.Busy = $false
    if ($r.Status -eq 200 -and $r.Data -and $r.Data['link']) {
      $sv.Invite = $r.Data; $sv.Alias = ''; $sv.Error = ''
      try { [System.Windows.Clipboard]::SetText([string]$r.Data['link']) } catch {}
      Request-Sync; Update-SharePeople
      Show-Notice (T 'win.share.inviteCopied' @{ name = $r.Data['share']['alias'] })
    } else { $sv.Error = Get-ApiError $r }
    if ($script:view -eq 'share') { Render }
  }
}
function Set-ShareAccess($person, [string]$access) {
  Start-OwnApi 'POST' 'shares/update' @{ id = [string]$person['id']; access = $access } {
    param($r)
    if ($r.Status -ne 200) { Show-Notice (T 'win.share.notChanged' @{ error = (Get-ApiError $r) }) }
    Update-SharePeople
  }
}
function Remove-ShareAccess($person) {
  $joined = [string]$person['state'] -eq 'joined'
  if ($joined) {
    $q = [System.Windows.MessageBox]::Show($w, (T 'win.share.revokeAsk' @{ name = $person['alias'] }), 'Saqme To Do', 'YesNo', 'Question')
    if ("$q" -ne 'Yes') { return }
  }
  Start-OwnApi 'POST' 'shares/revoke' @{ id = [string]$person['id'] } {
    param($r)
    if ($r.Status -ne 200) { Show-Notice (T 'win.share.notDone' @{ error = (Get-ApiError $r) }) } else { Request-Sync }
    Update-SharePeople
  }
}

function Render-ShareView {
  $sv = $script:shareView
  [void]$list.Children.Add((New-SettingsHeader (T 'win.share.header' @{ name = $sv.Name })))
  if (-not (Read-SyncConfigUi)) { Add-Note $script:ShareNeedsSync; return }
  if ($script:sync -and $script:sync.WorkerApi -and $script:sync.WorkerApi -lt $script:SharingApi) { Add-Note $script:WorkerTooOld; return }
  if (-not $sv.ProjectId -and $script:sync -and $script:sync.ProjectIds) { $sv.ProjectId = $script:sync.ProjectIds[$sv.Name]; if ($sv.ProjectId) { Update-SharePeople } }
  if (-not $sv.ProjectId) { Add-Note (T 'win.share.notOnServer'); return }
  # who (a name only you see, to recognise them later), what they may do, and the link
  Add-Heading (T 'win.share.invite')
  $box = New-Object System.Windows.Controls.TextBox
  Set-Name $box (T 'win.share.theirName') (T 'win.share.theirNameHelp')
  $box.Text = [string]$sv.Alias; $box.MaxLength = 60
  $box.Add_TextChanged({ param($s, $e) $script:shareView.Alias = $s.Text })
  $box.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'Return') { $e.Handled = $true; New-ShareInvite } })
  Add-CardRow (New-InputRow $box (T 'win.share.theirNameHint'))
  $seg = New-Segmented @(@('edit', $script:AccessText.edit[0], $script:AccessText.edit[1]), @('view', $script:AccessText.view[0], $script:AccessText.view[1])) $sv.Access { param($v) $script:shareView.Access = $v; Render } (T 'win.share.access')
  Add-CardRow (New-InfoRow (T 'win.share.access') '' $seg)
  Add-CardRow (New-ActionRow $(if ($sv.Busy) { T 'win.share.creating' } else { T 'win.share.create' }) { if (-not $script:shareView.Busy) { New-ShareInvite } } -Name (T 'win.share.create'))
  Add-Footnote (T 'win.share.inviteAbout' @{ access = $script:AccessText[$sv.Access][1] })
  if ($sv.Error) { Add-Footnote $sv.Error $Red }
  if ($sv.Invite) {
    $inv = $sv.Invite; $link = [string]$inv['link']
    $frame = New-Object System.Windows.Controls.Border
    $frame.Background = $Paper; $frame.CornerRadius = New-Object System.Windows.CornerRadius($CardRadius); $frame.Padding = '8'; $frame.HorizontalAlignment = 'Center'
    try { $frame.Child = New-QrImage $link; $frame.Child.Width = 180; $frame.Child.Height = 180 } catch { $frame.Child = New-Text (T 'win.share.qrFailed' @{ error = $_.Exception.Message }) $TypeSize.meta $Red }
    Add-Loose $frame
    $lb = New-Object System.Windows.Controls.TextBox
    Set-Name $lb (T 'win.share.inviteLink')
    $lb.Text = $link; $lb.IsReadOnly = $true
    $lb.Add_GotKeyboardFocus({ param($s, $e) $s.SelectAll() })
    $cp = New-TextButton (T 'win.share.copy') { param($x) try { [System.Windows.Clipboard]::SetText($x); Show-Notice (T 'win.share.linkCopied') } catch {} } $Accent $link
    Set-Name $cp (T 'win.share.copyName')
    $row = New-InputRow $lb '' $cp; $lb.Foreground = $Faint
    Add-CardRow $row
    Add-Footnote (T 'win.share.inviteFor' @{ name = $inv['share']['alias']; access = $script:AccessText[[string]$inv['share']['access']][2]; until = (Format-Ms ([long]$inv['expiresAt']) 'ddd H:mm') }) $Ink
  }
  # who has it: one row each, with their access; the row's menu changes it, or revokes it
  Add-Heading (T 'win.share.sharedWith')
  if ($null -eq $sv.People) { Add-Note (T 'win.share.loading'); return }
  if (-not @($sv.People).Count) { Add-Note (T 'win.share.nobody'); return }
  foreach ($p in @($sv.People)) {
    $state = [string]$p['state']
    $access = $script:AccessText[[string]$p['access']][0]
    $when = $(switch ($state) {
      'joined' { T 'win.share.joinedOn' @{ date = (Format-Ms ([long]$p['joinedAt']) 'd MMM') } }
      'pending' { T 'win.share.invitedOn' @{ date = (Format-Ms ([long]$p['createdAt']) 'd MMM') } }
      default { T 'win.share.expiredNever' } })
    $value = $(switch ($state) { 'joined' { $access } 'pending' { T 'win.share.invited' } default { T 'win.share.expired' } })
    $more = New-Text (G 0xE70D) 10 $TabInk; $more.FontFamily = $MDL2; $more.TextWrapping = 'NoWrap'; $more.Margin = '0,2,0,0'
    $g = New-RowGrid ([string]$p['alias']) $value (Hide-Decoration $more)
    $r = New-RowButton (T 'win.share.personName' @{ name = $p['alias']; access = $script:AccessText[[string]$p['access']][2]; when = $when }) (T 'win.share.personHelp') $g { param($x) Show-PersonMenu $x.Row $x.P } @{ P = $p; Row = $null }
    $r.Tag.Arg.Row = $r; $r.ToolTip = T 'win.share.personTip' @{ access = $access; when = $when }
    Add-CardRow $r
  }
}
# a person's menu in Share: their access (the current one in bold), then revoke / cancel the invite / remove it
function Show-PersonMenu($target, $p) {
  $m = New-Menu
  $state = [string]$p['state']
  if ($state -ne 'expired') {
    foreach ($v in @('edit', 'view')) {
      $cur = ([string]$p['access'] -eq $v)
      $mi = New-MenuItem $script:AccessText[$v][0]; $mi.ToolTip = $script:AccessText[$v][1]
      if ($cur) { $mi.FontWeight = 'SemiBold' }
      Set-Name $mi (T $(if ($cur) { 'win.share.accessForCurrent' } else { 'win.share.accessFor' }) @{ access = $script:AccessText[$v][0]; name = $p['alias'] }) $script:AccessText[$v][1]
      $mi.Tag = @{ P = $p; V = $v }
      $mi.Add_Click({ param($s, $e) if ($s.Tag.V -ne [string]$s.Tag.P['access']) { Set-ShareAccess $s.Tag.P $s.Tag.V } })
      [void]$m.Items.Add($mi)
    }
    [void]$m.Items.Add((New-Separator))
  }
  $end = New-MenuItem $(switch ($state) { 'joined' { T 'win.share.revoke' } 'pending' { T 'win.share.cancelInvite' } default { T 'win.share.remove' } }); $end.Tag = $p
  if ($state -eq 'joined') { $end.Foreground = $Red; $end.ToolTip = T 'win.share.revokeHelp' }
  $end.Add_Click({ param($s, $e) Remove-ShareAccess $s.Tag })
  [void]$m.Items.Add($end)
  $m.PlacementTarget = $target; $m.Placement = 'Bottom'; $m.IsOpen = $true
  $script:openPopup = $m
}

# ---------------------------------------------------------------- joining and leaving (the other side)
# Join: an invite link pasted in Settings > Sync & sharing, or handed over by a saqme://join link (the owner's join page).
# The app asks before it uses up the one-time code; the sync loop then claims it and binds a new file.
$script:joining = $null
function Start-JoinShare([string]$link) {
  $inv = Get-InviteLink $link
  if (-not $inv) { return 'bad' }
  $srvHost = ([Uri]$inv.Server).Host
  $r = [System.Windows.MessageBox]::Show($w, (T 'win.join.ask' @{ host = $srvHost }), 'Saqme To Do', 'YesNo', 'Question')
  if ("$r" -ne 'Yes') { return 'cancel' }
  if (-not $script:sync) { Start-SyncLoop }
  $ticket = New-SaqmeId 8
  $script:joining = @{ Ticket = $ticket; Server = $srvHost; File = $null; Since = (Get-Date) }
  $script:sync.Queue.Enqueue(@{ kind = 'join'; link = $link.Trim($script:JsSpace); ticket = $ticket })
  Request-Sync
  Show-Notice (T 'win.join.joining' @{ host = $srvHost })
  return 'ok'
}
function Receive-JoinResult {
  $j = $script:joining
  if (-not $j -or -not $script:sync) { return }
  if (-not $j.File) {
    $res = $script:sync.JoinResults[$j.Ticket]
    if (-not $res) { return }
    $script:sync.JoinResults.Remove($j.Ticket)
    if (-not $res.Ok) { $script:joining = $null; Show-Notice (T 'win.join.failed' @{ error = $res.Error }); return }
    $j.File = $res.File; $j.Since = Get-Date
    Show-Notice (T 'win.join.getting' @{ name = $res.File; host = $j.Server })
  }
  if (Test-Path -LiteralPath (Proj-Path $j.File)) {
    $script:joining = $null; $script:view = 'list'; Switch-Project $j.File
    Show-Notice (T 'win.join.done' @{ name = $j.File; host = $j.Server })
  } elseif (((Get-Date) - $j.Since).TotalSeconds -gt 120) { $script:joining = $null }
}
# a saqme:// link this app was started with, or that a second start handed over (.open-url in the data folder)
$openUrlFile = Join-Path $DataDir '.open-url'
function Receive-OpenUrl([string]$url = '') {
  if (-not $url -and (Test-Path -LiteralPath $openUrlFile)) {
    try { $url = [IO.File]::ReadAllText($openUrlFile).Trim(); Remove-Item -LiteralPath $openUrlFile -Force } catch { return }
  }
  if ($url -cmatch '^saqme://task\?id=([0-9a-z]{8,32})$') { Show-Main; [void](Open-TaskById $matches[1]); return }   # a tap on a deadline reminder
  if ($url -and (Get-InviteLink $url)) { Show-Main; [void](Start-JoinShare $url) }
}

# Leave: the file goes to lists\.trash and the list is no longer synced; nothing changes in the owner's list.
# The sync loop does it (it makes every change to the bindings); the tab goes at once.
function Leave-SharedList([string]$name) {
  $b = Get-ShareOf $name
  if (-not $b) { return }
  $r = [System.Windows.MessageBox]::Show($w, (T 'win.shared.leaveAsk' @{ name = $name }), 'Saqme To Do', 'YesNo', 'Question')
  if ("$r" -ne 'Yes') { return }
  Commit-Edit
  if (-not $script:sync) { Start-SyncLoop }
  $script:sync.Queue.Enqueue(@{ kind = 'leave'; share = [string]$b['id'] })
  Request-Sync
  $script:leaving[$name] = $true
  if ($script:proj -eq $name) { $n = @(Get-ProjectNames); Switch-Project $(if ($n.Count) { $n[0] } else { 'General' }) } else { Render }
  Show-Notice (T 'win.shared.left' @{ name = $name })
}

# Settings > Sync & sharing > Shared lists: join one (paste the invite link), and those this PC has, each with Leave
function Render-SharedListSettings {
  Add-Heading (T 'win.shared.title')
  $box = New-Object System.Windows.Controls.TextBox
  Set-Name $box (T 'win.share.inviteLink') (T 'win.shared.inviteHelp')
  $script:joinBox = $box
  $box.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'Return') { $e.Handled = $true; $r = Start-JoinShare $s.Text; if ($r -eq 'ok') { $s.Text = '' } elseif ($r -eq 'bad') { Set-BoxError $s } } })
  $go = New-TextButton (T 'win.shared.join') { $r = Start-JoinShare $script:joinBox.Text; if ($r -eq 'ok') { $script:joinBox.Text = '' } elseif ($r -eq 'bad') { Set-BoxError $script:joinBox; Show-Notice (T 'win.shared.notInvite') } }
  Add-CardRow (New-InputRow $box (T 'win.shared.pasteHint') $go)
  # (Deletions paused, for this PC's own lists or a shared one, is further down the Sync & sharing page)
  foreach ($b in $script:bindings) {
    $st = $(if ($script:sync -and $script:sync.Shares) { @($script:sync.Shares | Where-Object { $_.Id -eq [string]$b['id'] })[0] } else { $null })
    $trouble = $st -and @('offline', 'error') -contains $st.State
    $access = $script:AccessText[[string]$b['access']][0]
    $about = (T 'win.shared.from' @{ host = (Get-ShareHost $b); access = $script:AccessText[[string]$b['access']][2] }) + $(if ($trouble) { ", $($st.Message)" } else { '' })
    $lv = New-TextButton (T 'win.shared.leave') { param($x) Leave-SharedList $x } $Red ([string]$b['file'])
    Set-Name $lv (T 'win.shared.leaveName' @{ name = [string]$b['file'] }) (T 'win.shared.leaveHelp' @{ about = $about })
    Add-CardRow (New-InfoRow ([string]$b['file']) $(if ($trouble) { T 'win.shared.notSynced' } else { $access }) $lv -Dot:$trouble -Tip $about)
  }
  Add-Footnote (T 'win.shared.foot')
}

function Format-ConflictValue([string]$field, $v) {
  switch ($field) {
    'status' { return (St ([string]$v)).Name }
    'due' { if (-not $v) { return (T 'win.conflict.noDeadline') }; return [string]$v['date'] + $(if ($v['time']) { ' ' + [string]$v['time'] } else { '' }) }
    'deleted' { if ($v) { return (T 'win.conflict.deleted') } else { return (T 'win.conflict.kept') } }
    default { if ([string]$v) { return [string]$v } else { return (T 'win.conflict.empty') } }
  }
}

function Resolve-SyncConflict($c, [bool]$useOther) {
  if (-not $script:sync) { return }
  $script:resolving[$c.Id] = $true
  # (a shared list's conflict goes to its own engine: Share is its binding's id, '' for this PC's own server)
  if ($useOther) { $script:sync.Queue.Enqueue(@{ kind = 'task'; id = $c.Task; field = $c.Field; value = $c.Value; share = [string]$c.Share }) }
  $script:sync.Queue.Enqueue(@{ kind = 'conflict'; id = $c.Id; field = 'resolved'; value = $true; share = [string]$c.Share })
  Request-Sync
  [void](Update-SyncIndicator -Force)
  Render
}
function Dismiss-SyncNotice($n) {
  if (-not $script:sync) { return }
  $script:resolving[$n.Id] = $true
  $script:sync.Queue.Enqueue(@{ kind = 'notice'; share = [string]$n.Share; id = [string]$n.NoticeId })
  Request-Sync
  [void](Update-SyncIndicator -Force)
  Render
}

function Render-ConflictsView {
  [void]$list.Children.Add((New-SettingsHeader (T 'win.conflicts.title')))
  $all = @(Get-OpenConflictList)
  $notices = @(Get-NoticeList)
  if (-not $all.Count -and -not $notices.Count) {
    Add-Note (T 'win.conflict.none')
    return
  }
  # a version on one line: the whole of it (a long note, say) is in the tooltip and read by screen readers
  $flat = { param([string]$t) ($t -replace '\s*\r?\n\s*', ' / ').Trim() }
  # changes made in a view-only shared list (by hand, an editor, an AI assistant): the owner's version stays, and
  # what was typed is kept here, not lost. One card per task: what is kept, then Copy and Dismiss
  $what = @{}; foreach ($f in 'text', 'status', 'due', 'notes', 'deleted', 'new') { $what[$f] = T "win.conflict.field.$f" }
  foreach ($n in $notices) {
    Add-Heading $(if ($n.Text) { $n.Text } else { T 'win.conflict.untitled' })
    $val = $(if ($n.Field -eq 'deleted') { T 'win.conflict.deleted' } elseif ($n.Field -eq 'new') { [string]$n.Value } else { Format-ConflictValue $n.Field $n.Value })
    Add-CardRow (New-InfoRow (T 'win.conflict.yourVersion') (& $flat $val) -LongValue -Tip $val)
    Add-CardRow (New-ActionRow (T 'win.conflict.copy') { param($x) try { [System.Windows.Clipboard]::SetText($x); Show-Notice (T 'win.conflict.copied') } catch {} } $val -Name (T 'win.conflict.copyName') -Help $val)
    Add-CardRow (New-ActionRow (T 'win.conflict.dismiss') { param($x) Dismiss-SyncNotice $x } $n)
    $why = $(if ($n.Reason -eq 'this shared list is view-only') { T 'win.conflict.viewOnly' @{ list = $n.List } } else { T 'win.conflict.refused' @{ reason = $n.Reason } })
    Add-Footnote (T 'win.conflict.notSaved' @{ what = [string]$what[$n.Field]; list = $n.List; why = $why })
  }
  # changed on two devices before they synced: the version that won (Now) and the other one, then the choice
  $names = $what
  foreach ($c in $all) {
    Add-Heading $(if ($c.TaskText) { $c.TaskText } else { T 'win.conflict.untitled' })
    foreach ($pair in @(@((T 'win.conflict.now'), $c.Current), @((T 'win.conflict.otherVersion'), $c.Value))) {
      $v = Format-ConflictValue $c.Field $pair[1]
      Add-CardRow (New-InfoRow $pair[0] (& $flat $v) -LongValue -Tip $v)
    }
    $useText = $(if ($c.Field -eq 'deleted') { if ($c.Value) { T 'win.conflict.deleteIt' } else { T 'win.conflict.restoreIt' } } else { T 'win.conflict.useOther' })
    Add-CardRow (New-ActionRow (T 'win.conflict.keepNow') { param($x) Resolve-SyncConflict $x $false } $c -Name (T 'win.conflict.keepNowName'))
    Add-CardRow (New-ActionRow $useText { param($x) Resolve-SyncConflict $x $true } $c -Name $(if ($c.Field -eq 'deleted') { $useText } else { T 'win.conflict.useOtherName' }))
    Add-Footnote $(if ($c.Field -eq 'deleted') { T 'win.conflict.deletedEdited' } else { T 'win.conflict.changedTwice' @{ what = [string]$names[$c.Field] } })
  }
}

# ---------------------------------------------------------------- keyboard
function Set-Sel($it, [switch]$Focus) {
  Enter-TodayList $it   # (For Today: the selected task's list is the open one, for the keys that change it)
  $script:sel = $it
  $first = $null; $selRow = $null
  # (only the rows whose state changes are touched: the one selected before and the new one; long lists stay quick)
  foreach ($row in $script:rows) {
    if (-not $first) { $first = $row }
    $isSel = ($null -ne $it -and $row.Tag -eq $it)
    if ($isSel -or $row.BorderBrush -eq $Accent) {
      Paint-TaskRow $row $isSel
      if ($script:HasA11y) { $row.IsSelected = $isSel }
      [System.Windows.Input.KeyboardNavigation]::SetIsTabStop($row, $isSel)
    }
    if ($isSel) { $row.BringIntoView(); $selRow = $row }
  }
  # one Tab stop for the list: the selected task, else the first one (the list stays reachable with Tab)
  $stop = $(if ($selRow) { $selRow } else { $first })
  if ($script:tabRow -and $script:tabRow -ne $stop) { [System.Windows.Input.KeyboardNavigation]::SetIsTabStop($script:tabRow, $false) }
  if ($stop) { [System.Windows.Input.KeyboardNavigation]::SetIsTabStop($stop, $true) }
  $script:tabRow = $stop
  # keyboard focus follows the selection (screen readers then read the task), unless someone is typing
  $f = [System.Windows.Input.Keyboard]::FocusedElement
  if ($selRow -and ($Focus -or $null -eq $f -or $f -eq $w -or (Is-TaskRow $f)) -and -not ($f -is [System.Windows.Controls.TextBox])) { [void]$selRow.Focus() }
}
function Sel-Row { foreach ($c in $script:rows) { if ($c.Tag -eq $script:sel) { return $c } }; return $null }

function Node-HasMore($it) {
  $i = $script:items.IndexOf($it)
  return ($it.Notes -or ($i -ge 0 -and (Subtree-End $i) -gt $i + 1))
}
$w.Add_PreviewKeyDown({
  param($s, $e)
  $mods = [System.Windows.Input.Keyboard]::Modifiers
  $ctrl  = ($mods -band [System.Windows.Input.ModifierKeys]::Control) -ne 0
  $shift = ($mods -band [System.Windows.Input.ModifierKeys]::Shift) -ne 0
  $key = $(if ($e.Key -eq 'System') { $e.SystemKey.ToString() } else { $e.Key.ToString() })
  $alt = $e.Key -eq 'System'

  # app-wide shortcuts (work even while typing)
  if ($ctrl -and $key -eq 'Tab') { $e.Handled = $true; Commit-Edit; Cycle-Project $(if ($shift) { -1 } else { 1 }); return }
  if ($ctrl -and $key -eq 'Next') { $e.Handled = $true; Commit-Edit; Cycle-Project 1; return }
  if ($ctrl -and $key -eq 'PageUp') { $e.Handled = $true; Commit-Edit; Cycle-Project -1; return }
  if ($ctrl -and $key -eq 'OemComma') { $e.Handled = $true; Toggle-Settings; return }
  if ($ctrl -and $key -eq 'N') { $e.Handled = $true; Commit-Edit; if ($script:view -ne 'list') { $script:view = 'list'; Render }; [void]$addBox.Focus(); return }

  $f = [System.Windows.Input.Keyboard]::FocusedElement
  # (Shift+F10 arrives as the System key)
  if ($f -eq $script:titleBtn -and (($key -eq 'F10' -and $shift) -or $key -eq 'Apps')) { $e.Handled = $true; if (-not $script:todayView) { Show-ListMenu $script:proj $true }; return }
  if ($script:HasA11y -and $f -is [Saqme.AccessibleBorder] -and $f.Role -ne 'listitem' -and -not $ctrl -and -not $alt) {
    if ($key -eq 'Return' -or $key -eq 'Space') { return }   # the focused button's own action (its KeyDown)
    if ($f -eq $script:titleBtn -and ($key -eq 'Left' -or $key -eq 'Right')) {
      $e.Handled = $true; Commit-Edit; Cycle-Project $(if ($key -eq 'Left') { -1 } else { 1 }); return
    }
    if ($f -eq $script:titleBtn -and $key -eq 'Down') { $e.Handled = $true; Show-ListsMenu; return }
    if ($key -eq 'Tab') { return }
  }
  if ($key -eq 'Tab' -and -not $ctrl) { return }   # moves keyboard focus through the window (WPF)
  if ($f -is [System.Windows.Controls.TextBox]) {
    if ($f -eq $addBox -and $key -eq 'Up' -and $script:visible.Count) {
      $e.Handled = $true; [void]$w.Focus(); Set-Sel $script:visible[$script:visible.Count - 1]
    }
    return    # the task / notes / tab editors handle their own keys
  }

  if ($ctrl -and $key -eq 'Z') { $e.Handled = $true; Undo-Last; return }   # (text boxes keep their own Ctrl+Z)
  if ($script:view -ne 'list') {
    if ($key -eq 'Escape') { $e.Handled = $true; Go-Back }
    return
  }

  $vis = $script:visible
  if ($vis.Count -eq 0) { return }
  $i = $(if ($script:sel) { $vis.IndexOf($script:sel) } else { -1 })
  $sel = $script:sel

  # the task's menu from the keyboard, like a right-click: Shift+F10 or the Menu key
  if (($key -eq 'F10' -and $shift) -or $key -eq 'Apps') {
    if ($sel) { $e.Handled = $true; $r = Sel-Row; if ($r) { Show-RowMenu $r $sel } }
    return
  }
  if ($alt -and ($key -eq 'Up' -or $key -eq 'Down')) {
    $e.Handled = $true
    if ($sel -and (Node-Rank $sel) -eq 0 -and -not $script:readOnly -and -not $script:todayView) { Nudge-Task $sel $(if ($key -eq 'Up') { -1 } else { 1 }); Set-Sel $sel }
    return
  }
  if ($ctrl) {
    switch ($key) {
      'D' { if ($sel) { $e.Handled = $true; $r = Sel-Row; if ($r) { Show-DuePopup $sel $r } } }
      'I' { if ($sel) { $e.Handled = $true; Begin-Notes $sel } }
      'M' { if ($sel) { $e.Handled = $true; $r = Sel-Row; if ($r) { Show-RowMenu $r $sel } } }
    }
    return
  }
  switch ($key) {
    'Down'   { $e.Handled = $true; if ($i + 1 -lt $vis.Count) { Set-Sel $vis[$i + 1] } }
    'Up'     { $e.Handled = $true; if ($i -le 0) { Set-Sel $vis[0] } else { Set-Sel $vis[$i - 1] } }
    'Return' { $e.Handled = $true; if ($sel) { Edit-Item $sel } else { Set-Sel $vis[0] } }
    'Space'  { if ($sel -and -not $script:readOnly) { $e.Handled = $true; $sel.Mark = $(if ((Rank $sel.Mark) -eq 2) { ' ' } else { 'x' }); Save-Items; Render } }
    'Right'  { if ($sel -and (Node-HasMore $sel)) { $e.Handled = $true; $script:openState[(Open-Key $sel)] = '1'; Save-State; Render } }
    'Left'   {
      if ($sel) {
        $e.Handled = $true
        $k = Open-Key $sel
        $isOpen = $(if ($script:openState.ContainsKey($k)) { $script:openState[$k] -eq '1' } else { $vis.Count -gt $i + 1 -and $vis[$i + 1].Level -gt $sel.Level })
        if ((Node-HasMore $sel) -and $isOpen) { $script:openState[$k] = '0'; Save-State; Render }
        elseif ($sel.Level -gt 0 -and -not $script:todayView) { for ($p = $i - 1; $p -ge 0; $p--) { if ($vis[$p].Level -lt $sel.Level) { Set-Sel $vis[$p]; break } } }
      }
    }
    'Escape' { $e.Handled = $true; Set-Sel $null }
  }
})
$w.Add_Activated({ if (-not [System.Windows.Input.Keyboard]::FocusedElement) { [void]$w.Focus() } })

# ---------------------------------------------------------------- reminders (Windows notifications)
#   timed deadlines: 15 min before + at the time;  date-only deadlines: one digest at notifyAt (10:00) for
#   everything due today or overdue.  Covers all projects.  Fires late if the PC was off at that moment.
$script:notified = @{}
foreach ($l in (Read-Lines $notifFile)) { if ($l) { $script:notified[$l] = $true } }
function Mark-Notified([string]$k) {
  $script:notified[$k] = $true
  $cut = (Get-Date).Date.AddDays(-7).ToString('yyyy-MM-dd')
  $keep = @($script:notified.Keys | Where-Object { $_.Substring(0, [Math]::Min(10, $_.Length)) -ge $cut })
  try { Write-Utf8 $notifFile (($keep -join "`n") + "`n") } catch {}
}
# $taskId: the task a deadline reminder is about. A click on the toast (or the balloon, when toasts are not available)
# opens that task (Open-TaskById); without one it just brings the app up.
$script:balloonTask = ''
function Show-Toast([string]$title, [string]$body, [string]$attr, [string]$taskId = '') {
  if ($SmokeTest) { return }   # the installer's self-check must not pop anything up
  if ($taskId -cnotmatch '^[0-9a-z]{8,32}$') { $taskId = '' }   # (a task without an id of its own has no link)
  $launch = $(if ($taskId) { "saqme://task?id=$taskId" } else { 'saqme:open' })
  $script:balloonTask = $taskId
  $esc = [System.Security.SecurityElement]
  if ($script:toastOk) {
    try {
      $xml = "<toast activationType=`"protocol`" launch=`"$launch`"><visual><binding template=`"ToastGeneric`">" +
             "<text>$($esc::Escape($title))</text><text>$($esc::Escape($body))</text>" +
             "<text placement=`"attribution`">$($esc::Escape($attr))</text></binding></visual>" +
             "<actions><action content=`"Open Saqme`" activationType=`"protocol`" arguments=`"$launch`"/></actions></toast>"
      $x = New-Object Windows.Data.Xml.Dom.XmlDocument
      $x.LoadXml($xml)
      [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($AppId).Show((New-Object Windows.UI.Notifications.ToastNotification $x))
      return
    } catch {}
  }
  try { $tray.ShowBalloonTip(8000, $title, $body, [System.Windows.Forms.ToolTipIcon]::Info) } catch {}
}
function Get-DueTasks {
  $res = New-Object System.Collections.ArrayList
  foreach ($p in @(Get-ProjectNames)) {
    foreach ($it in (Read-Items (Read-TextFile (Proj-Path $p)))) {
      if ($it.Kind -eq 'task' -and $it.Due -and $it.Text) {
        [void]$res.Add(@{ Id = $(if ($it.Id) { $it.Id } else { "$p|$($it.Text)" }); Text = $it.Text; Status = $it.Mark; Due = $it.Due; DueTime = $it.DueTime; Project = $p })
      }
    }
  }
  return ,$res
}
function Check-Reminders {
  $atStr = $(if ($script:cfg.notifyAt) { $script:cfg.notifyAt } else { '10:00' })
  foreach ($r in (Get-Reminders (Get-DueTasks) (Get-Date) $atStr $script:notified)) {
    Show-Toast $r.Title $r.Body $r.Sub $r.Task
    foreach ($k in $r.Keys) { Mark-Notified $k }
  }
}

# ---------------------------------------------------------------- tray icon (X hides, tray > Quit exits)
$script:quitting = $false
$w.Add_Closing({ param($s, $e) if (-not $script:quitting) { $e.Cancel = $true; Commit-Edit; $w.Hide() } })
function Show-Main {
  Request-Sync
  $w.Show()
  if ($w.WindowState -eq 'Minimized') { $w.WindowState = 'Normal' }
  [void]$w.Activate()
}
function Quit-App {
  Commit-Edit
  if ($script:saveFailed) { Save-Items }
  if ($script:saveFailed) { Save-Recovery }   # still not written: keep a copy rather than lose the edits
  Stop-SyncLoop
  Stop-ListsWatch
  $script:quitting = $true
  try { $tray.Visible = $false; $tray.Dispose() } catch {}
  $w.Close()
  $w.Dispatcher.InvokeShutdown()
}
$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Text = Get-VersionText   # (with what an update needs, when it needs something: Update-VersionDisplay)
try {
  $src = [System.Drawing.Image]::FromFile($logoFile)
  $ts = [Math]::Max(16, [System.Windows.Forms.SystemInformation]::SmallIconSize.Width)   # the tray's size in device pixels (20 at 125%, 24 at 150%)
  $ib = New-Object System.Drawing.Bitmap $ts, $ts
  $ig = [System.Drawing.Graphics]::FromImage($ib)
  $ig.InterpolationMode = 'HighQualityBicubic'; $ig.SmoothingMode = 'HighQuality'
  $sc = [Math]::Min(($ts - 2) / $src.Width, ($ts - 2) / $src.Height); $iw = [int]($src.Width * $sc); $ih = [int]($src.Height * $sc)
  $ig.DrawImage($src, [int](($ts - $iw) / 2), [int](($ts - $ih) / 2), $iw, $ih); $src.Dispose()
  $tray.Icon = [System.Drawing.Icon]::FromHandle($ib.GetHicon())
} catch { $tray.Icon = [System.Drawing.SystemIcons]::Application }
$cms = New-Object System.Windows.Forms.ContextMenuStrip
$cms.ShowImageMargin = $false
$cms.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#' + $T.MenuBg.Substring(3))
$cms.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#' + $T.Ink.Substring(3))
$cms.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
$miOpen = $cms.Items.Add(''); $miOpen.Add_Click({ Show-Main })
[void]$cms.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$miQuit = $cms.Items.Add(''); $miQuit.Add_Click({ Quit-App })
Register-Words { $miOpen.Text = T 'win.tray.open'; $miQuit.Text = T 'win.tray.quit' }
$tray.ContextMenuStrip = $cms
$tray.Add_BalloonTipClicked({ if ($script:balloonTask) { $id = $script:balloonTask; Show-Main; [void](Open-TaskById $id) } })
$tray.Add_MouseClick({ param($s, $e) if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Show-Main } })
$tray.Visible = -not $SmokeTest

# ---------------------------------------------------------------- start
$w.Left = $wa.Right - $w.Width - 20; $w.Top = $wa.Top + 20
if (Test-Path $posFile) {
  try {
    $p = (Get-Content $posFile -Raw).Trim().Split(',')
    $l = [double]$p[0]; $t = [double]$p[1]
    if ($l -ge $wa.Left - 300 -and $l -le $wa.Right - 40 -and $t -ge $wa.Top - 10 -and $t -le $wa.Bottom - 40) { $w.Left = $l; $w.Top = $t }
  } catch {}
}
if ($w.Left + $w.Width -gt $wa.Right + 7) { $w.Left = $wa.Right + 7 - $w.Width }

$script:sizeDirty = $false
$w.Add_SizeChanged({
  $script:sizeDirty = $true
  if (($w.Width -lt $MetaBelowW) -ne $script:metaBelow) { Render }   # (the rows' deadlines move to or from under the text)
})

$names = @(Get-ProjectNames)
$start = $script:cfg.active
if ($names -notcontains $start) { $start = $names[0] }
Switch-Project $start
# another app's private copy of the data folder with something the real one lacks: say so once (Settings > Your lists)
if (-not $SmokeTest) {
  try { Update-CopyFindings } catch {}
  foreach ($c in $script:copyFindings) {
    $msg = "$($c.Name) has a private copy of your lists folder with what yours lacks ($(Format-Missing $c)). Settings > Your lists can bring it back."
    Show-Notice $msg; Show-Toast 'Saqme To Do' $msg 'Saqme To Do'
  }
}

# live reload when files change on disk (e.g. an AI assistant edits a list or adds a project). The lists folder is
# watched: the timer looks at the files (the open list, Tab-Signature) 300 ms after the last change there, when the
# open list or what it was loaded from changed, and every 10 s in case the watcher missed something (its Error event,
# a full buffer, forces a look too). Its events come on another thread and wait in PowerShell's event queue until
# the timer reads them, here on the UI thread. Without a watcher the timer looks on every tick.
$ListsWatchEvents = 'Changed', 'Created', 'Deleted', 'Renamed', 'Error'
$script:listsWatch = $null; $script:filesDirty = $true; $script:filesChangedAt = [DateTime]::MinValue
$script:filesPollAt = [DateTime]::MinValue; $script:filesLooked = $null; $script:watchRetryAt = [DateTime]::MinValue
function Start-ListsWatch {
  $fsw = $null
  try {
    $fsw = New-Object IO.FileSystemWatcher($listsDir)
    $fsw.NotifyFilter = [IO.NotifyFilters]'FileName, LastWrite, Size'
    foreach ($e in $ListsWatchEvents) { [void](Register-ObjectEvent -InputObject $fsw -EventName $e -SourceIdentifier "ListsWatch.$e") }
    $fsw.EnableRaisingEvents = $true
    $script:listsWatch = $fsw
  } catch { Stop-ListsWatch; if ($fsw) { try { $fsw.Dispose() } catch {} } }   # (the local one is not in $script:listsWatch yet)
}
function Stop-ListsWatch {
  foreach ($e in $ListsWatchEvents) { Unregister-Event -SourceIdentifier "ListsWatch.$e" -ErrorAction SilentlyContinue }
  if ($script:listsWatch) { try { $script:listsWatch.Dispose() } catch {} }
  $script:listsWatch = $null
  foreach ($ev in @(Get-Event -ErrorAction SilentlyContinue)) { if ($ev.SourceIdentifier -like 'ListsWatch.*') { Remove-Event -EventIdentifier $ev.EventIdentifier } }
}
function Test-ListsFile([string]$name) { return ($name -and ($name.EndsWith('.md', [StringComparison]::OrdinalIgnoreCase) -or $name -eq '.order' -or $name -eq '.remotes.json')) }
function Get-OpenListStamp { return "$($script:todo)|$(if ($script:lastWrite) { $script:lastWrite.Ticks })" }
# $true when the timer should look at the files now; Complete-FilesLook once it did
function Test-FilesLook {
  if (-not $script:listsWatch) {   # (it could not be started: looks on every tick, and starting it is tried again every 10 s)
    if ([DateTime]::Now -ge $script:watchRetryAt) { $script:watchRetryAt = [DateTime]::Now.AddSeconds(10); Start-ListsWatch }
    return $true
  }
  $failed = $false
  if ($ExecutionContext.Events.ReceivedEvents.Count) { foreach ($ev in @(Get-Event -ErrorAction SilentlyContinue)) {
    if ($ev.SourceIdentifier -notlike 'ListsWatch.*') { continue }
    $a = $ev.SourceEventArgs
    $isError = $ev.SourceIdentifier -eq 'ListsWatch.Error'
    if ($isError) { $failed = $true }
    if ($isError -or (Test-ListsFile $a.Name) -or ($a -is [IO.RenamedEventArgs] -and (Test-ListsFile $a.OldName))) {
      $script:filesDirty = $true
      if ($ev.TimeGenerated -gt $script:filesChangedAt) { $script:filesChangedAt = $ev.TimeGenerated }
    }
    Remove-Event -EventIdentifier $ev.EventIdentifier
  } }   # (a cmdlet call only when something came)
  if ($failed) { Stop-ListsWatch; Start-ListsWatch; $script:watchRetryAt = [DateTime]::Now.AddSeconds(10); return $true }   # (a full buffer, or the folder went away and came back: a look now, not after the debounce)
  $now = [DateTime]::Now
  return (($script:filesDirty -and ($now - $script:filesChangedAt).TotalMilliseconds -ge 300) -or $now -ge $script:filesPollAt -or
          (Get-OpenListStamp) -cne $script:filesLooked)
}
function Complete-FilesLook {
  $script:filesDirty = $false; $script:filesPollAt = (Get-Date).AddSeconds(10); $script:filesLooked = Get-OpenListStamp
}
$script:tick = 0
$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(800)
$timer.Add_Tick({
  if ($showEvt.WaitOne(0)) { Show-Main; Receive-OpenUrl }
  if ($quitEvt.WaitOne(0)) { Quit-App; return }
  if ($script:pendingUrl -and $w.IsVisible) { $u = $script:pendingUrl; $script:pendingUrl = $null; Receive-OpenUrl $u }
  if ($script:setupRun) { Watch-SyncSetup }
  if (($script:upd.Tick++) % 4 -eq 0) { Step-Updates }
  if ($script:pairReq) { Receive-PairCode }
  elseif ($script:view -eq 'pair' -and $script:pairCode -and $script:pairCode.Until -lt (Get-Date)) { Render }   # a fresh code
  if ($script:apiReqs.Count) { Receive-OwnApi }
  if ($script:view -eq 'updates' -and -not $SmokeTest) { Step-ServiceStatus }
  if ($script:view -eq 'ai' -and -not $SmokeTest) { Step-ConnectorStatus }
  if ($script:joining) { Receive-JoinResult }
  while ($script:sync -and $script:sync.Rewritten -and $script:sync.Rewritten.Count) {
    # a list's file was gone (not deleted here): the sync wrote it again from the last sync instead of deleting it
    $x = $script:sync.Rewritten.Dequeue()
    [void]$script:rewritten.Insert(0, @{ Name = [string]$x.Name; Count = [int]$x.Count; At = (Get-Date) })
    while ($script:rewritten.Count -gt 10) { $script:rewritten.RemoveAt($script:rewritten.Count - 1) }
    $msg = "'$($x.Name)' was missing from the lists folder, so Saqme wrote it again from the last sync ($($x.Count) $(if ($x.Count -eq 1) { 'task' } else { 'tasks' })). Nothing was deleted."
    Show-Notice $msg; Show-Toast 'Saqme To Do' $msg $x.Name; Render
  }
  while ($script:sync -and $script:sync.Ended.Count) {
    # its owner stopped sharing a list with this PC: it stays, as one of this PC's own lists
    $x = $script:sync.Ended.Dequeue()
    $msg = $(if ($x.Kept) { "'$($x.Name)' is no longer shared with you: its owner stopped sharing it. It stays here as your own list." } else { "'$($x.Name)' is no longer shared with you: its owner stopped sharing it." })
    Show-Notice $msg; Show-Toast 'Saqme To Do' $msg $x.Name; Render
  }
  if (-not $script:sync -and $script:tick % 10 -eq 5 -and (((Test-Path -LiteralPath $syncCfgFile) -and (Read-SyncConfigUi)) -or (Read-ShareBindings $listsDir).Count)) {
    Start-SyncLoop   # setup (-CloudOnly) just connected this PC, or a list shared with it is there
  }
  if ($script:sync) {
    if ($script:sync.Plan) { Apply-SyncPlan }
    $typing = [System.Windows.Input.Keyboard]::FocusedElement -is [System.Windows.Controls.TextBox]
    # (the views that show how sync stands; the others stay as they are, with keyboard focus where it was)
    if ((Update-SyncIndicator) -and @('settings', 'sync', 'conflicts', 'share', 'pair', 'trash') -contains $script:view -and -not $typing) { Render }
  }
  if ($script:posDirty -and $w.IsLoaded -and -not $script:maxed -and $w.WindowState -eq 'Normal') {
    $script:posDirty = $false
    try { Set-Content -Path $posFile -Value ("{0},{1}" -f [int]$w.Left, [int]$w.Top) } catch {}
  }
  if ($script:sizeDirty -and $w.IsLoaded -and -not $script:maxed -and $w.WindowState -eq 'Normal') {
    $script:sizeDirty = $false
    $script:cfg.width = [string][int]$w.ActualWidth
    if ($w.SizeToContent -eq 'Manual') { $script:cfg.height = [string][int]$w.ActualHeight }
    Save-Settings
  }
  if ($script:editItem -or $script:tabEditing -or $script:notesBox -or $script:drag -or (Test-PopupOpen)) { return }
  if ($script:listBusy) { if (Use-Loaded (Load-Items -Settle)) { Render }; return }   # waiting for another program
  if ($script:saveFailed) { Save-Items; return }   # keep trying; never reload over unsaved changes
  $look = Test-FilesLook   # (returning before Complete-FilesLook below: looked at again on the next tick)
  if ($look -and -not (Test-Path -LiteralPath $script:todo)) {
    $n = @(Get-ProjectNames)
    if ($n.Count) { Switch-Project $n[0] } else { Switch-Project 'General' }
    return
  }
  if ($look) {
    try {
      $lw = (Get-Item -LiteralPath $script:todo -ErrorAction Stop).LastWriteTimeUtc
      if ($lw -ne $script:lastWrite) {
        # changed by another program: read it once it has settled (it may still be writing)
        $new = Load-Items -Settle
        if ($null -ne $new) { [void](Use-Loaded $new); Render }
        return
      }
    } catch { return }   # (not readable just now: the flag stays set, the next tick looks again)
  }
  $script:tick++
  if ($script:tick % 12 -eq 0 -and $script:cfg.theme -eq 'auto' -and (Resolve-Theme 'auto') -ne $script:themeName) { Apply-Theme (Resolve-Theme 'auto') }
  if ($script:tick -eq 6 -or $script:tick % 37 -eq 0) { try { Check-Reminders } catch {} }
  if ($script:tick % 750 -eq 0) {   # (every 10 minutes or so) a copy of the lists once a day
    $nb = (Get-ListsBackups $DataDir) | Select-Object -First 1
    if (-not $nb -or ((Get-Date) - $nb.At).TotalHours -ge 24) { [void](New-ListsBackup $DataDir 'daily') }
  }
  if ($look -or ($script:tick % 3 -eq 0 -and -not ([string]$script:tabSig).EndsWith('|' + (Tab-Extras)))) {
    $sig = Tab-Signature
    if ($sig -ne $script:tabSig) { if ($script:todayView) { Render } else { Render-Tabs } }   # (For Today shows every list: any file changing redraws it)
    if ($look -and $script:tabSig -eq $sig) { Complete-FilesLook }   # (tabs that could not be drawn now: looked at again)
  }
  # midnight: refresh deadline labels (Today / Tomorrow / overdue)
  # (and each minute in For Today, where a task whose time has just passed moves up to Overdue)
  if ($script:tick % 75 -eq 0) { $d = (Get-Date).Date; if ($d -ne $script:lastDay -or $script:todayView) { $script:lastDay = $d; Render } }
})
$script:lastDay = (Get-Date).Date
if ((Read-SyncConfigUi) -or (Read-ShareBindings $listsDir).Count) { Start-SyncLoop }   # (lists shared with this PC sync without sync of its own too)

if ($SmokeTest) {
  # headless self-check used by the installer and the tests: builds every view and runs the main editing
  # paths without showing a window or a tray icon, then exits (0 = fine)
  $code = 0
  try {
    if ($env:SAQME_SMOKE_SHOTS) {
      # the untouched list first (README screenshots), before the self-check adds its own tasks
      $w.Height = 600
      foreach ($theme in 'dark', 'light') {
        Apply-Theme $theme
        $sz = New-Object System.Windows.Size($w.Width, $w.Height)
        $outer.Measure($sz); $outer.Arrange((New-Object System.Windows.Rect(0, 0, $w.Width, $w.Height))); $outer.UpdateLayout()
        $rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap([int]($w.Width * 2), [int]($w.Height * 2), 192, 192, [System.Windows.Media.PixelFormats]::Pbgra32)
        $rtb.Render($outer)
        $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
        $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
        $fs = [IO.File]::Create((Join-Path $env:SAQME_SMOKE_SHOTS "showcase-$theme.png")); try { $enc.Save($fs) } finally { $fs.Close() }
      }
    }
    Add-Task 'smoke task one'
    $first = @($script:items | Where-Object { $_.Kind -eq 'task' -and $_.Text -eq 'smoke task one' })[0]
    if (-not $first.Id) { throw 'new task has no id' }
    Add-Subtask $first; $script:editBox.Text = 'smoke subtask'; Commit-Edit
    $first.Due = (Get-Date).ToString('yyyy-MM-dd'); $first.DueTime = '9:00'; $first.Notes = 'see https://example.com'; Save-Items; Render
    Show-DuePopup $first $list
    $script:openPopup.IsOpen = $false
    $script:openState[(Open-Key $first)] = '1'; Render
    $text = [IO.File]::ReadAllText($script:todo)
    if ($text -notmatch ('- \[ \] smoke task one due:\d{4}-\d{2}-\d{2}T9:00 \^' + $first.Id)) { throw "unexpected file content: $text" }
    foreach ($v in @('settings') + @($script:SettingsPages.Keys) + @('keys', 'pair', 'conflicts', 'trash', 'backups', 'list')) { $script:view = $v; Render }
    # Settings: every setting and action is on its page, each page opens from Settings the way Enter or a screen
    # reader's Invoke opens it, and Back (the header, Esc) goes up one level. Nothing here is switched or pressed
    # (Start with Windows is the real Startup folder's shortcut). The settings file keeps its keys.
    $find = { param($root, [string]$k) foreach ($c in (Get-Controls $root)) { if ((Get-FocusKey $c) -eq $k) { return $c } }; return $null }
    $activate = { param($el) if ($script:HasA11y) { $el.RaiseActivate() } elseif ($el.Tag -is [hashtable]) { & $el.Tag.Do $el.Tag.Arg } else { Show-View $el.Tag } }
    $mustHave = [ordered]@{
      general       = @('Dark', 'Light', 'Auto', 'Start with Windows', 'open-keys')
      notifications = @('Daily summary time', 'Send a test notification')
      sync          = $(if (Read-SyncConfigUi) { @('Sync now', 'open-pair', 'Invite link', 'Join') } else { @('Set up sync', 'Pairing link', 'Connect', 'Invite link', 'Join') })
      yourlists     = @('Open the lists folder', 'open-trash', 'open-backups')
      ai            = @('Copy instructions for your AI', 'Save the instructions for your AI as a file')
      updates       = @('back')
      about         = @('Open the data folder')
    }
    if ((@($mustHave.Keys) -join ',') -ne (@($script:SettingsPages.Keys) -join ',')) { throw 'a Settings page without checks' }
    foreach ($pg in $mustHave.Keys) {
      Show-View 'settings'
      $row = & $find $list "open-$pg"
      if (-not $row) { throw "Settings has no row for $pg" }
      & $activate $row
      if ($script:view -ne $pg) { throw "the $pg row opened '$($script:view)'" }
      foreach ($k in $mustHave[$pg]) {
        $c = & $find $list $k
        if (-not $c -or -not $c.IsEnabled -or ($script:HasA11y -and -not $c.Focusable)) { throw "Settings > $($script:SettingsPages[$pg]): '$k' missing or out of keyboard reach" }
      }
      Go-Back
      if ($script:view -ne 'settings') { throw "Back from $pg went to '$($script:view)'" }
    }
    # Use with AI: the text names this data folder's real lists folder; the saved file is that text and never goes into the lists folder
    $ai = Get-ThisAiPrompt
    if (-not $ai.Contains("`n$([IO.Path]::GetFullPath($listsDir))`n") -or -not $ai.Contains('Never delete') -or $ai.Contains("`r")) { throw 'the AI instructions do not name the lists folder' }
    $aiFile = Join-Path $DataDir 'SAQME.md'
    $aiErr = Save-AiPromptFile $aiFile
    if ($aiErr) { throw "saving the AI instructions: $aiErr" }
    if ([IO.File]::ReadAllText($aiFile) -cne $ai) { throw 'the saved AI instructions differ from the copied ones' }
    Remove-Item -LiteralPath $aiFile -Force
    if (-not (Save-AiPromptFile (Join-Path $listsDir 'SAQME.md')) -or (Test-Path -LiteralPath (Join-Path $listsDir 'SAQME.md'))) { throw 'the AI instructions were saved into the lists folder' }
    foreach ($sub in @(@('general', 'keys'), @('yourlists', 'trash'), @('yourlists', 'backups'))) {
      Show-View $sub[0]; & $activate (& $find $list "open-$($sub[1])")
      if ($script:view -ne $sub[1]) { throw "$($sub[0]) did not open $($sub[1])" }
      Go-Back
      if ($script:view -ne $sub[0]) { throw "Back from $($sub[1]) went to '$($script:view)'" }
    }
    foreach ($p in @(@('settings', 'list'), @('share', 'list'), @('keys', 'general'), @('pair', 'sync'), @('conflicts', 'sync'), @('trash', 'yourlists'), @('backups', 'yourlists'), @('ai', 'settings'), @('about', 'settings'))) {
      if ((Get-ViewParent $p[0]) -ne $p[1]) { throw "Back from $($p[0]) goes to $(Get-ViewParent $p[0])" }
    }
    # with sync set up: Sync now, Pair phone, and Advanced, closed at first, with Turn off sync in it
    $hadCfg = Test-Path -LiteralPath $syncCfgFile
    if (-not $hadCfg) { [void](New-Item -ItemType Directory -Path $syncDir -Force); Write-TextFileAtomic $syncCfgFile (ConvertTo-JsonText @{ url = 'https://saqme.example.workers.dev'; token = ('k' * 43); deviceId = 'pc-smoke'; enabled = $true }) }
    $script:advancedOpen = $false; Show-View 'sync'
    foreach ($k in 'Sync now', 'open-pair', 'advanced') { if (-not (& $find $list $k)) { throw "Sync & sharing: '$k' missing" } }
    if ((& $find $list 'Turn off sync') -or ($script:HasA11y -and (& $find $list 'advanced').IsExpanded)) { throw 'Advanced is open at first' }
    & $activate (& $find $list 'advanced')
    if (-not (& $find $list 'Turn off sync') -or ($script:HasA11y -and -not (& $find $list 'advanced').IsExpanded)) { throw 'Advanced did not open' }
    $script:advancedOpen = $false
    # Use with AI with sync: the connector first (a stand-in answer of the Worker's GET /api/connector), the files after
    $connWas = $script:conn.Status
    $script:conn.Status = @{ enabled = $true; url = 'https://saqme.example.workers.dev/api/mcp/abc'; createdAt = 1; lastUsedAt = $null }
    Show-View 'ai'
    foreach ($k in 'Connect Claude', 'Connect ChatGPT', 'Copy link for your AI app', 'Make a new link', 'Disconnect your AI', 'Copy instructions for your AI') { if (-not (& $find $list $k)) { throw "Use with AI: '$k' missing" } }
    $aiTexts = @($list.Children | Where-Object { $_ -is [System.Windows.Controls.TextBlock] } | ForEach-Object { $_.Text })
    $aiText = $aiTexts -join "`n"
    if (-not $aiText.Contains('Add custom connector') -or -not $aiText.Contains('No authentication')) { throw 'Use with AI: the steps for Claude and ChatGPT are missing' }
    if ([array]::IndexOf($aiTexts, 'Connect your AI') -lt 0 -or [array]::IndexOf($aiTexts, 'Connect your AI') -gt [array]::IndexOf($aiTexts, 'Claude Desktop on this PC')) { throw 'Use with AI with sync: the link comes first, Claude Desktop after it' }
    & $activate (& $find $list 'Connect Claude')
    if ([System.Windows.Clipboard]::GetText() -ne 'https://saqme.example.workers.dev/api/mcp/abc') { throw 'Connect Claude did not copy the link' }
    $script:conn.Status = @{ enabled = $false; url = $null }
    Show-View 'ai'
    if (-not (& $find $list 'Connect your AI') -or (& $find $list 'Copy link for your AI app')) { throw 'Use with AI: off, it offers Connect your AI only' }
    $script:conn.Status = $connWas
    if (-not $hadCfg) { Remove-Item -LiteralPath $syncCfgFile -Force }
    # Use with AI without sync: Claude Desktop first. Not there: Install. There (a scratch profile in the temp data folder,
    # never the real one): Connect adds Saqme next to what its settings have, Disconnect takes out only Saqme
    if (-not $script:claudeRoots.AppData.StartsWith($DataDir)) { throw 'the self-check would look at the real Claude Desktop' }
    if (-not $hadCfg) {   # (a self-check with a sync service, widget-shots.ps1 -SyncUrl, has sync)
      $script:desk.At = 0; Show-View 'ai'
      $aiTexts = @($list.Children | Where-Object { $_ -is [System.Windows.Controls.TextBlock] } | ForEach-Object { $_.Text })
      if ([array]::IndexOf($aiTexts, 'Claude Desktop on this PC') -lt 0 -or [array]::IndexOf($aiTexts, 'Claude Desktop on this PC') -gt [array]::IndexOf($aiTexts, 'Connect your AI')) { throw 'Use with AI without sync: Claude Desktop comes first' }
      if (-not (& $find $list 'Install Claude Desktop') -or (& $find $list 'Connect Claude Desktop')) { throw 'Use with AI: Install Claude Desktop when it is not there' }
      [void](New-Item -ItemType Directory -Force -Path (Join-Path $script:claudeRoots.Local 'Packages\Claude_pzs8sxrjxfjjc'), (Join-Path $script:claudeRoots.AppData 'Claude'))
      $deskCfg = Join-Path $script:claudeRoots.AppData 'Claude\claude_desktop_config.json'
      [IO.File]::WriteAllText($deskCfg, '{"mcpServers":{"other":{"command":"x"}},"preferences":{"a":1}}')
      $script:desk.At = 0; Show-View 'ai'
      & $activate (& $find $list 'Connect Claude Desktop')
      $o = ConvertFrom-JsonText ([IO.File]::ReadAllText($deskCfg))
      if ((@($o['mcpServers'].Keys) -join ',') -ne 'other,saqme' -or -not $o['preferences'] -or -not (Test-Path -LiteralPath "$deskCfg.saqme-backup")) { throw 'Connect Claude Desktop: Saqme added next to the rest, with a backup' }
      if (@($o['mcpServers']['saqme']['args'])[-1] -ne [IO.Path]::GetFullPath($DataDir).TrimEnd('\')) { throw 'Connect Claude Desktop: the data folder' }
      if (-not (& $find $list 'Disconnect Claude Desktop')) { throw 'Use with AI: connected, it offers Disconnect Claude Desktop' }
      & $activate (& $find $list 'Disconnect Claude Desktop')
      if ((@((ConvertFrom-JsonText ([IO.File]::ReadAllText($deskCfg)))['mcpServers'].Keys) -join ',') -ne 'other') { throw 'Disconnect Claude Desktop takes out Saqme only' }
    }
    $keys = @(Read-Lines $cfgFile | Where-Object { $_ -match '^\w+=' } | ForEach-Object { ($_ -split '=', 2)[0] } | Sort-Object)
    if (($keys -join ',') -ne 'active,autoUpdate,height,lang,notifyAt,showCompleted,theme,updatedSeen,width') { throw "the settings file's keys changed: $($keys -join ',')" }
    # the version: the line under every Settings view (plain while no update needs a look), About, the tray icon's tooltip
    $ver = Get-VersionText
    $hasText = { param($root, [string]$t) foreach ($c in (Get-Controls $root)) { if ($c -is [System.Windows.Controls.TextBlock] -and $c.Text -eq $t) { return $true } }; return $false }
    if ($ver -notmatch '^Saqme To Do \d+\.\d+\.\d+$') { throw "version: $ver" }
    foreach ($v in @('settings') + @($script:SettingsPages.Keys) + @('keys', 'trash', 'backups')) {
      Show-View $v
      if ($verBar.Visibility -ne 'Visible' -or -not (& $hasText $verBar $ver)) { throw "no version line under $v" }
    }
    if ($null -eq $InstallRoot -and (& $find $verBar 'version')) { throw 'the version line links to Updates with nothing to show' }
    Show-View 'about'
    if (-not (& $hasText $list $script:Release.Version)) { throw 'About does not say the version' }
    if (-not $tray.Text.StartsWith($ver)) { throw "tray tooltip: $($tray.Text)" }
    Show-View 'list'
    if ($verBar.Visibility -ne 'Collapsed') { throw 'the version line shows in the list' }
    # Set up sync from inside a packaged app explains itself instead of starting setup there
    $env:SAQME_TEST_PACKAGE = 'Some.App_1.0.0.0_x64__test'
    try { Start-SyncSetup } finally { Remove-Item Env:\SAQME_TEST_PACKAGE }
    if ($script:setupRun -or [string]$script:setupOutcome.message -notmatch 'Some\.App_1\.0\.0\.0') { throw 'Set up sync started inside a package' }
    $script:setupOutcome = $null
    # Settings > Updates as an installed copy sees it: an update available, one waiting for the Cloudflare sign-in. The
    # version line gets a dot and opens Updates; the Updates row in Settings and the tray icon's tooltip say it too
    $keepRoot = $InstallRoot; $InstallRoot = Join-Path $DataDir 'smoke-install'
    [void](New-Item -ItemType Directory -Path (Join-Path $InstallRoot 'update') -Force)
    Write-TextFileAtomic (Join-Path $InstallRoot 'update\result.json') (ConvertTo-JsonText @{ ok = $false; held = $true; needsLogin = $true; version = '99.0.0'; message = 'Sign in to Cloudflare to finish the update.'; at = 1 })
    $script:upd.Latest = @{ version = '99.0.0' }
    Show-View 'settings'
    if (-not (Get-AvailableUpdate) -or -not (Get-UpdateResult)['needsLogin']) { throw 'Settings > Updates' }
    $nameOf = { param($el) [System.Windows.Automation.AutomationProperties]::GetName($el) }
    $vl = & $find $verBar 'version'
    if (-not $vl -or (& $nameOf $vl) -notmatch "^$([regex]::Escape($ver))\. Sign in to Cloudflare") { throw 'the version line does not say the update waits for the sign-in' }
    if ((& $nameOf (& $find $list 'open-updates')) -notmatch 'Sign in to Cloudflare') { throw 'the Updates row does not say it' }
    if ($tray.Text -notmatch "^$([regex]::Escape($ver))`nSign in") { throw "tray tooltip: $($tray.Text)" }
    & $activate $vl
    if ($script:view -ne 'updates') { throw "the version line opened '$($script:view)'" }
    foreach ($k in 'Update now to 99.0.0', 'Sign in to Cloudflare', 'Install updates automatically') { if (-not (& $find $list $k)) { throw "Settings > Updates: '$k' missing" } }
    if (& $find $verBar 'version') { throw 'on Updates, the version line links to Updates' }
    Remove-Item -LiteralPath (Join-Path $InstallRoot 'update\result.json') -Force   # signed in: only available now
    Show-View 'about'
    if ((& $nameOf (& $find $verBar 'version')) -notmatch 'Update available: 99\.0\.0' -or -not (& $find $list 'open-updates')) { throw 'About and the version line: update available' }
    # Updates > Your sync service (with sync of its own): the token to paste, then how updating itself stands. (What
    # the Worker answers is set here: the smoke test has no Worker; worker/test/node/self-update.test.js has it.)
    $keepCfg = ${function:Read-SyncConfigUi}
    ${function:script:Read-SyncConfigUi} = { @{ url = 'https://saqme.smoke.test'; token = 'k' } }
    try {
      $script:svc.Status = @{ version = '0.8.0'; knowsItself = $true; token = $false; auto = $true; tokenUrl = 'https://dash.cloudflare.com/profile/api-tokens'; log = @() }
      Show-View 'updates'
      foreach ($k in 'Open Cloudflare''s token page', 'Cloudflare API token') { if (-not (& $find $list $k)) { throw "Updates > Your sync service: '$k' missing" } }
      $script:svc.Status = @{ version = '0.8.0'; knowsItself = $true; token = $true; auto = $true; latest = '0.9.0'; checkedAt = 1; last = @{ ok = $true; message = 'Up to date (0.8.0).' }; log = @(@{ at = 1; text = 'checked' }) }
      Render
      foreach ($k in 'Update your sync service now', 'Update by itself', 'Remove the token') { if (-not (& $find $list $k)) { throw "Updates > Your sync service: '$k' missing" } }
      if (-not (& $hasText $list '0.9.0 available')) { throw 'Updates > Your sync service does not say a new version is out' }
    } finally { ${function:script:Read-SyncConfigUi} = $keepCfg; $script:svc.Status = $null }
    $script:upd.Latest = $null; Remove-Item -LiteralPath $InstallRoot -Recurse -Force; $InstallRoot = $keepRoot
    Show-View 'list'; Update-VersionDisplay
    if ($null -eq $InstallRoot -and $tray.Text -ne $ver) { throw "tray tooltip after the update: $($tray.Text)" }
    Write-Output 'SETTINGS OK'
    # Grouped lists (docs/design.md): every view is cards of rows. A card's first row has its rounded top corners and
    # its last row the bottom ones; between two rows of a card a hairline starts where the lower row's text starts (a
    # task's notes follow it without one); a Settings row is one line (its texts never wrap: explanations are
    # footnotes); in the list the deadline sits on the right of the task's line.
    $cardsIn = {
      # the view's cards, each a list of @{ Row; Line } (Line: the hairline above the row, or $null)
      $cards = New-Object System.Collections.ArrayList; $cur = $null; $line = $null
      foreach ($c in $list.Children) {
        if ($c -is [System.Windows.Controls.Border] -and $c.Height -eq 1 -and $c.Tag -is [double]) { $line = $c; continue }
        $part = $c -is [System.Windows.Controls.Border] -and @($GroupBg, $GroupHover, $GroupSel, $GroupPress) -contains $c.Background
        if (-not $part) { $cur = $null; $line = $null; continue }
        if (-not $cur -or $c.Margin.Top -gt 0) { $cur = New-Object System.Collections.ArrayList; [void]$cards.Add($cur) }
        [void]$cur.Add(@{ Row = $c; Line = $line }); $line = $null
      }
      return ,$cards
    }
    $checkCards = {
      param([string]$where)
      $cards = & $cardsIn
      if (-not $cards.Count) { throw "${where}: no cards" }
      foreach ($cd in $cards) {
        for ($k = 0; $k -lt $cd.Count; $k++) {
          $r = $cd[$k].Row.CornerRadius
          $top = $(if ($k -eq 0) { $CardRadius } else { 0 }); $bottom = $(if ($k -eq $cd.Count - 1) { $CardRadius } else { 0 })
          if ($r.TopLeft -ne $top -or $r.TopRight -ne $top -or $r.BottomLeft -ne $bottom -or $r.BottomRight -ne $bottom) { throw "${where}: the corners of row $($k + 1) of $($cd.Count) are $r" }
          if ($k -eq 0 -and $cd[$k].Line) { throw "${where}: a hairline above a card" }
        }
      }
      return ,$cards
    }
    foreach ($v in @('settings') + @($script:SettingsPages.Keys) + @('keys')) {
      Show-View $v
      foreach ($cd in (& $checkCards "Settings view '$v'")) {
        for ($k = 0; $k -lt $cd.Count; $k++) {
          if ($k -gt 0 -and -not $cd[$k].Line) { throw "Settings view '$v': no hairline between two rows" }
          if ($k -gt 0 -and @($CardPad, ($CardPad + 28)) -notcontains $cd[$k].Line.Tag) { throw "Settings view '$v': a hairline starts at $($cd[$k].Line.Tag)" }
          foreach ($t in (Get-Controls $cd[$k].Row)) { if ($t -is [System.Windows.Controls.TextBlock] -and $t.TextWrapping -ne 'NoWrap') { throw "Settings view '$v': '$($t.Text)' can take a second line" } }
        }
      }
    }
    Show-View 'settings'
    $homeCards = & $cardsIn
    $pageCards = @($homeCards | ForEach-Object { (@($_ | ForEach-Object { [System.Windows.Automation.AutomationProperties]::GetAutomationId($_.Row) }) -join ',') })
    if (($pageCards -join ' | ') -ne 'open-general,open-notifications,open-sync,open-yourlists,open-ai | open-updates,open-about' -or -not (& $hasText $list 'App')) { throw "Settings is not two cards of pages: $($pageCards -join ' | ')" }
    $groupedHome = $script:proj
    Write-TextFileAtomic (Proj-Path 'Grouped check') ("- [ ] G one due:$((Get-Date).ToString('yyyy-MM-dd')) ^gggggg01`n  > a note`n  - [ ] G sub ^gggggg02`n  - [x] G sub done ^gggggg03`n" +
      "- [ ] G two ^gggggg04`n- [>] G later ^gggggg05`n- [x] G done ^gggggg06`n")
    Switch-Project 'Grouped check'
    $script:openState['gggggg01'] = '1'; $script:cfg.showCompleted = '1'; $script:view = 'list'; Render
    $cards = & $checkCards 'the list'
    $rowsOf = { param($cd) @($cd | ForEach-Object { if (Is-TaskRow $_.Row) { $_.Row.Tag.Id.Substring(6) } else { 'notes' } }) -join ',' }
    $shape = @($cards | ForEach-Object { & $rowsOf $_ }) -join ' | '
    if ($shape -ne '01,notes,02,03,04 | 05 | 06') { throw "the list's cards: $shape" }
    foreach ($e in $cards[0]) {
      if (Is-TaskRow $e.Row) {
        if ($e.Row.Tag.Id -ne 'gggggg01' -and $e.Line.Tag -ne $RowTextX + $e.Row.Tag.Level * $Tokens.Row.indent) { throw "the hairline above '$($e.Row.Tag.Text)' starts at $($e.Line.Tag)" }
      } elseif ($e.Line) { throw 'a hairline between a task and its notes' }
    }
    $meta = $cards[0][0].Row.Child.Children[3]
    if ([System.Windows.Controls.Grid]::GetColumn($meta) -ne 4 -or -not @($meta.Children | Where-Object { [System.Windows.Automation.AutomationProperties]::GetName($_) -like 'Deadline: Today*' }).Count) { throw 'the deadline is not on the right of the line' }
    if (-not (& $hasText $list 'Postponed')) { throw 'no Postponed heading' }
    Set-Sel $cards[0][4].Row.Tag
    foreach ($e in $cards[0]) {
      if (-not (Is-TaskRow $e.Row)) { continue }
      $ok = $(if ($e.Row.Tag.Id -eq 'gggggg04') { $e.Row.Background -eq $GroupSel -and $e.Row.BorderBrush -eq $Accent } else { $e.Row.BorderBrush -eq $e.Row.Background })
      if (-not $ok) { throw "the selection paints '$($e.Row.Tag.Text)' wrong" }
    }
    # a selected closed task is drawn in smoke (closed grey is under 4.5 : 1 on the selection tint), and back in closed grey
    $doneRow = $cards[0][3].Row
    if ($doneRow.Tag.Id -ne 'gggggg03') { throw 'the done subtask is not where the check looks' }
    $closedGrey = (Brush (St 'x').Text).Color
    if ($doneRow.Child.Children[2].Foreground.Color -ne $closedGrey) { throw 'a closed task is not in closed grey' }
    Set-Sel $doneRow.Tag
    if ($doneRow.Child.Children[2].Foreground.Color -ne $Faint.Color -or $doneRow.Child.Children[2].TextDecorations.Count -ne 1) { throw 'a selected closed task is not in smoke grey with its strike-through' }
    Set-Sel $cards[0][4].Row.Tag
    if ($doneRow.Child.Children[2].Foreground.Color -ne $closedGrey) { throw 'a closed task stays smoke grey after the selection moved' }
    $doneHead = $null
    foreach ($c in (Get-Controls $list)) { if ([System.Windows.Automation.AutomationProperties]::GetName($c) -eq 'Completed, 1 task') { $doneHead = $c } }
    if (-not $doneHead -or ($script:HasA11y -and ($doneHead.Role -ne 'disclosure' -or -not $doneHead.IsExpanded))) { throw 'the Completed heading is not an open disclosure' }
    & $activate $doneHead
    if ($script:cfg.showCompleted -ne '0' -or (& $cardsIn).Count -ne 2) { throw 'Completed did not close' }
    Switch-Project $groupedHome
    Remove-Item -LiteralPath (Proj-Path 'Grouped check') -Force
    Render
    $first = @($script:items | Where-Object { $_.Kind -eq 'task' -and $_.Id -eq $first.Id })[0]   # (the list was loaded again)
    Write-Output 'GROUPED OK'
    Apply-Theme $(if ($script:themeName -eq 'dark') { 'light' } else { 'dark' })
    [void](New-QrImage 'https://saqme.example.workers.dev/#pair=0123456789abcdefghijklmnopqrstuvwxyzABCDEFG')
    Check-Reminders
    # an outside edit (editor / AI assistant) while the widget holds the list is merged, never overwritten
    $disk = [IO.File]::ReadAllText($script:todo)
    Write-TextFileAtomic $script:todo ($disk + "- [ ] added by an assistant ^zzzzzzzz`n")
    $first.Mark = '/'; Save-Items
    $after = [IO.File]::ReadAllText($script:todo)
    if ($after -notmatch 'added by an assistant' -or $after -notmatch '- \[/\] smoke task one') { throw "outside edit lost: $after" }
    # the lists folder is watched: the timer looks at the files after a change there, not before (Test-FilesLook)
    Start-ListsWatch
    if (-not $script:listsWatch) { throw 'the lists folder is not watched' }
    Start-Sleep -Milliseconds 400; [void](Test-FilesLook); Complete-FilesLook
    if (Test-FilesLook) { throw 'looked at the files without a change' }
    $disk = [IO.File]::ReadAllText($script:todo)
    Write-TextFileAtomic $script:todo ($disk + "- [ ] watched edit ^wwwwwww1`n")
    $until = (Get-Date).AddSeconds(5)
    while (-not (Test-FilesLook)) { if ((Get-Date) -gt $until) { throw 'an outside edit was not noticed' }; Start-Sleep -Milliseconds 100 }
    Complete-FilesLook; Stop-ListsWatch
    [void](Use-Loaded (Load-Items))
    # Drag and drop through the code the mouse handlers run (Start-Drag / Drag-Move / End-Drag), Alt+Up/Down,
    # Ctrl+Z, a delete and its restore from Recently deleted, and the save guard: a list never loses a task
    # that was not deleted (1.0.0 lost every dragged task, and sync sent them as deletes)
    $homeList = $script:proj
    Write-TextFileAtomic (Proj-Path 'Drag check') ("- [ ] P one ^pppppp01`n  - [ ] P sub a ^pppppp02`n  - [x] P sub b ^pppppp03`n  - [ ] P sub c ^pppppp04`n" +
      "- [ ] Q two ^qqqqqq01`n- [ ] R three ^rrrrrr01`n- [>] S later ^ssssss01`n- [x] T done ^tttttt01`n")
    Switch-Project 'Drag check'
    $script:cfg.showCompleted = '1'; Render
    $layout = { $outer.Measure((New-Object System.Windows.Size(420, 1200))); $outer.Arrange((New-Object System.Windows.Rect(0, 0, 420, 1200))); $outer.UpdateLayout() }
    $fileText = { [IO.File]::ReadAllText($script:todo) }
    $ids = { $set = Get-TaskIdSet (Read-Items (& $fileText)); $a = New-Object string[] $set.Count; $set.CopyTo($a); [Array]::Sort($a, [StringComparer]::Ordinal); $a -join ',' }
    $all = & $ids
    if ($all.Split(',').Count -ne 8) { throw "drag check list: $all" }
    $rowOf = { param($id) @($list.Children | Where-Object { (Is-TaskRow $_) -and $_.Tag.Id -ceq $id })[0] }
    $dragTo = {   # (not $drag: this runs at script scope, where $drag is the widget's own)
      param([string]$from, [string]$to, [string]$where)
      & $layout
      Start-Drag (& $rowOf $from).Child.Children[5]
      & $layout
      if ($where -eq 'end') { $y = 100000 } else {
        $dst = & $rowOf $to
        $top = $dst.TranslatePoint((New-Object System.Windows.Point(0, 0)), $list).Y
        $y = $(if ($where -eq 'above') { $top + 1 } else { $top + $dst.ActualHeight - 1 })
      }
      $ev = New-Object psobject -Property @{ Y = $y }
      $ev | Add-Member -MemberType ScriptMethod -Name GetPosition -Value { param($rel) New-Object System.Windows.Point(4, $this.Y) }
      Drag-Move $ev; End-Drag $true
      if ((& $ids) -ne $all) { throw "drag $from $where $to lost tasks:`n$(& $fileText)" }
    }
    $order = { (@((Read-Items (& $fileText)) | Where-Object { $_.Kind -eq 'task' } | ForEach-Object { ('  ' * $_.Level) + $_.Id.Substring(0, 1) + $_.Id.Substring(7) }) -join ' ') }
    & $dragTo 'pppppp01' 'qqqqqq01' 'below'      # a task with subtasks, between top-level tasks
    if ((& $order) -ne 'q1 p1   p2   p3   p4 r1 s1 t1') { throw "drag below: $(& $order)" }
    & $dragTo 'rrrrrr01' 'pppppp02' 'above'      # into a parent
    if ((& $order) -ne 'q1 p1   r1   p2   p3   p4 s1 t1') { throw "drag into a parent: $(& $order)" }
    & $dragTo 'rrrrrr01' $null 'end'             # out again, to the end
    & $dragTo 'pppppp04' 'qqqqqq01' 'above'      # a subtask out of its parent
    if ((& $order) -ne 'p4 q1 p1   p2   p3 s1 t1 r1') { throw "drag out of a parent: $(& $order)" }
    $t0 = & $fileText
    & $dragTo 'pppppp01' 'pppppp02' 'above'      # into its own subtasks: cancelled, nothing changes
    if ((& $fileText) -cne $t0) { throw 'a drop into its own subtasks changed the list' }
    Nudge-Task @($script:items | Where-Object { $_.Id -eq 'qqqqqq01' })[0] -1
    Nudge-Task @($script:items | Where-Object { $_.Id -eq 'pppppp01' })[0] 1
    if ((& $ids) -ne $all) { throw "Alt+Up/Down lost tasks:`n$(& $fileText)" }
    # Ctrl+Z right after a drag puts the list back
    $t0 = & $fileText
    & $dragTo 'qqqqqq01' $null 'end'
    Undo-Last
    if ((& $fileText) -cne $t0) { throw "undo after a drag:`n$(& $fileText)" }
    # a delete goes to Recently deleted; Ctrl+Z, or Restore there, brings it back
    Delete-Task @($script:items | Where-Object { $_.Id -eq 'pppppp01' })[0]
    if ((& $ids) -match 'pppppp0[123]') { throw 'delete' }
    $en = @(Get-DeletedEntries | Where-Object { $_.First -eq 'P one' })
    if ($en.Count -ne 1 -or $en[0].Count -ne 3) { throw "Recently deleted: $($en.Count) entries" }
    $script:view = 'trash'; Render; $script:view = 'list'
    Undo-Last
    if ((& $ids) -ne $all) { throw "undo after a delete:`n$(& $fileText)" }
    Delete-Task @($script:items | Where-Object { $_.Id -eq 'pppppp01' })[0]
    Restore-Deleted @(Get-DeletedEntries | Where-Object { $_.First -eq 'P one' })[0]
    if ((& $ids) -ne $all) { throw "restore:`n$(& $fileText)" }
    # the guard: a change that drops a task nobody deleted is not saved
    $t0 = & $fileText; $refused = $script:refusedSaves
    $script:items.Remove(@($script:items | Where-Object { $_.Id -eq 'qqqqqq01' })[0])
    Save-Items
    if ((& $fileText) -cne $t0 -or $script:refusedSaves -ne $refused + 1 -or -not @($script:items | Where-Object { $_.Id -eq 'qqqqqq01' }).Count) { throw 'the save guard let a task go' }
    # and random drags between all kinds of rows
    $rng = New-Object System.Random 19
    for ($k = 0; $k -lt 30; $k++) {
      & $layout
      $rows = @($list.Children | Where-Object { (Is-TaskRow $_) -and $_.Child.Children[5].Child })
      & $dragTo $rows[$rng.Next($rows.Count)].Tag.Id $rows[$rng.Next($rows.Count)].Tag.Id @('above', 'below')[$rng.Next(2)]
    }
    Switch-Project $homeList
    Remove-Item -LiteralPath (Proj-Path 'Drag check') -Force
    Render
    Write-Output 'DRAG OK'
    # a list shared with this PC (bound in lists\.remotes.json): view-only, it renders read-only and is never written;
    # its list menu offers Leave, not Delete or Rename; an own list's Share view says it needs sync (none here)
    Write-TextFileAtomic (Proj-Path 'Shared check') "- [ ] owner's task ^shshsh01`n  - [ ] owner's subtask ^shshsh02`n"
    Save-ShareBindings $listsDir @(@{ id = 'ssmoke000001'; file = 'Shared check'; server = 'https://owner.example'; project = 'pshared01'; access = 'view'; name = 'Shared check'; joinedAt = 1 })
    $script:bindSig = $null
    Switch-Project 'Shared check'
    if (-not $script:readOnly) { throw 'a view-only shared list is not read-only' }
    $t0 = [IO.File]::ReadAllText($script:todo)
    $script:items[0].Text = 'changed here'; Save-Items
    if ([IO.File]::ReadAllText($script:todo) -cne $t0 -or $script:items[0].Text -ne "owner's task") { throw 'a view-only list was written' }
    Delete-Task $script:items[0]; Begin-Notes $script:items[0]
    if ([IO.File]::ReadAllText($script:todo) -cne $t0) { throw 'a view-only list was changed' }
    $lm = New-ListContextMenu 'Shared check'
    if (@($lm.Items | Where-Object { $_.Header -eq 'Leave this list' }).Count -ne 1 -or @($lm.Items | Where-Object { $_.Header -eq 'Delete list' }).Count) { throw 'shared list menu' }
    if ($script:titleBtn.ContextMenu.Items.Count -ne (4 + @(New-MoveItems 'Shared check').Count) -or (Get-ListInfo 'Shared check').Open -ne 2) { throw 'the title of a shared list' }
    Show-Share $homeList; Render-Settings
    foreach ($v in 'settings', 'sync', 'conflicts', 'list') { $script:view = $v; Render }
    if (-not (Get-InviteLink 'https://owner.example/join#code=AAAAAAAAAAAAAAAAAAAAAA')) { throw 'invite link' }
    Save-ShareBindings $listsDir @(); $script:bindSig = $null
    Switch-Project $homeList
    Remove-Item -LiteralPath (Proj-Path 'Shared check') -Force
    Render
    Write-Output 'SHARED OK'
    # the list switcher: the title is a menu button with a dot for another list that has something due; its menu has
    # a row per list (the current one selected) and New list; closing it and a choice work
    $swHome = $script:proj
    Write-TextFileAtomic (Proj-Path 'Switch check') ("- [ ] S one due:$((Get-Date).AddDays(-1).ToString('yyyy-MM-dd')) ^swswsw01`n- [ ] S two due:$((Get-Date).ToString('yyyy-MM-dd')) ^swswsw02`n- [ ] S three ^swswsw03`n- [x] S done due:$((Get-Date).AddDays(-3).ToString('yyyy-MM-dd')) ^swswsw04`n")
    $swInfo = Get-ListInfo 'Switch check'
    if ($swInfo.Open -ne 3 -or $swInfo.Due -ne 2 -or $swInfo.Over -ne 1) { throw "list counts: $($swInfo | ConvertTo-Json -Compress)" }
    Render-Tabs
    $tb = $script:titleBtn
    $dotOf = { param($b) @($b.Child.Children | Where-Object { $_ -is [System.Windows.Shapes.Ellipse] }).Count }
    if ([System.Windows.Automation.AutomationProperties]::GetName($tb) -ne $swHome -or $tb.Child.Children[$tb.Child.Children.Count - 1].Text -ne $swHome) { throw 'the title is not the current list' }
    if ($script:HasA11y -and ($tb.Role -ne 'disclosure' -or $tb.IsExpanded)) { throw 'the title is not a closed menu button' }
    if ((& $dotOf $tb) -ne 1 -or ([string]$tb.ToolTip) -notlike '*Switch check*') { throw 'no dot for a list with something due' }
    # (docked right, so the first child is the rightmost: the title reads name, chevron, dot, as on the phone)
    if ($tb.Child.Children[0] -isnot [System.Windows.Shapes.Ellipse] -or -not [object]::ReferenceEquals($tb.Child.Children[1], $script:titleChev)) { throw 'the title does not read name, chevron, dot' }
    Show-ListsMenu
    $swNames = @(Get-ProjectNames)
    if (-not $script:listsPopup.IsOpen -or $script:listsRows.Count -ne $swNames.Count + 2) { throw "the lists menu has $($script:listsRows.Count) rows for $($swNames.Count) lists" }   # (For Today, the lists, New list)
    if ($script:HasA11y -and (-not $tb.IsExpanded -or -not @($script:listsRows | Where-Object { $_.Role -eq 'radio' -and $_.IsSelected -and $_.Tag -eq $swHome }).Count)) { throw 'the menu is not expanded or does not select the current list' }
    $swRow = @($script:listsRows | Where-Object { $_.Tag -eq 'Switch check' })[0]
    if ([System.Windows.Automation.AutomationProperties]::GetName($swRow) -ne 'Switch check, 2 due, 1 overdue') { throw "the row says: $([System.Windows.Automation.AutomationProperties]::GetName($swRow))" }
    $swSrc = New-Object System.Windows.Interop.HwndSource(0, 0, 0, 0, 0, 'swkeys', [IntPtr]::Zero)   # (a source for the key events)
    $swKey = {   # a key as the menu's root sees it: whether the menu took it
        param([string]$key)
        $root = $script:listsPopup.Child.Children[1]   # (the menu card; the shadow sits behind it in the same grid)
        $ke = New-Object System.Windows.Input.KeyEventArgs([System.Windows.Input.Keyboard]::PrimaryDevice, $swSrc, 0, [System.Windows.Input.Key]$key)
        $ke.RoutedEvent = [System.Windows.UIElement]::PreviewKeyDownEvent
        $root.RaiseEvent($ke)
        return $ke.Handled
    }
    foreach ($k in 'Down', 'Up', 'Home', 'End') { if (-not (& $swKey $k)) { throw "the lists menu ignored $k" } }
    if (& $swKey 'A') { throw 'the lists menu took a letter' }
    if (-not (& $swKey 'Escape') -or $script:listsPopup.IsOpen) { throw 'Esc did not close the lists menu' }
    $swSrc.Dispose()
    # a list's own menu moves it: the first list has no Move up, the last no Move down; a move rewrites lists\.order
    $mvNames = @(Get-ProjectNames)
    $mvFirst = (New-ListContextMenu $mvNames[0]); $mvLast = (New-ListContextMenu $mvNames[-1])
    $hasItem = { param($m, $h) @($m.Items | Where-Object { $_.Header -eq $h }).Count -eq 1 }
    if ((& $hasItem $mvFirst 'Move up') -or -not (& $hasItem $mvFirst 'Move down') -or -not (& $hasItem $mvLast 'Move up') -or (& $hasItem $mvLast 'Move down')) { throw 'Move up / Move down at the ends of the lists' }
    Move-List $mvNames[0] 1
    $mvAfter = @(Get-ProjectNames)
    if (($mvAfter -join '|') -ne (@($mvNames[1], $mvNames[0]) + @($mvNames | Select-Object -Skip 2) -join '|')) { throw "Move down gave: $($mvAfter -join ', ')" }
    if (@(Read-Lines $orderFile)[0] -cne $mvNames[1]) { throw 'the move did not reach lists\.order' }
    Move-List $mvNames[0] -1
    if ((@(Get-ProjectNames) -join '|') -ne ($mvNames -join '|')) { throw 'Move up did not undo it' }
    Show-ListsMenu
    Close-ListsMenu $true
    if ($script:listsPopup.IsOpen) { throw 'the lists menu did not close' }
    if ($script:HasA11y -and $tb.IsExpanded) { throw 'the title still says it is expanded' }
    Choose-List 'Switch check'
    if ($script:proj -ne 'Switch check') { throw 'choosing a list did not switch to it' }
    if (([string]$script:titleBtn.ToolTip) -like '*earlier in:*Switch check*') { throw 'the dot names the current list' }
    $script:openPopup = $null
    Switch-Project $swHome
    Remove-Item -LiteralPath (Proj-Path 'Switch check') -Force
    Render
    Write-Output 'SWITCHER OK'
    # For Today: the open tasks of every list due soon, by deadline; a change made there is made in its own list
    $tdDay = { param([int]$n) (Get-Date).Date.AddDays($n).ToString('yyyy-MM-dd') }
    Write-Utf8 (Proj-Path 'Today A') ("# Today A`n- [ ] later one due:$(& $tdDay 2) ^tdaaaaa1`n- [ ] far one due:$(& $tdDay 9) ^tdaaaaa2`n- [/] no deadline ^tdaaaaa3`n")
    Write-Utf8 (Proj-Path 'Today B') ("# Today B`n- [ ] overdue one due:$(& $tdDay -1) ^tdbbbbb1`n- [x] done one due:$(& $tdDay -1) ^tdbbbbb2`n- [!] today one due:$(& $tdDay 0) ^tdbbbbb3`n")
    Show-Today
    if (-not $script:todayView -or $script:titleBtn.Child.Children[$script:titleBtn.Child.Children.Count - 1].Text -ne 'For Today') { throw 'For Today did not open or is not the title' }
    $tdMine = { @($script:visible | Where-Object { $_.Id -like 'td*' } | ForEach-Object { $_.Text }) -join '|' }   # (the self-check's own tasks in General are due today too)
    $tdTexts = & $tdMine
    if ($tdTexts -ne 'overdue one|today one|later one') { throw "For Today shows: $tdTexts" }
    if ($addBorder.Visibility -ne 'Collapsed') { throw 'For Today has an add line' }
    # a status change in the row of another list than the open one
    $tdRow = @($script:visible | Where-Object { $_.Id -ceq 'tdbbbbb1' })[0]
    Enter-TodayList $tdRow
    if ($script:proj -ne 'Today B' -or $script:items.IndexOf($tdRow) -lt 0) { throw 'pressing a row did not open its list' }
    $tdRow.Mark = '/'; Save-Items; Render
    if (-not ([IO.File]::ReadAllText((Proj-Path 'Today B')) -match '(?m)^- \[/\] overdue one')) { throw 'the status did not reach its list' }
    if ([IO.File]::ReadAllText((Proj-Path 'Today A')) -notmatch 'later one due') { throw 'another list changed' }
    # a text change in a row of the other list
    $tdRow = @($script:visible | Where-Object { $_.Text -eq 'later one' })[0]
    Edit-Item $tdRow
    if (-not $script:editBox) { throw 'a For Today row could not be edited' }
    $script:editBox.Text = 'later one, renamed'; Commit-Edit
    if (-not ([IO.File]::ReadAllText((Proj-Path 'Today A')) -match '(?m)^- \[ \] later one, renamed due:')) { throw 'the text did not reach its list' }
    if ($script:proj -ne 'Today A' -or -not $script:todayView) { throw 'editing left For Today' }
    # a finished task leaves the view
    $tdRow = @($script:visible | Where-Object { $_.Text -eq 'today one' })[0]
    Enter-TodayList $tdRow; $tdRow.Mark = 'x'; Save-Items; Render
    if ((& $tdMine) -ne 'overdue one|later one, renamed') { throw 'a done task is still in For Today' }
    # the lists menu offers it, and a task opens in its list
    Show-ListsMenu
    if ($script:listsRows[0].Tag -or -not $script:listsPopup.IsOpen -or $script:listsRows.Count -ne @(Get-ProjectNames).Count + 2) { throw 'the lists menu has no For Today row' }
    Close-ListsMenu $true
    Show-TaskInList (@($script:visible | Where-Object { $_.Text -eq 'overdue one' })[0])
    if ($script:todayView -or $script:proj -ne 'Today B' -or -not $script:sel -or $script:sel.Id -ne 'tdbbbbb1') { throw 'the task did not open in its list' }
    Switch-Project $swHome
    foreach ($n in 'Today A', 'Today B') { Remove-Item -LiteralPath (Proj-Path $n) -Force }
    Render
    Write-Output 'FOR TODAY OK'
    # a click on a deadline reminder (saqme://task?id=...): the list that holds the task opens on it, highlighted; a task
    # moved to another list is found there; one that is gone (or a made-up id) changes nothing and is no error
    Write-Utf8 (Proj-Path 'Click A') ("# Click A`n- [ ] ring the bank due:$(& $tdDay 0) 16:00 ^clkaaaa1`n  - [ ] sub of it ^clkaaaa2`n")
    Write-Utf8 (Proj-Path 'Click B') "# Click B`n- [ ] other ^clkbbbb1`n"
    Switch-Project $swHome
    [void](Open-TaskById 'clkaaaa2')
    if ($script:proj -ne 'Click A' -or -not $script:sel -or $script:sel.Id -ne 'clkaaaa2') { throw "the reminder click did not open the task: $($script:proj)" }
    if (-not $script:flashTimer -or -not (Sel-Row)) { throw 'the task is not highlighted' }
    $script:flashTimer.Stop(); $script:flashTimer = $null
    Write-Utf8 (Proj-Path 'Click A') "# Click A`n"
    Write-Utf8 (Proj-Path 'Click B') "# Click B`n- [ ] other ^clkbbbb1`n- [ ] ring the bank due:$(& $tdDay 0) 16:00 ^clkaaaa1`n"
    Switch-Project $swHome
    [void](Open-TaskById 'clkaaaa1')
    if ($script:proj -ne 'Click B' -or $script:sel.Id -ne 'clkaaaa1') { throw "a moved task was not found in its new list: $($script:proj)" }
    $script:flashTimer.Stop(); $script:flashTimer = $null
    Switch-Project $swHome
    foreach ($u in 'clkgone99', '', 'X;rm -rf', 'CLKAAAA1') { if (Open-TaskById $u) { throw "a reminder for '$u' opened something" } }
    if ($script:proj -ne $swHome -or $script:flashTimer) { throw 'a reminder for a task that is gone changed something' }
    foreach ($n in 'Click A', 'Click B') { Remove-Item -LiteralPath (Proj-Path $n) -Force }
    Render
    Write-Output 'REMINDER CLICK OK'
    # Focus ring, header, press feedback and moving between views (docs/design.md, "Motion"; no window on screen here,
    # so nothing moves by itself: $script:motion 'on' sets moves up as on screen, and they are ended by hand)
    if (-not $script:HasA11y) { throw 'a11y.cs did not load' }
    $mvRoot = $w.Content   # (the window's root, where the kind of input is watched)
    $mvSrc = New-Object System.Windows.Interop.HwndSource(0, 0, 0, 0, 0, 'mvkeys', [IntPtr]::Zero)
    $mvKey = { param($el, [string]$k)
      $ke = New-Object System.Windows.Input.KeyEventArgs([System.Windows.Input.Keyboard]::PrimaryDevice, $mvSrc, 0, [System.Windows.Input.Key]$k)
      $ke.RoutedEvent = [System.Windows.UIElement]::PreviewKeyDownEvent; $el.RaiseEvent($ke) }
    $mvClick = { $me = New-Object System.Windows.Input.MouseButtonEventArgs([System.Windows.Input.Mouse]::PrimaryDevice, 0, 'Left'); $me.RoutedEvent = [System.Windows.UIElement]::PreviewMouseDownEvent; $mvRoot.RaiseEvent($me) }
    # the ring of every control (its focus visual) shows while the keyboard is in use, never after a click
    $probe = New-Object System.Windows.Controls.Control; $probe.Template = $script:FocusRing.Setters[0].Value; [void]$probe.ApplyTemplate()
    $ringEl = [System.Windows.Media.VisualTreeHelper]::GetChild($probe, 0)
    & $mvClick
    if ($ringEl.Visibility -ne 'Hidden') { throw 'a focus ring shows after a click' }
    & $mvKey $mvRoot 'Tab'
    if ($ringEl.Visibility -ne 'Visible' -or $ringEl.Stroke.Color -ne $Accent.Color -or $ringEl.StrokeThickness -ne 2) { throw 'no focus ring after Tab' }
    & $mvClick; & $mvKey $addBox 'A'
    if ($ringEl.Visibility -ne 'Hidden') { throw 'typing in a text box shows the focus ring' }
    Show-View 'general'; & $mvClick; & $mvKey $mvRoot 'Escape'   # (Esc, which the window handles: Back)
    if ($script:view -ne 'settings' -or $ringEl.Visibility -ne 'Visible') { throw "Esc: view '$($script:view)', ring $($ringEl.Visibility)" }
    $mvSrc.Dispose()
    # in Settings the header is only the Settings button, pressed, and the window buttons; the list brings the rest back
    $headOk = { param([bool]$in)
      $peer = [System.Windows.Automation.Peers.UIElementAutomationPeer]::CreatePeerForElement($logo)
      $toggles = $null -ne $peer.GetPattern([System.Windows.Automation.Peers.PatternInterface]::Toggle)
      $aside = @($titleHost, $syncBox, $menuBtn | Where-Object { $_.Visibility -ne $(if ($in) { 'Hidden' } else { 'Visible' }) -or $_.IsHitTestVisible -eq $in }).Count
      return ($aside -eq 0 -and $toggles -and $logo.IsChecked -eq $in -and ($logo.Background -eq $Selected) -eq $in -and
        @($minBtn, $maxBtn, $clsBtn | Where-Object { $_.Visibility -ne 'Visible' }).Count -eq 0 -and $null -ne $peer.GetPattern([System.Windows.Automation.Peers.PatternInterface]::Invoke)) }
    if (-not (& $headOk $true)) { throw 'the header in Settings is not the pressed Settings button and the window buttons' }
    Show-View 'list'
    if (-not (& $headOk $false)) { throw 'the header in the list is not back' }
    # pressed, a row tints and fades back to its rest (at once without motion); a button shrinks only with motion
    Show-View 'settings'
    $pr = & $find $list 'open-general'; $prRest = $pr.Background
    [Saqme.AccessibleBorder]::Motion = $false
    $pr.Press($true)
    if ($pr.Background -ne $GroupPress) { throw 'a pressed row does not tint' }
    $pr.Press($false)
    if ($pr.Background -ne $prRest) { throw 'a row let go does not go back to its rest' }
    $logo.Press($true)
    if ($logo.RenderTransform -is [System.Windows.Media.ScaleTransform] -and $logo.RenderTransform.ScaleX -ne 1) { throw 'a button shrinks without motion' }
    $logo.Press($false)
    [Saqme.AccessibleBorder]::Motion = $true
    if ([System.Windows.SystemParameters]::ClientAreaAnimation -and [System.Windows.SystemParameters]::UIEffects) {
      $logo.Press($true)
      if ($logo.RenderTransform -isnot [System.Windows.Media.ScaleTransform] -or -not $logo.RenderTransform.HasAnimatedProperties) { throw 'a pressed button does not shrink' }
      $logo.Press($false)
      # pressed again while its tint fades back (a quick double click), a row still comes back to its own rest
      $pr.Press($true); $pr.Press($false); $pr.Press($true)
      [Saqme.AccessibleBorder]::Motion = $false; $pr.Press($false); [Saqme.AccessibleBorder]::Motion = $true
      if ($pr.Background -ne $prRest) { throw 'a row pressed again while its tint faded back does not come back to its rest' }
    }
    # moves: from the list a fade, a page in a push, Back the other way; each takes the view that was on screen to the
    # ghost, ends the one before, and the header waits for the move; any number of quick clicks end as one view
    Show-View 'list'; $script:motion = 'on'
    $listCount = $list.Children.Count
    Toggle-Settings
    if ($script:move.Kind -ne 'fade' -or $ghost.Children.Count -ne $listCount -or $ghostHost.Visibility -ne 'Visible' -or -not (& $find $list 'open-general') -or $titleHost.Visibility -ne 'Visible' -or $titleHost.IsHitTestVisible) { throw 'opening Settings is not a fade from the list' }
    $homeCount = $list.Children.Count
    & $activate (& $find $list 'open-general')
    if ($script:move.Kind -ne 'push' -or $ghost.Children.Count -ne $homeCount -or [System.Windows.Controls.Panel]::GetZIndex($scroll) -le [System.Windows.Controls.Panel]::GetZIndex($ghostHost)) { throw "a page does not push over Settings ($($script:move.Kind), $($ghost.Children.Count) of $homeCount)" }
    if ($titleHost.Visibility -ne 'Hidden') { throw 'the header did not settle when the move before ended' }
    Go-Back
    if ($script:move.Kind -ne 'back' -or [System.Windows.Controls.Panel]::GetZIndex($scroll) -ge [System.Windows.Controls.Panel]::GetZIndex($ghostHost) -or -not (& $find $list 'open-general')) { throw 'Back does not move the page off' }
    $script:motion = 'hold'
    & $activate (& $find $list 'open-general')
    Show-ViewMoveAt 140
    $mid = $scrollShift.X
    if (-not ($mid -gt 0 -and $mid -lt $w.Width) -or $ghostShift.X -ge 0 -or $ghostHost.Opacity -ge 1) { throw "half way, a page is not half in ($mid)" }
    $script:motion = 'on'
    foreach ($k in 1..7) { Toggle-Settings; $kb = & $find $list 'open-sync'; if ($k % 3 -eq 0 -and $kb) { & $activate $kb } }
    Finish-ViewMove
    $atRest = { $ghost.Children.Count -eq 0 -and $ghostHost.Visibility -eq 'Collapsed' -and $scrollShift.X -eq 0 -and $scrollShift.Y -eq 0 -and $ghostShift.X -eq 0 -and $scroll.Opacity -eq 1 -and $ghostHost.Opacity -eq 1 -and -not $script:move }
    $backs = 0; foreach ($c in (Get-Controls $list)) { if ((Get-FocusKey $c) -eq 'back') { $backs++ } }
    if (-not (& $atRest) -or -not (& $headOk ($script:view -ne 'list')) -or $backs -ne [int]($script:view -ne 'list') -or $script:shownView -ne $script:view) { throw "quick clicks left the view '$($script:view)' half moved ($backs Back buttons)" }
    $script:motion = ''; Show-View 'list'
    if (-not (& $atRest) -or -not (& $headOk $false)) { throw 'the list after the moves' }
    Write-Output 'MOTION OK'
    # Backups (Settings > Your lists > Backups): one made at start; a changed list gets a new one, an unchanged one none;
    # bringing one back writes a list that is gone again and puts back a task that is gone, and changes nothing else
    if (-not (Get-ListsBackups $DataDir).Count) { throw 'no backup made when the app started' }
    Write-TextFileAtomic (Proj-Path 'Backup check') "- [ ] B one ^bkbkbk01`n  - [x] B one sub ^bkbkbk02`n- [ ] B two ^bkbkbk03`n"
    $bk = New-ListsBackup $DataDir 'daily' ((Get-Date).AddSeconds(1))
    if (-not $bk) { throw 'no backup of changed lists' }
    if (New-ListsBackup $DataDir 'daily' ((Get-Date).AddSeconds(2))) { throw 'a backup of unchanged lists' }
    Write-TextFileAtomic (Proj-Path 'Backup check') "- [ ] B two edited ^bkbkbk03`n"
    $keep = [IO.File]::ReadAllText((Proj-Path 'General'))
    Show-View 'backups'
    $bkRow = & $find $list "Bring back from the backup of $(((Get-ListsBackups $DataDir) | Where-Object { $_.Name -eq $bk }).At.ToString('d MMM H:mm', $CI))"
    if (-not $bkRow) { throw 'the backup is not on the Backups page' }
    foreach ($f in (Get-ChildItem -LiteralPath $listsDir -Filter *.md -File)) { $f.LastWriteTimeUtc = [DateTime]::UtcNow.AddSeconds(-10) }   # (settled lists)
    $did = Restore-Backup ((Get-ListsBackups $DataDir) | Where-Object { $_.Name -eq $bk }) -Confirmed
    if ($did -notmatch '2 tasks') { throw "backup restore said: $did" }
    $bkText = [IO.File]::ReadAllText((Proj-Path 'Backup check'))
    if ($bkText -cne "- [ ] B one ^bkbkbk01`n  - [x] B one sub ^bkbkbk02`n- [ ] B two edited ^bkbkbk03`n") { throw "backup restore wrote: $bkText" }
    if ([IO.File]::ReadAllText((Proj-Path 'General')) -cne $keep) { throw 'backup restore changed another list' }
    Show-View 'list'
    Remove-Item -LiteralPath (Proj-Path 'Backup check') -Force
    Render
    # another app's private copy with something the real folder lacks: offered on Your lists (not changed, only read)
    $script:copyFindings = @(@{ App = 'Some.App_abcdefghijklm'; Name = 'Some.App'; Path = $backupsDir; Lists = @('Lost'); Tasks = 3 })
    Show-View 'yourlists'
    if (-not (& $find $list 'Bring back from Some.App') -or -not (& $find $list "Open Some.App's copy")) { throw 'Your lists does not offer what another app''s copy has' }
    $script:copyFindings = @(); Show-View 'list'
    Write-Output 'BACKUP OK'
    if (-not $script:sync) {
      # a deleted list is in Recently deleted; Restore brings its file back from lists\.trash, as it was, in its old place
      $tripText = "# Berlin`nHotel near the station.`n- [ ] Tickets ^smktrip1`n- [x] Hotel ^smktrip2`n"
      Write-Utf8 (Proj-Path 'Smoke trip') $tripText
      $tripAt = [array]::IndexOf(@(Get-ProjectNames), 'Smoke trip')
      Delete-Project 'Smoke trip' -Confirmed
      if (Test-Path -LiteralPath (Proj-Path 'Smoke trip')) { throw 'Delete list left the file' }
      $gone = @(Get-DeletedLists | Where-Object { $_.List -eq 'Smoke trip' })
      if ($gone.Count -ne 1 -or $gone[0].Count -ne 2) { throw "Recently deleted lists: $($gone.Count)" }
      Show-View 'trash'
      if (-not (& $find $list 'Restore the list Smoke trip')) { throw 'the deleted list is not in Recently deleted' }
      Restore-DeletedList $gone[0]
      if ([IO.File]::ReadAllText((Proj-Path 'Smoke trip')) -cne $tripText) { throw "restored list: $([IO.File]::ReadAllText((Proj-Path 'Smoke trip')))" }
      if ([array]::IndexOf(@(Get-ProjectNames), 'Smoke trip') -ne $tripAt -or $script:proj -ne 'Smoke trip') { throw "restored list at $([array]::IndexOf(@(Get-ProjectNames), 'Smoke trip')), not $tripAt" }
      if (@(Get-DeletedLists).Count) { throw 'the restored list is still in Recently deleted' }
      Switch-Project 'General'
      Delete-Project 'Smoke trip' -Confirmed   # (and deleted again: Recently deleted has a list in every language below)
      Write-Output 'LIST RESTORE OK'
    }
    $first = @($script:items | Where-Object { $_.Kind -eq 'task' -and $_.Text -eq 'smoke task one' })[0]
    if ($script:sync) {
      # with a sync config in the data dir: the real loop must push our task, and a change made on
      # "another device" must come back into the open list through the UI-thread plan
      $syncCfg = Read-SyncConfigUi
      $api = ([string]$syncCfg['url']).TrimEnd('/') + '/api/sync'
      $wait = {
        param([scriptblock]$cond, [string]$what)
        $deadline = (Get-Date).AddSeconds(60)
        while ((Get-Date) -lt $deadline) {
          if ($script:sync.Plan) { Apply-SyncPlan }
          if (& $cond) { return }
          Start-Sleep -Milliseconds 200
        }
        throw "timed out waiting for: $what ($($script:sync.Status): $($script:sync.StatusText))"
      }
      $serverRow = {
        $r = Invoke-SaqmeApi $api ([string]$syncCfg['token']) 'POST' @{ deviceId = 'smoke-probe'; cursor = 0; changes = @() }
        foreach ($row in @($r.Data['changes'])) { if ($row['kind'] -eq 'task' -and $row['id'] -eq $first.Id) { return $row } }
        return $null
      }
      & $wait { $null -ne (& $serverRow) } 'the task to reach the server'
      $row = & $serverRow
      $change = @{ kind = 'task'; id = $first.Id; fields = @{ text = @{ v = 'changed on another device'; ts = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds(); base = [long]$row['fields']['text']['ts'] } } }
      [void](Invoke-SaqmeApi $api ([string]$syncCfg['token']) 'POST' @{ deviceId = 'smoke-phone'; cursor = 0; changes = @($change) })
      Request-Sync
      & $wait { @($script:items | Where-Object { $_.Id -eq $first.Id -and $_.Text -eq 'changed on another device' }).Count -eq 1 } 'the remote edit to show up in the open list'
      Write-Output "SYNC OK ($($script:sync.Status))"
      # Pair phone: a one-time code from the Worker, fetched in the background
      $script:view = 'pair'; Render
      & $wait { Receive-PairCode; $script:pairCode -and $script:pairCode.Code } 'a pairing code'
      if ($script:pairCode.Code -notmatch '^[2-9A-HJKMNP-Z]{4}-[2-9A-HJKMNP-Z]{4}$') { throw "unexpected pairing code: $($script:pairCode.Code)" }
      $claim = Invoke-SaqmeApi (([string]$syncCfg['url']).TrimEnd('/') + '/api/pair/claim') '' 'POST' @{ code = $script:pairCode.Code }
      if ($claim.Status -ne 200 -or [string]$claim.Data['token'] -ne [string]$syncCfg['token']) { throw "the pairing code did not pair: $($claim.Status) $($claim.Text)" }
      Write-Output 'PAIR CODE OK'
      $script:view = 'list'; Render
      # a task deleted on another device shows in Recently deleted here; restoring it undeletes it everywhere
      $rowOfId = {
        param($id)
        $r = Invoke-SaqmeApi $api ([string]$syncCfg['token']) 'POST' @{ deviceId = 'smoke-probe'; cursor = 0; changes = @() }
        foreach ($x in @($r.Data['changes'])) { if ($x['kind'] -eq 'task' -and $x['id'] -eq $id) { return $x } }
        return $null
      }
      Add-Task 'smoke deleted elsewhere'
      $other = @($script:items | Where-Object { $_.Text -eq 'smoke deleted elsewhere' })[0]
      Request-Sync
      & $wait { $null -ne (& $rowOfId $other.Id) } 'the new task to reach the server'
      $orow = & $rowOfId $other.Id
      $gone = @{ kind = 'task'; id = $other.Id; fields = @{ deleted = @{ v = $true; ts = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds(); base = [long]$orow['fields']['deleted']['ts'] } } }
      [void](Invoke-SaqmeApi $api ([string]$syncCfg['token']) 'POST' @{ deviceId = 'smoke-phone'; cursor = 0; changes = @($gone) })
      Request-Sync
      & $wait { -not @($script:items | Where-Object { $_.Id -eq $other.Id }).Count } 'the delete from the other device to arrive'
      & $wait { @(Get-DeletedEntries | Where-Object { $_.First -eq 'smoke deleted elsewhere' }).Count -eq 1 } 'the task in Recently deleted'
      Restore-Deleted @(Get-DeletedEntries | Where-Object { $_.First -eq 'smoke deleted elsewhere' })[0]
      Request-Sync
      & $wait { $x = & $rowOfId $other.Id; $x -and -not $x['fields']['deleted']['v'] } 'the restore to reach the server'
      Write-Output 'RESTORE OK'
      # a list deleted on another device (or by the AI connector) is in Recently deleted here; Restore undeletes it on the
      # server, and its file comes back from its copy in lists\.trash, heading and all, in its place
      $tripText = "# Berlin`n- [ ] Tickets ^smksync1`n"
      Write-Utf8 (Proj-Path 'Smoke synced trip') $tripText
      Request-Sync
      $projOf = {
        $r = Invoke-SaqmeApi $api ([string]$syncCfg['token']) 'POST' @{ deviceId = 'smoke-probe'; cursor = 0; changes = @() }
        foreach ($x in @($r.Data['changes'])) { if ($x['kind'] -eq 'project' -and $x['fields']['name']['v'] -ceq 'Smoke synced trip') { return $x } }
        return $null
      }
      & $wait { $null -ne (& $projOf) } 'the new list to reach the server'
      $trip = & $projOf
      $gone = @{ kind = 'project'; id = $trip['id']; fields = @{ deleted = @{ v = $true; ts = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds(); base = [long]$trip['fields']['deleted']['ts'] } } }
      [void](Invoke-SaqmeApi $api ([string]$syncCfg['token']) 'POST' @{ deviceId = 'smoke-phone'; cursor = 0; changes = @($gone) })
      Request-Sync
      & $wait { -not (Test-Path -LiteralPath (Proj-Path 'Smoke synced trip')) } 'the deleted list to go to lists\.trash'
      & $wait { @(Get-DeletedLists | Where-Object { $_.Project -eq $trip['id'] }).Count -eq 1 } 'the list in Recently deleted'
      Restore-DeletedList @(Get-DeletedLists | Where-Object { $_.Project -eq $trip['id'] })[0]
      & $wait { (Test-Path -LiteralPath (Proj-Path 'Smoke synced trip')) -and [IO.File]::ReadAllText((Proj-Path 'Smoke synced trip')) -ceq $tripText } 'the list to come back as it was'
      if ((& $projOf)['fields']['deleted']['v']) { throw 'the list is still deleted on the server' }
      Write-Output 'LIST SYNC RESTORE OK'
      if ($env:SAQME_SMOKE_SHOTS) {
        # a stale edit from yet another device -> a conflict to look at
        $stale = @{ kind = 'task'; id = $first.Id; fields = @{ text = @{ v = 'older edit from a laptop'; ts = [long]$row['fields']['text']['ts'] + 5; base = [long]$row['fields']['text']['ts'] } } }
        [void](Invoke-SaqmeApi $api ([string]$syncCfg['token']) 'POST' @{ deviceId = 'smoke-laptop'; cursor = 0; changes = @($stale) })
        Request-Sync
        & $wait { @(Get-OpenConflictList).Count -gt 0 } 'a conflict'
      }
    }
    # every view in each language (Settings > General > Language switches at once): drawn without an error, and no
    # key on screen where its words should be (a key missing from that language's file shows as itself)
    foreach ($code in $script:Langs) {
      [void](Set-AppLanguage $code); Update-Words
      foreach ($v in @('settings') + @($script:SettingsPages.Keys) + @('keys', 'language', 'pair', 'conflicts', 'trash', 'backups', 'list')) {
        $script:view = $v; Render
        foreach ($c in (Get-Controls $outer)) {
          if ($c -is [System.Windows.Controls.TextBlock] -and $c.Text -cmatch '^(win|status|date|language|today|remind)\.[a-z]') { throw "$code, $v shows the key $($c.Text)" }
        }
      }
    }
    [void](Set-AppLanguage 'en'); Update-Words
    if ($env:SAQME_SMOKE_SHOTS) {
      # off-screen renders of the main views, for visual checks (scripts/dev/widget-shots.ps1; SAQME_LANG: in that language)
      if ($env:SAQME_LANG) { [void](Set-AppLanguage (Get-PickedLanguage '' $env:SAQME_LANG)); Update-Words }
      $shot = {
        param([string]$name)
        [void](Update-SyncIndicator -Force)
        $sz = New-Object System.Windows.Size($w.Width, $w.Height)
        $outer.Measure($sz); $outer.Arrange((New-Object System.Windows.Rect(0, 0, $w.Width, $w.Height))); $outer.UpdateLayout()
        $sc = $(if ($env:SAQME_SMOKE_SCALE -match '^[0-9.]+$') { [double]$env:SAQME_SMOKE_SCALE } else { 2 })   # 1 = 100%, 1.25, 1.5; default 2 (sharp screenshots)
        $rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap([int]($w.Width * $sc), [int]($w.Height * $sc), (96 * $sc), (96 * $sc), [System.Windows.Media.PixelFormats]::Pbgra32)
        $rtb.Render($outer)
        $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
        $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
        $fs = [IO.File]::Create((Join-Path $env:SAQME_SMOKE_SHOTS "$name.png")); try { $enc.Save($fs) } finally { $fs.Close() }
      }
      $w.Height = 640
      foreach ($theme in 'dark', 'light') {
        Apply-Theme $theme
        foreach ($v in @('list', 'settings') + @($script:SettingsPages.Keys) + @('pair', 'conflicts')) { $script:view = $v; Render; & $shot "$v-$theme" }
        # a page on its way in, half way (docs/design.md, "Motion"): Settings > General
        $script:view = 'settings'; Render
        $script:motion = 'hold'; $script:view = 'general'; Render; Show-ViewMoveAt 140; & $shot "move-general-$theme"
        Finish-ViewMove; $script:motion = ''
      }
    }
    Write-Output 'SMOKE OK'
  } catch {
    Write-Output "SMOKE FAIL: $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))"
    $code = 1
  }
  Stop-SyncLoop
  Stop-ListsWatch
  try { $tray.Dispose() } catch {}
  if ($script:mutexHeld) { try { $mutex.ReleaseMutex() } catch {} }
  if ($script:smokeTemp) { Remove-Item -LiteralPath $DataDir -Recurse -Force -ErrorAction SilentlyContinue }
  exit $code
}
Start-ListsWatch
$timer.Start()

if (-not $script:startHidden) { $w.Show() }   # (else in the tray only, as it was before the updater restarted it)
[System.Windows.Threading.Dispatcher]::Run()   # runs until Quit
try { $tray.Dispose() } catch {}
if ($script:mutexHeld) { try { $mutex.ReleaseMutex() } catch {} }
