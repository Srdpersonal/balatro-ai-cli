import argparse
import os
import shutil
import sys
import zipfile
from pathlib import Path

DEFAULT_GAME_EXE = Path(r"c:\Users\Genius\Desktop\Balatro.Build.17459173\Balatro.exe")
TRAINER_LUA_PATH = Path(__file__).resolve().parent / "trainer" / "trainer.lua"
REQUIRE_LINE = 'require "cheat/trainer"'
ARCHIVE_TRAINER_NAME = "cheat/trainer.lua"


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


def verify_patched(exe_path: Path) -> None:
    with zipfile.ZipFile(exe_path, "r") as zf:
        bad = zf.testzip()
        if bad is not None:
            raise RuntimeError(f"ZIP 校验失败，损坏条目: {bad}")
        names = set(zf.namelist())
        if ARCHIVE_TRAINER_NAME not in names:
            raise RuntimeError(f"缺少注入文件: {ARCHIVE_TRAINER_NAME}")
        main_bytes = zf.read("main.lua").decode("utf-8", errors="replace")
        if REQUIRE_LINE not in main_bytes.splitlines()[-3:]:
            raise RuntimeError("main.lua 末尾未包含 trainer 加载语句")


def install(game_exe: Path) -> int:
    if not game_exe.is_file():
        print(f"[错误] 找不到游戏主程序: {game_exe}", file=sys.stderr)
        return 1
    if not TRAINER_LUA_PATH.is_file():
        print(f"[错误] 找不到修改器脚本: {TRAINER_LUA_PATH}", file=sys.stderr)
        return 1

    orig_exe = game_exe.with_name(game_exe.name + ".orig")
    if not orig_exe.exists():
        print(f"正在创建原始备份: {orig_exe}")
        shutil.copy2(game_exe, orig_exe)
    else:
        print(f"使用已有原始备份: {orig_exe}")

    stub_size = find_stub_size(orig_exe)
    trainer_bytes = TRAINER_LUA_PATH.read_bytes()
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
                    if info.filename == ARCHIVE_TRAINER_NAME:
                        continue
                    data = src_zf.read(info.filename)
                    if info.filename == "main.lua":
                        text = data.decode("utf-8")
                        if not text.endswith("\n"):
                            text += "\n"
                        text += f"{REQUIRE_LINE}\n"
                        data = text.encode("utf-8")
                    copy_zip_entry(dst_zf, info, data)

                trainer_info = zipfile.ZipInfo(filename=ARCHIVE_TRAINER_NAME)
                trainer_info.compress_type = zipfile.ZIP_DEFLATED
                dst_zf.writestr(trainer_info, trainer_bytes)

        verify_patched(tmp_exe)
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

    print("[成功] 修改器已注入 Balatro.exe 并通过完整性校验。")
    print("游戏内快捷键: F1 面板 | F2/F3 出牌 | F5/F6 弃牌 | F9/F10 金额 | ]/[ 小丑槽 | =/- 手牌上限 | F11 全解锁")
    return 0


def uninstall(game_exe: Path) -> int:
    orig_exe = game_exe.with_name(game_exe.name + ".orig")
    if not orig_exe.is_file():
        print(f"[错误] 未找到原始备份文件: {orig_exe}", file=sys.stderr)
        return 1
    try:
        tmp_exe = game_exe.with_name(game_exe.name + ".restore.tmp")
        shutil.copy2(orig_exe, tmp_exe)
        os.replace(tmp_exe, game_exe)
    except PermissionError:
        if tmp_exe.exists():
            tmp_exe.unlink(missing_ok=True)
        print("[错误] 无法还原 Balatro.exe，请先关闭正在运行的游戏后重试。", file=sys.stderr)
        return 1
    print(f"[成功] 已从 {orig_exe.name} 还原原始 Balatro.exe。")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Balatro 修改器安装/卸载工具")
    parser.add_argument("action", choices=["install", "uninstall"], nargs="?", default="install")
    parser.add_argument("--game", type=Path, default=DEFAULT_GAME_EXE, help="Balatro.exe 路径")
    args = parser.parse_args()

    if args.action == "install":
        return install(args.game)
    return uninstall(args.game)


if __name__ == "__main__":
    raise SystemExit(main())
