import argparse
import os
import shutil
import sys
import zipfile
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parent
DEFAULT_GAME_EXE = Path(r"c:\Users\Genius\Desktop\Balatro.Build.17459173\Balatro.exe")

TRAINER_FILES = [
    ("cheat/trainer.lua", ROOT_DIR / "trainer" / "trainer.lua"),
]
TRAINER_REQUIRE = 'require "cheat/trainer"'

BRIDGE_FILES = [
    ("ai/json.lua", ROOT_DIR / "bridge" / "json.lua"),
    ("ai/bridge.lua", ROOT_DIR / "bridge" / "ai_bridge.lua"),
]
BRIDGE_REQUIRE = 'require "ai/bridge"'

ALL_INJECTED_NAMES = {name for name, _ in TRAINER_FILES + BRIDGE_FILES}


def find_stub_size(orig_exe: Path) -> int:
    with zipfile.ZipFile(orig_exe, "r") as zf:
        infos = zf.infolist()
        if not infos:
            raise RuntimeError("游戏 exe 内未找到 ZIP 资源条目")
        return min(info.header_offset for info in infos)


def copy_zip_entry(dst_zf: zipfile.ZipFile, src_info: zipfile.ZipInfo, data: bytes) -> None:
    new_info = zipfile.ZipInfo(filename=src_info.filename, date_time=src_info.date_time)
    new_info.compress_type = src_info.compress_type
    new_info.external_attr = src_info.external_attr
    new_info.create_system = src_info.create_system
    new_info.flag_bits = src_info.flag_bits
    dst_zf.writestr(new_info, data)


def verify_patched(exe_path: Path, expected_files: list[str], expected_requires: list[str], forbidden_files: list[str]) -> None:
    with zipfile.ZipFile(exe_path, "r") as zf:
        bad = zf.testzip()
        if bad is not None:
            raise RuntimeError(f"ZIP 校验失败，损坏条目: {bad}")
        names = set(zf.namelist())
        for name in expected_files:
            if name not in names:
                raise RuntimeError(f"缺少注入文件: {name}")
        for name in forbidden_files:
            if name in names:
                raise RuntimeError(f"检测到不应存在的残留注入文件: {name}")
        main_bytes = zf.read("main.lua").decode("utf-8", errors="replace")
        tail = main_bytes.splitlines()[-5:]
        for req in expected_requires:
            if req not in tail:
                raise RuntimeError(f"main.lua 末尾未包含加载语句: {req}")


def install_mode(game_exe: Path, mode: str) -> int:
    if not game_exe.is_file():
        print(f"[错误] 找不到游戏主程序: {game_exe}", file=sys.stderr)
        return 1

    if mode == "bridge":
        files_to_inject = BRIDGE_FILES
        requires = [BRIDGE_REQUIRE]
        forbidden = [name for name, _ in TRAINER_FILES]
        label = "AI Bridge (纯净无作弊模式)"
    elif mode == "trainer":
        files_to_inject = TRAINER_FILES
        requires = [TRAINER_REQUIRE]
        forbidden = [name for name, _ in BRIDGE_FILES]
        label = "修改器 (Trainer v0.3)"
    else:
        raise ValueError(f"未知模式: {mode}")

    payloads: list[tuple[str, bytes]] = []
    for archive_name, src_path in files_to_inject:
        if not src_path.is_file():
            print(f"[错误] 找不到脚本文件: {src_path}", file=sys.stderr)
            return 1
        payloads.append((archive_name, src_path.read_bytes()))

    orig_exe = game_exe.with_name(game_exe.name + ".orig")
    if not orig_exe.exists():
        print(f"正在创建原始备份: {orig_exe}")
        shutil.copy2(game_exe, orig_exe)
    else:
        print(f"使用已有原始备份: {orig_exe}")

    stub_size = find_stub_size(orig_exe)
    tmp_exe = game_exe.with_name(game_exe.name + ".tmp")

    try:
        with open(orig_exe, "rb") as src_f:
            stub_data = src_f.read(stub_size)

        with open(tmp_exe, "wb") as out_f:
            out_f.write(stub_data)
            with zipfile.ZipFile(orig_exe, "r") as src_zf, zipfile.ZipFile(
                out_f, "w", compression=zipfile.ZIP_DEFLATED
            ) as dst_zf:
                for info in src_zf.infolist():
                    if info.filename in ALL_INJECTED_NAMES:
                        continue
                    data = src_zf.read(info.filename)
                    if info.filename == "main.lua":
                        text = data.decode("utf-8")
                        if not text.endswith("\n"):
                            text += "\n"
                        for req in requires:
                            text += f"{req}\n"
                        data = text.encode("utf-8")
                    copy_zip_entry(dst_zf, info, data)

                for archive_name, content in payloads:
                    zinfo = zipfile.ZipInfo(filename=archive_name)
                    zinfo.compress_type = zipfile.ZIP_DEFLATED
                    dst_zf.writestr(zinfo, content)

        verify_patched(tmp_exe, [name for name, _ in files_to_inject], requires, forbidden)
        os.replace(tmp_exe, game_exe)
    except PermissionError:
        if tmp_exe.exists():
            tmp_exe.unlink(missing_ok=True)
        print("[错误] 无法写入 Balatro.exe，请先关闭正在运行的游戏后重试。", file=sys.stderr)
        return 1
    except Exception as exc:
        if tmp_exe.exists():
            tmp_exe.unlink(missing_ok=True)
        print(f"[错误] 安装失败: {exc}", file=sys.stderr)
        return 1

    print(f"[成功] 已从原始备份重建并注入 {label}。")
    if mode == "bridge":
        print("启动游戏后将在 127.0.0.1:12346 提供本地 JSON-RPC 接口（无任何修改器/作弊代码，F12 可隐藏角标）。")
        print("使用命令: python balatro_cli.py status")
    else:
        print("游戏内快捷键: F1 面板 | F2/F3 出牌 | F5/F6 弃牌 | F9/F10 金额 | ]/[ 小丑槽 | =/- 手牌上限 | F11 全解锁")
    return 0


def uninstall(game_exe: Path) -> int:
    orig_exe = game_exe.with_name(game_exe.name + ".orig")
    if not orig_exe.is_file():
        print(f"[错误] 未找到原始备份文件: {orig_exe}", file=sys.stderr)
        return 1
    tmp_exe = game_exe.with_name(game_exe.name + ".restore.tmp")
    try:
        shutil.copy2(orig_exe, tmp_exe)
        os.replace(tmp_exe, game_exe)
    except PermissionError:
        if tmp_exe.exists():
            tmp_exe.unlink(missing_ok=True)
        print("[错误] 无法还原 Balatro.exe，请先关闭正在运行的游戏后重试。", file=sys.stderr)
        return 1
    print(f"[成功] 已从 {orig_exe.name} 还原原始 Balatro.exe。")
    return 0


def show_status(game_exe: Path) -> int:
    if not game_exe.is_file():
        print(f"[错误] 找不到游戏主程序: {game_exe}", file=sys.stderr)
        return 1
    orig_exe = game_exe.with_name(game_exe.name + ".orig")
    with zipfile.ZipFile(game_exe, "r") as zf:
        names = set(zf.namelist())
        main_tail = zf.read("main.lua").decode("utf-8", errors="replace").splitlines()[-5:]
    has_bridge = ("ai/bridge.lua" in names) and (BRIDGE_REQUIRE in main_tail)
    has_trainer = ("cheat/trainer.lua" in names) and (TRAINER_REQUIRE in main_tail)

    print(f"游戏程序: {game_exe}")
    print(f"原始备份: {'存在' if orig_exe.is_file() else '不存在'} ({orig_exe.name})")
    if has_bridge and not has_trainer:
        print("当前状态: AI Bridge (纯净无作弊模式)")
    elif has_trainer and not has_bridge:
        print("当前状态: Trainer 修改器模式")
    elif has_bridge and has_trainer:
        print("当前状态: 混合注入 (AI Bridge + Trainer)")
    else:
        print("当前状态: 原版未注入 (Vanilla)")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Balatro 注入管理工具 (AI Bridge / Trainer)")
    parser.add_argument(
        "action",
        choices=["install-bridge", "install-trainer", "install", "uninstall", "status"],
        nargs="?",
        default="install-bridge",
        help="install-bridge: 安装纯净 AI 桥接 | install-trainer: 安装修改器 | status: 查看状态 | uninstall: 还原原版",
    )
    parser.add_argument("--game", type=Path, default=DEFAULT_GAME_EXE, help="Balatro.exe 路径")
    args = parser.parse_args()

    if args.action == "install-bridge":
        return install_mode(args.game, "bridge")
    if args.action in ("install-trainer", "install"):
        return install_mode(args.game, "trainer")
    if args.action == "status":
        return show_status(args.game)
    return uninstall(args.game)


if __name__ == "__main__":
    raise SystemExit(main())
