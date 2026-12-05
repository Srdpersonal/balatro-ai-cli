from __future__ import annotations

from typing import Any

SUIT_SYMBOLS = {
    "Spades": "♠",
    "Hearts": "♥",
    "Clubs": "♣",
    "Diamonds": "♦",
}

RANK_SHORT = {
    "Ace": "A",
    "King": "K",
    "Queen": "Q",
    "Jack": "J",
    "10": "10",
    "9": "9",
    "8": "8",
    "7": "7",
    "6": "6",
    "5": "5",
    "4": "4",
    "3": "3",
    "2": "2",
    "Stone": "Stone",
}

RANK_ORDER = ["Ace", "King", "Queen", "Jack", "10", "9", "8", "7", "6", "5", "4", "3", "2", "Stone"]


def _fmt_num(val: Any) -> str:
    if val is None:
        return "0"
    if isinstance(val, (int, float)):
        if abs(val) >= 1e9:
            return f"{val:.3e}"
        if float(val).is_integer():
            return f"{int(val):,}"
        return f"{val:,.2f}"
    return str(val)


def _fmt_playing_card(c: dict[str, Any]) -> str:
    idx = c.get("index")
    if c.get("face_down"):
        flags = ["FACE DOWN"]
        if c.get("forced_selection"):
            flags.append("FORCED")
        if c.get("debuffed"):
            flags.append("DEBUFFED")
        return f"[{idx}] ?? ({', '.join(flags)})"

    rank = RANK_SHORT.get(str(c.get("rank", "?")), str(c.get("rank", "?")))
    suit_raw = str(c.get("suit", ""))
    suit = SUIT_SYMBOLS.get(suit_raw, suit_raw)
    core = "Stone" if rank == "Stone" else f"{rank}{suit}"

    tags: list[str] = []
    if c.get("enhancement"):
        tags.append(str(c["enhancement"]))
    if c.get("edition"):
        tags.append(str(c["edition"]))
    if c.get("seal"):
        tags.append(f"{c['seal']} Seal")
    if c.get("bonus_chips"):
        tags.append(f"+{c['bonus_chips']}c")
    if c.get("debuffed"):
        tags.append("DEBUFFED")
    if c.get("forced_selection"):
        tags.append("FORCED")
    if c.get("highlighted"):
        tags.append("*")

    suffix = f" ({', '.join(tags)})" if tags else ""
    return f"[{idx}] {core}{suffix}"


def _fmt_card_tags(item: dict[str, Any]) -> str:
    tags: list[str] = []
    if item.get("edition"):
        tags.append(str(item["edition"]))
    if item.get("eternal"):
        tags.append("Eternal")
    if item.get("perishable"):
        tally = item.get("perish_tally")
        tags.append(f"Perishable({tally})" if tally is not None else "Perishable")
    if item.get("rental"):
        tags.append("Rental")
    if item.get("debuffed"):
        tags.append("DEBUFFED")
    return f" [{', '.join(tags)}]" if tags else ""


def format_state(st: dict[str, Any], show_deck: bool = True, show_hands: bool = True) -> str:
    lines: list[str] = []
    state_name = st.get("state", "UNKNOWN")
    overlay = st.get("overlay", "NONE")
    ready = st.get("ready", False)
    busy_reason = st.get("busy_reason")

    header = f"=== BALATRO | State: {state_name}"
    if overlay != "NONE":
        header += f" | Overlay: {overlay}"
    if not ready:
        header += f" | BUSY ({busy_reason})"
    header += f" | Speed: {st.get('gamespeed', 1)}x ==="
    lines.append(header)

    run = st.get("run")
    if run:
        mode_tag = " [ENDLESS]" if run.get("endless") else (" [WON]" if run.get("won") else "")
        lines.append(
            f"Run: Ante {run.get('ante')}/{run.get('win_ante')}{mode_tag} | Round {run.get('round')} | "
            f"${run.get('dollars')} | Hands {run.get('hands_left')}/{run.get('base_hands')} | "
            f"Discards {run.get('discards_left')}/{run.get('base_discards')} | "
            f"Best Hand: {_fmt_num(run.get('best_hand'))}"
        )
        lines.append(
            f"Deck: {run.get('deck')} ({run.get('deck_key')}) | Stake {run.get('stake')} | "
            f"Seed: {run.get('seed')}{' (seeded)' if run.get('seeded') else ''}"
        )

    # Overlay alerts
    if overlay == "WIN":
        lines.append("\n*** YOU WIN (Ante 8 Cleared)! ***")
        lines.append("Commands: `endless` (continue to Endless Mode for higher scores) | `start` | `menu`")
    elif overlay == "GAME_OVER" or state_name == "GAME_OVER":
        lines.append("\n*** GAME OVER ***")
        if run:
            lines.append(
                f"Final Scoreboard: Ante {run.get('ante')} | Round {run.get('round')} | "
                f"Best Single Hand: {_fmt_num(run.get('best_hand'))} | "
                f"Most Played: {run.get('most_played_hand')} | Won: {run.get('won')}"
            )
    elif overlay == "OTHER":
        lines.append("\n[Notice] An overlay popup is open. Run `dismiss` to close it.")

    # Main Menu info
    if state_name == "MENU":
        lines.append(f"Saved run available: {'Yes' if st.get('has_saved_run') else 'No'}")
        decks = [d for d in (st.get("available_decks") or []) if d.get("unlocked")]
        if decks:
            deck_str = ", ".join(f"{d['key']}({d['name']})" for d in decks)
            lines.append(f"Unlocked decks: {deck_str}")

    # Active Blind
    blind = st.get("blind")
    if blind and state_name in ("SELECTING_HAND", "HAND_PLAYED", "DRAW_TO_HAND", "ROUND_EVAL"):
        cur_chips = (run or {}).get("chips", 0)
        req_chips = blind.get("chips_required", 0)
        rem = max(0, req_chips - cur_chips) if isinstance(req_chips, (int, float)) and isinstance(cur_chips, (int, float)) else 0
        bline = (
            f"\nBlind [{blind.get('type') or 'Active'}]: {blind.get('name')} | "
            f"Score: {_fmt_num(cur_chips)} / {_fmt_num(req_chips)} (need {_fmt_num(rem)}) | "
            f"Reward: ${blind.get('reward', 0)}"
        )
        if blind.get("disabled"):
            bline += " [DISABLED]"
        lines.append(bline)
        if blind.get("debuff_text"):
            lines.append(f"  Blind Rule: {blind['debuff_text']}")

    # Blind Select
    bs = st.get("blind_select")
    if bs:
        lines.append(f"\nBlind Select (On Deck: {bs.get('on_deck')}):")
        for b in bs.get("blinds", []):
            marker = ">>>" if b.get("type") == bs.get("on_deck") else "   "
            line = (
                f"  {marker} {b['type']:5s} [{b['status']:8s}] {b['name']} | "
                f"Target: {_fmt_num(b['chips_required'])} | Reward: ${b['reward']}"
            )
            lines.append(line)
            if b.get("debuff_text"):
                lines.append(f"        Rule: {b['debuff_text']}")
            if b.get("tag_name"):
                lines.append(f"        Skip Tag: {b['tag_name']} — {b.get('tag_desc', '')}")
        if bs.get("can_reroll_boss"):
            lines.append(f"  (Boss Reroll available: ${bs.get('boss_reroll_cost', 10)})")

    # Round Eval
    reval = st.get("round_eval")
    if reval:
        lines.append(
            f"\nRound Evaluation: Cash Out +${reval.get('cash_out_dollars', 0)} "
            f"({'READY' if reval.get('cash_out_ready') else 'tallying...'})"
        )

    # Jokers
    jokers = st.get("jokers")
    if run and jokers is not None:
        lines.append(f"\nJokers ({run.get('joker_count', len(jokers))}/{run.get('joker_slots', 0)}):")
        if not jokers:
            lines.append("  (none)")
        else:
            for j in jokers:
                if j.get("face_down"):
                    lines.append(f"  [{j['index']}] ?? (Face Down Joker){_fmt_card_tags(j)} (sell ${j.get('sell_cost', 0)})")
                else:
                    desc = j.get("description") or ""
                    sell_s = f"sell ${j.get('sell_cost', 0)}" if j.get("can_sell") else "cannot sell"
                    lines.append(f"  [{j['index']}] {j.get('name')}{_fmt_card_tags(j)} ({sell_s}) — {desc}")

    # Consumables
    consumables = st.get("consumables")
    if run and consumables is not None:
        lines.append(f"\nConsumables ({run.get('consumable_count', len(consumables))}/{run.get('consumable_slots', 0)}):")
        if not consumables:
            lines.append("  (none)")
        else:
            for c in consumables:
                t_hint = ""
                if c.get("max_targets", 0) > 0:
                    t_hint = f", targets {c.get('min_targets', 1)}..{c['max_targets']}"
                usable = "USABLE" if c.get("can_use") else "not usable now"
                lines.append(
                    f"  [{c['index']}] {c.get('name')} ({c.get('set')}{t_hint}, {usable}, sell ${c.get('sell_cost', 0)}) "
                    f"— {c.get('description', '')}"
                )

    # Shop
    shop = st.get("shop")
    if shop:
        reroll_s = f"${shop.get('reroll_cost', 0)}"
        if shop.get("free_rerolls", 0) > 0:
            reroll_s += f" (free rerolls: {shop['free_rerolls']})"
        lines.append(f"\nShop (Reroll: {reroll_s}, {'can reroll' if shop.get('can_reroll') else 'insufficient $'}):")
        lines.append("  Cards:")
        if not shop.get("cards"):
            lines.append("    (empty)")
        for item in shop.get("cards", []):
            flags = []
            if item.get("can_buy"):
                flags.append("buy")
            if item.get("can_buy_and_use"):
                flags.append("buy --use")
            flag_s = f" [{' / '.join(flags)}]" if flags else " [cannot buy]"
            lines.append(
                f"    [{item['index']}] ${item.get('cost', 0)} {item.get('name')} ({item.get('set')})"
                f"{_fmt_card_tags(item)}{flag_s} — {item.get('description', '')}"
            )
        lines.append("  Vouchers:")
        if not shop.get("vouchers"):
            lines.append("    (none)")
        for item in shop.get("vouchers", []):
            flag_s = " [redeem]" if item.get("can_redeem") else " [cannot afford]"
            lines.append(
                f"    [{item['index']}] ${item.get('cost', 0)} {item.get('name')}{flag_s} — {item.get('description', '')}"
            )
        lines.append("  Boosters:")
        if not shop.get("boosters"):
            lines.append("    (none)")
        for item in shop.get("boosters", []):
            flag_s = " [open]" if item.get("can_open") else " [cannot afford]"
            lines.append(
                f"    [{item['index']}] ${item.get('cost', 0)} {item.get('name')}{flag_s} — {item.get('description', '')}"
            )

    # Booster Pack
    pack = st.get("pack")
    if pack:
        lines.append(f"\nBooster Pack ({pack.get('type')} | Choices Left: {pack.get('choices_left', 1)}):")
        for item in pack.get("cards", []):
            t_hint = ""
            if item.get("max_targets", 0) > 0:
                t_hint = f", --targets {item.get('min_targets', 1)}..{item['max_targets']}"
            pick_s = "pick" if item.get("can_pick") else "unavailable"
            lines.append(
                f"  [{item['index']}] {item.get('name')} ({item.get('set')}{t_hint})"
                f"{_fmt_card_tags(item)} [{pick_s}] — {item.get('description', '')}"
            )

    # Hand
    hand = st.get("hand")
    if hand is not None:
        lines.append(f"\nHand ({len(hand)} cards):")
        if not hand:
            lines.append("  (empty)")
        else:
            lines.append("  " + "  ".join(_fmt_playing_card(c) for c in hand))

    # Active Tags & Redeemed Vouchers (compact)
    tags = st.get("tags") or []
    if tags:
        lines.append("\nActive Tags: " + " ; ".join(f"{t['name']} ({t.get('description', '')})" for t in tags))
    vouchers_used = st.get("vouchers_used") or []
    if vouchers_used:
        lines.append("Vouchers: " + ", ".join(v["name"] for v in vouchers_used))

    # Poker Hands (compact)
    if show_hands and st.get("poker_hands"):
        parts = [
            f"{h['name']} Lv.{h['level']}({_fmt_num(h['chips'])}x{_fmt_num(h['mult'])})"
            for h in st["poker_hands"]
        ]
        lines.append("\nPoker Hands:")
        for i in range(0, len(parts), 3):
            lines.append("  " + " | ".join(parts[i : i + 3]))

    # Fair Deck Summary
    ds = st.get("deck_summary")
    if show_deck and ds:
        bs_suit = ds.get("by_suit") or {}
        suit_s = (
            f"♠{bs_suit.get('Spades', 0)} ♥{bs_suit.get('Hearts', 0)} "
            f"♣{bs_suit.get('Clubs', 0)} ♦{bs_suit.get('Diamonds', 0)}"
        )
        if bs_suit.get("Stone", 0):
            suit_s += f" Stone:{bs_suit['Stone']}"
        by_rank = ds.get("by_rank") or {}
        rank_parts = [f"{RANK_SHORT.get(r, r)}:{by_rank[r]}" for r in RANK_ORDER if by_rank.get(r)]
        lines.append(
            f"\nDeck ({ds.get('remaining', 0)}/{ds.get('total', 0)} remaining, unordered): "
            f"{suit_s} | Enh:{ds.get('enhanced_count', 0)} Seal:{ds.get('sealed_count', 0)} Ed:{ds.get('edition_count', 0)}"
        )
        if rank_parts:
            lines.append("  Ranks: " + " ".join(rank_parts))

    # Legal actions
    legal = st.get("legal_actions") or []
    if legal:
        lines.append("\nLegal Actions: " + ", ".join(legal))

    return "\n".join(lines)
