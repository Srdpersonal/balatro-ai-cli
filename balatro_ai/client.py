from __future__ import annotations

import json
import os
import socket
import time
from pathlib import Path
from typing import Any


class BridgeError(RuntimeError):
    """Raised when the Balatro AI Bridge returns an error or cannot be reached."""


class BalatroClient:
    """TCP JSON-Lines client for the in-game Balatro AI Bridge."""

    def __init__(
        self,
        host: str = "127.0.0.1",
        port: int | None = None,
        timeout: float = 10.0,
        log_path: str | Path | None = None,
    ) -> None:
        self.host = host
        self.port = port if port is not None else int(os.getenv("BALATRO_BRIDGE_PORT", "12346"))
        self.timeout = timeout
        self._req_id = 0
        self._sock: socket.socket | None = None
        self._rfile: Any = None
        env_log = os.getenv("BALATRO_LOG_FILE")
        resolved_log = log_path or (Path(env_log) if env_log else None)
        self.log_path = Path(resolved_log) if resolved_log else None

    def close(self) -> None:
        if self._rfile is not None:
            try:
                self._rfile.close()
            except OSError:
                pass
            self._rfile = None
        if self._sock is not None:
            try:
                self._sock.close()
            except OSError:
                pass
            self._sock = None

    def __enter__(self) -> BalatroClient:
        return self

    def __exit__(self, *_: Any) -> None:
        self.close()

    def _ensure_connected(self) -> None:
        if self._sock is not None:
            return
        last_exc: OSError | None = None
        for retry in range(3):
            try:
                sock = socket.create_connection((self.host, self.port), timeout=self.timeout)
                sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                sock.settimeout(self.timeout)
                self._sock = sock
                self._rfile = sock.makefile("r", encoding="utf-8", newline="\n")
                return
            except OSError as exc:
                last_exc = exc
                # Retry briefly on transient Windows ephemeral-port contention (WSAEADDRINUSE = 10048)
                if getattr(exc, "winerror", None) == 10048 and retry < 2:
                    time.sleep(0.15 * (retry + 1))
                    continue
                break
        raise BridgeError(
            f"无法连接到 Balatro AI Bridge ({self.host}:{self.port}): {last_exc}。"
            "请确认已执行 `python patcher.py install-bridge` 并已启动 Balatro.exe。"
        ) from last_exc

    def call(self, method: str, params: dict[str, Any] | None = None) -> dict[str, Any]:
        self._req_id += 1
        req_id = self._req_id
        payload = json.dumps(
            {"id": req_id, "method": method, "params": params or {}},
            ensure_ascii=False,
        ) + "\n"
        encoded = payload.encode("utf-8")

        last_err: Exception | None = None
        for attempt in range(2):
            self._ensure_connected()
            assert self._sock is not None and self._rfile is not None
            try:
                self._sock.sendall(encoded)
                line = self._rfile.readline()
                if not line:
                    raise ConnectionError("bridge closed connection")
                resp = json.loads(line)
                if not resp.get("ok"):
                    raise BridgeError(resp.get("error") or "unknown bridge error")
                return resp.get("result", {})
            except BridgeError:
                raise
            except (OSError, ConnectionError, json.JSONDecodeError) as exc:
                last_err = exc
                self.close()
                if attempt == 0:
                    continue
                raise BridgeError(f"与 Balatro AI Bridge 通信失败: {exc}") from exc
        raise BridgeError(f"与 Balatro AI Bridge 通信失败: {last_err}")

    def _append_log(self, action: str, params: dict[str, Any], result: dict[str, Any], state: dict[str, Any] | None) -> None:
        if not self.log_path:
            return
        try:
            self.log_path.parent.mkdir(parents=True, exist_ok=True)
            entry = {
                "ts": time.time(),
                "action": action,
                "params": params,
                "result": result,
                "state_summary": {
                    "state": state.get("state"),
                    "overlay": state.get("overlay"),
                    "ante": (state.get("run") or {}).get("ante"),
                    "round": (state.get("run") or {}).get("round"),
                    "dollars": (state.get("run") or {}).get("dollars"),
                    "chips": (state.get("run") or {}).get("chips"),
                    "best_hand": (state.get("run") or {}).get("best_hand"),
                    "won": (state.get("run") or {}).get("won"),
                    "seed": (state.get("run") or {}).get("seed"),
                } if state else None,
            }
            with open(self.log_path, "a", encoding="utf-8") as f:
                f.write(json.dumps(entry, ensure_ascii=False) + "\n")
        except OSError:
            pass

    def wait_ready(
        self,
        timeout: float = 30.0,
        poll_interval: float = 0.10,
        settle_ticks: int = 2,
        min_delay: float = 0.18,
        expect_leave_state: str | None = None,
    ) -> dict[str, Any]:
        if min_delay > 0:
            time.sleep(min_delay)

        deadline = time.monotonic() + timeout
        ready_streak = 0
        last_poll: dict[str, Any] = {}
        left_initial = expect_leave_state is None
        use_poll = True

        while time.monotonic() < deadline:
            if use_poll:
                try:
                    st = self.call("poll")
                except BridgeError as exc:
                    if "unknown method: poll" in str(exc):
                        use_poll = False
                        st = self.call("state")
                    else:
                        raise
            else:
                st = self.call("state")
            last_poll = st
            if not left_initial and st.get("state") != expect_leave_state:
                left_initial = True

            if st.get("ready") and (left_initial or time.monotonic() > deadline - timeout + 1.5):
                ready_streak += 1
                if ready_streak >= settle_ticks:
                    return self.call("state") if use_poll else st
            else:
                ready_streak = 0
            time.sleep(poll_interval)

        raise BridgeError(
            f"等待游戏状态稳定超时 ({timeout:.1f}s): "
            f"state={last_poll.get('state')}, overlay={last_poll.get('overlay')}, "
            f"busy_reason={last_poll.get('busy_reason')}"
        )

    def _dispatch(
        self,
        method: str,
        params: dict[str, Any] | None = None,
        wait: bool = True,
        wait_timeout: float = 30.0,
        min_delay: float = 0.2,
        expect_leave_state: str | None = None,
    ) -> dict[str, Any]:
        res = self.call(method, params)
        if wait:
            st = self.wait_ready(
                timeout=wait_timeout,
                min_delay=min_delay,
                expect_leave_state=expect_leave_state,
            )
            self._append_log(method, params or {}, res, st)
            return st
        self._append_log(method, params or {}, res, None)
        return res

    # --- High-level typed methods (shared by CLI Mode A and future Runner Mode B) ---

    def ping(self) -> dict[str, Any]:
        return self.call("ping")

    def state(self) -> dict[str, Any]:
        return self.call("state")

    def set_speed(self, speed: float) -> dict[str, Any]:
        return self.call("set_speed", {"speed": speed})

    def start_run(
        self,
        deck: str = "b_red",
        stake: int = 1,
        seed: str | None = None,
        wait: bool = True,
        wait_timeout: float = 30.0,
    ) -> dict[str, Any]:
        params: dict[str, Any] = {"deck": deck, "stake": stake}
        if seed:
            params["seed"] = seed
        return self._dispatch(
            "start_run",
            params,
            wait=wait,
            wait_timeout=wait_timeout,
            min_delay=0.45,
            expect_leave_state="MENU",
        )

    def continue_run(self, wait: bool = True, wait_timeout: float = 30.0) -> dict[str, Any]:
        return self._dispatch(
            "continue_run",
            wait=wait,
            wait_timeout=wait_timeout,
            min_delay=0.45,
            expect_leave_state="MENU",
        )

    def go_to_menu(self, wait: bool = True, wait_timeout: float = 20.0) -> dict[str, Any]:
        return self._dispatch("go_to_menu", wait=wait, wait_timeout=wait_timeout, min_delay=0.35)

    def dismiss_overlay(self, wait: bool = True, wait_timeout: float = 15.0) -> dict[str, Any]:
        return self._dispatch("dismiss_overlay", wait=wait, wait_timeout=wait_timeout, min_delay=0.2)

    def continue_endless(self, wait: bool = True, wait_timeout: float = 15.0) -> dict[str, Any]:
        return self._dispatch("continue_endless", wait=wait, wait_timeout=wait_timeout, min_delay=0.25)

    def select_blind(self, wait: bool = True, wait_timeout: float = 30.0) -> dict[str, Any]:
        return self._dispatch(
            "select_blind",
            wait=wait,
            wait_timeout=wait_timeout,
            min_delay=0.35,
            expect_leave_state="BLIND_SELECT",
        )

    def skip_blind(self, wait: bool = True, wait_timeout: float = 30.0) -> dict[str, Any]:
        return self._dispatch("skip_blind", wait=wait, wait_timeout=wait_timeout, min_delay=0.35)

    def reroll_boss(self, wait: bool = True, wait_timeout: float = 20.0) -> dict[str, Any]:
        return self._dispatch("reroll_boss", wait=wait, wait_timeout=wait_timeout, min_delay=0.35)

    def preview_hand(self, indices: list[int]) -> dict[str, Any]:
        return self.call("preview_hand", {"indices": indices})

    def play(self, indices: list[int], wait: bool = True, wait_timeout: float = 45.0) -> dict[str, Any]:
        return self._dispatch(
            "play",
            {"indices": indices},
            wait=wait,
            wait_timeout=wait_timeout,
            min_delay=0.35,
        )

    def discard(self, indices: list[int], wait: bool = True, wait_timeout: float = 30.0) -> dict[str, Any]:
        return self._dispatch(
            "discard",
            {"indices": indices},
            wait=wait,
            wait_timeout=wait_timeout,
            min_delay=0.3,
        )

    def sort_hand(self, by: str = "rank", wait: bool = True) -> dict[str, Any]:
        return self._dispatch("sort_hand", {"by": by}, wait=wait, min_delay=0.05)

    def reorder(
        self,
        area: str,
        from_idx: int | None = None,
        to_idx: int | None = None,
        order: list[int] | None = None,
        wait: bool = True,
    ) -> dict[str, Any]:
        params: dict[str, Any] = {"area": area}
        if order is not None:
            params["order"] = order
        else:
            params["from"] = from_idx
            params["to"] = to_idx
        return self._dispatch("reorder", params, wait=wait, min_delay=0.08)

    def cash_out(self, wait: bool = True, wait_timeout: float = 30.0) -> dict[str, Any]:
        return self._dispatch(
            "cash_out",
            wait=wait,
            wait_timeout=wait_timeout,
            min_delay=0.35,
            expect_leave_state="ROUND_EVAL",
        )

    def shop_buy(
        self,
        index: int,
        use: bool = False,
        wait: bool = True,
        wait_timeout: float = 25.0,
    ) -> dict[str, Any]:
        return self._dispatch("shop_buy", {"index": index, "use": use}, wait=wait, wait_timeout=wait_timeout, min_delay=0.25)

    def shop_redeem(self, index: int, wait: bool = True, wait_timeout: float = 25.0) -> dict[str, Any]:
        return self._dispatch("shop_redeem", {"index": index}, wait=wait, wait_timeout=wait_timeout, min_delay=0.3)

    def shop_open_pack(self, index: int, wait: bool = True, wait_timeout: float = 30.0) -> dict[str, Any]:
        return self._dispatch(
            "shop_open_pack",
            {"index": index},
            wait=wait,
            wait_timeout=wait_timeout,
            min_delay=0.4,
            expect_leave_state="SHOP",
        )

    def shop_reroll(self, wait: bool = True, wait_timeout: float = 20.0) -> dict[str, Any]:
        return self._dispatch("shop_reroll", wait=wait, wait_timeout=wait_timeout, min_delay=0.25)

    def shop_next(self, wait: bool = True, wait_timeout: float = 25.0) -> dict[str, Any]:
        return self._dispatch(
            "shop_next",
            wait=wait,
            wait_timeout=wait_timeout,
            min_delay=0.35,
            expect_leave_state="SHOP",
        )

    def pack_pick(
        self,
        index: int,
        targets: list[int] | None = None,
        wait: bool = True,
        wait_timeout: float = 30.0,
    ) -> dict[str, Any]:
        params: dict[str, Any] = {"index": index}
        if targets:
            params["targets"] = targets
        return self._dispatch("pack_pick", params, wait=wait, wait_timeout=wait_timeout, min_delay=0.3)

    def pack_skip(self, wait: bool = True, wait_timeout: float = 25.0) -> dict[str, Any]:
        return self._dispatch("pack_skip", wait=wait, wait_timeout=wait_timeout, min_delay=0.3)

    def use_consumable(
        self,
        index: int,
        targets: list[int] | None = None,
        wait: bool = True,
        wait_timeout: float = 25.0,
    ) -> dict[str, Any]:
        params: dict[str, Any] = {"index": index}
        if targets:
            params["targets"] = targets
        return self._dispatch("use_consumable", params, wait=wait, wait_timeout=wait_timeout, min_delay=0.25)

    def sell(
        self,
        area: str,
        index: int,
        wait: bool = True,
        wait_timeout: float = 20.0,
    ) -> dict[str, Any]:
        return self._dispatch("sell", {"area": area, "index": index}, wait=wait, wait_timeout=wait_timeout, min_delay=0.25)
