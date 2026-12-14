# ============================================================
# GlassDeck 桌面玻璃组件（Playnite 游戏桌面小组件）
#
# 用法：
#   右键本文件 -> 使用 PowerShell 运行
#   或命令行： powershell -ExecutionPolicy Bypass -File "GlassDeck-Widget.ps1"
#
# 可选参数：
#   -SelfTest   生成预览图（%APPDATA%\GlassDeck\preview.png）后退出
#   -NoPin      不钉入桌面层（改为普通悬浮窗口）
#   -Reset      重置设置与卡片位置
#
# 功能：
#   * 钉在 Windows 桌面层（壁纸之上、图标之下），透明液态玻璃背景
#   * 卡片三档预设：小(128) / 中(180) / 大(248)
#   * 磁吸网格 / 自由摆放，拖拽换位（占用槽互换），位置持久化
#   * 单击卡片启动游戏；状态点：绿=可玩 黄=磁盘离线 灰=未安装
#   * 数据来自 Playnite games.db；Playnite 运行时自动用缓存快照
#   * 右键面板空白处：尺寸/列数/排列/透明度/开机自启/退出
# ============================================================
param(
    [switch]$SelfTest,
    [switch]$Reset,
    [switch]$NoPin,
    [switch]$Detach,
    [switch]$Show
)

$ErrorActionPreference = 'Stop'
$script:AppDir       = Join-Path $env:APPDATA 'GlassDeck'
$script:LogPath      = Join-Path $AppDir 'glassdeck.log'
$script:SettingsPath = Join-Path $AppDir 'settings.json'
$script:PositionsPath= Join-Path $AppDir 'positions.json'
$script:CachePath    = Join-Path $AppDir 'games-cache.json'
$script:PlayniteDir  = Join-Path $env:LOCALAPPDATA 'Playnite'
$script:LibraryDir   = Join-Path $env:APPDATA 'Playnite\library'
$script:DbPath       = Join-Path $script:LibraryDir 'games.db'
$script:PlayniteExe  = Join-Path $script:PlayniteDir 'Playnite.DesktopApp.exe'

function Write-Log([string]$msg) {
    try {
        if (-not (Test-Path $script:AppDir)) { New-Item -ItemType Directory -Path $script:AppDir -Force | Out-Null }
        Add-Content -Path $script:LogPath -Value ("[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg) -Encoding UTF8
    } catch { }
}

# 全局异常捕获：崩溃原因写入日志（此前进程静默退出无从排查）
try {
    Add-Type -AssemblyName WindowsBase
    [System.Windows.Threading.Dispatcher]::CurrentDispatcher.add_UnhandledException({
        param($s, $e)
        try { Write-Log "Dispatcher未处理异常(已阻止退出): $($e.Exception) | $($e.Exception.ScriptStackTrace)" } catch { }
        $e.Handled = $true
    })
    [AppDomain]::CurrentDomain.add_UnhandledException({
        param($s, $e)
        try { Write-Log "AppDomain未处理异常: $($e.ExceptionObject)" } catch { }
    })
} catch { Write-Log "异常钩子注册失败: $_" }

# 分离模式：派生独立子进程后立即退出（脱离启动器的进程树/超时管理）
if ($Detach) {
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = Join-Path $PSHOME 'powershell.exe'
        $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`""
        $psi.WindowStyle = 'Hidden'
        $psi.UseShellExecute = $false
        [void][System.Diagnostics.Process]::Start($psi)
        Write-Log "已派生独立进程，父进程立即退出"
    } catch { Write-Log "派生失败: $_" }
    exit 0
}

# ---------------- 设置 / 位置 持久化 ----------------
$script:Settings = @{ CardSize = 'M'; Columns = 4; Mode = 'magnetic'; Tint = 0.35; AutoStart = $false; PanelX = -1; PanelY = -1; Collapsed = $false }
$script:Positions = @{ slots = @{}; free = @{}; hidden = @() }

function Load-Settings {
    if (Test-Path $script:SettingsPath) {
        try {
            $j = Get-Content $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($k in @('CardSize','Columns','Mode','Tint','AutoStart','PanelX','PanelY','Collapsed')) {
                $p = $j.PSObject.Properties[$k]
                if ($p) { $script:Settings[$k] = $p.Value }
            }
        } catch { Write-Log "settings 加载失败: $_" }
    }
}
function Save-Settings {
    try {
        if (-not (Test-Path $script:AppDir)) { New-Item -ItemType Directory -Path $script:AppDir -Force | Out-Null }
        $script:Settings | ConvertTo-Json -Depth 4 | Set-Content -Path $script:SettingsPath -Encoding UTF8
    } catch { Write-Log "settings 保存失败: $_" }
}
function Load-Positions {
    if (Test-Path $script:PositionsPath) {
        try {
            $j = Get-Content $script:PositionsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($j.slots) { $j.slots.PSObject.Properties | ForEach-Object { $script:Positions.slots[$_.Name] = [int]$_.Value } }
            if ($j.free)  { $j.free.PSObject.Properties  | ForEach-Object { $v = $_.Value; $script:Positions.free[$_.Name] = @([double]$v[0], [double]$v[1]) } }
            if ($j.hidden){ $script:Positions.hidden = @($j.hidden) }
        } catch { Write-Log "positions 加载失败: $_" }
    }
}
function Save-Positions {
    try {
        $obj = @{ slots = $script:Positions.slots; free = $script:Positions.free; hidden = $script:Positions.hidden }
        $obj | ConvertTo-Json -Depth 6 | Set-Content -Path $script:PositionsPath -Encoding UTF8
    } catch { Write-Log "positions 保存失败: $_" }
}

if ($Reset) {
    Remove-Item $script:SettingsPath, $script:PositionsPath -Force -ErrorAction SilentlyContinue
    Write-Log "已重置设置与位置"
}

Load-Settings
Load-Positions

# ---------------- 卡片尺寸预设 ----------------
$script:Sizes = @{
    S = @{ CardW = 128; Gap = 12 }
    M = @{ CardW = 180; Gap = 14 }
    L = @{ CardW = 248; Gap = 16 }
}
function Get-CardMetrics {
    if ([bool]$script:Settings.Collapsed) {
        # 收缩模式使用独立的紧凑卡片，不覆盖展开模式的 S/M/L 选择。
        return @{ CardW = 184; CardH = 60; CoverW = 36; CoverH = 48; Gap = 8; Compact = $true }
    }
    $s = $script:Sizes[$script:Settings.CardSize]
    if ($s -eq $null) { $s = $script:Sizes['M'] }
    $cw = [int]$s.CardW; $gap = [int]$s.Gap
    $coverW = $cw - 16
    $coverH = [int][Math]::Round($coverW * 4 / 3)
    $ch = $coverH + 46
    return @{ CardW = $cw; CardH = $ch; CoverW = $coverW; CoverH = $coverH; Gap = $gap; Compact = $false }
}

# ---------------- 数据读取（LiteDB） ----------------
function Get-BsonId($d) {
    try {
        $v = $d['_id']
        if ($v -eq $null -or $v.IsNull) { return '' }
        try { return $v.AsGuid.ToString() } catch { try { return $v.AsObjectId.ToString() } catch { return [string]$v.ToString() } }
    } catch { return '' }
}
function Get-BsonString($d, [string]$key) {
    try {
        if (-not $d.ContainsKey($key)) { return '' }
        $v = $d[$key]
        if ($v -eq $null -or $v.IsNull) { return '' }
        return [string]$v.AsString
    } catch { return '' }
}
function Get-BsonBool($d, [string]$key) {
    try {
        if (-not $d.ContainsKey($key)) { return $false }
        $v = $d[$key]
        if ($v -eq $null -or $v.IsNull) { return $false }
        return [bool]$v.AsBoolean
    } catch { return $false }
}
function Test-DriveReady([string]$path) {
    try {
        $root = [System.IO.Path]::GetPathRoot($path)
        if ([string]::IsNullOrWhiteSpace($root) -or $root.Length -lt 3) { return $true }
        $d = New-Object System.IO.DriveInfo $root
        return $d.IsReady
    } catch { return $true }
}
function Resolve-CoverPath([string]$raw) {
    if ([string]::IsNullOrWhiteSpace($raw)) { return '' }
    if ($raw -like 'http://*' -or $raw -like 'https://*') { return '' }
    try { if (Test-Path -LiteralPath $raw) { return $raw } } catch { }
    try {
        $p = Join-Path $script:LibraryDir $raw
        if (Test-Path -LiteralPath $p) { return $p }
    } catch { }
    try {
        $filesRoot = Join-Path $script:LibraryDir 'files'
        if (Test-Path $filesRoot) {
            $hit = Get-ChildItem $filesRoot -Recurse -File -Filter ($raw + '.*') -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($hit) { return $hit.FullName }
        }
    } catch { }
    return ''
}
function Pick-PlayAction($actions) {
    $candidates = @($actions | Where-Object { ($_.Type -eq 0 -or $_.Type -eq 1) -and (-not [string]::IsNullOrWhiteSpace($_.Path)) })
    if ($candidates.Count -eq 0) { return $null }
    $play = @($candidates | Where-Object { $_.IsPlay })
    if ($play.Count -gt 0) { return $play[0] }
    $manual = @($candidates | Where-Object { -not $_.Managed })
    if ($manual.Count -gt 0) { return $manual[0] }
    return $candidates[0]
}
# 商店游戏启动动作推导（Playnite 库插件的 PlayAction 不落库，运行时动态提供）
function Get-FallbackAction($pluginId, $gameId) {
    if ([string]::IsNullOrWhiteSpace($pluginId) -or [string]::IsNullOrWhiteSpace($gameId)) { return $null }
    try {
        if ($pluginId -ieq 'cb91dfc9-b977-43bf-8e70-55f46e410fab') {
            if ($gameId -match '^\d+$') {
                return @{ Type = 1; Path = "steam://rungameid/$gameId"; Args = ''; WorkDir = ''; Managed = $true; IsPlay = $true }
            }
        } elseif ($pluginId -ieq '00000002-dbd1-46c6-b5d0-b1ba559d10e4') {
            return @{ Type = 1; Path = "com.epicgames.launcher://apps/${gameId}?action=launch&silent=true"; Args = ''; WorkDir = ''; Managed = $true; IsPlay = $true }
        }
    } catch { }
    return $null
}

function Read-PlayniteGames {
    if (-not ('LiteDB.LiteDatabase' -as [type])) {
        Add-Type -Path (Join-Path $script:PlayniteDir 'LiteDB.dll')
    }
    $db = New-Object LiteDB.LiteDatabase -ArgumentList ("Filename=$script:DbPath;ReadOnly=true")
    try {
        $col = $db.GetCollection('Game')
        $docs = $col.FindAll()
        $list = @()
        foreach ($d in $docs) {
            try {
                $id = Get-BsonId $d
                $name = Get-BsonString $d 'Name'
                if ([string]::IsNullOrEmpty($id) -or [string]::IsNullOrEmpty($name)) { continue }
                if (Get-BsonBool $d 'Hidden') { continue }
                $pluginId = Get-BsonString $d 'PluginId'
                $gameId = Get-BsonString $d 'GameId'
                $actions = @()
                if ($d.ContainsKey('GameActions') -and -not $d['GameActions'].IsNull) {
                    foreach ($a in $d['GameActions']) {
                        try {
                            if ($a -eq $null -or $a.IsNull) { continue }
                            $t = -1
                            try { if ($a.ContainsKey('Type') -and -not $a['Type'].IsNull) { $t = [int]$a['Type'].AsInt32 } } catch { }
                            $actions += @{
                                Type    = $t
                                Path    = (Get-BsonString $a 'Path')
                                Args    = (Get-BsonString $a 'Arguments')
                                WorkDir = (Get-BsonString $a 'WorkingDir')
                                Managed = (Get-BsonBool $a 'IsManagedByPlugin')
                                IsPlay  = (Get-BsonBool $a 'IsPlayAction')
                            }
                        } catch { }
                    }
                }
                $m = @{
                    Id          = $id
                    Name        = $name
                    Installed   = (Get-BsonBool $d 'IsInstalled')
                    SortingName = (Get-BsonString $d 'SortingName')
                    InstallDir  = (Get-BsonString $d 'InstallDirectory')
                    CoverRaw    = (Get-BsonString $d 'CoverImage')
                    Cover       = ''
                    Action      = (Pick-PlayAction $actions)
                    PluginId    = $pluginId
                    GameId      = $gameId
                }
                if ($m.Action -eq $null) { $m.Action = Get-FallbackAction $pluginId $gameId }
                if ([string]::IsNullOrWhiteSpace($m.SortingName)) { $m.SortKey = $m.Name } else { $m.SortKey = $m.SortingName }
                $list += $m
            } catch { Write-Log "解析游戏文档失败: $_" }
        }
        return $list
    } finally {
        $db.Dispose()
    }
}
function Save-GamesCache($games) {
    try {
        @{ UpdatedAt = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); Games = $games } |
            ConvertTo-Json -Depth 6 | Set-Content -Path $script:CachePath -Encoding UTF8
    } catch { Write-Log "缓存保存失败: $_" }
}
function Read-GamesCache {
    try {
        if (-not (Test-Path $script:CachePath)) { return $null }
        $j = Get-Content $script:CachePath -Raw -Encoding UTF8 | ConvertFrom-Json
        $list = @()
        foreach ($g in $j.Games) {
            $a = $null
            if ($g.Action) {
                $a = @{ Type = [int]$g.Action.Type; Path = [string]$g.Action.Path; Args = [string]$g.Action.Args; WorkDir = [string]$g.Action.WorkDir; Managed = [bool]$g.Action.Managed; IsPlay = [bool]$g.Action.IsPlay }
            }
            $sn = [string]$g.SortingName
            $m = @{
                Id = [string]$g.Id; Name = [string]$g.Name; Installed = [bool]$g.Installed
                SortingName = $sn; InstallDir = [string]$g.InstallDir
                CoverRaw = [string]$g.CoverRaw; Cover = [string]$g.Cover
                PluginId = [string]$g.PluginId; GameId = [string]$g.GameId
                Action = $a
            }
            if ($a -eq $null -and -not [string]::IsNullOrEmpty($m.PluginId)) { $m.Action = Get-FallbackAction $m.PluginId $m.GameId }
            if ([string]::IsNullOrWhiteSpace($sn)) { $m.SortKey = $m.Name } else { $m.SortKey = $sn }
            $list += $m
        }
        return $list
    } catch { Write-Log "缓存读取失败: $_"; return $null }
}

# ---------------- 加载数据（实时 -> 缓存 兜底） ----------------
$script:DataLive = $false
$script:DataTime = ''
$script:Models = $null
try {
    $script:Models = Read-PlayniteGames
    if ($script:Models -and $script:Models.Count -gt 0) {
        $script:DataLive = $true
        $script:DataTime = Get-Date -Format 'HH:mm'
        Save-GamesCache $script:Models
    }
} catch {
    Write-Log "实时读取失败（Playnite 运行中会锁定数据库）: $_"
}
if (-not $script:Models -or $script:Models.Count -eq 0) {
    $script:Models = Read-GamesCache
    if ($script:Models -and $script:Models.Count -gt 0) {
        $j = Get-Content $script:CachePath -Raw -Encoding UTF8 | ConvertFrom-Json
        $script:DataTime = [string]$j.UpdatedAt
    }
}
if ($script:Models -eq $null) { $script:Models = @() }
foreach ($m in $script:Models) {
    if ([string]::IsNullOrEmpty($m.Cover) -and -not [string]::IsNullOrEmpty($m.CoverRaw)) {
        $m.Cover = Resolve-CoverPath $m.CoverRaw
    }
    if (-not $m.Installed) { $m.State = 'notinstalled' }
    elseif (($m.Action -and $m.Action.Type -eq 0) -and -not (Test-DriveReady $m.Action.Path)) { $m.State = 'offline' }
    else { $m.State = 'ok' }
}
Write-Log ("数据加载完成: {0} 款游戏, Live={1}" -f $script:Models.Count, $script:DataLive)

# ---------------- WPF / Win32 加载 ----------------
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml

if (-not ('GlassNative' -as [type])) {
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public static class GlassNative
{
    [StructLayout(LayoutKind.Sequential)]
    public struct ACCENT_POLICY { public int AccentState; public int AccentFlags; public uint GradientColor; public int AnimationId; }
    [StructLayout(LayoutKind.Sequential)]
    public struct WINCOMPATTRDATA { public int Attribute; public int DataSize; public IntPtr Data; }
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X; public int Y; }

    [DllImport("user32.dll")]
    public static extern bool GetCursorPos(out POINT p);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr FindWindow(string cls, string win);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string win);
    [DllImport("user32.dll")]
    public static extern int SendMessageTimeout(IntPtr hwnd, uint msg, IntPtr wparam, IntPtr lparam, uint flags, uint timeout, out UIntPtr result);
    [DllImport("user32.dll")]
    public static extern IntPtr SetParent(IntPtr child, IntPtr newParent);
    [DllImport("user32.dll")]
    public static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")]
    public static extern int GetWindowLong(IntPtr hwnd, int index);
    [DllImport("user32.dll")]
    public static extern int SetWindowLong(IntPtr hwnd, int index, int value);
    [DllImport("user32.dll")]
    public static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);
    [DllImport("user32.dll")]
    public static extern bool SetWindowCompositionAttribute(IntPtr hwnd, ref WINCOMPATTRDATA data);
}
"@
}

if (-not ('GlassGuard' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
public class GlassGuard {
    public delegate bool EnumChildProc(IntPtr hwnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr h, uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string win);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumChildProc callback, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr hwnd, StringBuilder className, int maxCount);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint processId);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hwnd, int command);

    public static IntPtr FindWallpaperWindow(IntPtr parent, IntPtr self) {
        IntPtr found = IntPtr.Zero;
        EnumChildWindows(parent, delegate(IntPtr h, IntPtr l) {
            if (h == self) return true;
            StringBuilder buffer = new StringBuilder(256);
            GetClassName(h, buffer, buffer.Capacity);
            string cls = buffer.ToString();
            string process = "";
            try {
                uint pid;
                GetWindowThreadProcessId(h, out pid);
                if (pid != 0) process = Process.GetProcessById((int)pid).ProcessName;
            } catch { }
            bool match = cls.IndexOf("WPEDesktop", StringComparison.OrdinalIgnoreCase) >= 0
                || cls.IndexOf("WPELiveWallpaper", StringComparison.OrdinalIgnoreCase) >= 0
                || process.StartsWith("wallpaper", StringComparison.OrdinalIgnoreCase);
            if (match) found = h;
            return true;
        }, IntPtr.Zero);
        return found;
    }
}
"@
}
function Get-WorkerWLayers {
    $iconW = [IntPtr]::Zero; $wallW = [IntPtr]::Zero
    $h = [GlassNative]::FindWindowEx([IntPtr]::Zero, [IntPtr]::Zero, 'WorkerW', $null)
    while ($h -ne [IntPtr]::Zero) {
        $sv = [GlassNative]::FindWindowEx($h, [IntPtr]::Zero, 'SHELLDLL_DefView', $null)
        if ($sv -ne [IntPtr]::Zero) { $iconW = $h }
        elseif ($iconW -ne [IntPtr]::Zero -and $wallW -eq [IntPtr]::Zero) { $wallW = $h }
        $h = [GlassNative]::FindWindowEx([IntPtr]::Zero, $h, 'WorkerW', $null)
    }
    return @([IntPtr]$iconW, [IntPtr]$wallW)
}
function Set-AboveWallpaperEngine([IntPtr]$hwnd, [IntPtr]$parent, [switch]$VerboseLog) {
    try {
        if ($hwnd -eq [IntPtr]::Zero -or -not [GlassGuard]::IsWindow($hwnd)) { return }
        if ($parent -eq [IntPtr]::Zero) {
            $parent = [GlassGuard]::GetAncestor($hwnd, 1) # GA_PARENT，不把 Owner 误认为桌面父层
            if ($parent -eq [IntPtr]::Zero) { return }
        }
        # 类名可能随 Wallpaper Engine 版本变化，同时按子窗口类名和进程名枚举。
        $wpe = [GlassGuard]::FindWallpaperWindow($parent, $hwnd)
        if ($wpe -eq [IntPtr]::Zero) { $wpe = [GlassGuard]::FindWindowEx($parent, [IntPtr]::Zero, 'WPEDesktopDX11Window', $null) }
        if ($wpe -eq [IntPtr]::Zero) { $wpe = [GlassGuard]::FindWindowEx($parent, [IntPtr]::Zero, $null, 'WPELiveWallpaper') }
        if ($wpe -ne [IntPtr]::Zero -and $wpe -ne $hwnd) {
            # hWndInsertAfter 是“位于本窗口之前”的窗口；传 WPE 反而会把组件压到壁纸下。
            # 当前 WorkerW 与图标层分离，因此 HWND_TOP 只提升同层兄弟窗口，不会盖住桌面图标。
            [void][GlassGuard]::SetWindowPos($hwnd, [IntPtr]::Zero, 0, 0, 0, 0, 0x13)
            if ($VerboseLog) { Write-Log ("已提升至 WorkerW 顶层，位于动态壁纸之上 (WPE=0x{0})" -f $wpe.ToString('X')) }
        }
    } catch { Write-Log "壁纸层级调整失败: $_" }
}
function Pin-WindowToDesktop([IntPtr]$hwnd) {
    try {
        $layers = Get-WorkerWLayers
        $iconW = $layers[0]; $wallW = $layers[1]
        # 壁纸层 WorkerW 不存在时才向 Progman 发 0x052C（避免重复运行不断生成新 WorkerW）
        if ($wallW -eq [IntPtr]::Zero) {
            $progman = [GlassNative]::FindWindow('Progman', $null)
            if ($progman -ne [IntPtr]::Zero) {
                $res = [UIntPtr]::Zero
                [GlassNative]::SendMessageTimeout($progman, 0x052C, [IntPtr]::Zero, [IntPtr]::Zero, 0, 1000, [ref]$res) | Out-Null
                $layers = Get-WorkerWLayers
                $iconW = [IntPtr]$layers[0]; $wallW = [IntPtr]$layers[1]
            }
        }
        $target = if ($wallW -ne [IntPtr]::Zero) { $wallW } elseif ($iconW -ne [IntPtr]::Zero) { $iconW } else { [IntPtr]::Zero }
        if ($target -eq [IntPtr]::Zero) { Write-Log '钉入桌面失败: 未找到 WorkerW'; return $false }
        # Wallpaper Engine 的 DirectX 子窗口与 WPF 透明子窗口不兼容，钉入后会被截获/覆盖。
        # 在实际 SetParent 前检测，直接降级为普通无任务栏窗口，避免出现“存在但不可见”。
        if ($wallW -ne [IntPtr]::Zero) {
            $wpe = [GlassGuard]::FindWallpaperWindow($wallW, $hwnd)
            if ($wpe -ne [IntPtr]::Zero) {
                # 不使用 SetParent 或 WorkerW Owner（两者在当前 WPE 环境都会导致不可见）。
                # 普通 WS_EX_TOOLWINDOW 窗口在桌面显示于壁纸之上，且可被其他应用正常覆盖。
                Write-Log ("检测到 Wallpaper Engine (WPE=0x{0})，使用非置顶桌面窗口模式" -f $wpe.ToString('X'))
                return $false
            }
        }
        [GlassNative]::SetParent($hwnd, $target) | Out-Null
        Set-AboveWallpaperEngine $hwnd $target -VerboseLog
        Write-Log ("已钉入桌面层 (WorkerW=0x{0})" -f $target.ToString('X'))
        return $true
    } catch { Write-Log "钉入桌面失败: $_"; return $false }
}
function Enable-Glass([IntPtr]$hwnd) {
    try {
        $accent = New-Object 'GlassNative+ACCENT_POLICY'
        $accent.AccentState = 3
        $accent.AccentFlags = 0
        $accent.GradientColor = 0
        $accent.AnimationId = 0
        $size = [System.Runtime.InteropServices.Marshal]::SizeOf([type]'GlassNative+ACCENT_POLICY')
        $ptr = [System.Runtime.InteropServices.Marshal]::AllocHGlobal($size)
        try {
            [System.Runtime.InteropServices.Marshal]::StructureToPtr($accent, $ptr, $false)
            $data = New-Object 'GlassNative+WINCOMPATTRDATA'
            $data.Attribute = 19
            $data.DataSize = $size
            $data.Data = $ptr
            $ok = [GlassNative]::SetWindowCompositionAttribute($hwnd, [ref]$data)
            Write-Log "玻璃模糊应用: $ok"
            return $ok
        } finally { [System.Runtime.InteropServices.Marshal]::FreeHGlobal($ptr) }
    } catch { Write-Log "玻璃模糊失败: $_"; return $false }
}
function Set-WidgetExStyle([IntPtr]$hwnd) {
    try {
        $ex = [GlassNative]::GetWindowLong($hwnd, -20)
        # WS_EX_TOOLWINDOW + WS_EX_NOACTIVATE：不占任务栏，也不因恢复窗口抢焦点。
        [GlassNative]::SetWindowLong($hwnd, -20, ($ex -bor 0x80 -bor 0x08000000)) | Out-Null
    } catch { Write-Log "EXSTYLE 失败: $_" }
}

function Protect-WidgetWindow {
    if ($script:UserHidden -or -not $script:HasShown) { return }
    try {
        $hwnd = $script:Hwnd
        if ($hwnd -eq $null -or $hwnd -eq [IntPtr]::Zero -or -not [GlassGuard]::IsWindow($hwnd)) { return }
        # Win+D 可能最小化普通顶层窗口；只在非用户主动隐藏时恢复。
        if ([GlassGuard]::IsIconic($hwnd)) {
            $win.WindowState = [System.Windows.WindowState]::Normal
            [void][GlassGuard]::ShowWindow($hwnd, 9) # SW_RESTORE
        }
        if (-not [GlassGuard]::IsWindowVisible($hwnd)) {
            $win.Show()
            [void][GlassGuard]::ShowWindow($hwnd, 8) # SW_SHOWNA
        }
        if ($script:IsPinned) {
            if ([GlassGuard]::GetAncestor($hwnd, 1) -eq [IntPtr]::Zero) {
                $script:IsPinned = Pin-WindowToDesktop $hwnd
            }
            if ($script:IsPinned) { Set-AboveWallpaperEngine $hwnd ([IntPtr]::Zero) }
        } else {
            # 非置顶模式：不得周期性 HWND_TOPMOST/TOP，否则会重新遮挡其他应用。
        }
    } catch { Write-Log "窗口可见性守卫失败: $_" }
}

# ---------------- 主题 / 画刷 ----------------
function Get-IsDarkMode {
    try {
        $v = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction Stop
        return ($v.AppsUseLightTheme -eq 0)
    } catch { return $false }
}
$script:Dark = Get-IsDarkMode
function New-Brush([byte]$a, [byte]$r, [byte]$g, [byte]$b) {
    $br = New-Object System.Windows.Media.SolidColorBrush
    $br.Color = [System.Windows.Media.Color]::FromArgb($a, $r, $g, $b)
    $br.Freeze()
    return $br
}
if ($script:Dark) {
    $script:FgBrush     = New-Brush 242 242 245 247
    $script:FgMuted     = New-Brush 170 190 192 200
    $script:PanelBrush  = New-Brush ([byte][int](255 * $script:Settings.Tint)) 20 21 27
    $script:PanelBorder = New-Brush 90 255 255 255
    $script:CardBrush   = New-Brush 60 255 255 255
    $script:CardBorder  = New-Brush 60 255 255 255
    $script:CardHover   = New-Brush 110 255 255 255
} else {
    $script:FgBrush     = New-Brush 230 30 32 38
    $script:FgMuted     = New-Brush 160 70 74 82
    $script:PanelBrush  = New-Brush ([byte][int](255 * $script:Settings.Tint)) 250 250 252
    $script:PanelBorder = New-Brush 120 255 255 255
    $script:CardBrush   = New-Brush 120 255 255 255
    $script:CardBorder  = New-Brush 110 255 255 255
    $script:CardHover   = New-Brush 190 255 255 255
}
$script:DotOk    = New-Brush 255 46 204 113
$script:DotWarn  = New-Brush 255 240 180 41
$script:DotGray  = New-Brush 255 154 160 166
$script:HintBrush= New-Brush 40 255 255 255

# ---------------- 构建窗口 ----------------
$script:Metrics = Get-CardMetrics
$script:Pad = 12
$script:HeaderH = 34
$script:UserHidden = $false
$script:HasShown = $false
$script:IsPinned = $false
$script:Hwnd = [IntPtr]::Zero

$win = New-Object System.Windows.Window
$win.WindowStyle = 'None'
$win.AllowsTransparency = $true
$win.Background = [System.Windows.Media.Brushes]::Transparent
$win.ShowInTaskbar = $false
$win.ShowActivated = $false
$win.ResizeMode = 'NoResize'
$win.Title = 'GlassDeck'
$win.UseLayoutRounding = $true
$win.MinWidth = 180
$win.MinHeight = 96

$rootBorder = New-Object System.Windows.Controls.Border
$rootBorder.CornerRadius = New-Object System.Windows.CornerRadius 22
$rootBorder.BorderThickness = New-Object System.Windows.Thickness 1
$rootBorder.Background = $script:PanelBrush
$rootBorder.BorderBrush = $script:PanelBorder
$rootBorder.Padding = New-Object System.Windows.Thickness 14
$win.Content = $rootBorder

$rootGrid = New-Object System.Windows.Controls.Grid
$r0 = New-Object System.Windows.Controls.RowDefinition; $r0.Height = 'Auto'
$r1 = New-Object System.Windows.Controls.RowDefinition; $r1.Height = '*'
$rootGrid.RowDefinitions.Add($r0); $rootGrid.RowDefinitions.Add($r1)
$rootBorder.Child = $rootGrid

# 头部：标题 + 数据状态 + 两个按钮（刷新 / 菜单）
$header = New-Object System.Windows.Controls.Grid
$header.Height = $script:HeaderH
$header.Margin = New-Object System.Windows.Thickness 0, 0, 0, 8
[void]$rootGrid.Children.Add($header)
[System.Windows.Controls.Grid]::SetRow($header, 0)

$htitle = New-Object System.Windows.Controls.TextBlock
$htitle.Text = 'GlassDeck · 游戏台'
$htitle.FontSize = 13
$htitle.Foreground = $script:FgBrush
$htitle.VerticalAlignment = 'Center'
[void]$header.Children.Add($htitle)

$hstatus = New-Object System.Windows.Controls.TextBlock
$hstatus.FontSize = 11
$hstatus.Foreground = $script:FgMuted
$hstatus.VerticalAlignment = 'Center'
$hstatus.Margin = New-Object System.Windows.Thickness 10, 0, 0, 0
if ($script:DataLive) { $hstatus.Text = "实时数据 $script:DataTime" } else { $hstatus.Text = "缓存数据 $script:DataTime（关闭 Playnite 后右键刷新）" }
$hc = $hstatus; $header.Children.Add($hc)
[System.Windows.Controls.Grid]::SetColumn($hc, 1)

$hcol0 = New-Object System.Windows.Controls.ColumnDefinition; $hcol0.Width = 'Auto'
$hcol1 = New-Object System.Windows.Controls.ColumnDefinition; $hcol1.Width = '*'
$hcol2 = New-Object System.Windows.Controls.ColumnDefinition; $hcol2.Width = 'Auto'
$hcol3 = New-Object System.Windows.Controls.ColumnDefinition; $hcol3.Width = 'Auto'
$hcol4 = New-Object System.Windows.Controls.ColumnDefinition; $hcol4.Width = 'Auto'
$hcol5 = New-Object System.Windows.Controls.ColumnDefinition; $hcol5.Width = 'Auto'
[void]$header.ColumnDefinitions.Add($hcol0); [void]$header.ColumnDefinitions.Add($hcol1)
[void]$header.ColumnDefinitions.Add($hcol2); [void]$header.ColumnDefinitions.Add($hcol3)
[void]$header.ColumnDefinitions.Add($hcol4); [void]$header.ColumnDefinitions.Add($hcol5)
[System.Windows.Controls.Grid]::SetColumn($htitle, 0)

$hbtnCollapse = New-Object System.Windows.Controls.TextBlock
$hbtnCollapse.Text = [string][char]0x2261
$hbtnCollapse.FontFamily = New-Object System.Windows.Media.FontFamily 'Segoe UI'
$hbtnCollapse.FontSize = 18
$hbtnCollapse.Foreground = $script:FgMuted
$hbtnCollapse.VerticalAlignment = 'Center'
$hbtnCollapse.Margin = New-Object System.Windows.Thickness 0, 0, 12, 0
$hbtnCollapse.Cursor = 'Hand'
$hbtnCollapse.ToolTip = '收缩为单列小图标 / 展开'
[void]$header.Children.Add($hbtnCollapse)
[System.Windows.Controls.Grid]::SetColumn($hbtnCollapse, 2)

$hbtnRefresh = New-Object System.Windows.Controls.TextBlock
$hbtnRefresh.Text = [string][char]0xE72C
$hbtnRefresh.FontFamily = New-Object System.Windows.Media.FontFamily 'Segoe MDL2 Assets'
$hbtnRefresh.FontSize = 14
$hbtnRefresh.Foreground = $script:FgMuted
$hbtnRefresh.VerticalAlignment = 'Center'
$hbtnRefresh.Margin = New-Object System.Windows.Thickness 0, 0, 12, 0
$hbtnRefresh.Cursor = 'Hand'
[void]$header.Children.Add($hbtnRefresh)
[System.Windows.Controls.Grid]::SetColumn($hbtnRefresh, 3)

$hbtnHide = New-Object System.Windows.Controls.TextBlock
$hbtnHide.Text = [string][char]0x2014
$hbtnHide.FontFamily = New-Object System.Windows.Media.FontFamily 'Segoe UI'
$hbtnHide.FontSize = 16
$hbtnHide.Foreground = $script:FgMuted
$hbtnHide.VerticalAlignment = 'Center'
$hbtnHide.Margin = New-Object System.Windows.Thickness 0, 0, 12, 0
$hbtnHide.Cursor = 'Hand'
$hbtnHide.ToolTip = '隐藏组件（双击托盘图标或从开始菜单恢复）'
[void]$header.Children.Add($hbtnHide)
[System.Windows.Controls.Grid]::SetColumn($hbtnHide, 4)

$hbtnMenu = New-Object System.Windows.Controls.TextBlock
$hbtnMenu.Text = [string][char]0xE713
$hbtnMenu.FontFamily = New-Object System.Windows.Media.FontFamily 'Segoe MDL2 Assets'
$hbtnMenu.FontSize = 14
$hbtnMenu.Foreground = $script:FgMuted
$hbtnMenu.VerticalAlignment = 'Center'
$hbtnMenu.Cursor = 'Hand'
[void]$header.Children.Add($hbtnMenu)
[System.Windows.Controls.Grid]::SetColumn($hbtnMenu, 5)

# 卡片画布
$scroll = New-Object System.Windows.Controls.ScrollViewer
$scroll.VerticalScrollBarVisibility = 'Auto'
$scroll.HorizontalScrollBarVisibility = 'Disabled'
[void]$rootGrid.Children.Add($scroll)
[System.Windows.Controls.Grid]::SetRow($scroll, 1)

$script:Canvas = New-Object System.Windows.Controls.Canvas
$scroll.Content = $script:Canvas

# 液态玻璃滚动条：真正 4px 细条、贴右缘、跟随明暗主题配色、半隐藏、悬停显形
try {
    if ($script:Dark) { $sbTrack = '#22FFFFFF'; $sbThumb = '#59FFFFFF' } else { $sbTrack = '#14000000'; $sbThumb = '#59000000' }
    $sbXaml = @"
<ResourceDictionary xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
  <Style x:Key="GlassScrollBar" TargetType="ScrollBar">
    <Setter Property="Width" Value="4"/>
    <Setter Property="HorizontalAlignment" Value="Right"/>
    <Setter Property="Margin" Value="0,4,-14,10"/>
    <Setter Property="Background" Value="Transparent"/>
    <Setter Property="Opacity" Value="0.45"/>
    <Setter Property="Template">
      <Setter.Value>
        <ControlTemplate TargetType="ScrollBar">
          <Grid Background="Transparent" Margin="-14,0,0,0">
            <Border Width="4" HorizontalAlignment="Right" CornerRadius="2" Background="$sbTrack"/>
            <Track x:Name="PART_Track" IsDirectionReversed="True">
              <Track.DecreaseRepeatButton>
                <RepeatButton Command="ScrollBar.PageUpCommand" Focusable="False">
                  <RepeatButton.Template>
                    <ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate>
                  </RepeatButton.Template>
                </RepeatButton>
              </Track.DecreaseRepeatButton>
              <Track.IncreaseRepeatButton>
                <RepeatButton Command="ScrollBar.PageDownCommand" Focusable="False">
                  <RepeatButton.Template>
                    <ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate>
                  </RepeatButton.Template>
                </RepeatButton>
              </Track.IncreaseRepeatButton>
              <Track.Thumb>
                <Thumb Focusable="False">
                  <Thumb.Template>
                    <ControlTemplate TargetType="Thumb">
                      <Border Width="4" HorizontalAlignment="Right" CornerRadius="2" Background="$sbThumb"/>
                    </ControlTemplate>
                  </Thumb.Template>
                </Thumb>
              </Track.Thumb>
            </Track>
          </Grid>
        </ControlTemplate>
      </Setter.Value>
    </Setter>
    <Style.Triggers>
      <Trigger Property="IsMouseOver" Value="True">
        <Setter Property="Opacity" Value="1"/>
      </Trigger>
    </Style.Triggers>
  </Style>
  <Style x:Key="GlassScrollViewer" TargetType="ScrollViewer">
    <Setter Property="Template">
      <Setter.Value>
        <ControlTemplate TargetType="ScrollViewer">
          <Grid Background="{TemplateBinding Background}">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Grid.RowDefinitions>
              <RowDefinition Height="*"/>
              <RowDefinition Height="Auto"/>
            </Grid.RowDefinitions>
            <ScrollContentPresenter Grid.Column="0" Grid.Row="0" Margin="{TemplateBinding Padding}" CanContentScroll="{TemplateBinding CanContentScroll}" Content="{TemplateBinding Content}" ContentTemplate="{TemplateBinding ContentTemplate}"/>
            <ScrollBar Grid.Column="1" Grid.Row="0" x:Name="PART_VerticalScrollBar" Orientation="Vertical" Width="4" HorizontalAlignment="Right" Margin="0,4,-14,10" Opacity="0.45" Value="{TemplateBinding VerticalOffset}" Maximum="{TemplateBinding ScrollableHeight}" ViewportSize="{TemplateBinding ViewportHeight}" Visibility="{TemplateBinding ComputedVerticalScrollBarVisibility}" Style="{StaticResource GlassScrollBar}"/>
            <ScrollBar Grid.Column="0" Grid.Row="1" x:Name="PART_HorizontalScrollBar" Orientation="Horizontal" Value="{TemplateBinding HorizontalOffset}" Maximum="{TemplateBinding ScrollableWidth}" ViewportSize="{TemplateBinding ViewportWidth}" Visibility="{TemplateBinding ComputedHorizontalScrollBarVisibility}"/>
          </Grid>
        </ControlTemplate>
      </Setter.Value>
    </Setter>
  </Style>
</ResourceDictionary>
"@
    $sbDict = [System.Windows.Markup.XamlReader]::Parse($sbXaml)
    $script:GlassSbStyle = $sbDict['GlassScrollBar']
    # 关键：滚动条在 ScrollViewer 模板内部生成，不吃隐式样式——直接给 ScrollViewer 换模板，
    # 由模板实例化出 Width=4 的滚动条（元素属性为本地值，必定生效）
    $script:GlassScrollStyle = $sbDict['GlassScrollViewer']
    if ($script:GlassScrollStyle -ne $null) { $scroll.Style = $script:GlassScrollStyle }
} catch { Write-Log "滚动条样式加载失败: $_" }

# WPF 模板内部生成的控件不吃 Window 级隐式样式——布局完成后在可视树里找到滚动条直接套用
function Apply-GlassScrollBar {
    try {
        if ($script:GlassSbStyle -eq $null) { Write-Log '滚动条样式为空，未应用'; return }
        $script:GlassSbTemplate = $null
        foreach ($st in $script:GlassSbStyle.Setters) {
            if ($st -is [System.Windows.Setter] -and $st.Property.Name -eq 'Template') { $script:GlassSbTemplate = $st.Value }
        }
        $stack = New-Object System.Collections.Stack
        $stack.Push($win)
        $hits = 0
        while ($stack.Count -gt 0) {
            $node = $stack.Pop()
            if ($node -is [System.Windows.Controls.Primitives.ScrollBar] -and $node.Orientation -eq 'Vertical') {
                $hits++
                $before = $node.ActualWidth
                $node.Style = $script:GlassSbStyle
                $node.UpdateLayout()
                if ([math]::Abs($node.ActualWidth - 4) -gt 1) {
                    # 样式未生效时直接上本地值（本地值优先级最高，必定生效）
                    $node.Width = 4
                    $node.HorizontalAlignment = 'Right'
                    $node.Margin = New-Object System.Windows.Thickness 0, 4, -14, 10
                    if ($script:GlassSbTemplate -ne $null) { $node.Template = $script:GlassSbTemplate }
                    $node.UpdateLayout()
                }
                Write-Log ("滚动条套用 #{0}: 原宽={1:F2} → 最终={2:F2} Width属性={3} 父={4}" -f $hits, $before, $node.ActualWidth, $node.Width, [System.Windows.Media.VisualTreeHelper]::GetParent($node).GetType().Name)
            }
            $n = [System.Windows.Media.VisualTreeHelper]::GetChildrenCount($node)
            for ($i = 0; $i -lt $n; $i++) { $stack.Push([System.Windows.Media.VisualTreeHelper]::GetChild($node, $i)) }
        }
        Write-Log "滚动条样式应用完成: 共 $hits 条垂直滚动条"
    } catch { Write-Log "滚动条样式应用失败: $_" }
}

# 槽位提示框（磁吸拖拽时显示目标槽）
$script:SlotHint = New-Object System.Windows.Controls.Border
$script:SlotHint.CornerRadius = New-Object System.Windows.CornerRadius 12
$script:SlotHint.BorderBrush = New-Brush 130 255 255 255
$script:SlotHint.BorderThickness = New-Object System.Windows.Thickness 1.5
$script:SlotHint.Background = $script:HintBrush
$script:SlotHint.Visibility = 'Collapsed'
[void]$script:Canvas.Children.Add($script:SlotHint)
[System.Windows.Controls.Canvas]::SetZIndex($script:SlotHint, 500)

$script:EmptyNotice = New-Object System.Windows.Controls.TextBlock
$script:EmptyNotice.Text = '没有可显示的游戏数据 — 完全退出 Playnite 后，点击右上角刷新按钮'
$script:EmptyNotice.Foreground = $script:FgMuted
$script:EmptyNotice.FontSize = 12
$script:EmptyNotice.Margin = New-Object System.Windows.Thickness 4, 4, 4, 4
$script:EmptyNotice.Visibility = 'Collapsed'
[void]$script:Canvas.Children.Add($script:EmptyNotice)
[System.Windows.Controls.Canvas]::SetZIndex($script:EmptyNotice, 400)

$script:Cards = @{}

function Get-CoverBitmap([string]$path, [int]$decodeW) {
    try {
        $bi = New-Object System.Windows.Media.Imaging.BitmapImage
        $bi.BeginInit()
        $bi.CacheOption = 'OnLoad'
        $bi.DecodePixelWidth = $decodeW
        $bi.UriSource = New-Object System.Uri -ArgumentList $path, [System.UriKind]::Absolute
        $bi.EndInit()
        $bi.Freeze()
        return $bi
    } catch { Write-Log "封面加载失败 ${path}: $_"; return $null }
}

function New-Card([hashtable]$m) {
    $cw = [int]$script:Metrics.CardW; $ch = [int]$script:Metrics.CardH
    $covW = [int]$script:Metrics.CoverW; $covH = [int]$script:Metrics.CoverH

    $card = New-Object System.Windows.Controls.Border
    $card.CornerRadius = New-Object System.Windows.CornerRadius 12
    $card.BorderThickness = New-Object System.Windows.Thickness 1
    $card.Width = $cw; $card.Height = $ch
    $card.Background = $script:CardBrush
    $card.BorderBrush = $script:CardBorder
    $card.Cursor = 'Hand'
    $card.RenderTransformOrigin = '0.5,0.5'
    $card.Tag = $m

    $compact = [bool]$script:Metrics.Compact
    $grid = New-Object System.Windows.Controls.Grid
    if ($compact) {
        $gcol0 = New-Object System.Windows.Controls.ColumnDefinition; $gcol0.Width = 'Auto'
        $gcol1 = New-Object System.Windows.Controls.ColumnDefinition; $gcol1.Width = '*'
        [void]$grid.ColumnDefinitions.Add($gcol0)
        [void]$grid.ColumnDefinitions.Add($gcol1)
    } else {
        $grow0 = New-Object System.Windows.Controls.RowDefinition; $grow0.Height = 'Auto'
        $grow1 = New-Object System.Windows.Controls.RowDefinition; $grow1.Height = 'Auto'
        [void]$grid.RowDefinitions.Add($grow0)
        [void]$grid.RowDefinitions.Add($grow1)
    }
    $card.Child = $grid

    $cover = New-Object System.Windows.Controls.Border
    $cover.CornerRadius = New-Object System.Windows.CornerRadius $(if ($compact) { 6 } else { 9 })
    $cover.Width = $covW; $cover.Height = $covH
    if ($compact) { $cover.Margin = New-Object System.Windows.Thickness 6 } else { $cover.Margin = New-Object System.Windows.Thickness 8, 8, 8, 0 }
    $cover.Background = New-Brush 70 128 132 140
    $cover.Clip = New-Object System.Windows.Media.RectangleGeometry -ArgumentList (New-Object System.Windows.Rect -ArgumentList 0, 0, $covW, $covH), 9, 9
    [void]$grid.Children.Add($cover)
    if ($compact) { [System.Windows.Controls.Grid]::SetColumn($cover, 0) } else { [System.Windows.Controls.Grid]::SetRow($cover, 0) }

    if (-not [string]::IsNullOrEmpty($m.Cover)) {
        $bmp = Get-CoverBitmap $m.Cover ([int]($covW * 1.5))
        if ($bmp -ne $null) {
            $img = New-Object System.Windows.Controls.Image
            $img.Source = $bmp
            $img.Stretch = 'UniformToFill'
            $cover.Child = $img
        }
    }
    if ($cover.Child -eq $null) {
        $ph = New-Object System.Windows.Controls.Border
        $ph.Background = New-Brush 80 90 96 108
        $pt = New-Object System.Windows.Controls.TextBlock
        if ($m.Name.Length -gt 0) { $pt.Text = $m.Name.Substring(0, 1) }
        $pt.FontSize = $(if ($compact) { 16 } else { [int]($covW / 3) })
        $pt.Foreground = New-Brush 120 235 238 242
        $pt.HorizontalAlignment = 'Center'
        $pt.VerticalAlignment = 'Center'
        $ph.Child = $pt
        $cover.Child = $ph
    }

    $bar = New-Object System.Windows.Controls.Grid
    if ($compact) {
        $bar.Margin = New-Object System.Windows.Thickness 4, 0, 8, 0
        $bar.VerticalAlignment = 'Center'
    } else {
        $bar.Margin = New-Object System.Windows.Thickness 8, 4, 8, 4
        $bar.Height = 30
    }
    [void]$grid.Children.Add($bar)
    if ($compact) { [System.Windows.Controls.Grid]::SetColumn($bar, 1) } else { [System.Windows.Controls.Grid]::SetRow($bar, 1) }

    $dot = New-Object System.Windows.Shapes.Ellipse
    $dot.Width = 8; $dot.Height = 8
    $dot.VerticalAlignment = 'Center'
    $dot.Margin = New-Object System.Windows.Thickness 2, 0, 6, 0
    switch ($m.State) {
        'ok'           { $dot.Fill = $script:DotOk }
        'offline'      { $dot.Fill = $script:DotWarn }
        'notinstalled' { $dot.Fill = $script:DotGray }
        default        { $dot.Fill = $script:DotGray }
    }
    [void]$bar.Children.Add($dot)

    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = $m.Name
    $tb.FontSize = 12
    $tb.Foreground = $script:FgBrush
    $tb.VerticalAlignment = 'Center'
    $tb.TextTrimming = 'CharacterEllipsis'
    [void]$bar.Children.Add($tb)
    [System.Windows.Controls.Grid]::SetColumn($tb, 1)
    $bcol0 = New-Object System.Windows.Controls.ColumnDefinition; $bcol0.Width = 'Auto'
    $bcol1 = New-Object System.Windows.Controls.ColumnDefinition; $bcol1.Width = '*'
    [void]$bar.ColumnDefinitions.Add($bcol0); [void]$bar.ColumnDefinitions.Add($bcol1)
    [System.Windows.Controls.Grid]::SetColumn($dot, 0)

    $card.Add_MouseLeftButtonDown({ param($sender, $e) Invoke-CardDown $sender $e })
    $card.Add_MouseMove({ param($sender, $e) Invoke-CardMove $sender $e })
    $card.Add_MouseLeftButtonUp({ param($sender, $e) Invoke-CardUp $sender $e })
    $card.Add_MouseEnter({ param($sender, $e) $sender.BorderBrush = $script:CardHover; $sender.Background = $script:CardHover })
    $card.Add_MouseLeave({ param($sender, $e) $sender.BorderBrush = $script:CardBorder; $sender.Background = $script:CardBrush })
    $card.Add_MouseRightButtonDown({ param($sender, $e) $e.Handled = $true })

    [void]$script:Canvas.Children.Add($card)
    [System.Windows.Controls.Canvas]::SetZIndex($card, 10)
    $script:Cards[$m.Id] = $card
    return $card
}

function Build-CardMenu([hashtable]$m, $card) {
    $cm = New-Object System.Windows.Controls.ContextMenu
    $miRun = New-Object System.Windows.Controls.MenuItem
    $miRun.Header = '启动'
    $miRun.Add_Click({ param($s, $e) Start-CardLaunch $m }.GetNewClosure())
    $cm.Items.Add($miRun) | Out-Null
    if ($m.Action -and $m.Action.Type -eq 0 -and -not [string]::IsNullOrWhiteSpace($m.InstallDir)) {
        $miDir = New-Object System.Windows.Controls.MenuItem
        $miDir.Header = '打开安装目录'
        $miDir.Add_Click({ param($s, $e)
            try { Start-Process explorer.exe -ArgumentList ('"' + $m.InstallDir + '"') } catch { Write-Log "打开目录失败: $_" }
        }.GetNewClosure())
        $cm.Items.Add($miDir) | Out-Null
    }
    $miHide = New-Object System.Windows.Controls.MenuItem
    $miHide.Header = '隐藏卡片'
    $miHide.Add_Click({ param($s, $e)
        if ($script:Positions.hidden -notcontains $m.Id) { $script:Positions.hidden += $m.Id }
        Save-Positions
        $c = $script:Cards[$m.Id]
        if ($c -ne $null) { $c.Visibility = 'Collapsed' }
        Invoke-Layout
    }.GetNewClosure())
    $cm.Items.Add($miHide) | Out-Null
    $card.ContextMenu = $cm
}

# ---------------- 启动游戏 ----------------
function Show-Note([string]$msg) {
    try {
        $prevTop = $false
        if ($win -ne $null) { $prevTop = $win.Topmost; $win.Topmost = $true }
        [System.Windows.MessageBox]::Show($win, $msg, 'GlassDeck') | Out-Null
        if ($win -ne $null) { $win.Topmost = $prevTop }
    } catch {
        [System.Windows.MessageBox]::Show($msg, 'GlassDeck') | Out-Null
    }
}

function Start-CardLaunch([hashtable]$m) {
    try {
        if (-not $m.Installed) {
            Write-Log "启动中止: $($m.Name) 标记为未安装"
            Show-Note "『$($m.Name)』在 Playnite 中标记为未安装。"
            return
        }
        $a = $m.Action
        if ($a -eq $null -or [string]::IsNullOrWhiteSpace($a.Path)) {
            Write-Log "启动中止: $($m.Name) 无可用启动动作"
            if (Test-Path $script:PlayniteExe) { Start-Process $script:PlayniteExe | Out-Null }
            Show-Note "『$($m.Name)』没有可用的启动动作，已为你打开 Playnite。"
            return
        }
        if ($a.Type -eq 1) {
            Write-Log "启动(URL): $($m.Name) -> $($a.Path)"
            Start-Process $a.Path | Out-Null
            return
        }
        if ($a.Type -eq 0) {
            $exe = $a.Path
            if (-not [System.IO.Path]::IsPathRooted($exe) -and -not [string]::IsNullOrWhiteSpace($a.WorkDir)) {
                $exe = Join-Path $a.WorkDir $exe
            }
            if (-not (Test-DriveReady $exe)) {
                Write-Log "启动中止: $($m.Name) 磁盘未挂载 ($exe)"
                Show-Note "『$($m.Name)』所在磁盘当前未挂载，请先连接后重试。"
                return
            }
            if (Test-Path -LiteralPath $exe) {
                $psi = New-Object System.Diagnostics.ProcessStartInfo
                $psi.FileName = $exe
                $psi.UseShellExecute = $true
                if (-not [string]::IsNullOrWhiteSpace($a.WorkDir)) { $psi.WorkingDirectory = $a.WorkDir }
                if (-not [string]::IsNullOrWhiteSpace($a.Args)) { $psi.Arguments = $a.Args }
                [System.Diagnostics.Process]::Start($psi) | Out-Null
                Write-Log "启动(文件): $($m.Name) -> $exe"
                return
            }
            Write-Log "启动中止: $($m.Name) 找不到游戏文件 ($exe)"
            Show-Note "『$($m.Name)』未找到游戏文件：`n$exe`n`n请检查安装路径是否有效。"
            return
        }
        Write-Log "启动中止: $($m.Name) 特殊动作类型 Type=$($a.Type)，转交 Playnite"
        if (Test-Path $script:PlayniteExe) { Start-Process $script:PlayniteExe | Out-Null }
        Show-Note "『$($m.Name)』需通过 Playnite 启动（模拟器或特殊动作），已打开 Playnite。"
    } catch {
        Write-Log "启动失败: $($m.Name) -> $_"
        Show-Note "启动失败：$($_.Exception.Message)"
    }
}

# ---------------- 拖拽逻辑 ----------------
$script:Drag = @{ Id = ''; Card = $null; StartX = 0; StartY = 0; OffX = 0; OffY = 0; Dragging = $false; Time = [DateTime]::Now; TargetSlot = 0 }

function Invoke-CardDown($card, $e) {
    try {
        if ($e.ChangedButton -ne [System.Windows.Input.MouseButton]::Left) { return }
        $m = $card.Tag
        $p = $e.GetPosition($script:Canvas)
        $script:Drag.Id = $m.Id
        $script:Drag.Card = $card
        $script:Drag.StartX = $p.X; $script:Drag.StartY = $p.Y
        $script:Drag.OffX = $p.X - [System.Windows.Controls.Canvas]::GetLeft($card)
        $script:Drag.OffY = $p.Y - [System.Windows.Controls.Canvas]::GetTop($card)
        $script:Drag.Dragging = $false
        $script:Drag.Time = [DateTime]::Now
        $card.CaptureMouse()
        $e.Handled = $true
    } catch { Write-Log "CardDown 失败: $_" }
}
function Invoke-CardMove($card, $e) {
    try {
        if ($script:Drag.Id -ne $card.Tag.Id) { return }
        if ([bool]$script:Settings.Collapsed) { return }
        $p = $e.GetPosition($script:Canvas)
        if (-not $script:Drag.Dragging) {
            $dx = [Math]::Abs($p.X - $script:Drag.StartX)
            $dy = [Math]::Abs($p.Y - $script:Drag.StartY)
            $held = ([DateTime]::Now - $script:Drag.Time).TotalMilliseconds -ge 150
            if (($dx -gt 6 -or $dy -gt 6) -and $held) {
                $script:Drag.Dragging = $true
                $card.Opacity = 0.85
                [System.Windows.Controls.Canvas]::SetZIndex($card, 999)
                if ($script:Settings.Mode -eq 'magnetic') { $script:SlotHint.Visibility = 'Visible' }
            } else { return }
        }
        if ($script:Settings.Mode -eq 'free') {
            $x = $p.X - $script:Drag.OffX; $y = $p.Y - $script:Drag.OffY
            $x = [Math]::Max(0, [Math]::Round($x / 8) * 8)
            $y = [Math]::Max(0, [Math]::Round($y / 8) * 8)
            [System.Windows.Controls.Canvas]::SetLeft($card, $x)
            [System.Windows.Controls.Canvas]::SetTop($card, $y)
            $script:SlotHint.Visibility = 'Collapsed'
        } else {
            $x = $p.X - $script:Drag.OffX; $y = $p.Y - $script:Drag.OffY
            [System.Windows.Controls.Canvas]::SetLeft($card, $x)
            [System.Windows.Controls.Canvas]::SetTop($card, $y)
            $cw = $script:Metrics.CardW; $ch = $script:Metrics.CardH; $gap = $script:Metrics.Gap
            $cols = [Math]::Max(2, [int]$script:Settings.Columns)
            $cx = $x + $cw / 2; $cy = $y + $ch / 2
            $col = [int][Math]::Round(($cx - $script:Pad - $cw / 2) / ($cw + $gap))
            $row = [int][Math]::Round(($cy - $script:Pad - $ch / 2) / ($ch + $gap))
            $visibleCount = @($script:Models | Where-Object { $script:Positions.hidden -notcontains $_.Id }).Count
            $maxRow = [Math]::Max(0, [int][Math]::Ceiling($visibleCount / $cols) - 1)
            if ($col -lt 0) { $col = 0 }; if ($col -gt $cols - 1) { $col = $cols - 1 }
            if ($row -lt 0) { $row = 0 }; if ($row -gt $maxRow) { $row = $maxRow }
            $slot = $row * $cols + $col
            $sx = $script:Pad + $col * ($cw + $gap)
            $sy = $script:Pad + $row * ($ch + $gap)
            [System.Windows.Controls.Canvas]::SetLeft($script:SlotHint, $sx)
            [System.Windows.Controls.Canvas]::SetTop($script:SlotHint, $sy)
            $script:SlotHint.Width = $cw; $script:SlotHint.Height = $ch
            $script:Drag.TargetSlot = $slot
        }
        $e.Handled = $true
    } catch { Write-Log "CardMove 失败: $_" }
}
function Invoke-CardUp($card, $e) {
    try {
        $card.ReleaseMouseCapture()
        $wasDragging = $script:Drag.Dragging
        $id = $card.Tag.Id
        if (-not $wasDragging) {
            Start-CardLaunch $card.Tag
            return
        }
        if ($script:Settings.Mode -eq 'free') {
            $x = [System.Windows.Controls.Canvas]::GetLeft($card)
            $y = [System.Windows.Controls.Canvas]::GetTop($card)
            $script:Positions.free[$id] = @([double]$x, [double]$y)
            if ($script:Positions.slots.ContainsKey($id)) { $script:Positions.slots.Remove($id) }
        } else {
            $slot = [int]$script:Drag.TargetSlot
            $occ = $null
            foreach ($k in @($script:Positions.slots.Keys)) {
                if ($script:Positions.slots[$k] -eq $slot -and $k -ne $id) { $occ = $k }
            }
            if ($occ -ne $null) {
                if ($script:Positions.slots.ContainsKey($id)) { $script:Positions.slots[$occ] = [int]$script:Positions.slots[$id] }
                else { $script:Positions.slots.Remove($occ) }
            }
            $script:Positions.slots[$id] = $slot
            if ($script:Positions.free.ContainsKey($id)) { $script:Positions.free.Remove($id) }
        }
        Schedule-SavePositions
        Invoke-Layout
    } catch { Write-Log "CardUp 失败: $_" }
    finally {
        $script:Drag.Id = ''; $script:Drag.Card = $null; $script:Drag.Dragging = $false
        $card.Opacity = 1
        [System.Windows.Controls.Canvas]::SetZIndex($card, 10)
        $script:SlotHint.Visibility = 'Collapsed'
    }
}

# ---------------- 布局 ----------------
$script:SaveTimer = $null
function Schedule-SavePositions {
    if ($script:SaveTimer -eq $null) {
        $script:SaveTimer = New-Object System.Windows.Threading.DispatcherTimer
        $script:SaveTimer.Interval = New-Object System.TimeSpan 0, 0, 0, 0, 500
        $script:SaveTimer.Add_Tick({ param($s, $e) $s.Stop(); Save-Positions })
    }
    $script:SaveTimer.Stop()
    $script:SaveTimer.Start()
}
function Invoke-Layout {
    try {
        $collapsed = [bool]$script:Settings.Collapsed
        $cw = [int]$script:Metrics.CardW; $ch = [int]$script:Metrics.CardH; $gap = [int]$script:Metrics.Gap
        $cols = $(if ($collapsed) { 1 } else { [Math]::Max(2, [int]$script:Settings.Columns) })
        $script:Models = @($script:Models | Sort-Object -Property { $_.SortKey })
        $visible = @($script:Models | Where-Object { $script:Positions.hidden -notcontains $_.Id })

        # 修改尺寸前保存物理像素位置，避免 SetParent 后 WPF 尺寸重算把窗口移出可视区域。
        $oldRect = $null
        $hwnd = $script:Hwnd
        if ($script:HasShown -and $hwnd -ne [IntPtr]::Zero -and [GlassGuard]::IsWindow($hwnd)) {
            $rect = New-Object 'GlassNative+RECT'
            if ([GlassNative]::GetWindowRect($hwnd, [ref]$rect)) { $oldRect = $rect }
        }

        $used = @{}
        foreach ($k in @($script:Positions.slots.Keys)) { $used[[int]$script:Positions.slots[$k]] = $k }
        $nextFree = 0
        $index = 0

        foreach ($m in $visible) {
            $card = $script:Cards[$m.Id]
            if ($card -eq $null) { continue }
            $card.Visibility = 'Visible'
            [System.Windows.Controls.Canvas]::SetZIndex($card, 10)
            if ($collapsed) {
                # 单列只是视图状态，不改写展开模式的磁吸槽位或自由坐标。
                [System.Windows.Controls.Canvas]::SetLeft($card, $script:Pad)
                [System.Windows.Controls.Canvas]::SetTop($card, $script:Pad + $index * ($ch + $gap))
                $index++
            } elseif ($script:Settings.Mode -eq 'magnetic') {
                if (-not $script:Positions.slots.ContainsKey($m.Id)) {
                    while ($used.ContainsKey($nextFree)) { $nextFree++ }
                    $script:Positions.slots[$m.Id] = $nextFree
                    $used[$nextFree] = $m.Id
                }
                $slot = [int]$script:Positions.slots[$m.Id]
                $col = $slot % $cols; $row = [int][Math]::Floor($slot / $cols)
                [System.Windows.Controls.Canvas]::SetLeft($card, $script:Pad + $col * ($cw + $gap))
                [System.Windows.Controls.Canvas]::SetTop($card, $script:Pad + $row * ($ch + $gap))
            } else {
                if ($script:Positions.free.ContainsKey($m.Id)) {
                    [System.Windows.Controls.Canvas]::SetLeft($card, [double]$script:Positions.free[$m.Id][0])
                    [System.Windows.Controls.Canvas]::SetTop($card, [double]$script:Positions.free[$m.Id][1])
                } else {
                    while ($used.ContainsKey($nextFree)) { $nextFree++ }
                    $used[$nextFree] = $m.Id
                    $col = $nextFree % $cols; $row = [int][Math]::Floor($nextFree / $cols)
                    $x = $script:Pad + $col * ($cw + $gap); $y = $script:Pad + $row * ($ch + $gap)
                    [System.Windows.Controls.Canvas]::SetLeft($card, $x)
                    [System.Windows.Controls.Canvas]::SetTop($card, $y)
                    $script:Positions.free[$m.Id] = @([double]$x, [double]$y)
                }
            }
        }
        if (-not $collapsed) { Schedule-SavePositions }

        $count = $visible.Count
        $rows = [Math]::Max(1, [int][Math]::Ceiling($count / $cols))
        $canvasW = [Math]::Max(1, $script:Pad * 2 + $cols * $cw + ($cols - 1) * $gap)
        $canvasH = [Math]::Max(1, $script:Pad * 2 + $rows * $ch + ($rows - 1) * $gap)
        $script:Canvas.Width = $canvasW
        $script:Canvas.Height = $canvasH
        $script:EmptyNotice.Visibility = $(if ($count -eq 0) { 'Visible' } else { 'Collapsed' })

        $wa = [System.Windows.SystemParameters]::WorkArea
        $winW = [Math]::Max(180, $canvasW + 30)
        $winH = [Math]::Max(96, $canvasH + $script:HeaderH + 8 + 30)
        if ($winH -gt $wa.Height * 0.92) { $winH = [Math]::Floor($wa.Height * 0.92) }
        if ($winW -gt $wa.Width * 0.92) { $winW = [Math]::Floor($wa.Width * 0.92) }
        $win.Width = $winW
        $win.Height = $winH
        $win.UpdateLayout()

        $hstatus.Visibility = $(if ($collapsed) { 'Collapsed' } else { 'Visible' })
        $htitle.Text = $(if ($collapsed) { 'GlassDeck' } else { 'GlassDeck · 游戏台' })
        $hbtnCollapse.ToolTip = $(if ($collapsed) { '展开游戏网格' } else { '收缩为单列小图标' })
        $rootBorder.CornerRadius = New-Object System.Windows.CornerRadius $(if ($collapsed) { 16 } else { 22 })

        if ($oldRect -ne $null) {
            # 右侧吸附：尺寸变化时保留原右边缘，让收缩/展开只向左调整。
            $dpi = [System.Windows.Media.VisualTreeHelper]::GetDpi($win)
            $waPx = [System.Windows.SystemParameters]::WorkArea
            $targetLeft = [int]($oldRect.Right - $winW * $dpi.DpiScaleX); $targetTop = [int]$oldRect.Top
            $minLeft = [int]($waPx.Left * $dpi.DpiScaleX) + 8
            $minTop = [int]($waPx.Top * $dpi.DpiScaleY) + 8
            $maxLeft = [int]($waPx.Right * $dpi.DpiScaleX) - [int]($winW * $dpi.DpiScaleX) - 8
            $maxTop = [int]($waPx.Bottom * $dpi.DpiScaleY) - [int]($winH * $dpi.DpiScaleY) - 8
            if ($maxLeft -lt $minLeft) { $maxLeft = $minLeft }
            if ($maxTop -lt $minTop) { $maxTop = $minTop }
            if ($targetLeft -lt $minLeft) { $targetLeft = $minLeft }
            if ($targetTop -lt $minTop) { $targetTop = $minTop }
            if ($targetLeft -gt $maxLeft) { $targetLeft = $maxLeft }
            if ($targetTop -gt $maxTop) { $targetTop = $maxTop }
            $script:Settings.PanelX = $targetLeft
            $script:Settings.PanelY = $targetTop
            [void][GlassNative]::SetWindowPos($hwnd, [IntPtr]::Zero, $targetLeft, $targetTop, 0, 0, 0x15)
        }
        if ($script:HasShown -and -not $script:UserHidden) { Protect-WidgetWindow }
    } catch { Write-Log "布局失败: $_" }
}

function Rebuild-Cards {
    foreach ($id in @($script:Cards.Keys)) {
        $card = $script:Cards[$id]
        $script:Canvas.Children.Remove($card)
    }
    $script:Cards.Clear()
    foreach ($m in ($script:Models | Where-Object { $script:Positions.hidden -notcontains $_.Id })) {
        $card = New-Card $m
        Build-CardMenu $m $card
    }
}

function Toggle-WidgetCollapsed {
    $script:Settings.Collapsed = -not [bool]$script:Settings.Collapsed
    $script:Metrics = Get-CardMetrics
    Rebuild-Cards
    Invoke-Layout
    Save-Settings
    Write-Log ("视图切换: Collapsed={0}, Window={1:0}x{2:0}" -f $script:Settings.Collapsed, $win.ActualWidth, $win.ActualHeight)
}

function Ensure-StartMenuShortcut {
    try {
        $lnk = Join-Path ([Environment]::GetFolderPath('Programs')) 'GlassDeck.lnk'
        $ws = New-Object -ComObject WScript.Shell
        $sc = $ws.CreateShortcut($lnk)
        $sc.TargetPath = Join-Path $PSHOME 'powershell.exe'
        $sc.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $PSCommandPath + '" -Show'
        $sc.WorkingDirectory = Split-Path -Parent $PSCommandPath
        $sc.WindowStyle = 7
        $sc.Description = '显示 GlassDeck 桌面游戏组件'
        $sc.IconLocation = (Join-Path $PSHOME 'powershell.exe') + ',0'
        $sc.Save()
        Write-Log "开始菜单快捷方式已就绪: $lnk"
    } catch { Write-Log "开始菜单快捷方式创建失败: $_" }
}

function Initialize-TrayIcon {
    if ($script:TrayIcon -ne $null) { return }
    try {
        Add-Type -AssemblyName System.Windows.Forms, System.Drawing
        $script:TrayMenu = New-Object System.Windows.Forms.ContextMenuStrip
        $showItem = $script:TrayMenu.Items.Add('显示 GlassDeck')
        $showItem.add_Click({ param($s, $e) Show-Widget })
        $exitItem = $script:TrayMenu.Items.Add('退出 GlassDeck')
        $exitItem.add_Click({ param($s, $e) $win.Close() })
        $script:TrayIcon = New-Object System.Windows.Forms.NotifyIcon
        $script:TrayIcon.Icon = [System.Drawing.SystemIcons]::Application
        $script:TrayIcon.Text = 'GlassDeck - 双击显示'
        $script:TrayIcon.ContextMenuStrip = $script:TrayMenu
        $script:TrayIcon.add_DoubleClick({ param($s, $e) Show-Widget })
        $script:TrayIcon.Visible = $true
    } catch { Write-Log "托盘图标初始化失败: $_" }
}

function Hide-Widget {
    Save-Settings
    Save-Positions
    $script:UserHidden = $true
    $win.Hide()
    Initialize-TrayIcon
    if ($script:TrayIcon -ne $null) {
        $script:TrayIcon.ShowBalloonTip(5000, 'GlassDeck 已隐藏', '双击托盘图标，或从开始菜单再次打开 GlassDeck，即可恢复。', [System.Windows.Forms.ToolTipIcon]::Info)
    }
    Write-Log '用户主动隐藏组件；可通过托盘或开始菜单恢复'
}

function Show-Widget {
    $script:UserHidden = $false
    Initialize-TrayIcon
    if ($script:Hwnd -eq [IntPtr]::Zero) {
        $script:Hwnd = (New-Object System.Windows.Interop.WindowInteropHelper $win).Handle
    }
    $win.WindowState = [System.Windows.WindowState]::Normal
    $win.Show()
    $script:HasShown = $true
    if ($script:Hwnd -ne [IntPtr]::Zero) { [void][GlassGuard]::ShowWindow($script:Hwnd, 8) }
    Protect-WidgetWindow
    Write-Log '组件已恢复显示'
}

# ---------------- 面板右键菜单 ----------------
$script:PanelMenu = New-Object System.Windows.Controls.ContextMenu

function Set-CardSize([string]$SizeKey) {
    try {
        if (-not $script:Sizes.ContainsKey($SizeKey)) { return }
        $script:Settings.CardSize = $SizeKey
        Save-Settings
        $script:Metrics = Get-CardMetrics
        Rebuild-Cards
        Invoke-Layout
        Write-Log "卡片尺寸已切换为 $SizeKey，窗口保持可见"
    } catch {
        Write-Log "卡片尺寸切换失败: $_"
        Show-Note "卡片尺寸切换失败，已保留原窗口。"
    }
}

function Snap-WidgetRight {
    try {
        if ($script:Hwnd -eq [IntPtr]::Zero) { return }
        $dpi = [System.Windows.Media.VisualTreeHelper]::GetDpi($win)
        $wa = [System.Windows.SystemParameters]::WorkArea
        $x = [int](($wa.Right - $win.ActualWidth - 24) * $dpi.DpiScaleX)
        $y = [int](($wa.Top + 36) * $dpi.DpiScaleY)
        [void][GlassNative]::SetWindowPos($script:Hwnd, [IntPtr]::Zero, $x, $y, 0, 0, 0x15)
        $script:Settings.PanelX = $x; $script:Settings.PanelY = $y
        Save-Settings
        Write-Log "组件已吸附到屏幕右侧: X=$x Y=$y"
    } catch { Write-Log "右侧吸附失败: $_" }
}

function Build-PanelMenu {
    $script:PanelMenu.Items.Clear()

    $miRefresh = New-Object System.Windows.Controls.MenuItem
    $miRefresh.Header = '刷新数据（需先关闭 Playnite）'
    $miRefresh.Add_Click({ param($s, $e)
        try {
            $g = Read-PlayniteGames
            if ($g -and $g.Count -gt 0) {
                $script:Models = $g
                $script:DataLive = $true
                $script:DataTime = Get-Date -Format 'HH:mm'
                foreach ($m in $script:Models) {
                    if ([string]::IsNullOrEmpty($m.Cover) -and -not [string]::IsNullOrEmpty($m.CoverRaw)) { $m.Cover = Resolve-CoverPath $m.CoverRaw }
                    if (-not $m.Installed) { $m.State = 'notinstalled' }
                    elseif (($m.Action -and $m.Action.Type -eq 0) -and -not (Test-DriveReady $m.Action.Path)) { $m.State = 'offline' }
                    else { $m.State = 'ok' }
                }
                Save-GamesCache $script:Models
                Rebuild-Cards
                Invoke-Layout
                $hstatus.Text = "实时数据 $script:DataTime"
            } else {
                Show-Note '读取到 0 款游戏。'
            }
        } catch {
            Show-Note "读取失败：$($_.Exception.Message)`n`nPlaynite 正在运行时会锁定数据库，请先完全退出 Playnite 再刷新。"
        }
    })
    $script:PanelMenu.Items.Add($miRefresh) | Out-Null

    $script:PanelMenu.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null

    $miCollapse = New-Object System.Windows.Controls.MenuItem
    $miCollapse.Header = '收缩为单列小图标'
    $miCollapse.IsCheckable = $true
    $miCollapse.IsChecked = [bool]$script:Settings.Collapsed
    $miCollapse.Add_Click({ param($s, $e) Toggle-WidgetCollapsed })
    $script:PanelMenu.Items.Add($miCollapse) | Out-Null

    $miHideWidget = New-Object System.Windows.Controls.MenuItem
    $miHideWidget.Header = '隐藏组件（托盘 / 开始菜单可恢复）'
    $miHideWidget.Add_Click({ param($s, $e) Hide-Widget })
    $script:PanelMenu.Items.Add($miHideWidget) | Out-Null

    $miSnapRight = New-Object System.Windows.Controls.MenuItem
    $miSnapRight.Header = '吸附到屏幕右侧'
    $miSnapRight.Add_Click({ param($s, $e) Snap-WidgetRight })
    $script:PanelMenu.Items.Add($miSnapRight) | Out-Null

    $script:PanelMenu.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null

    $mSize = New-Object System.Windows.Controls.MenuItem
    $mSize.Header = '卡片尺寸'
    foreach ($sz in @(@('S', '小 (128px)'), @('M', '中 (180px)'), @('L', '大 (248px)'))) {
        $mi = New-Object System.Windows.Controls.MenuItem
        $mi.Header = $sz[1]
        $mi.IsCheckable = $true
        $mi.IsChecked = ($script:Settings.CardSize -eq $sz[0])
        $mi.Tag = $sz[0]
        $mi.Add_Click({ param($s, $e)
            Set-CardSize ([string]$s.Tag)
        })
        $mSize.Items.Add($mi) | Out-Null
    }
    $script:PanelMenu.Items.Add($mSize) | Out-Null

    $mCols = New-Object System.Windows.Controls.MenuItem
    $mCols.Header = '列数'
    foreach ($c in @(3, 4, 5, 6)) {
        $mi = New-Object System.Windows.Controls.MenuItem
        $mi.Header = "$c 列"
        $mi.IsCheckable = $true
        $mi.IsChecked = ([int]$script:Settings.Columns -eq $c)
        $cc = $c
        $mi.Add_Click({ param($s, $e)
            $script:Settings.Columns = $cc
            Save-Settings
            Invoke-Layout
        }.GetNewClosure())
        $mCols.Items.Add($mi) | Out-Null
    }
    $script:PanelMenu.Items.Add($mCols) | Out-Null

    $mMode = New-Object System.Windows.Controls.MenuItem
    $mMode.Header = '排列方式'
    $miMag = New-Object System.Windows.Controls.MenuItem
    $miMag.Header = '磁吸网格（拖拽换位）'
    $miMag.IsCheckable = $true
    $miMag.IsChecked = ($script:Settings.Mode -eq 'magnetic')
    $miMag.Add_Click({ param($s, $e)
        $script:Settings.Mode = 'magnetic'; Save-Settings; Invoke-Layout
    })
    $mMode.Items.Add($miMag) | Out-Null
    $miFree = New-Object System.Windows.Controls.MenuItem
    $miFree.Header = '自由摆放'
    $miFree.IsCheckable = $true
    $miFree.IsChecked = ($script:Settings.Mode -eq 'free')
    $miFree.Add_Click({ param($s, $e)
        $script:Settings.Mode = 'free'
        foreach ($m in $script:Models) {
            if (-not $script:Positions.free.ContainsKey($m.Id)) {
                $slot = 0
                if ($script:Positions.slots.ContainsKey($m.Id)) { $slot = [int]$script:Positions.slots[$m.Id] }
                $cols = [Math]::Max(2, [int]$script:Settings.Columns)
                $col = $slot % $cols; $row = [int][Math]::Floor($slot / $cols)
                $script:Positions.free[$m.Id] = @([double]($script:Pad + $col * ($script:Metrics.CardW + $script:Metrics.Gap)), [double]($script:Pad + $row * ($script:Metrics.CardH + $script:Metrics.Gap)))
            }
        }
        Save-Settings; Invoke-Layout
    })
    $mMode.Items.Add($miFree) | Out-Null
    $script:PanelMenu.Items.Add($mMode) | Out-Null

    $mTint = New-Object System.Windows.Controls.MenuItem
    $mTint.Header = '背景浓度'
    foreach ($t in @(@('淡', 0.22), @('中', 0.35), @('浓', 0.5))) {
        $mi = New-Object System.Windows.Controls.MenuItem
        $mi.Header = $t[0]
        $mi.IsCheckable = $true
        $mi.IsChecked = ([double]$script:Settings.Tint -eq $t[1])
        $tv = $t[1]
        $mi.Add_Click({ param($s, $e)
            $script:Settings.Tint = $tv
            Save-Settings
            if ($script:Dark) { $rootBorder.Background = New-Brush ([byte][int](255 * $tv)) 20 21 27 }
            else { $rootBorder.Background = New-Brush ([byte][int](255 * $tv)) 250 250 252 }
        }.GetNewClosure())
        $mTint.Items.Add($mi) | Out-Null
    }
    $script:PanelMenu.Items.Add($mTint) | Out-Null

    $script:PanelMenu.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null

    $hiddenCount = @($script:Positions.hidden).Count
    if ($hiddenCount -gt 0) {
        $mShow = New-Object System.Windows.Controls.MenuItem
        $mShow.Header = "显示已隐藏的卡片 ($hiddenCount)"
        foreach ($hid in @($script:Positions.hidden)) {
            $name = $hid
            $gm = $script:Models | Where-Object { $_.Id -eq $hid } | Select-Object -First 1
            if ($gm) { $name = $gm.Name }
            $mi = New-Object System.Windows.Controls.MenuItem
            $mi.Header = $name
            $hidId = $hid
            $mi.Add_Click({ param($s, $e)
                $script:Positions.hidden = @($script:Positions.hidden | Where-Object { $_ -ne $hidId })
                Save-Positions
                Rebuild-Cards
                Invoke-Layout
            }.GetNewClosure())
            $mShow.Items.Add($mi) | Out-Null
        }
        $script:PanelMenu.Items.Add($mShow) | Out-Null
    }

    $miAuto = New-Object System.Windows.Controls.MenuItem
    $miAuto.Header = '开机自启（随系统启动）'
    $miAuto.IsCheckable = $true
    $miAuto.IsChecked = [bool]$script:Settings.AutoStart
    $miAuto.Add_Click({ param($s, $e)
        Set-AutoStart (-not [bool]$script:Settings.AutoStart)
    })
    $script:PanelMenu.Items.Add($miAuto) | Out-Null

    $miExit = New-Object System.Windows.Controls.MenuItem
    $miExit.Header = '退出 GlassDeck'
    $miExit.Add_Click({ param($s, $e) $win.Close() })
    $script:PanelMenu.Items.Add($miExit) | Out-Null
}

function Set-AutoStart([bool]$on) {
    try {
        $lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'GlassDeck.lnk'
        if ($on) {
            $ws = New-Object -ComObject WScript.Shell
            $sc = $ws.CreateShortcut($lnk)
            $sc.TargetPath = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
            $sc.Arguments = '-ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $PSCommandPath + '"'
            $sc.WindowStyle = 7
            $sc.Save()
            Write-Log "已创建开机自启: $lnk"
        } else {
            if (Test-Path $lnk) { Remove-Item $lnk -Force }
            Write-Log "已移除开机自启"
        }
        $script:Settings.AutoStart = $on
        Save-Settings
    } catch {
        Write-Log "自启设置失败: $_"
        Show-Note "设置开机自启失败：$($_.Exception.Message)"
    }
}

Build-PanelMenu
$rootBorder.ContextMenu = $script:PanelMenu
$rootBorder.Add_ContextMenuOpening({ param($s, $e)
    Build-PanelMenu
})

$hbtnCollapse.Add_MouseLeftButtonDown({ param($s, $e)
    Toggle-WidgetCollapsed
    $e.Handled = $true
})
$hbtnHide.Add_MouseLeftButtonDown({ param($s, $e)
    Hide-Widget
    $e.Handled = $true
})
$hbtnMenu.Add_MouseLeftButtonDown({ param($s, $e)
    Build-PanelMenu
    try {
        $cp = New-Object 'GlassNative+POINT'
        [void][GlassNative]::GetCursorPos([ref]$cp)
        $dpiM = [System.Windows.Media.VisualTreeHelper]::GetDpi($win)
        $script:PanelMenu.PlacementTarget = $win
        $script:PanelMenu.Placement = 'AbsolutePoint'
        $script:PanelMenu.HorizontalOffset = $cp.X / $dpiM.DpiScaleX
        $script:PanelMenu.VerticalOffset = $cp.Y / $dpiM.DpiScaleY
        $script:PanelMenu.IsOpen = $true
    } catch {
        Write-Log "打开设置菜单失败: $_"
        $script:PanelMenu.Placement = 'MousePoint'
        $script:PanelMenu.IsOpen = $true
    }
    $e.Handled = $true
})
$hbtnRefresh.Add_MouseLeftButtonDown({ param($s, $e)
    try {
        $g = Read-PlayniteGames
        if ($g -and $g.Count -gt 0) {
            $script:Models = $g; $script:DataLive = $true; $script:DataTime = Get-Date -Format 'HH:mm'
            foreach ($m in $script:Models) {
                if ([string]::IsNullOrEmpty($m.Cover) -and -not [string]::IsNullOrEmpty($m.CoverRaw)) { $m.Cover = Resolve-CoverPath $m.CoverRaw }
                if (-not $m.Installed) { $m.State = 'notinstalled' }
                elseif (($m.Action -and $m.Action.Type -eq 0) -and -not (Test-DriveReady $m.Action.Path)) { $m.State = 'offline' }
                else { $m.State = 'ok' }
            }
            Save-GamesCache $script:Models
            Rebuild-Cards
            Invoke-Layout
            $hstatus.Text = "实时数据 $script:DataTime"
        } else {
            [System.Windows.MessageBox]::Show('读取到 0 款游戏。', 'GlassDeck') | Out-Null
        }
    } catch {
        [System.Windows.MessageBox]::Show("读取失败：$($_.Exception.Message)`n`nPlaynite 正在运行时会锁定数据库，请先完全退出 Playnite 再刷新。", 'GlassDeck') | Out-Null
    }
    $e.Handled = $true
})

# 头部拖动面板
$script:PanelDrag = @{ Active = $false; LastX = 0; LastY = 0 }
$header.Add_MouseLeftButtonDown({ param($s, $e)
    if ($e.ChangedButton -eq [System.Windows.Input.MouseButton]::Left) {
        $p = $e.GetPosition($header)
        $sp = $header.PointToScreen($p)
        $script:PanelDrag.Active = $true
        $script:PanelDrag.LastX = [int]$sp.X
        $script:PanelDrag.LastY = [int]$sp.Y
        $header.CaptureMouse()
        $e.Handled = $true
    }
})
$header.Add_MouseMove({ param($s, $e)
    if ($script:PanelDrag.Active) {
        $p = $e.GetPosition($header)
        $sp = $header.PointToScreen($p)
        $rect = New-Object 'GlassNative+RECT'
        $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper $win).Handle
        if ($hwnd -ne [IntPtr]::Zero -and [GlassNative]::GetWindowRect($hwnd, [ref]$rect)) {
            $nx = $rect.Left + ([int]$sp.X - $script:PanelDrag.LastX)
            $ny = $rect.Top + ([int]$sp.Y - $script:PanelDrag.LastY)
            [GlassNative]::SetWindowPos($hwnd, [IntPtr]::Zero, $nx, $ny, 0, 0, 0x1 -bor 0x4 -bor 0x10) | Out-Null
            $script:Settings.PanelX = $nx
            $script:Settings.PanelY = $ny
            Schedule-SavePositions
        }
        $script:PanelDrag.LastX = [int]$sp.X
        $script:PanelDrag.LastY = [int]$sp.Y
        $e.Handled = $true
    }
})
$header.Add_MouseLeftButtonUp({ param($s, $e)
    if ($script:PanelDrag.Active) { $header.ReleaseMouseCapture(); $script:PanelDrag.Active = $false; Save-Settings }
})

$win.Add_StateChanged({ param($s, $e)
    if ($script:HasShown -and -not $script:UserHidden -and $win.WindowState -eq [System.Windows.WindowState]::Minimized) {
        $win.Dispatcher.BeginInvoke([action] { Protect-WidgetWindow }, [System.Windows.Threading.DispatcherPriority]::Background) | Out-Null
    }
})

$win.Add_Closing({ param($s, $e)
    $script:UserHidden = $true
    if (-not $SelfTest) { Save-Settings; Save-Positions }
    if ($script:LayerGuard -ne $null) { $script:LayerGuard.Stop() }
    if ($script:ShowEventTimer -ne $null) { $script:ShowEventTimer.Stop() }
    if ($script:TrayIcon -ne $null) { $script:TrayIcon.Visible = $false; $script:TrayIcon.Dispose() }
    if ($script:TrayMenu -ne $null) { $script:TrayMenu.Dispose() }
    if ($script:ShowEvent -ne $null) { $script:ShowEvent.Dispose() }
    Write-Log "GlassDeck 退出"
})

# ---------------- 单实例 / 外部恢复请求 ----------------
if (-not $SelfTest) {
    Ensure-StartMenuShortcut
    $created = $false
    $resetMode = [System.Threading.EventResetMode]::AutoReset
    $script:ShowEvent = New-Object System.Threading.EventWaitHandle -ArgumentList @($false, $resetMode, 'Local\GlassDeckWidgetShow')
    $script:Mutex = New-Object System.Threading.Mutex($true, 'Local\GlassDeckWidget', [ref]$created)
    if (-not $created) {
        # 开始菜单或再次运行脚本时，不弹“已运行”提示，直接唤醒既有实例。
        [void]$script:ShowEvent.Set()
        Write-Log '检测到既有实例，已发送恢复显示请求'
        exit 0
    }
}

# ---------------- 预览模式（自检） ----------------
if ($SelfTest) {
    try {
        if ($script:Models.Count -eq 0) {
            $script:Models = @()
            $demo = @('赛博朋克 2077', '八方旅人', 'Halo Infinite', '新仙剑奇侠传', 'Kena: Bridge of Spirits', 'Titanfall 2', 'Overwatch', 'Final Fantasy XIV')
            $i = 0
            foreach ($n in $demo) {
                $script:Models += @{ Id = "demo$i"; Name = $n; Installed = $true; SortingName = ''; SortKey = $n; InstallDir = ''; CoverRaw = ''; Cover = ''; Action = $null; State = 'ok' }
                $i++
            }
        }
        $script:Positions.slots = @{}
        Rebuild-Cards
        Invoke-Layout
        $win.WindowStartupLocation = 'Manual'
        $win.Left = 20; $win.Top = 20
        $win.Show()
        $win.Dispatcher.Invoke([action] { $null }, [System.Windows.Threading.DispatcherPriority]::Render) | Out-Null
        $win.Dispatcher.Invoke([action] { $null }, [System.Windows.Threading.DispatcherPriority]::Render) | Out-Null
        Apply-GlassScrollBar
        $win.Dispatcher.Invoke([action] { $null }, [System.Windows.Threading.DispatcherPriority]::Render) | Out-Null
        $dpi = [System.Windows.Media.VisualTreeHelper]::GetDpi($win)
        $pxW = [int]($win.ActualWidth * $dpi.DpiScaleX)
        $pxH = [int]($win.ActualHeight * $dpi.DpiScaleY)
        $fmt = [System.Windows.Media.PixelFormats]::Pbgra32
        $rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap -ArgumentList $pxW, $pxH, (96 * $dpi.DpiScaleX), (96 * $dpi.DpiScaleY), $fmt
        $rtb.Render($win)
        $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
        $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb)) | Out-Null
        $preview = Join-Path $script:AppDir 'preview.png'
        $fs = [System.IO.File]::Open($preview, 'Create')
        $enc.Save($fs)
        $fs.Close()
        Write-Log "预览图已生成: $preview"

        # 布局回归：逐档重建卡片，验证窗口不会缩成 0；再验证单列紧凑模式。
        $originalSize = $script:Settings.CardSize
        $originalCollapsed = $script:Settings.Collapsed
        foreach ($sizeKey in @('S', 'M', 'L')) {
            $script:Settings.CardSize = $sizeKey
            $script:Settings.Collapsed = $false
            $script:Metrics = Get-CardMetrics
            Rebuild-Cards
            Invoke-Layout
            $win.UpdateLayout()
            if ($win.ActualWidth -le 0 -or $win.ActualHeight -le 0 -or $win.Visibility -ne 'Visible') {
                throw "尺寸 $sizeKey 布局后窗口不可见或尺寸无效"
            }
            Write-Output ("LAYOUT-OK size={0} window={1:0}x{2:0} cards={3}" -f $sizeKey, $win.ActualWidth, $win.ActualHeight, $script:Cards.Count)
        }
        $script:Settings.Collapsed = $true
        $script:Metrics = Get-CardMetrics
        Rebuild-Cards
        Invoke-Layout
        $win.UpdateLayout()
        if ($win.ActualWidth -le 0 -or $win.ActualHeight -le 0 -or -not $script:Metrics.Compact) {
            throw '单列紧凑布局验证失败'
        }
        Write-Output ("LAYOUT-OK collapsed=True window={0:0}x{1:0} cards={2} compactCover={3}x{4}" -f $win.ActualWidth, $win.ActualHeight, $script:Cards.Count, $script:Metrics.CoverW, $script:Metrics.CoverH)
        $script:Settings.CardSize = $originalSize
        $script:Settings.Collapsed = $originalCollapsed

        $win.Close()
        Write-Output "PREVIEW=$preview"
        exit 0
    } catch {
        Write-Log "SelfTest 失败: $_"
        Write-Output "SELFTEST-ERROR: $_"
        exit 1
    }
}

# ---------------- 正式运行 ----------------
Rebuild-Cards
Invoke-Layout
Initialize-TrayIcon
$win.Show()
$script:HasShown = $true
$win.UpdateLayout()
Apply-GlassScrollBar

$hwnd = (New-Object System.Windows.Interop.WindowInteropHelper $win).Handle
$script:Hwnd = $hwnd
if ($hwnd -ne [IntPtr]::Zero) {
    Set-WidgetExStyle $hwnd
    Enable-Glass $hwnd | Out-Null
    $pinned = $false
    if (-not $NoPin) { $pinned = Pin-WindowToDesktop $hwnd }
    $script:IsPinned = $pinned
    if (-not $pinned) { $win.Topmost = $false }
    # 同时守卫 Wallpaper Engine Z 序和 Win+D 导致的最小化/隐藏；用户主动隐藏时直接跳过。
    $script:LayerGuard = New-Object System.Windows.Threading.DispatcherTimer
    $script:LayerGuard.Interval = [TimeSpan]::FromSeconds(2)
    $script:LayerGuard.Add_Tick({ param($s, $e) Protect-WidgetWindow })
    $script:LayerGuard.Start()

    $dpi = [System.Windows.Media.VisualTreeHelper]::GetDpi($win)
    if ($script:Settings.PanelX -ge 0) {
        $wa = [System.Windows.SystemParameters]::WorkArea
        $savedX = [int]$script:Settings.PanelX; $savedY = [int]$script:Settings.PanelY
        $minX = [int]($wa.Left * $dpi.DpiScaleX) + 8; $minY = [int]($wa.Top * $dpi.DpiScaleY) + 8
        $maxX = [int]($wa.Right * $dpi.DpiScaleX) - [int]($win.ActualWidth * $dpi.DpiScaleX) - 8
        $maxY = [int]($wa.Bottom * $dpi.DpiScaleY) - [int]($win.ActualHeight * $dpi.DpiScaleY) - 8
        if ($maxX -lt $minX) { $maxX = $minX }; if ($maxY -lt $minY) { $maxY = $minY }
        if ($savedX -lt $minX) { $savedX = $minX }; if ($savedY -lt $minY) { $savedY = $minY }
        if ($savedX -gt $maxX) { $savedX = $maxX }; if ($savedY -gt $maxY) { $savedY = $maxY }
        $script:Settings.PanelX = $savedX; $script:Settings.PanelY = $savedY
        [GlassNative]::SetWindowPos($hwnd, [IntPtr]::Zero, $savedX, $savedY, 0, 0, (0x1 -bor 0x4 -bor 0x10)) | Out-Null
    } else {
        $wa = [System.Windows.SystemParameters]::WorkArea
        $x = $wa.Right - $win.ActualWidth - 24
        $y = $wa.Top + 36
        if ($x -lt 8) { $x = 8 }
        if ($y -lt 8) { $y = 8 }
        Write-Log ("定位诊断: Width={0:0} ActualWidth={1:0} ActualHeight={2:0} Dpi=({3:0.00},{4:0.00}) Cols={5} CardSize={6} 逻辑位=({7:0},{8:0})" -f $win.Width, $win.ActualWidth, $win.ActualHeight, $dpi.DpiScaleX, $dpi.DpiScaleY, $script:Settings.Columns, $script:Settings.CardSize, $x, $y)
        [GlassNative]::SetWindowPos($hwnd, [IntPtr]::Zero, [int]($x * $dpi.DpiScaleX), [int]($y * $dpi.DpiScaleY), 0, 0, (0x1 -bor 0x4 -bor 0x10)) | Out-Null
        $rect = New-Object 'GlassNative+RECT'
        [void][GlassNative]::GetWindowRect($hwnd, [ref]$rect)
        Write-Log ("定位结果(物理px): L={0} T={1} R={2} B={3}" -f $rect.Left, $rect.Top, $rect.Right, $rect.Bottom)
    }
} else {
    Write-Log "窗口句柄获取失败，跳过桌面层钉驻"
}

if ($script:Hwnd -ne [IntPtr]::Zero) { Protect-WidgetWindow }
$script:ShowEventTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:ShowEventTimer.Interval = [TimeSpan]::FromMilliseconds(400)
$script:ShowEventTimer.Add_Tick({ param($s, $e)
    try {
        if ($script:ShowEvent -ne $null -and $script:ShowEvent.WaitOne(0)) { Show-Widget }
    } catch { Write-Log "恢复请求处理失败: $_" }
})
$script:ShowEventTimer.Start()

Write-Log "进入消息循环"
$app = New-Object System.Windows.Application
$app.Run($win) | Out-Null
