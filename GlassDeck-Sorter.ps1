# ============================================================
# GlassDeck 排序器 —— Playnite 网格自定义顺序（拖拽排序）
#
# 用法：
#   右键本文件 -> 使用 PowerShell 运行
#   或命令行： powershell -ExecutionPolicy Bypass -File "GlassDeck-Sorter.ps1"
#
# 原理：
#   拖动卡片排好顺序 -> 点击「保存到 Playnite」-> 按顺序写入每款游戏的
#   SortingName（0001、0002...）-> 在 Playnite 里把排序设为「按名称」，
#   网格即按你的自定义顺序显示。
#
# 注意：
#   * 运行前请完全退出 Playnite（包括托盘后台），否则无法写库
#   * 保存前脚本会自动备份 games.db 到 %APPDATA%\Playnite\Backup\ 下
# ============================================================
param()

$ErrorActionPreference = 'Stop'
$script:LibraryDir = Join-Path $env:APPDATA 'Playnite\library'
$script:DbPath     = Join-Path $script:LibraryDir 'games.db'
$script:PlayniteExe= Join-Path $env:LOCALAPPDATA 'Playnite\Playnite.DesktopApp.exe'
$script:LogPath    = Join-Path $env:APPDATA 'GlassDeck\sorter.log'

function Write-Log([string]$msg) {
    try {
        $dir = Split-Path $script:LogPath
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        Add-Content -Path $script:LogPath -Value ("[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg) -Encoding UTF8
    } catch { }
}
Write-Log '=== GlassDeck 排序器启动 ==='

# ---------------- 前置检查 ----------------
$running = Get-Process -Name 'Playnite.DesktopApp', 'Playnite.FullscreenApp' -ErrorAction SilentlyContinue
if ($running) {
    [System.Windows.MessageBox]::Show('请先完全退出 Playnite（注意托盘后台），再运行排序器。', 'GlassDeck 排序器') | Out-Null
    exit 0
}
if (-not (Test-Path $script:DbPath)) {
    [System.Windows.MessageBox]::Show("找不到游戏库数据库：`n$script:DbPath", 'GlassDeck 排序器') | Out-Null
    exit 0
}

# ---------------- 备份 ----------------
try {
    $backupDir = Join-Path $env:APPDATA ("Playnite\Backup\GlassDeck-sorter-" + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
    Copy-Item $script:DbPath (Join-Path $backupDir 'games.db') -Force
    Write-Log "已备份: $backupDir"
} catch {
    [System.Windows.MessageBox]::Show("备份失败，已中止：$($_.Exception.Message)", 'GlassDeck 排序器') | Out-Null
    exit 0
}

# ---------------- 读取数据 ----------------
Add-Type -Path (Join-Path $env:LOCALAPPDATA 'Playnite\LiteDB.dll')
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml

$db = New-Object LiteDB.LiteDatabase -ArgumentList ("Filename=$script:DbPath")
$col = $db.GetCollection('Game')
$docs = @($col.FindAll())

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

$docsById = @{}
$models = @()
foreach ($d in $docs) {
    $id = Get-BsonId $d
    $name = Get-BsonString $d 'Name'
    if ([string]::IsNullOrEmpty($id) -or [string]::IsNullOrEmpty($name)) { continue }
    if (Get-BsonBool $d 'Hidden') { continue }
    $docsById[$id] = $d
    $m = @{
        Id = $id
        Name = $name
        SortingName = (Get-BsonString $d 'SortingName')
        Cover = (Resolve-CoverPath (Get-BsonString $d 'CoverImage'))
        Hidden = (Get-BsonBool $d 'Hidden')
    }
    $models += $m
}

# 初始顺序：已有 SortingName 的在前（按值），其余按名称
$script:Order = New-Object System.Collections.ArrayList
$named = @($models | Where-Object { -not [string]::IsNullOrWhiteSpace($_.SortingName) } | Sort-Object -Property { $_.SortingName })
$rest  = @($models | Where-Object { [string]::IsNullOrWhiteSpace($_.SortingName) } | Sort-Object -Property { $_.Name })
foreach ($m in $named) { [void]$script:Order.Add($m) }
foreach ($m in $rest)  { [void]$script:Order.Add($m) }
Write-Log ("读取 {0} 款游戏" -f $script:Order.Count)

if ($script:Order.Count -eq 0) {
    [System.Windows.MessageBox]::Show('没有可排序的游戏。', 'GlassDeck 排序器') | Out-Null
    $db.Dispose()
    exit 0
}

# ---------------- UI ----------------
$win = New-Object System.Windows.Window
$win.Title = 'GlassDeck 排序器 - 拖动卡片调整 Playnite 网格顺序'
$win.Width = 920
$win.Height = 680
$win.WindowStartupLocation = 'CenterScreen'
$win.Background = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromRgb(246, 247, 250))

$root = New-Object System.Windows.Controls.Grid
$win.Content = $root
$r0 = New-Object System.Windows.Controls.RowDefinition; $r0.Height = 'Auto'
$r1 = New-Object System.Windows.Controls.RowDefinition; $r1.Height = 'Auto'
$r2 = New-Object System.Windows.Controls.RowDefinition; $r2.Height = '*'
$r3 = New-Object System.Windows.Controls.RowDefinition; $r3.Height = 'Auto'
$root.RowDefinitions.Add($r0); $root.RowDefinitions.Add($r1); $root.RowDefinitions.Add($r2); $root.RowDefinitions.Add($r3)

$topBar = New-Object System.Windows.Controls.Border
$topBar.Background = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromRgb(28, 30, 38))
$topBar.Padding = New-Object System.Windows.Thickness 16, 10, 16, 10
$root.Children.Add($topBar)
$tg = New-Object System.Windows.Controls.Grid
$topBar.Child = $tg
$tt = New-Object System.Windows.Controls.TextBlock
$tt.Text = 'GlassDeck 排序器'
$tt.Foreground = [System.Windows.Media.Brushes]::White
$tt.FontSize = 14
$tt.VerticalAlignment = 'Center'
$tg.Children.Add($tt)
$th = New-Object System.Windows.Controls.TextBlock
$th.Text = '拖动卡片到目标位置 · 点击下方按钮保存'
$th.Foreground = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(180, 255, 255, 255))
$th.FontSize = 12
$th.VerticalAlignment = 'Center'
$th.HorizontalAlignment = 'Right'
$tg.Children.Add($th)
[System.Windows.Controls.Grid]::SetRow($topBar, 0)

$hint = New-Object System.Windows.Controls.TextBlock
$hint.Text = '保存后请在 Playnite 顶部面板把「排序」设为「按名称」，网格即显示此顺序。'
$hint.FontSize = 12
$hint.Foreground = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromRgb(90, 94, 104))
$hint.Margin = New-Object System.Windows.Thickness 16, 10, 16, 4
$root.Children.Add($hint)
[System.Windows.Controls.Grid]::SetRow($hint, 1)

$scroll = New-Object System.Windows.Controls.ScrollViewer
$scroll.VerticalScrollBarVisibility = 'Auto'
$scroll.HorizontalScrollBarVisibility = 'Disabled'
$root.Children.Add($scroll)
[System.Windows.Controls.Grid]::SetRow($scroll, 2)

$panel = New-Object System.Windows.Controls.WrapPanel
$panel.Margin = New-Object System.Windows.Thickness 12
$scroll.Content = $panel

$bottom = New-Object System.Windows.Controls.Grid
$bottom.Margin = New-Object System.Windows.Thickness 16, 6, 16, 14
$root.Children.Add($bottom)
[System.Windows.Controls.Grid]::SetRow($bottom, 3)
$c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = '*'
$c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = 'Auto'
$c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = 'Auto'
$c3 = New-Object System.Windows.Controls.ColumnDefinition; $c3.Width = 'Auto'
$bottom.ColumnDefinitions.Add($c0); $bottom.ColumnDefinitions.Add($c1); $bottom.ColumnDefinitions.Add($c2); $bottom.ColumnDefinitions.Add($c3)

$info = New-Object System.Windows.Controls.TextBlock
$info.Text = ''
$info.VerticalAlignment = 'Center'
$info.FontSize = 12
$info.Foreground = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromRgb(90, 94, 104))
$bottom.Children.Add($info)
[System.Windows.Controls.Grid]::SetColumn($info, 0)

function New-Button([string]$text, [int]$col) {
    $b = New-Object System.Windows.Controls.Button
    $b.Content = $text
    $b.Height = 32
    $b.MinWidth = 130
    $b.Margin = New-Object System.Windows.Thickness 8, 0, 0, 0
    $b.Padding = New-Object System.Windows.Thickness 10, 4, 10, 4
    [void]$bottom.Children.Add($b)
    [System.Windows.Controls.Grid]::SetColumn($b, $col)
    return $b
}
$btnSave  = New-Button '保存到 Playnite' 1
$btnClear = New-Button '清除自定义排序' 2
$btnClose = New-Button '退出' 3

# ---------------- 卡片与拖拽 ----------------
$script:CardW = 150
$script:CardH = 216
$script:Drag = @{ Card = $null; Id = ''; Dragging = $false; OffX = 0; OffY = 0; LastSx = 0; LastSy = 0; HoverIdx = -1; HoverCard = $null }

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
    } catch { return $null }
}

function New-SorterCard([hashtable]$m) {
    $card = New-Object System.Windows.Controls.Border
    $card.CornerRadius = New-Object System.Windows.CornerRadius 10
    $card.Width = $script:CardW
    $card.Height = $script:CardH
    $card.Margin = New-Object System.Windows.Thickness 6
    $card.Background = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(255, 255, 255, 255))
    $card.BorderBrush = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(70, 0, 0, 0))
    $card.BorderThickness = New-Object System.Windows.Thickness 1
    $card.Cursor = 'Hand'
    $card.Tag = $m
    $card.RenderTransformOrigin = '0.5,0.5'

    $g = New-Object System.Windows.Controls.Grid
    $card.Child = $g
    $cov = New-Object System.Windows.Controls.Border
    $cov.CornerRadius = New-Object System.Windows.CornerRadius 8
    $cov.Width = $script:CardW - 16
    $cov.Height = [int]((($script:CardW - 16) * 4 / 3))
    $cov.Margin = New-Object System.Windows.Thickness 8, 8, 8, 0
    $cov.Background = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(40, 60, 64, 72))
    $cov.Clip = New-Object System.Windows.Media.RectangleGeometry -ArgumentList (New-Object System.Windows.Rect -ArgumentList 0, 0, ($script:CardW - 16), [int]((($script:CardW - 16) * 4 / 3))), 8, 8
    [void]$g.Children.Add($cov)
    if (-not [string]::IsNullOrEmpty($m.Cover)) {
        $bmp = Get-CoverBitmap $m.Cover 200
        if ($bmp -ne $null) {
            $img = New-Object System.Windows.Controls.Image
            $img.Source = $bmp
            $img.Stretch = 'UniformToFill'
            $cov.Child = $img
        }
    }
    if ($cov.Child -eq $null) {
        $ph = New-Object System.Windows.Controls.Border
        $ph.Background = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(50, 60, 64, 72))
        $pt = New-Object System.Windows.Controls.TextBlock
        $pt.Text = $m.Name.Substring(0, 1)
        $pt.FontSize = 40
        $pt.Foreground = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(120, 255, 255, 255))
        $pt.HorizontalAlignment = 'Center'; $pt.VerticalAlignment = 'Center'
        $ph.Child = $pt
        $cov.Child = $ph
    }
    $bar = New-Object System.Windows.Controls.TextBlock
    $bar.Text = $m.Name
    $bar.FontSize = 12
    $bar.Foreground = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromRgb(32, 34, 40))
    $bar.Margin = New-Object System.Windows.Thickness 10, 6, 10, 8
    $bar.TextTrimming = 'CharacterEllipsis'
    $bar.VerticalAlignment = 'Bottom'
    [void]$g.Children.Add($bar)

    $card.Add_MouseLeftButtonDown({ param($sender, $e)
        try {
            if ($e.ChangedButton -ne [System.Windows.Input.MouseButton]::Left) { return }
            $sp = $sender.PointToScreen($e.GetPosition($sender))
            $script:Drag.Card = $sender
            $script:Drag.Id = $sender.Tag.Id
            $script:Drag.Dragging = $false
            $script:Drag.OffX = 0; $script:Drag.OffY = 0
            $script:Drag.LastSx = [int]$sp.X; $script:Drag.LastSy = [int]$sp.Y
            $script:Drag.HoverIdx = -1; $script:Drag.HoverCard = $null
            $sender.CaptureMouse()
            $e.Handled = $true
        } catch { }
    })
    $card.Add_MouseMove({ param($sender, $e)
        try {
            if ($script:Drag.Id -ne $sender.Tag.Id) { return }
            if ($e.LeftButton -ne [System.Windows.Input.MouseButtonState]::Pressed) { return }
            $sp = $sender.PointToScreen($e.GetPosition($sender))
            if (-not $script:Drag.Dragging) {
                $dx = [Math]::Abs($sp.X - $script:Drag.LastSx)
                $dy = [Math]::Abs($sp.Y - $script:Drag.LastSy)
                if ($dx -gt 5 -or $dy -gt 5) {
                    $script:Drag.Dragging = $true
                    $sender.Opacity = 0.85
                    $tf = New-Object System.Windows.Media.TranslateTransform 0, 0
                    $sender.RenderTransform = $tf
                    [System.Windows.Controls.Canvas]::SetZIndex($sender, 999)
                } else { return }
            }
            $script:Drag.OffX += ($sp.X - $script:Drag.LastSx)
            $script:Drag.OffY += ($sp.Y - $script:Drag.LastSy)
            $script:Drag.LastSx = [int]$sp.X; $script:Drag.LastSy = [int]$sp.Y
            if ($sender.RenderTransform -is [System.Windows.Media.TranslateTransform]) {
                $sender.RenderTransform.X = $script:Drag.OffX
                $sender.RenderTransform.Y = $script:Drag.OffY
            }
            # 命中检测：找鼠标最近的卡片
            $best = $null; $bestIdx = -1; $bestDist = [double]::MaxValue
            for ($i = 0; $i -lt $script:Order.Count; $i++) {
                $c = $script:Order[$i]
                $cc = $script:CardMap[$c.Id]
                if ($cc -eq $null -or $cc.Tag.Id -eq $sender.Tag.Id) { continue }
                $center = $cc.PointToScreen((New-Object System.Windows.Point -ArgumentList ($cc.Width / 2), ($cc.Height / 2)))
                $d2 = [Math]::Pow($center.X - $sp.X, 2) + [Math]::Pow($center.Y - $sp.Y, 2)
                if ($d2 -lt $bestDist) { $bestDist = $d2; $best = $cc; $bestIdx = $i }
            }
            if ($bestIdx -ne $script:Drag.HoverIdx) {
                if ($script:Drag.HoverCard -ne $null) { $script:Drag.HoverCard.BorderBrush = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(70, 0, 0, 0)) }
                $script:Drag.HoverIdx = $bestIdx
                $script:Drag.HoverCard = $best
                if ($best -ne $null) {
                    $best.BorderBrush = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(255, 0, 122, 255))
                    $best.BorderThickness = New-Object System.Windows.Thickness 2
                }
            }
            $e.Handled = $true
        } catch { }
    })
    $card.Add_MouseLeftButtonUp({ param($sender, $e)
        try {
            $sender.ReleaseMouseCapture()
            $wasDrag = $script:Drag.Dragging
            $hoverIdx = $script:Drag.HoverIdx
            if ($script:Drag.HoverCard -ne $null) {
                $script:Drag.HoverCard.BorderBrush = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(70, 0, 0, 0))
                $script:Drag.HoverCard.BorderThickness = New-Object System.Windows.Thickness 1
            }
            $sender.Opacity = 1
            $sender.RenderTransform = New-Object System.Windows.Media.TranslateTransform 0, 0
            $m = $sender.Tag
            $script:Drag.Card = $null; $script:Drag.Id = ''; $script:Drag.Dragging = $false; $script:Drag.HoverIdx = -1; $script:Drag.HoverCard = $null
            if (-not $wasDrag) { return }
            $old = $script:Order.IndexOf($m)
            if ($old -lt 0 -or $hoverIdx -lt 0 -or $hoverIdx -eq $old) { return }
            $script:Order.RemoveAt($old)
            $newIdx = $hoverIdx
            if ($hoverIdx -gt $old) { $newIdx = $hoverIdx - 1 }
            if ($newIdx -gt $script:Order.Count) { $newIdx = $script:Order.Count }
            $script:Order.Insert($newIdx, $m)
            Rebuild-Panel
            Update-Info
        } catch { }
    })

    return $card
}

$script:CardMap = @{}
function Rebuild-Panel {
    $panel.Children.Clear()
    $script:CardMap.Clear()
    foreach ($m in $script:Order) {
        $card = New-SorterCard $m
        $panel.Children.Add($card) | Out-Null
        $script:CardMap[$m.Id] = $card
    }
}
function Update-Info {
    $info.Text = ("共 {0} 款游戏 · 当前顺序将写入 SortingName（0001..）" -f $script:Order.Count)
}

function Save-Order {
    try {
        $i = 0
        $saved = 0
        foreach ($m in $script:Order) {
            $d = $docsById[$m.Id]
            if ($d -ne $null) {
                $val = ('{0:D4}' -f ($i + 1))
                $d['SortingName'] = $val
                if ($col.Update($d)) { $saved++ }
            }
            $i++
        }
        Write-Log "已保存 $saved 条 SortingName"
        $r = [System.Windows.MessageBox]::Show("已保存 $saved 款游戏的自定义顺序。`n`n现在打开 Playnite 并把排序设为「按名称」即可看到效果。`n`n要现在启动 Playnite 吗？", 'GlassDeck 排序器', 'YesNo', 'Information')
        if ($r -eq [System.Windows.MessageBoxResult]::Yes) {
            if (Test-Path $script:PlayniteExe) { Start-Process $script:PlayniteExe | Out-Null }
            $win.Close()
        }
    } catch {
        Write-Log "保存失败: $_"
        [System.Windows.MessageBox]::Show("保存失败：$($_.Exception.Message)", 'GlassDeck 排序器') | Out-Null
    }
}
function Clear-Order {
    try {
        $r = [System.Windows.MessageBox]::Show('将清除全部自定义排序（SortingName 置空）。继续？', 'GlassDeck 排序器', 'YesNo', 'Question')
        if ($r -ne [System.Windows.MessageBoxResult]::Yes) { return }
        $n = 0
        foreach ($id in $docsById.Keys) {
            $d = $docsById[$id]
            $d['SortingName'] = [LiteDB.BsonValue]::Null
            if ($col.Update($d)) { $n++ }
        }
        foreach ($m in $script:Order) { $m.SortingName = '' }
        $sorted = @($script:Order | Sort-Object -Property { $_.Name })
        $script:Order.Clear()
        foreach ($m in $sorted) { [void]$script:Order.Add($m) }
        Rebuild-Panel
        Write-Log "已清除 $n 条 SortingName"
        [System.Windows.MessageBox]::Show("已清除 $n 条自定义排序。", 'GlassDeck 排序器') | Out-Null
    } catch {
        Write-Log "清除失败: $_"
        [System.Windows.MessageBox]::Show("清除失败：$($_.Exception.Message)", 'GlassDeck 排序器') | Out-Null
    }
}

$btnSave.Add_Click({ param($s, $e) Save-Order })
$btnClear.Add_Click({ param($s, $e) Clear-Order })
$btnClose.Add_Click({ param($s, $e) $win.Close() })
$win.Add_Closing({ param($s, $e) $db.Dispose(); Write-Log '排序器退出' })

Rebuild-Panel
Update-Info
$app = New-Object System.Windows.Application
$app.Run($win) | Out-Null
