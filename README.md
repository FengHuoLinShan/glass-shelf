# GlassDeck

Playnite 10 游戏启动器的桌面增强工具集。项目由两个**免编译 PowerShell 脚本**组成。

## 包含什么

| 脚本 | 说明 |
|---|---|
| `GlassDeck-Widget.ps1` | 桌面液态玻璃游戏组件：钉入桌面层（壁纸之上、图标之下）、亚克力模糊背景、S/M/L 三档卡片（128/180/248px）、磁吸网格与自由拖拽摆放、位置持久化、单击启动游戏、状态点、右键设置面板、开机自启 |
| `GlassDeck-Sorter.ps1` | Playnite 网格自定义顺序：拖拽排序后写入 `SortingName`（0001..）到 `games.db`，在 Playnite 中设为「按名称」排序即可生效 |

## 用法

右键脚本 →「使用 PowerShell 运行」，或命令行：

```powershell
# 桌面玻璃组件（常驻）
powershell -ExecutionPolicy Bypass -File .\GlassDeck-Widget.ps1

# 组件可选参数
#   -SelfTest  生成预览图后退出
#   -Reset     重置设置与卡片位置
#   -NoPin     不钉桌面层，改为普通悬浮窗口
#   -Detach    派生孤儿进程常驻（后台任务场景）
#   -Show      显示已运行的实例

# 网格排序器（需先完全退出 Playnite）
powershell -ExecutionPolicy Bypass -File .\GlassDeck-Sorter.ps1
```

## 运行环境

- Windows 10 1909+（不依赖 Win11 DWM Backdrop，玻璃效果用 `ACCENT_ENABLE_BLURBEIND(3)` + WPF 半透明底实现）
- PowerShell 5.1（脚本保存为 UTF-8 BOM）
- Playnite 10
- 屏幕 2560×1440 @125% DPI 下开发与验证

## 数据位置

- 组件运行数据：`%APPDATA%\GlassDeck\`（`glassdeck.log` / `settings.json` / `positions.json` / `games-cache.json` / `preview.png`）
- 排序器日志：`%APPDATA%\GlassDeck\sorter.log`
- 排序器写库前自动备份 `games.db` 到 `%APPDATA%\Playnite\Backup\`

## 说明

- 组件数据来自 Playnite 的 `games.db`；Playnite 运行时会自动改用缓存快照，避免独占锁冲突。
- 排序器写库前必须**完全退出 Playnite**（含托盘后台），否则 LiteDB 独占锁会导致打不开数据库。
- 已知限制：启用 Wallpaper Engine 时，钉入桌面层的组件可能被动态壁纸遮挡。遇到此情况，可用 `-NoPin` 以普通悬浮窗口运行。
