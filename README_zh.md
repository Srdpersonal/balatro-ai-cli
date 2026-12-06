# Balatro（小丑牌）AI CLI & 原生桥接工具

[English](README.md) | **中文**

基于 Balatro v1.0.1o-FULL（LÖVE 2D 引擎）原生 Lua 注入实现的**纯净无作弊 AI 命令行接口（模式 A）**，可直接让 Coding Agent 或外部脚本通过命令行实时读取局面、做出决策并驱动真实游戏窗口对局。

## 实机演示

在完全公平、零作弊的真实窗口对局中（红色牌组 / 赌注 1），AI Agent 通过 CLI 自主完成弃牌赚经济、构筑 `男爵 + 未断选票 + 照片 + 星座` 体系、开幻灵/塔罗包贴蓝蜡封与克隆多彩人头牌，并在 Ante 6 Boss（巨蛇）中打出单轮 **8,959,586** 分：

| 真实游戏窗口（Ante 7 Boss 一击 `1,860,808` 分，左上角 `AI Bridge :12346 [Fair]` 角标） | AI Agent 自主调用 CLI 决策链路（Ante 6 大盲注与商店构筑） |
| :---: | :---: |
| ![Balatro AI Bridge 实机运行画面](assets/gameplay-boss-1.86m.jpg) | ![AI Agent 自主决策与 CLI 执行过程](assets/agent-workflow.jpg) |

## 架构概览

1. **游戏内 Lua Bridge**（[bridge/ai_bridge.lua](bridge/ai_bridge.lua)、[bridge/json.lua](bridge/json.lua)）
   - 通过 [patcher.py](patcher.py) 的 `install-bridge` 模式从原始备份 `Balatro.exe.orig` 重建注入，**不包含任何修改器/作弊代码**。
   - 复用游戏内 `love.dll` 原生内置的 LuaSocket，在本地 `127.0.0.1:12346`（可通过 `BALATRO_BRIDGE_PORT` 自定义）提供非阻塞 JSON-Lines RPC 服务。
   - **严格公平边界**：
     - 所有操作均执行与原生 UI 一致的合法性校验（金额、槽位、Boss 盲注规则、强制选牌等）。
     - Boss 盲注翻面暗牌（手牌及小丑牌）保持隐藏，不泄露牌面信息。
     - 牌库信息仅输出与游戏内「查看牌组」等价的**无序统计**，绝不暴露发牌顺序。
   - 游戏左上角显示轻量状态角标 `AI Bridge :12346 [Fair]`，按 `F12` 可显示/隐藏。

2. **Python 客户端与 CLI**（[balatro_ai/](balatro_ai/)、[balatro_cli.py](balatro_cli.py)）
   - [balatro_ai/client.py](balatro_ai/client.py)：可复用的 `BalatroClient`（内置阻塞事件同步等待与可选 JSONL 跑分日志记录，后续模式 B 自动评测可直接复用）。
   - [balatro_ai/formatter.py](balatro_ai/formatter.py)：面向人类与 LLM 的紧凑局面文本渲染器。
   - [balatro_cli.py](balatro_cli.py)（或 `python -m balatro_ai`）：完整 CLI 命令行入口。

---

## 快速开始（纯净 AI 模式）

> 注入或还原前，请先关闭正在运行的 `Balatro.exe`。

### 1. 安装纯净 AI Bridge（无修改器）

双击 [install_bridge.bat](install_bridge.bat) 或运行（可通过 `--game` 指定你的 `Balatro.exe` 路径）：

```bash
python patcher.py install-bridge --game "C:\Program Files (x86)\Steam\steamapps\common\Balatro\Balatro.exe"
python patcher.py status --game "C:\Program Files (x86)\Steam\steamapps\common\Balatro\Balatro.exe"
```

如需还原原版游戏，双击 [uninstall.bat](uninstall.bat) 或运行：

```bash
python patcher.py uninstall --game "C:\Program Files (x86)\Steam\steamapps\common\Balatro\Balatro.exe"
```

### 2. 启动游戏并连接

直接正常启动 `Balatro.exe`（或运行 `python balatro_cli.py launch`），然后查看局面：

```bash
python balatro_cli.py ping
python balatro_cli.py status
```

---

## CLI 常用命令

所有命令均支持全局参数：`--json`（JSON 输出）、`--compact`（精简输出）、`--no-wait`（不等待动画结算）、`--port <端口>`、`--log <runs/xxx.jsonl>`。

### 开局与系统
| 命令 | 说明 |
| --- | --- |
| `python balatro_cli.py status` | 查看当前完整局面（阶段、盲注、手牌、小丑、消耗牌、商店、牌型、牌库统计与合法操作） |
| `python balatro_cli.py wait` | 等待游戏启动并进入可操作稳定状态 |
| `python balatro_cli.py speed 4` | 设置游戏动画倍速（`0.5` ~ `16`） |
| `python balatro_cli.py start --deck b_red --stake 1 [--seed SEED]` | 开新局（支持指定牌组、1~8 赌注、固定种子） |
| `python balatro_cli.py continue` | 从主菜单继续存档对局 |
| `python balatro_cli.py endless` | 通关 Ante 8 后进入无尽模式继续冲高分 |
| `python balatro_cli.py dismiss` | 关闭当前弹窗覆盖层 |
| `python balatro_cli.py menu` | 返回主菜单 |

### 盲注与出牌
| 命令 | 说明 |
| --- | --- |
| `python balatro_cli.py blind select` | 选择当前盲注开始回合 |
| `python balatro_cli.py blind skip` | 跳过小盲注 / 大盲注并领取跳盲注标签 |
| `python balatro_cli.py blind reroll` | 重掷 Boss 盲注（需拥有对应优惠券且资金充足） |
| `python balatro_cli.py preview 1 2 3 4 5` | 预览选中手牌构成的牌型与基础筹码/倍率（不出牌，暗牌保持隐藏） |
| `python balatro_cli.py play 1 3 4 5 7` | 按 1-based 序号打出 1~5 张手牌 |
| `python balatro_cli.py discard 2 6` | 按 1-based 序号弃掉 1~5 张手牌 |
| `python balatro_cli.py sort rank` / `sort suit` | 按点数或花色整理手牌 |
| `python balatro_cli.py reorder jokers 1 4` | 将第 1 张小丑移动到第 4 位（也支持 `hand`、`consumables` 或 `--order 3 1 2`） |
| `python balatro_cli.py cashout` | 回合结算领取赏金进入商店 |

### 商店、卡包与卡牌管理
| 命令 | 说明 |
| --- | --- |
| `python balatro_cli.py shop buy 1 [--use]` | 购买商店第 1 张商品（加 `--use` 可即买即用消耗牌） |
| `python balatro_cli.py shop voucher 1` | 购买商店第 1 张优惠券 |
| `python balatro_cli.py shop pack 1` | 购买并打开第 1 个补充包 |
| `python balatro_cli.py shop reroll` | 重掷商店商品 |
| `python balatro_cli.py shop next` | 离开商店进入下一盲注 |
| `python balatro_cli.py pack pick 2 [--targets 1 3]` | 从补充包选第 2 张牌（需选定手牌的塔罗/幻灵牌用 `--targets` 指定） |
| `python balatro_cli.py pack skip` | 跳过当前补充包 |
| `python balatro_cli.py use 1 [--targets 2]` | 使用消耗牌槽中的第 1 张牌 |
| `python balatro_cli.py sell joker 2` | 出售第 2 张小丑牌（也可 `sell consumable 1`） |

---

## 附录：旧版修改器模式

原有的本地修改器脚本仍保留在 [trainer/trainer.lua](trainer/trainer.lua) 中，如需切换回纯修改器模式可运行 `python patcher.py install-trainer`；切换回纯净 AI 模式运行 `python patcher.py install-bridge`（两种模式均从 `Balatro.exe.orig` 独立重建，互不残留）。
