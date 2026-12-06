# Balatro AI CLI & Native Bridge

**English** | [中文](README_zh.md)

A **pure, fair-play AI CLI and in-game Lua RPC bridge** for Balatro (`v1.0.1o-FULL`, LÖVE 2D engine). It enables Coding Agents and external scripts to inspect real-time game state, reason over strategy, and drive live Balatro runs directly in the actual game window—without any cheats or trainers.

## Live Demo

In an unseeded, strictly fair live run (Red Deck / White Stake), an AI agent autonomously played via this CLI—farming economy with Mail-In Rebate, assembling a `Baron + Hanging Chad + Photograph + Constellation` engine, applying Blue Seal via Spectral Packs, cloning Polychrome face cards with Death, and scoring **8,959,586** in Ante 6 Boss (*The Serpent*):

| Live Game Window (`1,860,808` one-shot on Ante 7 Boss, `AI Bridge :12346 [Fair]` badge) | AI Agent Autonomous CLI Decision Loop (Ante 6 Big Blind & Shop) |
| :---: | :---: |
| ![Balatro AI Bridge live gameplay](assets/gameplay-boss-1.86m.jpg) | ![AI Agent CLI workflow](assets/agent-workflow.jpg) |

## Architecture

1. **In-Game Lua Bridge** ([bridge/ai_bridge.lua](bridge/ai_bridge.lua), [bridge/json.lua](bridge/json.lua))
   - Cleanly rebuilt and injected from a pristine backup (`Balatro.exe.orig`) via `python patcher.py install-bridge` with **zero trainer or cheat code**.
   - Reuses the native LuaSocket bundled inside `love.dll` to serve a non-blocking local JSON-Lines TCP RPC endpoint on `127.0.0.1:12346` (configurable via `BALATRO_BRIDGE_PORT`).
   - **Strict Fair-Play Guarantees**:
     - Enforces the exact same legality checks as the native UI (funds, slots, Boss Blind constraints, forced selections, etc.).
     - Face-down cards (hand cards and flipped Jokers during Boss Blinds) stay hidden and are never leaked.
     - Deck inspection returns only **unordered deck composition counts** matching the in-game "View Deck" panel—never draw-pile order.
   - Displays a minimal `AI Bridge :12346 [Fair]` badge in the top-left corner (toggle visibility anytime with `F12`).
   - Uses lightweight `poll` RPC and safe description serialization to prevent `DynaText`/`Moveable` memory and FPS leaks over long runs.

2. **Python Client & CLI** ([balatro_ai/](balatro_ai/), [balatro_cli.py](balatro_cli.py))
   - [balatro_ai/client.py](balatro_ai/client.py): Reusable `BalatroClient` with blocking-event synchronization and optional JSONL run logging (ready for automated multi-model benchmarking).
   - [balatro_ai/formatter.py](balatro_ai/formatter.py): Compact, LLM- and human-friendly text state renderer.
   - [balatro_cli.py](balatro_cli.py) (or `python -m balatro_ai`): Full command-line interface covering every game phase.

---

## Quick Start (Pure Fair AI Mode)

> Close `Balatro.exe` before installing or uninstalling the bridge.

### 1. Install the Pure AI Bridge

Run `patcher.py` pointing to your `Balatro.exe` (or double-click [install_bridge.bat](install_bridge.bat) if using the configured path):

```bash
python patcher.py install-bridge --game "C:\Program Files (x86)\Steam\steamapps\common\Balatro\Balatro.exe"
python patcher.py status --game "C:\Program Files (x86)\Steam\steamapps\common\Balatro\Balatro.exe"
```

To restore the original unpatched `Balatro.exe` at any time (or double-click [uninstall.bat](uninstall.bat)):

```bash
python patcher.py uninstall --game "C:\Program Files (x86)\Steam\steamapps\common\Balatro\Balatro.exe"
```

### 2. Launch Balatro & Connect

Launch `Balatro.exe` normally (or via `python balatro_cli.py launch --game <path>`), then check the bridge connection and live game state:

```bash
python balatro_cli.py ping
python balatro_cli.py status
```

---

## CLI Reference

All commands accept global flags: `--json` (raw JSON output), `--compact` (concise state view), `--no-wait` (return immediately without waiting for animations), `--port <port>`, `--timeout <sec>`, and `--log <runs/run.jsonl>`.

### Run & System Controls
| Command | Description |
| --- | --- |
| `python balatro_cli.py status` | Show current full game state (phase, blinds, hand, Jokers, consumables, shop, hand levels, deck counts, legal actions) |
| `python balatro_cli.py wait` | Wait until the game is connected and settled in an interactive state |
| `python balatro_cli.py speed 4` | Set game animation speed (`0.5` ~ `16`) |
| `python balatro_cli.py start --deck b_red --stake 1 [--seed SEED]` | Start a new run (supports deck ID, stake `1..8`, optional seed) |
| `python balatro_cli.py continue` | Continue a saved run directly from the Main Menu (auto-loads `save.jkr`) |
| `python balatro_cli.py endless` | Dismiss the Ante 8 Victory screen and continue into Endless Mode |
| `python balatro_cli.py dismiss` | Dismiss the active overlay menu |
| `python balatro_cli.py menu` | Return to the Main Menu |

### Blinds & Playing Hands
| Command | Description |
| --- | --- |
| `python balatro_cli.py blind select` | Enter the current blind |
| `python balatro_cli.py blind skip` | Skip Small/Big Blind to claim its Skip Tag |
| `python balatro_cli.py blind reroll` | Reroll the Boss Blind (requires Director's Cut / Retcon and sufficient funds) |
| `python balatro_cli.py preview 1 2 3 4 5` | Preview the poker hand type and base Chips/Mult for selected cards (fair-play safe on face-down cards) |
| `python balatro_cli.py play 1 3 4 5 7` | Play 1–5 hand cards by 1-based index |
| `python balatro_cli.py discard 2 6` | Discard 1–5 hand cards by 1-based index |
| `python balatro_cli.py sort rank` / `sort suit` | Sort hand by rank or suit |
| `python balatro_cli.py reorder jokers 1 4` | Move Joker `#1` to slot `#4` (also supports `hand`, `consumables`, or `--order 3 1 2`) |
| `python balatro_cli.py cashout` | Collect round rewards and enter the shop |

### Shop, Booster Packs & Card Management
| Command | Description |
| --- | --- |
| `python balatro_cli.py shop buy 1 [--use]` | Buy shop card `#1` (add `--use` to immediately buy & use a Planet/Tarot/Spectral) |
| `python balatro_cli.py shop voucher 1` | Buy shop voucher `#1` |
| `python balatro_cli.py shop pack 1` | Buy and open booster pack `#1` |
| `python balatro_cli.py shop reroll` | Reroll shop offerings |
| `python balatro_cli.py shop next` | Leave the shop and advance to Blind Select |
| `python balatro_cli.py pack pick 2 [--targets 1 3]` | Pick card `#2` from an open booster pack (pass `--targets` for hand-targeting Tarots/Spectrals) |
| `python balatro_cli.py pack skip` | Skip the current booster pack |
| `python balatro_cli.py use 1 [--targets 2]` | Use consumable `#1` (pass `--targets` if it targets hand cards) |
| `python balatro_cli.py sell joker 2` | Sell Joker `#2` (also supports `sell consumable 1`) |

---

## Appendix: Legacy Trainer Mode

The original standalone trainer script is kept separately in [trainer/trainer.lua](trainer/trainer.lua). To switch to trainer-only mode, run `python patcher.py install-trainer`; to switch back to pure fair AI mode, run `python patcher.py install-bridge`. Both modes rebuild cleanly from `Balatro.exe.orig` and never mix code.
