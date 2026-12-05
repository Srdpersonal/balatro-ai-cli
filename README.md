# Balatro（小丑牌）修改器 v0.3

基于 Balatro v1.0.1o-FULL（LÖVE 2D 引擎）源码结构分析制作的原生 Lua 注入式修改器。

## 实现原理

`Balatro.exe` 由 LÖVE2D 运行时 stub 与附加在末尾的明文 Lua ZIP 包组成：
- 修改器脚本 [trainer.lua](trainer/trainer.lua) 注入为包内 `cheat/trainer.lua`，并在 `main.lua` 末尾追加 `require "cheat/trainer"`。
- 通过包装 `love.keypressed`、`love.update` 和 `love.draw` 实现热键拦截、状态锁定与游戏内中文浮窗绘制（复用游戏自带字体 `resources/fonts/NotoSansSC-Bold.ttf`）。
- 直接修改游戏状态：
  - 当前回合出牌 / 弃牌：`G.GAME.current_round.hands_left` / `discards_left`（调用 `ease_hands_played`、`ease_discard`）
  - 每回合基础上限：`G.GAME.round_resets.hands` / `discards`
  - 金额：`G.GAME.dollars`（调用 `ease_dollars` 同步更新 HUD `'dollar_text_UI'`）
  - 小丑槽位 / 手牌上限：`G.jokers.config.card_limit` 与 `G.hand:change_size(delta)`（对局出牌阶段增加手牌上限时会自动从牌堆立刻补牌）
  - 全卡牌解锁：遍历 `G.P_CENTERS`、`G.P_BLINDS`、`G.P_TAGS` 设置 `unlocked` / `discovered` / `alerted = true`，并刷新图鉴与存档进度

## 使用方法

> 操作前请先关闭正在运行的 `Balatro.exe`。

- **安装 / 更新修改器**：双击 `install.bat` 或运行 `python patcher.py install`
  - 首次安装会自动在游戏目录生成原始备份 `Balatro.exe.orig`，之后每次安装均基于 `.orig` 重建，可安全重复执行。
- **卸载还原**：双击 `uninstall.bat` 或运行 `python patcher.py uninstall`
- **指定其他路径**：`python patcher.py install --game "你的路径\Balatro.exe"`

## 游戏内快捷键

| 快捷键 | 功能说明 |
| --- | --- |
| `F1` | 显示 / 隐藏左上角修改器状态面板 |
| `F2` / `F3` | 当前回合出牌次数 `+1` / `-1` |
| `F5` / `F6` | 当前回合弃牌次数 `+1` / `-1` |
| `Shift + F2` / `Shift + F3` | 每回合基础出牌次数 `+1` / `-1`（下回合起永久生效，最低 1） |
| `Shift + F5` / `Shift + F6` | 每回合基础弃牌次数 `+1` / `-1`（下回合起永久生效，最低 0） |
| `F9` / `F10` | 当前金额 `+$10` / `-$10`（`Shift + F9` / `F10` 为 `+$100` / `-$100`） |
| `F4` | 开启 / 关闭 **金额锁定**（保持不低于开启时金额，默认至少 `$100`） |
| `F7` | 开启 / 关闭 **无限出牌** 锁定（保持不低于开启时数值，默认至少 5） |
| `F8` | 开启 / 关闭 **无限弃牌** 锁定（保持不低于开启时数值，默认至少 5） |
| `]` / `[` | 小丑槽位 `+1` / `-1`（`Shift + ]` / `[` 为 `+5` / `-5`，最低 1） |
| `=` / `-` | 手牌上限 `+1` / `-1`（`Shift + =` / `-` 为 `+5` / `-5`，最低 1，出牌阶段增加会立刻补牌） |
| `F11`（3 秒内按两次确认） | 解锁并发现全部卡牌、牌组、盲注、标签及挑战，**保持成就可用** |
| `Shift + F11`（3 秒内按两次确认） | 官方同款完全解锁（额外设置 `all_unlocked = true`，解锁全部赌注，**会禁用该存档的成就获取**） |

## 存档与解锁注意事项

- 游戏存档位于 `%APPDATA%\Balatro`（例如 `%APPDATA%\Balatro\1\profile.jkr`）。
- 按两次 `F11` 或 `Shift + F11` 执行解锁后会**立即写入当前存档**，无法通过卸载修改器撤销该存档的解锁状态；建议操作前先备份 `%APPDATA%\Balatro`。
- 如只想保留游戏成就，请使用 `F11`；`Shift + F11` 会将该存档标记为官方全解锁状态并禁用成就。
