<#
.SYNOPSIS
    What's Locking This File? - Find out which program is stopping a file being deleted or moved, and close it.

.DESCRIPTION
    PowerShell/WPF tool for finding out which program is stopping a file being deleted or moved, and closing it.

    Asks Windows' Restart Manager which programs have the file (or any file in a folder) open, and
    lists them with their icon, process number and start time. Close it asks the program to close;
    Force close ends it after asking; services can be stopped and File Explorer restarted. When
    nothing is using it, the file can be recycled or moved. Can add "What's locking this?" to File
    Explorer's right-click menu (per user).

.PARAMETER Path
    A file or folder to look at straight away (used by the right-click menu).

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "What's Locking This File v<version>\" release folders, their zips and
                                        "What's Locking This File.lnk", made by Build.cmd (no exe)
    Settings and log: %APPDATA%\What's Locking This File

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
#>

#Requires -Version 5.1
[CmdletBinding()]
param([string]$Path)

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "What's Locking This File v<version>".
$script:AppName     = 'What''s Locking This File'
$script:AppVersion  = '1.02'
$script:Description = 'PowerShell/WPF tool for finding out which program is stopping a file being deleted or moved, and closing it'
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/Whats-Locking-This-File'
$script:IsPrivate   = $false   # private tools keep their data in <project>\Data, inside the vault
$script:AppId       = 'jason4bury.Whats-Locking-This-File'   # taskbar ID; the shortcut made by New-WhatsLockingThisFileShortcut.ps1 uses the same one

# ---------------------------------------------------------------------------
#  Where is everything? No exe: this script runs from Source\src\ (while
#  developing) or from a release folder, Builds\What's Locking This File v<version>\ (or
#  wherever the release zip was unpacked), with assets\ beside it.
# ---------------------------------------------------------------------------
# WPF needs an STA thread. Started any other way, restart in Windows PowerShell with -STA.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -ArgumentList (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"") + @(if ($Path) { '-Path'; "`"$Path`"" }))
    return
}

# One taskbar button with the tool's own icon (not PowerShell's), and pinning it pins the tool.
try {
    Add-Type -Namespace 'HomeTool' -Name 'Shell' -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);'
    [void][HomeTool.Shell]::SetCurrentProcessExplicitAppUserModelID($script:AppId)
} catch { Write-Verbose "No taskbar ID: $($_.Exception.Message)" }

$script:ProgramDir = Split-Path -Parent $PSCommandPath
$script:AssetsDir  = @((Join-Path $script:ProgramDir 'assets'), (Join-Path (Split-Path -Parent $script:ProgramDir) 'assets')) |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $script:AssetsDir) { $script:AssetsDir = Join-Path $script:ProgramDir 'assets' }

function Get-DataDir {
    <# Public tools: %APPDATA%\<App Name>. Never inside Source\ (keeps personal data out of git) or a
       release folder (each version has its own, so data kept there would be left behind by the next
       version). WLF_DATA_DIR overrides it (for tests). #>
    if ($env:WLF_DATA_DIR) { return $env:WLF_DATA_DIR }
    if (-not $script:IsPrivate) { return (Join-Path $env:APPDATA $script:AppName) }
    $up = Split-Path -Parent $script:ProgramDir
    if (@('Source', 'Builds') -contains (Split-Path -Leaf $up)) { return (Join-Path (Split-Path -Parent $up) 'Data') }
    return (Join-Path $script:ProgramDir 'Data')
}
$script:DataDir      = Get-DataDir
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:LogPath      = Join-Path $script:DataDir "$($script:AppName).log"
if (-not (Test-Path -LiteralPath $script:DataDir)) { New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null }

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.IO.Compression, System.IO.Compression.FileSystem

# ---------------------------------------------------------------------------
#  Home Tools folder picker (shared helper, v1.00)
#
#  Windows' own Explorer-style "Select Folder" box (IFileOpenDialog with
#  FOS_PICKFOLDERS) in place of the old "Browse For Folder" tree.
#
#  HomeTools.FolderDialog has the same members as
#  System.Windows.Forms.FolderBrowserDialog, so a tool swaps
#      New-Object System.Windows.Forms.FolderBrowserDialog
#  for
#      New-Object HomeTools.FolderDialog
#  and keeps the rest of its code (Description, SelectedPath, ShowDialog,
#  Dispose, the "-eq 'OK'" checks).
#
#  - Description becomes the box's title; SelectedPath is where it opens
#    (or the nearest folder above it that still exists).
#  - ShowDialog() / ShowDialog($owner): $owner can be a WinForms form, a WPF
#    window, a window handle or nothing (then the active window owns it).
#  - Returns [System.Windows.Forms.DialogResult] OK / Cancel when WinForms is
#    loaded, or the text 'OK' / 'Cancel' when it isn't (compares the same).
#  - No generic collections, so it compiles in Windows PowerShell 5.1 and
#    PowerShell 7 alike.
#
#  Canonical copy: E:\Created\_shared\Folder-Picker\Folder-Picker.ps1.
#  Tools are single-file builds, so each tool carries its own copy of this block.
# ---------------------------------------------------------------------------
if (-not ('HomeTools.FolderDialog' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
namespace HomeTools {
    [ComImport, Guid("DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7")] internal class FileOpenDialogCom { }
    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IShellItem {
        void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
        void GetParent(out IShellItem ppsi);
        void GetDisplayName(uint sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
        void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
        void Compare(IShellItem psi, uint hint, out int piOrder);
    }
    [ComImport, Guid("42f85136-db7e-439c-85f1-e4075d135fc8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IFileOpenDialog {
        [PreserveSig] int Show(IntPtr parent);
        void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
        void SetFileTypeIndex(uint iFileType);
        void GetFileTypeIndex(out uint piFileType);
        void Advise(IntPtr pfde, out uint pdwCookie);
        void Unadvise(uint dwCookie);
        void SetOptions(uint fos);
        void GetOptions(out uint pfos);
        void SetDefaultFolder(IShellItem psi);
        void SetFolder(IShellItem psi);
        void GetFolder(out IShellItem ppsi);
        void GetCurrentSelection(out IShellItem ppsi);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
        void GetResult(out IShellItem ppsi);
    }
    public class FolderDialog : IDisposable {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
        private static extern void SHCreateItemFromParsingName(string pszPath, IntPtr pbc, ref Guid riid, out IShellItem ppv);
        [DllImport("user32.dll")] private static extern IntPtr GetActiveWindow();

        public string Description = "";
        public string SelectedPath = "";
        public string InitialDirectory = "";
        public string OkButtonLabel = "";
        public bool ShowNewFolderButton = true;      // kept for FolderBrowserDialog code; the new box always has New folder
        public bool UseDescriptionForTitle = true;
        public bool AutoUpgradeEnabled = true;      // kept for FolderBrowserDialog code; always the new box
        public object RootFolder;                    // kept for FolderBrowserDialog code; not used
        public object Tag;

        public object ShowDialog() { return ShowDialog(null); }

        public object ShowDialog(object owner) {
            IFileOpenDialog dlg = (IFileOpenDialog)new FileOpenDialogCom();
            try {
                uint options;
                dlg.GetOptions(out options);
                dlg.SetOptions(options | 0x20 | 0x40 | 0x800);   // pick folders, file system only, must exist
                if (!string.IsNullOrEmpty(Description)) { dlg.SetTitle(Description.Replace("\r", " ").Replace("\n", " ")); }
                if (!string.IsNullOrEmpty(OkButtonLabel)) { dlg.SetOkButtonLabel(OkButtonLabel); }
                string start = NearestFolder(string.IsNullOrEmpty(SelectedPath) ? InitialDirectory : SelectedPath);
                if (start != null) {
                    try { Guid g = typeof(IShellItem).GUID; IShellItem item; SHCreateItemFromParsingName(start, IntPtr.Zero, ref g, out item); dlg.SetFolder(item); }
                    catch (Exception) { }
                }
                if (dlg.Show(OwnerHandle(owner)) != 0) { return Result("Cancel"); }
                IShellItem result;
                dlg.GetResult(out result);
                string path;
                result.GetDisplayName(0x80058000, out path);   // SIGDN_FILESYSPATH
                SelectedPath = path;
                return Result("OK");
            } finally { Marshal.ReleaseComObject(dlg); }
        }

        public void Reset() { Description = ""; SelectedPath = ""; InitialDirectory = ""; OkButtonLabel = ""; }
        public void Dispose() { }

        private static string NearestFolder(string path) {
            try {
                string p = string.IsNullOrEmpty(path) ? null : path.Trim().Trim('"');
                while (!string.IsNullOrEmpty(p)) {
                    if (Directory.Exists(p)) { return p; }
                    p = Path.GetDirectoryName(p);
                }
            } catch (Exception) { }
            return null;
        }

        private static IntPtr OwnerHandle(object owner) {
            try {
                if (owner is IntPtr) { return (IntPtr)owner; }
                if (owner != null) {
                    PropertyInfo h = owner.GetType().GetProperty("Handle");
                    if (h != null && h.PropertyType == typeof(IntPtr)) { return (IntPtr)h.GetValue(owner, null); }
                    Type helper = FindType("System.Windows.Interop.WindowInteropHelper");   // WPF window
                    if (helper != null) {
                        object w = Activator.CreateInstance(helper, new object[] { owner });
                        return (IntPtr)helper.GetProperty("Handle").GetValue(w, null);
                    }
                }
            } catch (Exception) { }
            return GetActiveWindow();
        }

        private static object Result(string name) {
            Type t = FindType("System.Windows.Forms.DialogResult");
            if (t != null) { return Enum.Parse(t, name); }
            return name;
        }

        private static Type FindType(string fullName) {
            foreach (Assembly a in AppDomain.CurrentDomain.GetAssemblies()) {
                Type t = a.GetType(fullName, false);
                if (t != null) { return t; }
            }
            return null;
        }
    }
}
'@
}

# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
function Write-AppLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 }
    catch { Write-Verbose "Couldn't write the log: $($_.Exception.Message)" }
}

function Get-AssetImage {
    <# A frozen image for a WPF Image or window Icon, or $null if the asset is missing. #>
    param([string]$Name)
    $path = Join-Path $script:AssetsDir $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    if ($Name -like '*.ico') { return [Windows.Media.Imaging.BitmapFrame]::Create((New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))), 'None', 'OnLoad') }   # every size of the .ico, so the taskbar and title bar get a sharp, full-size icon
    $img = New-Object Windows.Media.Imaging.BitmapImage
    $img.BeginInit()
    $img.StreamSource = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))
    $img.CacheOption = 'OnLoad'
    $img.EndInit(); $img.Freeze()
    return $img
}

function Get-AppSetting {
    <# Settings from settings.json in the data folder, with the defaults for anything unset. #>
    $s = [ordered]@{
        Look      = 'System'   # Light, Dark or System (the same as Windows)
    }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $j = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) { if ($s.Contains($p.Name)) { $s[$p.Name] = [string]$p.Value } }
        } catch { Write-AppLog "settings.json couldn't be read: $($_.Exception.Message)" }
    }
    return $s
}

function Save-AppSetting {
    try { ConvertTo-Json -InputObject ([pscustomobject]$script:Settings) -Depth 3 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8 }
    catch { Write-AppLog "settings.json couldn't be saved: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------------------
#  Look: Light, Dark or System (follow Windows), used from the next start.
#  The colour is fixed: it's chosen when the app is built, not in Settings.
#  The light and dark shades are worked out from it. (WLF_PREVIEW_ACCENT is only for making colour previews.)
# ---------------------------------------------------------------------------
$script:Settings = Get-AppSetting
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Dark' { return $true }
        'System' {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }  # no theme setting in the registry: use the light look
        }
        default { return $false }
    }
}
$script:Dark = Test-DarkLook
$script:AccentColour = '#44505C'   # Charcoal, picked by Jason 2026-12-15
if ($env:WLF_PREVIEW_ACCENT -match '^#[0-9A-Fa-f]{6}$') { $script:AccentColour = $env:WLF_PREVIEW_ACCENT }
function Get-Mix([string]$A, [string]$B, [double]$Part) {
    <# Colour A mixed with colour B: Part 0 is all B, 1 is all A. #>
    $ca = [Windows.Media.ColorConverter]::ConvertFromString($A); $cb = [Windows.Media.ColorConverter]::ConvertFromString($B)
    $m = { param($x, $y) [byte][Math]::Round($x * $Part + $y * (1 - $Part)) }
    return '#{0:X2}{1:X2}{2:X2}' -f (& $m $ca.R $cb.R), (& $m $ca.G $cb.G), (& $m $ca.B $cb.B)
}
$tint = if ($script:Dark) {
    @{ Accent = (Get-Mix $script:AccentColour '#FFFFFF' 0.55); Select = (Get-Mix $script:AccentColour '#121418' 0.45); Hover = (Get-Mix $script:AccentColour '#121418' 0.22); Band = (Get-Mix $script:AccentColour '#121418' 0.16) }
} else {
    @{ Accent = $script:AccentColour; Select = (Get-Mix $script:AccentColour '#FFFFFF' 0.16); Hover = (Get-Mix $script:AccentColour '#FFFFFF' 0.07); Band = (Get-Mix $script:AccentColour '#FFFFFF' 0.12) }
}
$script:Palette = if ($script:Dark) {
    @{ Page = '#121418'; Card = '#1A1D23'; Line = '#2C313A'; ScrollThumb = '#2C313A'; Ink = '#E6E9EF'; Soft = '#9AA2B1'; AccentInk = '#FFFFFF'
       Field = '#101216'; Good = '#4CC38A'; Warn = '#E8A93E'; Bad = '#F07178'; Gold = '#F2B33D' }
} else {
    @{ Page = '#F4F5F8'; Card = '#FFFFFF'; Line = '#D9DCE4'; ScrollThumb = '#858B9D'; Ink = '#1B1F27'; Soft = '#5A6170'; AccentInk = '#FFFFFF'
       Field = '#FFFFFF'; Good = '#1E8A57'; Warn = '#9A5B00'; Bad = '#B3261E'; Gold = '#B7791F' }
}
foreach ($k in $tint.Keys) { $script:Palette[$k] = $tint[$k] }
$script:BrushConv = New-Object Windows.Media.BrushConverter
function Get-Brush([string]$Key) { return $script:BrushConv.ConvertFromString($script:Palette[$Key]) }

function Set-TitleBar([Windows.Window]$Window) {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    if (-not $script:Dark) { return }
    try {
        if (-not ('WlfDwm' -as [type])) { Add-Type -Namespace '' -Name 'WlfDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][WlfDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
    } catch { Write-Verbose 'no dark title bar' }
}

function Expand-Xaml([string]$Xaml) {
    <# Puts the look's colours into a window's XAML ({Page}, {Ink} ...) and the shared styles in place of STYLES. #>
    $Xaml = $Xaml.Replace('STYLES', $script:Styles)
    foreach ($k in $script:Palette.Keys) { $Xaml = $Xaml.Replace("{$k}", $script:Palette[$k]) }
    return $Xaml
}

function New-XamlWindow {
    param([Parameter(Mandatory)][string]$Xaml, [Windows.Window]$Owner)
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Expand-Xaml $Xaml))))
    if ($Owner) { $w.Owner = $Owner; $w.Icon = $Owner.Icon }
    elseif ($script:AppIcon) { $w.Icon = $script:AppIcon }
    $w.Add_SourceInitialized({ Set-TitleBar $this })
    return $w
}
$script:AppIcon = Get-AssetImage 'Whats-Locking-This-File.ico'

# The little x inside a type-in box empties it (any TextBox using the ClearBox style).
[Windows.EventManager]::RegisterClassHandler([Windows.Controls.TextBox], [Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler]{
        param($s, $e)
        if ($e.OriginalSource -is [Windows.Controls.Button] -and $e.OriginalSource.Name -eq 'ClearX') { $s.Clear(); [void]$s.Focus(); $e.Handled = $true }
    })

# Shared styles: rounded buttons (normal and accent), slim scroll bars, text boxes (ClearBox has
# its own clear button), tick boxes, round choice buttons, drop-down lists, list rows, menus and the calendar.
$script:Styles = @'
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Padding" Value="14,6"/><Setter Property="Margin" Value="0,0,8,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Background" Value="{Select}"/><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Accent" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="{Accent}"/><Setter Property="Foreground" Value="{AccentInk}"/><Setter Property="BorderBrush" Value="{Accent}"/><Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderThickness="0" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Opacity" Value="0.7"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Small" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="9,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="Icon" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="8,5"/><Setter Property="Margin" Value="0,0,4,0"/><Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="BuThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Border x:Name="T" CornerRadius="4" Background="{ScrollThumb}"/>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="T" Property="Background" Value="{Soft}"/></Trigger>
          <Trigger Property="IsDragging" Value="True"><Setter TargetName="T" Property="Background" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BuPage" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Background" Value="Transparent"/>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Vertical">
          <Setter Property="Width" Value="12"/><Setter Property="MinWidth" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True" Width="6" HorizontalAlignment="Center" Margin="0,3">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageUpCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageDownCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Width" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Height" Value="12"/><Setter Property="MinHeight" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" Height="6" VerticalAlignment="Center" Margin="3,0">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageLeftCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageRightCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Height" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{Field}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="CaretBrush" Value="{Ink}"/><Setter Property="Padding" Value="8,0"/><Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Box" Width="18" Height="18" CornerRadius="4" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <TextBlock x:Name="Tick" Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Box" Property="Background" Value="{Accent}"/><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ComboToggle" TargetType="ToggleButton">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ToggleButton">
        <Border x:Name="B" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6">
          <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Height" Value="32"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Margin" Value="0,4,0,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBox">
        <Grid>
          <ToggleButton Style="{StaticResource ComboToggle}" Focusable="False" ClickMode="Press"
                        IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"/>
          <ContentPresenter Content="{TemplateBinding SelectionBoxItem}" Margin="10,0,32,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
          <Popup IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
            <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4" Margin="0,4,0,0"
                    MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
              <ScrollViewer MaxHeight="360" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
            </Border>
          </Popup>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="4"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ListBoxItem">
      <Setter Property="Padding" Value="0"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/><Setter Property="Foreground" Value="{Ink}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="6" Margin="0,0,0,2"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ContextMenu">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ContextMenu">
        <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4"><StackPanel IsItemsHost="True"/></Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="MenuItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="MenuItem">
        <Border x:Name="B" Background="Transparent" Padding="12,7" CornerRadius="4"><ContentPresenter ContentSource="Header"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Head" TargetType="TextBlock">
      <Setter Property="FontSize" Value="15"/><Setter Property="FontWeight" Value="SemiBold"/>
    </Style>
    <Style x:Key="Label" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{Soft}"/><Setter Property="Margin" Value="0,10,0,4"/>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="8"/>
    </Style>
    <!-- The date calendar, in the app's own look (Windows' one stays light in the dark look) -->
    <Style x:Key="CalNav" TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Focusable" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="Transparent" CornerRadius="4" Padding="8,5"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalDay" TargetType="CalendarDayButton">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarDayButton">
        <Border x:Name="B" Background="Transparent" BorderBrush="Transparent" BorderThickness="1" CornerRadius="4" Margin="1" MinWidth="32" MinHeight="30">
          <TextBlock x:Name="T" Text="{TemplateBinding Content}" Foreground="{Ink}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsInactive" Value="True"><Setter TargetName="T" Property="Foreground" Value="{Soft}"/><Setter TargetName="T" Property="Opacity" Value="0.55"/></Trigger>
          <Trigger Property="IsToday" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Accent}"/><Setter TargetName="T" Property="Foreground" Value="{AccentInk}"/><Setter TargetName="T" Property="Opacity" Value="1"/></Trigger>
          <Trigger Property="IsBlackedOut" Value="True"><Setter TargetName="T" Property="Opacity" Value="0.3"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalMonth" TargetType="CalendarButton">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarButton">
        <Border x:Name="B" Background="Transparent" CornerRadius="4" Margin="2" MinWidth="54" MinHeight="44">
          <TextBlock x:Name="T" Text="{TemplateBinding Content}" Foreground="{Ink}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsInactive" Value="True"><Setter TargetName="T" Property="Foreground" Value="{Soft}"/></Trigger>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="HasSelectedDays" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalItem" TargetType="CalendarItem">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarItem">
        <ControlTemplate.Resources>
          <DataTemplate x:Key="{x:Static CalendarItem.DayTitleTemplateResourceKey}">
            <TextBlock Text="{Binding}" Foreground="{Soft}" FontSize="12" HorizontalAlignment="Center" Margin="0,4,0,4"/>
          </DataTemplate>
        </ControlTemplate.Resources>
        <Grid x:Name="PART_Root">
          <StackPanel>
            <DockPanel Margin="0,0,0,4">
              <Button x:Name="PART_PreviousButton" DockPanel.Dock="Left" Style="{StaticResource CalNav}" Content="&#xE76B;" FontFamily="Segoe MDL2 Assets" FontSize="11"/>
              <Button x:Name="PART_NextButton" DockPanel.Dock="Right" Style="{StaticResource CalNav}" Content="&#xE76C;" FontFamily="Segoe MDL2 Assets" FontSize="11"/>
              <Button x:Name="PART_HeaderButton" Style="{StaticResource CalNav}" FontWeight="SemiBold"/>
            </DockPanel>
            <Grid>
            <Grid x:Name="PART_MonthView" Visibility="Visible">
              <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
              <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
            </Grid>
            <Grid x:Name="PART_YearView" Visibility="Hidden">
              <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
              <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
            </Grid>
            </Grid>
          </StackPanel>
          <Rectangle x:Name="PART_DisabledVisual" Visibility="Collapsed"/>
        </Grid>
        <ControlTemplate.Triggers>
          <DataTrigger Binding="{Binding DisplayMode, RelativeSource={RelativeSource FindAncestor, AncestorType={x:Type Calendar}}}" Value="Year">
            <Setter TargetName="PART_MonthView" Property="Visibility" Value="Collapsed"/><Setter TargetName="PART_YearView" Property="Visibility" Value="Visible"/>
          </DataTrigger>
          <DataTrigger Binding="{Binding DisplayMode, RelativeSource={RelativeSource FindAncestor, AncestorType={x:Type Calendar}}}" Value="Decade">
            <Setter TargetName="PART_MonthView" Property="Visibility" Value="Collapsed"/><Setter TargetName="PART_YearView" Property="Visibility" Value="Visible"/>
          </DataTrigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Calendar">
      <Setter Property="CalendarItemStyle" Value="{StaticResource CalItem}"/>
      <Setter Property="CalendarDayButtonStyle" Value="{StaticResource CalDay}"/>
      <Setter Property="CalendarButtonStyle" Value="{StaticResource CalMonth}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Calendar">
        <StackPanel x:Name="PART_Root" Margin="4"><CalendarItem x:Name="PART_CalendarItem" Style="{TemplateBinding CalendarItemStyle}"/></StackPanel>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ClearBox" TargetType="TextBox" BasedOn="{StaticResource {x:Type TextBox}}">
      <Setter Property="Height" Value="32"/><Setter Property="Padding" Value="8,0,30,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <Grid>
            <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/>
            <Button x:Name="ClearX" Content="&#xE711;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Top"
                    Margin="0,4,4,0" Width="22" Height="22" Padding="0" Cursor="Hand" ToolTip="Clear" Focusable="False">
              <Button.Template><ControlTemplate TargetType="Button">
                <Border x:Name="C" Background="Transparent" CornerRadius="4"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
                <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="C" Property="Background" Value="{Hover}"/></Trigger></ControlTemplate.Triggers>
              </ControlTemplate></Button.Template>
            </Button>
          </Grid>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="Text" Value=""><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
          <Trigger Property="IsReadOnly" Value="True"><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="RadioButton">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RadioButton">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Ring" Width="18" Height="18" CornerRadius="9" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <Ellipse x:Name="Dot" Width="8" Height="8" Fill="{AccentInk}" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Ring" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Ring" Property="Background" Value="{Accent}"/><Setter TargetName="Ring" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="Dot" Property="Visibility" Value="Visible"/>
          </Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Section" TargetType="TextBlock">
      <Setter Property="FontSize" Value="13"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Foreground" Value="{Accent}"/><Setter Property="Margin" Value="0,18,0,6"/>
    </Style>
    <Style x:Key="MiniList" TargetType="ListBox">
      <Setter Property="BorderThickness" Value="1"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="Background" Value="{Field}"/><Setter Property="Padding" Value="3"/>
      <Setter Property="ScrollViewer.HorizontalScrollBarVisibility" Value="Disabled"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBox">
        <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="6" Padding="{TemplateBinding Padding}">
          <ScrollViewer Focusable="False" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
        </Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
'@

#region MESSAGES
# ---------------------------------------------------------------------------
#  Messages and questions in the app's own look (not Windows' grey MessageBox)
# ---------------------------------------------------------------------------
$script:MessageXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="500" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock x:Name="MsgText" TextWrapping="Wrap" LineHeight="21"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="MsgYes" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True"/>
      <Button x:Name="MsgNo" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@

function Show-AppMessage {
    <# A message, or a question (with -NoText: $true for the first button). #>
    param([Parameter(Mandatory)][string]$Text, [string]$Title = $script:AppName, [string]$YesText = 'OK', [string]$NoText,
          [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    if (-not $Owner) { $w.WindowStartupLocation = 'CenterScreen' }
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText
    if ($NoText) { $no.Content = $NoText } else { $no.Visibility = 'Collapsed'; $yes.Margin = '0'; $yes.IsCancel = $true }
    $script:MsgAnswer = $false
    $yes.Add_Click({ $script:MsgAnswer = $true; [Windows.Window]::GetWindow($this).Close() })
    $no.Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
    return $script:MsgAnswer
}
#endregion MESSAGES

#region ABOUT-BOX
# ---------------------------------------------------------------------------
#  About box (house style): logo, name, version, the one-line description,
#  the copyright and MIT licence, the repo link and where settings live.
# ---------------------------------------------------------------------------
$script:AboutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="WidthAndHeight" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="13" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22" MaxWidth="440">
    <StackPanel Orientation="Horizontal">
      <Image x:Name="AboutLogo" Width="64" Height="64" Margin="0,0,16,0" RenderOptions.BitmapScalingMode="HighQuality"/>
      <StackPanel VerticalAlignment="Center">
        <TextBlock x:Name="AboutName" FontSize="20" FontWeight="SemiBold" TextWrapping="Wrap"/>
        <TextBlock x:Name="AboutVersion" Foreground="{Soft}"/>
      </StackPanel>
    </StackPanel>
    <TextBlock x:Name="AboutDescription" TextWrapping="Wrap" Margin="0,14,0,0"/>
    <TextBlock x:Name="AboutData" TextWrapping="Wrap" Margin="0,10,0,0" Foreground="{Soft}"/>
    <TextBlock Margin="0,10,0,0"><Hyperlink x:Name="AboutRepo" Foreground="{Accent}"><Run x:Name="AboutRepoText"/></Hyperlink></TextBlock>
    <TextBlock x:Name="AboutCopyright" Margin="0,4,0,0" Foreground="{Soft}"/>
    <Button x:Name="AboutClose" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,16,0,0" IsDefault="True" IsCancel="True"/>
  </StackPanel>
</Window>
'@

function Show-About {
    param([Windows.Window]$Owner)
    $w = New-XamlWindow $script:AboutXaml $Owner
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source       = Get-AssetImage 'Whats-Locking-This-File.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = $script:Description
    $w.FindName('AboutData').Text         = "Settings and log: $script:DataDir"
    $w.FindName('AboutRepoText').Text     = $script:RepoUrl
    $w.FindName('AboutRepo').NavigateUri  = [Uri]$script:RepoUrl
    $w.FindName('AboutRepo').Add_RequestNavigate({ param($s, $e) Start-Process $e.Uri.AbsoluteUri; $e.Handled = $true })
    $w.FindName('AboutCopyright').Text    = "$script:Copyright  ·  MIT licence"
    $w.FindName('AboutClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}
#endregion ABOUT-BOX


if ($env:WLF_AUTO_ANSWER) {
    # Tests only: every question is answered with its first button, without showing it.
    function Show-AppMessage {
        param([Parameter(Mandatory)][string]$Text, [string]$Title, [string]$YesText = 'OK', [string]$NoText, [Windows.Window]$Owner)
        Write-AppLog "Test answer '$YesText' to: $($Text -replace "`r?`n", ' ')"
        return $true
    }
}

# ---------------------------------------------------------------------------
#  Help
# ---------------------------------------------------------------------------
$script:HelpText = @'
=== Getting started
## What it does
When Windows says a file "is open in another program" and won't let you delete, move or rename it, What's Locking This File? finds the program that has it open and lets you close that program.
## Looking
Drag the file onto the window, or press Choose a file... (or Choose a folder... to look at everything inside a folder), or type or paste its path and press Look. It uses Windows' own Restart Manager, the same thing Windows Update and installers use to find out which programs need closing.
For a folder it looks at every file inside it (up to 20,000), and also lists programs that are running from that folder.
## When nothing is using it
The app says so, and offers Recycle it (to the Recycle Bin), Move it... and Open its folder.

=== Closing programs
## Closing a program
- Close it asks the program to close, the same as pressing its X: it may ask you to save your work first. If the program has no window, or doesn't close within a few seconds, the app offers Force close.
- Force close ends the program straight away. Anything not saved in it is lost, so it always asks first.
- Windows services (programs that run in the background without a window) are stopped with Stop service, which needs admin.
- File Explorer can be restarted, which closes its windows for a moment.
- Parts of Windows that it can't safely close are shown, but not closed.
After closing something the app looks again by itself.
## Programs it can't see properly
Programs started as admin, or by another account on the PC, can be found, but closing them needs admin. Press Look as admin: Windows asks once, and the app opens again as admin with the same file.
Some locks don't come from an open file: a Command Prompt or program whose current folder is inside the folder, or a File Explorer window showing it. Close those windows if a folder still won't move.

=== More
## The right-click menu
Tick Add to the right-click menu to get "What's locking this?" when you right-click a file or folder in File Explorer. In Windows 11 it's under Show more options. It's added just for you, needs no admin, and is taken off again when you untick it.
## Look
Light, Dark or the same as Windows, at the bottom right. The new look is used the next time the app starts.
## Where your settings are kept
On this PC in %APPDATA%\What's Locking This File: settings.json and a log of what was closed. About shows the full path. Nothing is sent anywhere.
'@

function Show-Help {
    <# Help, one page per topic (buttons along the top). -Topic opens a page, such as More. #>
    param([string]$Topic = 'Getting started', $Owner = $script:Window)
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1100" Height="880" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14.5" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="24,18,24,16">
    <WrapPanel x:Name="HelpTabs" DockPanel.Dock="Top" Margin="0,0,0,14"/>
    <Button x:Name="HelpClose" DockPanel.Dock="Bottom" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,14,0,0" IsCancel="True" IsDefault="True"/>
    <Border BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="0,10,0,0">
      <ScrollViewer x:Name="HelpScroll" VerticalScrollBarVisibility="Auto"><StackPanel x:Name="HelpHost" Margin="0,0,14,0" MaxWidth="880" HorizontalAlignment="Left"/></ScrollViewer>
    </Border>
  </DockPanel>
</Window>
'@
    $w = New-XamlWindow $x $Owner
    $w.Title = "$script:AppName Help"
    $pages = [ordered]@{}
    $name = ''
    foreach ($line in ($script:HelpText -split "`r?`n")) {
        if ($line -match '^=== (.+)$') { $name = $Matches[1]; $pages[$name] = New-Object System.Collections.Generic.List[string]; continue }
        if ($name) { $pages[$name].Add($line) }
    }
    $state = @{ Window = $w; Pages = $pages; Host = $w.FindName('HelpHost'); Scroll = $w.FindName('HelpScroll'); Tabs = $w.FindName('HelpTabs'); Buttons = @{} }
    $state.Show = {
        param($st, [string]$Page)
        $hostPanel = $st.Host
        $hostPanel.Children.Clear()
        foreach ($k in $st.Buttons.Keys) {
            $b = $st.Buttons[$k]
            if ($k -eq $Page) { $b.Style = $st.Window.FindResource('Accent') } else { $b.ClearValue([Windows.FrameworkElement]::StyleProperty) }
        }
        $title = New-Object Windows.Controls.TextBlock
        $title.Text = $Page; $title.FontSize = 22; $title.FontWeight = 'SemiBold'; $title.Margin = '0,0,0,4'
        [void]$hostPanel.Children.Add($title)
        foreach ($line in $st.Pages[$Page]) {
            if (-not $line.Trim()) { continue }
            $tb = New-Object Windows.Controls.TextBlock
            $tb.TextWrapping = 'Wrap'; $tb.LineHeight = 22
            if ($line -match '^## (.+)$') {
                $tb.Text = $Matches[1]; $tb.FontWeight = 'SemiBold'; $tb.FontSize = 16; $tb.Foreground = Get-Brush 'Accent'; $tb.Margin = '0,16,0,6'
                [void]$hostPanel.Children.Add($tb); continue
            }
            $mark = ''
            if ($line -match '^(\d+)\. (.+)$') { $mark = "$($Matches[1])."; $line = $Matches[2] }
            elseif ($line -match '^- (.+)$') { $mark = [string][char]0x2022; $line = $Matches[1] }
            if ($mark) {
                $row = New-Object Windows.Controls.DockPanel
                $row.Margin = '6,2,0,4'
                $m = New-Object Windows.Controls.TextBlock
                $m.Text = $mark; $m.Width = 26; $m.Foreground = Get-Brush 'Accent'; $m.FontWeight = 'SemiBold'; $m.LineHeight = 22
                [Windows.Controls.DockPanel]::SetDock($m, 'Left')
                $tb.Text = $line
                [void]$row.Children.Add($m); [void]$row.Children.Add($tb)
                [void]$hostPanel.Children.Add($row); continue
            }
            $tb.Text = $line; $tb.Margin = '0,0,0,6'
            [void]$hostPanel.Children.Add($tb)
        }
        $st.Scroll.ScrollToTop()
    }
    foreach ($p in $pages.Keys) {
        $b = New-Object Windows.Controls.Button
        $b.Content = $p; $b.Margin = '0,0,8,8'; $b.MinWidth = 90; $b.Tag = @{ St = $state; Page = $p }
        $b.Add_Click({ & $this.Tag.St.Show $this.Tag.St $this.Tag.Page })
        $state.Buttons[$p] = $b
        [void]$state.Tabs.Children.Add($b)
    }
    if (-not $pages.Contains($Topic)) { $Topic = @($pages.Keys)[0] }
    & $state.Show $state $Topic
    $w.FindName('HelpClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}

#region FINDING
# ---------------------------------------------------------------------------
#  Windows' Restart Manager: which programs have these files open?
# ---------------------------------------------------------------------------
if (-not ('LockFinder.RM' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
namespace LockFinder {
public class Locker {
    public int Pid; public string Name; public string Service; public int Type; public long StartTicks; public uint Session;
}
public static class RM {
    [StructLayout(LayoutKind.Sequential)]
    struct RM_UNIQUE_PROCESS { public int dwProcessId; public uint StartLow; public uint StartHigh; }   // FILETIME: two DWORDs, no padding
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct RM_PROCESS_INFO {
        public RM_UNIQUE_PROCESS Process;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string strAppName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string strServiceShortName;
        public int ApplicationType; public uint AppStatus; public uint TSSessionId;
        [MarshalAs(UnmanagedType.Bool)] public bool bRestartable;
    }
    [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)] static extern int RmStartSession(out uint h, int flags, StringBuilder key);
    [DllImport("rstrtmgr.dll")] static extern int RmEndSession(uint h);
    [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)]
    static extern int RmRegisterResources(uint h, uint nFiles, string[] files, uint nApps, IntPtr apps, uint nServices, IntPtr services);
    [DllImport("rstrtmgr.dll")]
    static extern int RmGetList(uint h, out uint needed, ref uint count, [In, Out] RM_PROCESS_INFO[] info, ref uint reasons);

    // Every program that has any of these files open. Throws with Windows' error number if it can't ask.
    public static List<Locker> Find(string[] files) {
        var result = new List<Locker>();
        uint h; var key = new StringBuilder(64);
        int rc = RmStartSession(out h, 0, key);
        if (rc != 0) throw new System.ComponentModel.Win32Exception(rc);
        try {
            for (int i = 0; i < files.Length; i += 1000) {
                int n = Math.Min(1000, files.Length - i);
                var part = new string[n]; Array.Copy(files, i, part, 0, n);
                rc = RmRegisterResources(h, (uint)n, part, 0, IntPtr.Zero, 0, IntPtr.Zero);
                if (rc != 0) throw new System.ComponentModel.Win32Exception(rc);
            }
            uint needed, count = 0, reasons = 0;
            RM_PROCESS_INFO[] info = null;
            for (int tries = 0; tries < 5; tries++) {
                rc = RmGetList(h, out needed, ref count, info, ref reasons);
                if (rc == 0) break;
                if (rc != 234) throw new System.ComponentModel.Win32Exception(rc);   // 234: more data
                info = new RM_PROCESS_INFO[needed]; count = needed;
            }
            if (rc != 0) throw new System.ComponentModel.Win32Exception(rc);
            for (int i = 0; i < count; i++) {
                var p = info[i];
                result.Add(new Locker { Pid = p.Process.dwProcessId, Name = p.strAppName, Service = p.strServiceShortName,
                    Type = p.ApplicationType, StartTicks = ((long)p.Process.StartHigh << 32) | p.Process.StartLow, Session = p.TSSessionId });
            }
        } finally { RmEndSession(h); }
        return result;
    }
}
}
'@
}

$script:KindNames = @{ 0 = 'Program'; 1 = 'Program'; 2 = 'Program'; 3 = 'Windows service'; 4 = 'File Explorer'; 5 = 'Command window'; 1000 = 'Part of Windows' }
$script:MaxFiles = 20000

function Test-IsAdmin {
    return ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-ProcessDetail([int]$ProcessId) {
    <# Exe path, start time and window of a process, as far as Windows lets us see them. #>
    $d = @{ Path = ''; Started = $null; Window = $false; Exe = ''; Title = '' }
    try {
        $p = Get-Process -Id $ProcessId -ErrorAction Stop
        $d.Exe = "$($p.ProcessName).exe"
        try { $d.Path = $p.Path } catch { Write-Verbose 'no path' }
        try { $d.Started = $p.StartTime } catch { Write-Verbose 'no start time' }
        $d.Window = $p.MainWindowHandle -ne [IntPtr]::Zero
        $d.Title = $p.MainWindowTitle
    } catch { Write-Verbose "process $ProcessId has gone" }
    if (-not $d.Path) {
        try { $c = Get-CimInstance Win32_Process -Filter "ProcessId=$ProcessId" -ErrorAction Stop; if ($c.ExecutablePath) { $d.Path = $c.ExecutablePath }; if (-not $d.Exe) { $d.Exe = $c.Name } } catch { Write-Verbose 'no CIM' }
    }
    return $d
}

function Find-Locker([string]$Target) {
    <# The programs using Target (a file, or every file in a folder), each with its details. #>
    $isFolder = Test-Path -LiteralPath $Target -PathType Container
    $files = if ($isFolder) {
        @(Get-ChildItem -LiteralPath $Target -Recurse -File -Force -ErrorAction SilentlyContinue | Select-Object -First ($script:MaxFiles + 1) | ForEach-Object FullName)
    } else { @((Get-Item -LiteralPath $Target -Force).FullName) }
    $script:TooMany = $files.Count -gt $script:MaxFiles
    if ($script:TooMany) { $files = $files[0..($script:MaxFiles - 1)] }
    $found = [ordered]@{}
    if ($files.Count) {
        foreach ($l in [LockFinder.RM]::Find([string[]]$files)) {
            if ($l.Pid -eq $PID) { continue }
            $found["$($l.Pid)"] = @{ Pid = $l.Pid; Name = $l.Name; Service = $l.Service; Type = $l.Type; StartTicks = $l.StartTicks; Why = $(if ($isFolder) { 'Has a file in the folder open' } else { 'Has the file open' }) }
        }
    }
    if ($isFolder) {
        # Programs running from inside the folder lock it too (Restart Manager doesn't count those).
        $root = (Get-Item -LiteralPath $Target -Force).FullName.TrimEnd('\') + '\'
        foreach ($p in Get-Process) {
            if ($p.Id -eq $PID -or $found.Contains("$($p.Id)")) { continue }
            $path = $null; try { $path = $p.Path } catch { Write-Verbose 'no path' }
            if ($path -and $path.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) {
                $ticks = 0; try { $ticks = $p.StartTime.ToFileTime() } catch { Write-Verbose 'no start' }
                $found["$($p.Id)"] = @{ Pid = $p.Id; Name = $(if ($p.MainWindowTitle) { $p.MainWindowTitle } else { $p.ProcessName }); Service = ''; Type = 0; StartTicks = $ticks; Why = 'Is running from this folder' }
            }
        }
    }
    $list = foreach ($f in $found.Values) {
        $d = Get-ProcessDetail $f.Pid
        $f.Path = $d.Path; $f.Started = $d.Started; $f.Window = $d.Window; $f.Exe = $d.Exe; $f.Title = $d.Title
        if (-not $f.Name) { $f.Name = $d.Exe }
        [pscustomobject]$f
    }
    return @($list | Sort-Object @{ e = { if ($_.Type -eq 1000) { 9 } elseif ($_.Type -eq 3) { 5 } else { 1 } } }, Name)
}

function Test-SameProcess($Item) {
    <# The process with this number is still the one we found (numbers get reused). #>
    try {
        $p = Get-Process -Id $Item.Pid -ErrorAction Stop
        if (-not $Item.StartTicks) { return $true }
        return [Math]::Abs($p.StartTime.ToFileTime() - $Item.StartTicks) -lt 20000000   # 2 seconds
    } catch { return $false }  # the process has ended (or can't be read)
}
#endregion FINDING

#region ACTIONS
# ---------------------------------------------------------------------------
#  Closing programs, and what to do with the file afterwards
# ---------------------------------------------------------------------------
function Invoke-Look {
    $ui = $script:UI
    $target = $ui.TxtPath.Text.Trim().Trim('"')
    if (-not $target) { Show-State 'Empty'; return }
    if (-not (Test-Path -LiteralPath $target)) { [void](Show-AppMessage "That file or folder can't be found:`n`n$target"); return }
    $script:Target = (Get-Item -LiteralPath $target -Force).FullName
    $ui.TxtPath.Text = $script:Target
    $script:Window.Cursor = 'Wait'
    try { $script:Lockers = Find-Locker $script:Target }
    catch { [void](Show-AppMessage "Couldn't ask Windows which programs are using it:`n`n$($_.Exception.Message)"); return }
    finally { $script:Window.Cursor = $null }
    $script:LastLook = Get-Date
    Show-Result
    Write-AppLog "Looked at $script:Target - $(@($script:Lockers).Count) program(s)"
}

function Close-Locker($Item, [switch]$Force, [switch]$Confirmed) {
    if ($Item.Type -eq 1000) { [void](Show-AppMessage "$($Item.Name) is part of Windows and can't be closed safely. Restarting the PC frees the file."); return }
    if (-not (Test-SameProcess $Item)) { Set-Status "$($Item.Name) has already closed." 'Soft'; Invoke-Look; return }
    if (-not $Force) {
        $p = Get-Process -Id $Item.Pid
        if ($p.MainWindowHandle -eq [IntPtr]::Zero) {
            if (Show-AppMessage "$($Item.Name) has no window to close, so it can only be force closed.`n`nForce close it? Anything not saved in it is lost." -YesText 'Force close' -NoText 'Cancel') { Close-Locker $Item -Force -Confirmed }
            return
        }
        Write-AppLog "Asking $($Item.Name) ($($Item.Pid)) to close"
        [void]$p.CloseMainWindow()
        Set-Status "Asked $($Item.Name) to close..." 'Soft'
        $script:Waiting = @{ Item = $Item; Until = (Get-Date).AddSeconds(6) }
        $script:WaitTimer.Start()
        return
    }
    if (-not $Confirmed -and -not (Show-AppMessage "Force close $($Item.Name)?`n`nIt ends straight away. Anything not saved in it is lost." -YesText 'Force close' -NoText 'Cancel')) { return }
    try {
        Stop-Process -Id $Item.Pid -Force -ErrorAction Stop
        Write-AppLog "Force closed $($Item.Name) ($($Item.Pid))"
        Set-Status "Closed $($Item.Name)."
    } catch {
        $msg = if (-not (Test-IsAdmin)) { "Windows wouldn't let the app close $($Item.Name). It's probably running as admin: press Look as admin and try again." } else { "Couldn't close $($Item.Name):`n`n$($_.Exception.Message)" }
        [void](Show-AppMessage $msg)
    }
    Start-Sleep -Milliseconds 400
    Invoke-Look
}

function Watch-Closing {
    $w = $script:Waiting
    if (-not $w) { $script:WaitTimer.Stop(); return }
    if (-not (Test-SameProcess $w.Item)) {
        $script:WaitTimer.Stop(); $script:Waiting = $null
        Write-AppLog "$($w.Item.Name) closed"
        Set-Status "$($w.Item.Name) closed."
        Invoke-Look; return
    }
    if ((Get-Date) -gt $w.Until) {
        $script:WaitTimer.Stop(); $script:Waiting = $null
        if (Show-AppMessage "$($w.Item.Name) hasn't closed. It may be asking you something (look for its window), or it may be stuck.`n`nForce close it? Anything not saved in it is lost." -YesText 'Force close' -NoText 'Leave it') {
            try { Stop-Process -Id $w.Item.Pid -Force -ErrorAction Stop; Write-AppLog "Force closed $($w.Item.Name) ($($w.Item.Pid))"; Set-Status "Closed $($w.Item.Name)." } catch { [void](Show-AppMessage "Couldn't close $($w.Item.Name):`n`n$($_.Exception.Message)") }
            Start-Sleep -Milliseconds 400
        }
        Invoke-Look
    }
}

function Stop-LockerService($Item) {
    if (-not (Test-IsAdmin)) { [void](Show-AppMessage "Stopping a Windows service needs admin. Press Look as admin, then Stop service."); return }
    $svc = Get-Service -Name $Item.Service -ErrorAction SilentlyContinue
    $name = if ($svc) { $svc.DisplayName } else { $Item.Name }
    if (-not (Show-AppMessage "Stop the Windows service $name?`n`nIt starts again the next time Windows (or a program) needs it." -YesText 'Stop service' -NoText 'Cancel')) { return }
    try { Stop-Service -Name $Item.Service -Force -ErrorAction Stop; Write-AppLog "Stopped service $($Item.Service)"; Set-Status "Stopped $name." }
    catch { [void](Show-AppMessage "Couldn't stop $($name):`n`n$($_.Exception.Message)") }
    Invoke-Look
}

function Invoke-RestartExplorer {
    if (-not (Show-AppMessage "Restart File Explorer now?`n`nThe taskbar and desktop disappear for a moment and come back, and any open File Explorer windows close. Your files and other programs aren't touched." -YesText 'Restart Explorer' -NoText 'Cancel')) { return }
    if ($env:WLF_TEST_HOOK) { Set-Status 'Test mode: Explorer was not restarted.' 'Soft'; return }
    Write-AppLog 'Restarting Explorer'
    Get-Process -Name explorer -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Milliseconds 1500
    if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }
    Set-Status 'File Explorer restarted.'
    Start-Sleep -Milliseconds 500
    Invoke-Look
}

function Open-InExplorer([string]$Path) {
    if (-not $Path) { return }
    if (Test-Path -LiteralPath $Path -PathType Leaf) { Start-Process explorer.exe "/select,`"$Path`"" }
    elseif (Test-Path -LiteralPath $Path) { Start-Process explorer.exe "`"$Path`"" }
}

function Invoke-RecycleTarget {
    $t = $script:Target
    if (-not (Show-AppMessage "Move this to the Recycle Bin?`n`n$t" -YesText 'Recycle' -NoText 'Cancel')) { return }
    Add-Type -AssemblyName Microsoft.VisualBasic
    try {
        if ($env:WLF_TEST_RECYCLE_DIR) { Move-Item -LiteralPath $t -Destination (Join-Path $env:WLF_TEST_RECYCLE_DIR ([guid]::NewGuid().ToString('N') + '-' + (Split-Path -Leaf $t))) }
        elseif (Test-Path -LiteralPath $t -PathType Container) { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($t, 'OnlyErrorDialogs', 'SendToRecycleBin') }
        else { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($t, 'OnlyErrorDialogs', 'SendToRecycleBin') }
        Write-AppLog "Recycled $t"
        Set-Status "$(Split-Path -Leaf $t) is in the Recycle Bin."
        $script:UI.TxtPath.Text = ''; $script:Target = $null; Show-State 'Empty'
    } catch { [void](Show-AppMessage "Couldn't recycle it:`n`n$($_.Exception.Message)"); Invoke-Look }
}

function Invoke-MoveTarget {
    $t = $script:Target
    $d = New-Object HomeTools.FolderDialog
    $d.Description = "Move $(Split-Path -Leaf $t) to"
    $d.SelectedPath = Split-Path -Parent $t
    $ok = $d.ShowDialog($script:Window) -eq 'OK'; $to = $d.SelectedPath; $d.Dispose()
    if (-not $ok -or -not $to) { return }
    $dest = Join-Path $to (Split-Path -Leaf $t)
    if (Test-Path -LiteralPath $dest) { [void](Show-AppMessage "There's already something called $(Split-Path -Leaf $t) in that folder. Nothing was moved."); return }
    try {
        Move-Item -LiteralPath $t -Destination $dest -ErrorAction Stop
        Write-AppLog "Moved $t to $dest"
        Set-Status "Moved to $to."
        $script:UI.TxtPath.Text = $dest; Invoke-Look
    } catch { [void](Show-AppMessage "Couldn't move it:`n`n$($_.Exception.Message)"); Invoke-Look }
}

function Start-AsAdmin {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
    $t = $script:UI.TxtPath.Text.Trim()
    if ($t) { $argList += @('-Path', "`"$t`"") }
    try { Start-Process -FilePath $ps -ArgumentList $argList -Verb RunAs -ErrorAction Stop } catch { Set-Status 'Windows didn''t start it as admin (the question was turned down).' 'Soft'; return }
    $script:Window.Close()
}
#endregion ACTIONS

#region MENU
# ---------------------------------------------------------------------------
#  "What's locking this?" on File Explorer's right-click menu (just for this user)
# ---------------------------------------------------------------------------
$script:MenuRoot = if ($env:WLF_MENU_ROOT) { $env:WLF_MENU_ROOT } else { 'HKCU:\Software\Classes' }
$script:MenuKeys = @('*\shell\WhatsLockingThis', 'Directory\shell\WhatsLockingThis')

function Get-MenuCommand {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    return "`"$ps`" -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File `"$PSCommandPath`" -Path `"%1`""
}

function Test-MenuOn { return Test-Path -LiteralPath (Join-Path $script:MenuRoot $script:MenuKeys[0]) }

function Set-Menu([bool]$On) {
    foreach ($k in $script:MenuKeys) {
        $key = Join-Path $script:MenuRoot $k
        if ($On) {
            New-Item -Path "$key\command" -Force | Out-Null
            Set-ItemProperty -LiteralPath $key -Name 'MUIVerb' -Value "What's locking this?"
            $icon = Join-Path $script:AssetsDir 'Whats-Locking-This-File.ico'
            if (Test-Path -LiteralPath $icon) { Set-ItemProperty -LiteralPath $key -Name 'Icon' -Value $icon }
            Set-ItemProperty -LiteralPath "$key\command" -Name '(default)' -Value (Get-MenuCommand)
        } elseif (Test-Path -LiteralPath $key) { Remove-Item -LiteralPath $key -Recurse -Force }
    }
    Write-AppLog "Right-click menu $(if ($On) { 'added' } else { 'taken off' })"
}

function Update-MenuPath {
    <# A new version lives in a new folder: keep the menu pointing at this copy. #>
    if (-not (Test-MenuOn)) { return }
    $now = (Get-ItemProperty -LiteralPath (Join-Path $script:MenuRoot "$($script:MenuKeys[0])\command") -ErrorAction SilentlyContinue).'(default)'
    if ($now -ne (Get-MenuCommand)) { Set-Menu $true }
}
#endregion MENU

#region WINDOW
# ---------------------------------------------------------------------------
#  The main window
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1060" Height="760" MinWidth="820" MinHeight="560" WindowStartupLocation="CenterScreen" AllowDrop="True"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Background="{Page}">
    <Border DockPanel.Dock="Top" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="22,14">
      <StackPanel>
        <DockPanel>
          <Image x:Name="Logo" Width="44" Height="44" Margin="0,0,14,0" RenderOptions.BitmapScalingMode="HighQuality"/>
          <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
            <Button x:Name="BtnHelp" Content="Help" MinWidth="70"/>
            <Button x:Name="BtnAbout" Content="About" MinWidth="70" Margin="0"/>
          </StackPanel>
          <StackPanel VerticalAlignment="Center">
            <TextBlock x:Name="TxtHead" FontSize="19" FontWeight="SemiBold" TextWrapping="Wrap"/>
            <TextBlock x:Name="TxtSub" Foreground="{Soft}" Margin="0,2,0,0" TextWrapping="Wrap"/>
          </StackPanel>
        </DockPanel>
        <DockPanel Margin="0,14,0,0">
          <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
            <Button x:Name="BtnFile" Content="Choose a file..." Margin="8,0,0,0"/>
            <Button x:Name="BtnFolder" Content="Choose a folder..." Margin="8,0,0,0"/>
            <Button x:Name="BtnLook" Content="Look" Style="{StaticResource Accent}" MinWidth="90" Margin="8,0,0,0"/>
            <Button x:Name="BtnAdmin" Content="Look as admin" Margin="8,0,0,0" ToolTip="Opens the app again as admin (Windows asks first), to see and close programs started as admin"/>
          </StackPanel>
          <TextBox x:Name="TxtPath" Style="{StaticResource ClearBox}"/>
        </DockPanel>
      </StackPanel>
    </Border>
    <Border DockPanel.Dock="Bottom" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="22,10">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <TextBlock Text="Look" VerticalAlignment="Center" Foreground="{Soft}" Margin="0,0,8,0"/>
          <ComboBox x:Name="CmbLook" Width="190">
            <ComboBoxItem Content="Light"/>
            <ComboBoxItem Content="Dark"/>
            <ComboBoxItem Content="The same as Windows"/>
          </ComboBox>
        </StackPanel>
        <CheckBox x:Name="ChkMenu" DockPanel.Dock="Left" Content="Add to the right-click menu" VerticalAlignment="Center" Margin="0,0,20,0"
                  ToolTip="Adds &quot;What's locking this?&quot; when you right-click a file or folder in File Explorer (just for you, no admin)"/>
        <TextBlock x:Name="TxtStatus" VerticalAlignment="Center" TextWrapping="Wrap" Margin="0,0,16,0"/>
      </DockPanel>
    </Border>
    <Grid Margin="22,16,22,14">
      <Border x:Name="DropZone" BorderBrush="{Line}" BorderThickness="2" CornerRadius="10" Background="{Card}">
        <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center">
          <TextBlock Text="&#xE896;" FontFamily="Segoe MDL2 Assets" FontSize="46" Foreground="{Accent}" HorizontalAlignment="Center"/>
          <TextBlock Text="Drop a file or folder here" FontSize="20" FontWeight="SemiBold" HorizontalAlignment="Center" Margin="0,14,0,0"/>
          <TextBlock Text="or choose one above, to see which program is stopping it being deleted or moved." Foreground="{Soft}" HorizontalAlignment="Center" Margin="0,6,0,0"/>
        </StackPanel>
      </Border>
      <Border x:Name="FreePanel" Style="{StaticResource Card}" Visibility="Collapsed" Padding="26,22">
        <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center">
          <TextBlock Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="46" Foreground="{Good}" HorizontalAlignment="Center"/>
          <TextBlock x:Name="TxtFree" FontSize="20" FontWeight="SemiBold" HorizontalAlignment="Center" Margin="0,14,0,0" TextWrapping="Wrap" TextAlignment="Center"/>
          <TextBlock x:Name="TxtFreeSub" Foreground="{Soft}" HorizontalAlignment="Center" Margin="0,6,0,0" TextWrapping="Wrap" TextAlignment="Center" MaxWidth="620"/>
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Center" Margin="0,20,0,0">
            <Button x:Name="BtnRecycle" Content="Recycle it"/>
            <Button x:Name="BtnMove" Content="Move it..."/>
            <Button x:Name="BtnOpen" Content="Open its folder" Margin="0"/>
          </StackPanel>
        </StackPanel>
      </Border>
      <ScrollViewer x:Name="ListScroll" VerticalScrollBarVisibility="Auto" Visibility="Collapsed">
        <StackPanel x:Name="LockList"/>
      </ScrollViewer>
    </Grid>
  </DockPanel>
</Window>
'@

function Set-Status([string]$Text, [string]$Tone = 'Good') {
    $script:UI.TxtStatus.Text = $Text
    $script:UI.TxtStatus.Foreground = Get-Brush $Tone
    $script:StatusTimer.Stop()
    if ($Text -and $Tone -ne 'Bad') { $script:StatusTimer.Start() }
}

function Show-State([string]$State) {
    $ui = $script:UI
    $ui.DropZone.Visibility = if ($State -eq 'Empty') { 'Visible' } else { 'Collapsed' }
    $ui.FreePanel.Visibility = if ($State -eq 'Free') { 'Visible' } else { 'Collapsed' }
    $ui.ListScroll.Visibility = if ($State -eq 'List') { 'Visible' } else { 'Collapsed' }
    if ($State -eq 'Empty') {
        $ui.TxtHead.Text = 'Which program has my file open?'
        $ui.TxtSub.Text = 'Drop a file or folder on the window, or choose one, then press Look.'
    }
}

function New-Text([string]$Text, [string]$Tone = 'Ink', [double]$Size = 14, [string]$Weight = 'Normal') {
    $t = New-Object Windows.Controls.TextBlock
    $t.Text = $Text; $t.Foreground = Get-Brush $Tone; $t.FontSize = $Size; $t.FontWeight = $Weight; $t.TextWrapping = 'Wrap'
    return $t
}

function New-Button([string]$Text, [scriptblock]$Click, $Item, [switch]$Accent) {
    $b = New-Object Windows.Controls.Button
    $b.Content = $Text; $b.Tag = $Item; $b.Margin = '8,0,0,0'
    if ($Accent) { $b.Style = $script:Window.FindResource('Accent') }
    $b.Add_Click($Click)
    return $b
}

function Get-ExeIcon([string]$Path) {
    try {
        if ($Path -and (Test-Path -LiteralPath $Path)) {
            Add-Type -AssemblyName System.Drawing
            $ico = [Drawing.Icon]::ExtractAssociatedIcon($Path)
            $src = [Windows.Interop.Imaging]::CreateBitmapSourceFromHIcon($ico.Handle, [Windows.Int32Rect]::Empty, [Windows.Media.Imaging.BitmapSizeOptions]::FromEmptyOptions())
            $ico.Dispose(); return $src
        }
    } catch { Write-Verbose 'no icon' }
    return $null
}

function Show-Result {
    $ui = $script:UI
    $list = @($script:Lockers)
    $name = Split-Path -Leaf $script:Target
    $isFolder = Test-Path -LiteralPath $script:Target -PathType Container
    $what = if ($isFolder) { "the folder $name" } else { $name }
    if (-not $list.Count) {
        $ui.TxtHead.Text = "Nothing is using $what"
        $ui.TxtSub.Text = $script:Target
        $ui.TxtFree.Text = 'Nothing is using it now'
        $sub = 'You should be able to delete, move or rename it.'
        if ($isFolder) { $sub += ' If a folder still won''t move, close any File Explorer or Command Prompt window that is showing it.' }
        if (-not (Test-IsAdmin)) { $sub += ' If Windows still says it''s in use, try Look as admin: programs started as admin may be hidden.' }
        if ($script:TooMany) { $sub += " Only the first $($script:MaxFiles) files in the folder were checked." }
        $ui.TxtFreeSub.Text = $sub
        Show-State 'Free'; return
    }
    $ui.TxtHead.Text = "$($list.Count) program$(if ($list.Count -ne 1) { 's are' } else { ' is' }) using $what"
    $ui.TxtSub.Text = "$script:Target$(if ($script:TooMany) { "  ·  only the first $($script:MaxFiles) files were checked" })"
    $ui.LockList.Children.Clear()
    foreach ($it in $list) {
        $card = New-Object Windows.Controls.Border
        $card.Style = $script:Window.FindResource('Card'); $card.Padding = '16,14'; $card.Margin = '0,0,0,10'
        $dock = New-Object Windows.Controls.DockPanel
        $img = New-Object Windows.Controls.Image
        $img.Width = 36; $img.Height = 36; $img.Margin = '0,2,16,0'; $img.VerticalAlignment = 'Top'
        $img.Source = Get-ExeIcon $it.Path
        if (-not $img.Source) { $img.Source = $ui.Logo.Source }
        [Windows.Controls.DockPanel]::SetDock($img, 'Left'); [void]$dock.Children.Add($img)
        $btns = New-Object Windows.Controls.StackPanel
        $btns.Orientation = 'Horizontal'; $btns.VerticalAlignment = 'Center'
        switch ($it.Type) {
            1000 { }
            3 { [void]$btns.Children.Add((New-Button 'Stop service' { Invoke-Safely { Stop-LockerService $this.Tag } } $it -Accent)) }
            4 { [void]$btns.Children.Add((New-Button 'Restart Explorer' { Invoke-Safely { Invoke-RestartExplorer } } $it -Accent)) }
            default {
                [void]$btns.Children.Add((New-Button 'Close it' { Invoke-Safely { Close-Locker $this.Tag } } $it -Accent))
                [void]$btns.Children.Add((New-Button 'Force close' { Invoke-Safely { Close-Locker $this.Tag -Force } } $it))
            }
        }
        if ($it.Path) { [void]$btns.Children.Add((New-Button 'Open its folder' { Invoke-Safely { Open-InExplorer $this.Tag.Path } } $it)) }
        [Windows.Controls.DockPanel]::SetDock($btns, 'Right'); [void]$dock.Children.Add($btns)
        $text = New-Object Windows.Controls.StackPanel
        $top = New-Object Windows.Controls.WrapPanel
        [void]$top.Children.Add((New-Text $it.Name 'Ink' 16 'SemiBold'))
        $chip = New-Object Windows.Controls.Border
        $chip.CornerRadius = '9'; $chip.Padding = '8,1'; $chip.Margin = '10,2,0,0'; $chip.VerticalAlignment = 'Center'; $chip.Background = Get-Brush 'Band'
        $kind = $script:KindNames[[int]$it.Type]; if (-not $kind) { $kind = 'Program' }
        $chip.Child = New-Text $kind 'Soft' 12
        [void]$top.Children.Add($chip)
        [void]$text.Children.Add($top)
        $bits = @()
        if ($it.Title -and $it.Title -ne $it.Name) { $bits += "window: $($it.Title)" }
        if ($it.Exe) { $bits += $it.Exe }
        $bits += "process $($it.Pid)"
        if ($it.Started) { $bits += "started $($it.Started.ToString($(if ($it.Started.Date -eq (Get-Date).Date) { 'HH:mm' } else { 'd MMM HH:mm' }), [Globalization.CultureInfo]::GetCultureInfo('en-GB')))" }
        if ($it.Type -eq 3 -and $it.Service) { $bits += "service $($it.Service)" }
        $line = New-Text ($bits -join '  ·  ') 'Soft' 13; $line.Margin = '0,3,0,0'
        [void]$text.Children.Add($line)
        $why = $it.Why
        if ($it.Type -eq 1000) { $why += '. Part of Windows: it can''t be closed safely, but restarting the PC frees the file.' }
        elseif ($it.Type -eq 4) { $why += '. Restarting File Explorer closes its windows for a moment.' }
        elseif (-not $it.Path -and -not (Test-IsAdmin)) { $why += '. Started as admin or by another account: use Look as admin to close it.' }
        $w = New-Text $why 'Soft' 13; $w.Margin = '0,2,0,0'
        [void]$text.Children.Add($w)
        if ($it.Path) { $pt = New-Text $it.Path 'Soft' 12; $pt.Margin = '0,2,0,0'; $pt.TextTrimming = 'CharacterEllipsis'; $pt.TextWrapping = 'NoWrap'; [void]$text.Children.Add($pt) }
        [void]$dock.Children.Add($text)
        $card.Child = $dock
        [void]$ui.LockList.Children.Add($card)
    }
    Show-State 'List'
}

function Select-Target([switch]$Folder) {
    if ($Folder) {
        $d = New-Object HomeTools.FolderDialog
        $d.Description = 'Choose the folder that won''t delete or move'
        if ($script:Target) { $d.SelectedPath = $script:Target }
        $ok = $d.ShowDialog($script:Window) -eq 'OK'; $p = $d.SelectedPath; $d.Dispose()
    } else {
        $d = New-Object Microsoft.Win32.OpenFileDialog
        $d.Title = 'Choose the file that won''t delete or move'
        $d.Filter = 'All files (*.*)|*.*'
        $ok = [bool]$d.ShowDialog($script:Window); $p = $d.FileName
    }
    if ($ok -and $p) { $script:UI.TxtPath.Text = $p; Invoke-Look }
}

function Invoke-Safely([scriptblock]$Action) {
    try { & $Action }
    catch { Write-AppLog "Error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"; [void](Show-AppMessage "Something went wrong:`n`n$($_.Exception.Message)") }
}
#endregion WINDOW

# ---------------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------------
try {
    $window = New-XamlWindow $mainXaml
    $script:Window = $window
    $window.Title = "$script:AppName v$script:AppVersion$(if (Test-IsAdmin) { '  (admin)' })"
    $window.Icon = Get-AssetImage 'Whats-Locking-This-File.ico'
    Set-TitleBar $window
    $ui = @{}
    foreach ($n in 'Logo', 'BtnHelp', 'BtnAbout', 'TxtHead', 'TxtSub', 'TxtPath', 'BtnFile', 'BtnFolder', 'BtnLook', 'BtnAdmin', 'CmbLook', 'ChkMenu', 'TxtStatus',
        'DropZone', 'FreePanel', 'TxtFree', 'TxtFreeSub', 'BtnRecycle', 'BtnMove', 'BtnOpen', 'ListScroll', 'LockList') { $ui[$n] = $window.FindName($n) }
    $script:UI = $ui
    $script:StatusTimer = New-Object Windows.Threading.DispatcherTimer
    $script:StatusTimer.Interval = [TimeSpan]::FromSeconds(10)
    $script:StatusTimer.Add_Tick({ $script:StatusTimer.Stop(); $script:UI.TxtStatus.Text = '' })
    $script:WaitTimer = New-Object Windows.Threading.DispatcherTimer
    $script:WaitTimer.Interval = [TimeSpan]::FromMilliseconds(400)
    $script:WaitTimer.Add_Tick({ Invoke-Safely { Watch-Closing } })
    $ui.Logo.Source = Get-AssetImage 'Whats-Locking-This-File.png'
    if (Test-IsAdmin) { $ui.BtnAdmin.Visibility = 'Collapsed' }
    $ui.CmbLook.SelectedIndex = switch ($script:Settings.Look) { 'Light' { 0 } 'Dark' { 1 } default { 2 } }
    $ui.CmbLook.Add_SelectionChanged({
            $script:Settings.Look = @('Light', 'Dark', 'System')[$ui.CmbLook.SelectedIndex]; Save-AppSetting
            Set-Status 'The new look is used the next time the app starts.' 'Soft'
        })
    try { Update-MenuPath } catch { Write-AppLog "Right-click menu not updated: $($_.Exception.Message)" }
    $ui.ChkMenu.IsChecked = Test-MenuOn
    $ui.ChkMenu.Add_Click({ Invoke-Safely {
                Set-Menu ([bool]$script:UI.ChkMenu.IsChecked)
                Set-Status $(if ($script:UI.ChkMenu.IsChecked) { 'Added "What''s locking this?" to the right-click menu (in Windows 11, under Show more options).' } else { 'Taken off the right-click menu.' })
            } })
    $ui.BtnLook.Add_Click({ Invoke-Safely { Invoke-Look } })
    $ui.TxtPath.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Return') { Invoke-Safely { Invoke-Look } } })
    $ui.BtnFile.Add_Click({ Invoke-Safely { Select-Target } })
    $ui.BtnFolder.Add_Click({ Invoke-Safely { Select-Target -Folder } })
    $ui.BtnAdmin.Add_Click({ Invoke-Safely { Start-AsAdmin } })
    $ui.BtnRecycle.Add_Click({ Invoke-Safely { Invoke-RecycleTarget } })
    $ui.BtnMove.Add_Click({ Invoke-Safely { Invoke-MoveTarget } })
    $ui.BtnOpen.Add_Click({ Invoke-Safely { Open-InExplorer $script:Target } })
    $ui.BtnHelp.Add_Click({ Show-Help })
    $ui.BtnAbout.Add_Click({ Show-About $window })
    $window.Add_DragOver({ param($s, $e) $e.Effects = if ($e.Data.GetDataPresent([Windows.DataFormats]::FileDrop)) { 'Link' } else { 'None' }; $e.Handled = $true })
    $window.Add_Drop({ param($s, $e)
            $files = $e.Data.GetData([Windows.DataFormats]::FileDrop)
            if ($files -and $files.Count) { $script:UI.TxtPath.Text = [string]$files[0]; Invoke-Safely { Invoke-Look } }
        })
    $window.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'F1') { $e.Handled = $true; Show-Help } elseif ($e.Key -eq 'F5') { $e.Handled = $true; Invoke-Safely { Invoke-Look } } })
    Show-State 'Empty'
    if ($Path) { $ui.TxtPath.Text = $Path; $window.Add_ContentRendered({ Invoke-Safely { Invoke-Look } }) }
    if ($env:WLF_TEST_HOOK) { $window.Add_ContentRendered({ Invoke-Safely { . $env:WLF_TEST_HOOK } }) }
    Write-AppLog "Started v$script:AppVersion from $script:ProgramDir$(if (Test-IsAdmin) { ' (as admin)' })"
    [void]$window.ShowDialog()
} catch {
    $inner = $_.Exception.InnerException
    $where = if ($inner -and $inner.ErrorRecord) { $inner.ErrorRecord.InvocationInfo.PositionMessage + ' ' + $inner.ErrorRecord.ScriptStackTrace } else { $_.InvocationInfo.PositionMessage }
    Write-AppLog "Error: $($_.Exception.Message) $where"
    [void][Windows.MessageBox]::Show("$script:AppName couldn't start:`n`n$($_.Exception.Message)`n`nDetails are in $script:LogPath", $script:AppName, 'OK', 'Error')
    exit 1
}
