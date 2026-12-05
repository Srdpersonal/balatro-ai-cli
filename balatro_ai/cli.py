from __future__ import annotations

import argparse
import json
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

from .client import BalatroClient, BridgeError
from .formatter import format_state

DEFAULT_GAME_EXE = Path(r"c:\Users\Genius\Desktop\Balatro.Build.17459173\Balatro.exe")


def _configure_stdio() -> None:
    for stream in (sys.stdout, sys.stderr):
        if hasattr(stream, "reconfigure"):
            try:
                stream.reconfigure(encoding="utf-8", errors="replace")
            except Exception:
                pass


def _print_output(data: dict[str, Any], as_json: bool, is_state: bool = True, compact: bool = False) -> None:
    if as_json:
        print(json.dumps(data, ensure_ascii=False, indent=2))
        return
    if is_state and "state" in data and "ready" in data:
        print(format_state(data, show_deck=not compact, show_hands=not compact))
    else:
        print(json.dumps(data, ensure_ascii=False, indent=2))


def _launch_game(args: argparse.Namespace) -> int:
    game_exe = Path(args.game)
    if not game_exe.is_file():
        print(f"[错误] 找不到游戏程序: {game_exe}", file=sys.stderr)
        return 1

    # Check if bridge is already reachable
    client = BalatroClient(host=args.host, port=args.port, timeout=2.0)
    try:
        info = client.ping()
        print(f"Balatro AI Bridge 已在运行 (port={info.get('port')}, game={info.get('game_version')}).")
        if args.wait:
            st = client.wait_ready(timeout=args.timeout, min_delay=0.0)
            _print_output(st, args.json, is_state=True, compact=args.compact)
        return 0
    except BridgeError:
        pass
    finally:
        client.close()

    popen_kwargs: dict[str, Any] = {
        "cwd": str(game_exe.parent),
        "stdin": subprocess.DEVNULL,
        "stdout": subprocess.DEVNULL,
        "stderr": subprocess.DEVNULL,
        "close_fds": True,
    }
    if sys.platform == "win32":
        popen_kwargs["creationflags"] = (
            getattr(subprocess, "DETACHED_PROCESS", 0)
            | getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0)
        )
    subprocess.Popen([str(game_exe)], **popen_kwargs)
    print(f"已启动 {game_exe}，正在等待 AI Bridge ({client.host}:{client.port}) 就绪...")

    deadline = time.monotonic() + args.timeout
    while time.monotonic() < deadline:
        c = BalatroClient(host=args.host, port=args.port, timeout=2.0)
        try:
            c.ping()
            if args.wait:
                st = c.wait_ready(timeout=max(5.0, deadline - time.monotonic()), min_delay=0.1)
                _print_output(st, args.json, is_state=True, compact=args.compact)
            else:
                print("AI Bridge 已上线。")
            return 0
        except BridgeError:
            time.sleep(0.35)
        finally:
            c.close()

    print(
        f"[错误] 启动后 {args.timeout:.0f}s 内未检测到 AI Bridge。"
        "请确认已执行 `python patcher.py install-bridge`。",
        file=sys.stderr,
    )
    return 1


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="balatro_cli.py",
        description="Balatro (小丑牌) AI CLI — 纯净无作弊原生控制工具",
    )
    parser.add_argument("--host", default="127.0.0.1", help="Bridge host (default: 127.0.0.1)")
    parser.add_argument("--port", type=int, default=None, help="Bridge port (default: 12346 / BALATRO_BRIDGE_PORT)")
    parser.add_argument("--json", action="store_true", help="以 JSON 格式输出")
    parser.add_argument("--compact", action="store_true", help="精简文本输出（隐藏牌库与牌型表）")
    parser.add_argument("--no-wait", action="store_true", help="发出动作后不等待动画结算直接返回")
    parser.add_argument("--timeout", type=float, default=35.0, help="等待状态稳定超时秒数 (default: 35)")
    parser.add_argument("--log", type=str, default=None, help="追加记录操作日志到 JSONL 文件")

    sub = parser.add_subparsers(dest="cmd", required=True)

    sub.add_parser("ping", help="测试与游戏内 AI Bridge 的连接")
    sub.add_parser("status", aliases=["state"], help="查看当前完整游戏局面")
    sub.add_parser("wait", help="等待游戏进入可操作稳定状态并输出局面")

    p_launch = sub.add_parser("launch", help="启动 Balatro.exe 并等待 AI Bridge 就绪")
    p_launch.add_argument("--game", default=str(DEFAULT_GAME_EXE), help="Balatro.exe 路径")
    p_launch.add_argument("--no-wait-ready", dest="wait", action="store_false", default=True, help="仅等待端口上线，不等主菜单就绪")

    p_speed = sub.add_parser("speed", help="设置游戏动画倍速 (0.5 ~ 16)")
    p_speed.add_argument("value", type=float, help="倍速，例如 1, 2, 4, 8, 16")

    p_start = sub.add_parser("start", help="开始新的一局")
    p_start.add_argument("--deck", default="b_red", help="牌组 key 或名称 (默认 b_red / red)")
    p_start.add_argument("--stake", type=int, default=1, help="赌注等级 1..8 (默认 1 白注)")
    p_start.add_argument("--seed", default=None, help="固定种子 (可选，方便多模型同种子对比)")

    sub.add_parser("continue", help="从主菜单继续上次存档对局")
    sub.add_parser("menu", help="返回主菜单")
    sub.add_parser("endless", help="通关 Ante 8 后进入无尽模式继续刷高分")
    sub.add_parser("dismiss", help="关闭当前弹窗覆盖层")

    p_blind = sub.add_parser("blind", help="盲注阶段操作: select | skip | reroll")
    p_blind.add_argument("action", choices=["select", "skip", "reroll"], help="选择盲注 / 跳过盲注 / 重掷 Boss")

    p_preview = sub.add_parser("preview", help="预览选中手牌构成的牌型（不出牌，暗牌保持隐藏）")
    p_preview.add_argument("indices", type=int, nargs="+", help="1-based 手牌序号 (1..5 张)")

    p_play = sub.add_parser("play", help="打出指定序号的手牌")
    p_play.add_argument("indices", type=int, nargs="+", help="1-based 手牌序号 (1..5 张)")

    p_discard = sub.add_parser("discard", help="弃掉指定序号的手牌")
    p_discard.add_argument("indices", type=int, nargs="+", help="1-based 手牌序号 (1..5 张)")

    p_sort = sub.add_parser("sort", help="按点数或花色整理手牌")
    p_sort.add_argument("by", choices=["rank", "suit"], help="排序方式")

    p_reorder = sub.add_parser("reorder", help="调整小丑/手牌/消耗牌顺序")
    p_reorder.add_argument("area", choices=["jokers", "joker", "hand", "consumables", "consumable"], help="区域")
    p_reorder.add_argument("positions", type=int, nargs="*", help="两个参数: <from> <to>")
    p_reorder.add_argument("--order", type=int, nargs="+", default=None, help="完整新顺序排列，如 --order 3 1 2")

    sub.add_parser("cashout", help="回合结算领取赏金进入商店")

    p_shop = sub.add_parser("shop", help="商店操作")
    shop_sub = p_shop.add_subparsers(dest="shop_action", required=True)
    p_sbuy = shop_sub.add_parser("buy", help="购买商店货架卡牌")
    p_sbuy.add_argument("index", type=int, help="1-based 商品序号")
    p_sbuy.add_argument("--use", action="store_true", help="购买并立即使用（适用于消耗牌）")
    p_sv = shop_sub.add_parser("voucher", help="购买优惠券")
    p_sv.add_argument("index", type=int, help="1-based 优惠券序号")
    p_sp = shop_sub.add_parser("pack", help="购买并打开补充包")
    p_sp.add_argument("index", type=int, help="1-based 补充包序号")
    shop_sub.add_parser("reroll", help="重掷商店商品")
    shop_sub.add_parser("next", help="离开商店进入下一盲注")

    p_pack = sub.add_parser("pack", help="开包阶段操作")
    pack_sub = p_pack.add_subparsers(dest="pack_action", required=True)
    p_ppick = pack_sub.add_parser("pick", help="从补充包选择一张牌")
    p_ppick.add_argument("index", type=int, help="1-based 包内卡牌序号")
    p_ppick.add_argument("--targets", type=int, nargs="+", default=None, help="需要指定手牌目标的塔罗/幻灵牌的 1-based 手牌序号")
    pack_sub.add_parser("skip", help="跳过当前补充包")

    p_use = sub.add_parser("use", help="使用消耗牌槽中的卡牌")
    p_use.add_argument("index", type=int, help="1-based 消耗牌序号")
    p_use.add_argument("--targets", type=int, nargs="+", default=None, help="目标手牌 1-based 序号")

    p_sell = sub.add_parser("sell", help="出售小丑牌或消耗牌")
    p_sell.add_argument("area", choices=["joker", "jokers", "consumable", "consumables"], help="区域")
    p_sell.add_argument("index", type=int, help="1-based 卡牌序号")

    return parser


def main(argv: list[str] | None = None) -> int:
    _configure_stdio()
    parser = build_parser()
    args = parser.parse_args(argv)

    if args.cmd == "launch":
        return _launch_game(args)

    wait = not args.no_wait
    client = BalatroClient(
        host=args.host,
        port=args.port,
        timeout=min(15.0, args.timeout),
        log_path=args.log,
    )

    try:
        if args.cmd == "ping":
            res = client.ping()
            _print_output(res, args.json, is_state=False)
        elif args.cmd in ("status", "state"):
            res = client.state()
            _print_output(res, args.json, is_state=True, compact=args.compact)
        elif args.cmd == "wait":
            deadline = time.monotonic() + args.timeout
            while True:
                try:
                    client.ping()
                    break
                except BridgeError:
                    if time.monotonic() >= deadline:
                        raise
                    time.sleep(0.25)
            res = client.wait_ready(timeout=max(1.0, deadline - time.monotonic()), min_delay=0.0)
            _print_output(res, args.json, is_state=True, compact=args.compact)
        elif args.cmd == "speed":
            res = client.set_speed(args.value)
            _print_output(res, args.json, is_state=False)
        elif args.cmd == "start":
            res = client.start_run(deck=args.deck, stake=args.stake, seed=args.seed, wait=wait, wait_timeout=args.timeout)
            _print_output(res, args.json, is_state=wait, compact=args.compact)
        elif args.cmd == "continue":
            res = client.continue_run(wait=wait, wait_timeout=args.timeout)
            _print_output(res, args.json, is_state=wait, compact=args.compact)
        elif args.cmd == "menu":
            res = client.go_to_menu(wait=wait, wait_timeout=args.timeout)
            _print_output(res, args.json, is_state=wait, compact=args.compact)
        elif args.cmd == "endless":
            res = client.continue_endless(wait=wait, wait_timeout=args.timeout)
            _print_output(res, args.json, is_state=wait, compact=args.compact)
        elif args.cmd == "dismiss":
            res = client.dismiss_overlay(wait=wait, wait_timeout=args.timeout)
            _print_output(res, args.json, is_state=wait, compact=args.compact)
        elif args.cmd == "blind":
            if args.action == "select":
                res = client.select_blind(wait=wait, wait_timeout=args.timeout)
            elif args.action == "skip":
                res = client.skip_blind(wait=wait, wait_timeout=args.timeout)
            else:
                res = client.reroll_boss(wait=wait, wait_timeout=args.timeout)
            _print_output(res, args.json, is_state=wait, compact=args.compact)
        elif args.cmd == "preview":
            res = client.preview_hand(args.indices)
            if args.json:
                _print_output(res, True, is_state=False)
            else:
                if res.get("face_down"):
                    warn = " [BOSS DEBUFFED!]" if res.get("boss_debuffed") else ""
                    print(f"Preview: ???? (contains face-down card){warn}")
                else:
                    warn = " [BOSS DEBUFFED!]" if res.get("boss_debuffed") else ""
                    print(
                        f"Preview: {res.get('disp_name')} (Lv.{res.get('level')}) — "
                        f"Base {res.get('chips')} x {res.get('mult')}{warn}"
                    )
        elif args.cmd == "play":
            res = client.play(args.indices, wait=wait, wait_timeout=args.timeout)
            _print_output(res, args.json, is_state=wait, compact=args.compact)
        elif args.cmd == "discard":
            res = client.discard(args.indices, wait=wait, wait_timeout=args.timeout)
            _print_output(res, args.json, is_state=wait, compact=args.compact)
        elif args.cmd == "sort":
            res = client.sort_hand(args.by, wait=wait)
            _print_output(res, args.json, is_state=wait, compact=args.compact)
        elif args.cmd == "reorder":
            if args.order is not None:
                res = client.reorder(args.area, order=args.order, wait=wait)
            elif len(args.positions) == 2:
                res = client.reorder(args.area, from_idx=args.positions[0], to_idx=args.positions[1], wait=wait)
            else:
                parser.error("reorder 需要 `<from> <to>` 两个序号，或者使用 `--order 3 1 2`")
            _print_output(res, args.json, is_state=wait, compact=args.compact)
        elif args.cmd == "cashout":
            res = client.cash_out(wait=wait, wait_timeout=args.timeout)
            _print_output(res, args.json, is_state=wait, compact=args.compact)
        elif args.cmd == "shop":
            if args.shop_action == "buy":
                res = client.shop_buy(args.index, use=args.use, wait=wait, wait_timeout=args.timeout)
            elif args.shop_action == "voucher":
                res = client.shop_redeem(args.index, wait=wait, wait_timeout=args.timeout)
            elif args.shop_action == "pack":
                res = client.shop_open_pack(args.index, wait=wait, wait_timeout=args.timeout)
            elif args.shop_action == "reroll":
                res = client.shop_reroll(wait=wait, wait_timeout=args.timeout)
            else:
                res = client.shop_next(wait=wait, wait_timeout=args.timeout)
            _print_output(res, args.json, is_state=wait, compact=args.compact)
        elif args.cmd == "pack":
            if args.pack_action == "pick":
                res = client.pack_pick(args.index, targets=args.targets, wait=wait, wait_timeout=args.timeout)
            else:
                res = client.pack_skip(wait=wait, wait_timeout=args.timeout)
            _print_output(res, args.json, is_state=wait, compact=args.compact)
        elif args.cmd == "use":
            res = client.use_consumable(args.index, targets=args.targets, wait=wait, wait_timeout=args.timeout)
            _print_output(res, args.json, is_state=wait, compact=args.compact)
        elif args.cmd == "sell":
            res = client.sell(args.area, args.index, wait=wait, wait_timeout=args.timeout)
            _print_output(res, args.json, is_state=wait, compact=args.compact)
        else:
            parser.error(f"未知命令: {args.cmd}")
        return 0
    except BridgeError as exc:
        print(f"[错误] {exc}", file=sys.stderr)
        return 1
    finally:
        client.close()


if __name__ == "__main__":
    raise SystemExit(main())
