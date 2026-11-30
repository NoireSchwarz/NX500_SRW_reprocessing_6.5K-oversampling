"""Stage the integrated Lite payload on the selected Windows SD card."""

import argparse
import json
from pathlib import Path, PurePosixPath
import re
import tempfile

from card_files import copy_new, identity, root_entry, sha


TRIGGERS = ("install.sh", "nx_cs.adj", "info.tg")
FIRMWARE_SHA = "f4c238e811970cf858b5d734119477ea191d35cd29d9f84b584157ecfc4ee997"
HERE = Path(__file__).resolve().parent


def module_files():
    module = HERE / "module"
    pins = json.loads((HERE / "module-checksums.json").read_text("ascii"))
    actual = {file.relative_to(module).as_posix() for file in module.rglob("*") if file.is_file()}
    if not set(TRIGGERS) <= pins.keys() or actual != pins.keys():
        raise ValueError("安装包文件不齐全")
    for leaf, digest in pins.items():
        rel = PurePosixPath(leaf)
        file = module / leaf
        if (rel.is_absolute() or rel.as_posix() != leaf or ".." in rel.parts or
                ":" in leaf or "\\" in leaf or file.resolve() != module.resolve() / leaf or
                file.is_symlink() or sha(file) != digest):
            raise ValueError(f"安装包校验失败 {leaf}")
    return module, pins


def card_paths(card, serial):
    identity(card, serial)
    for name in (*TRIGGERS, "nx-on-wake", "install"):
        if root_entry(card, name).exists():
            raise FileExistsError(f"卡根目录已有安装入口 {name}")
    module = root_entry(card, "nx-lut-demo")
    looks = root_entry(card, "looks")
    firmware = root_entry(card, "NX500.bin")
    log_dir = root_entry(card, "NXDEMO51") / "logs"
    log = log_dir / "install.log"
    for path in (module, looks, log_dir.parent, log_dir):
        if path.resolve() != path or (path.exists() and not path.is_dir()):
            raise ValueError(f"卡上目录路径异常 {path.name}")
    if log.resolve() != log or (log.exists() and not log.is_file()):
        raise ValueError("无法核对原有安装日志")
    if firmware.exists() and (firmware.resolve() != firmware or not firmware.is_file() or sha(firmware) != FIRMWARE_SHA):
        raise ValueError("卡根目录的固件未通过 NX500 1.12 校验")
    return module, looks, firmware, log


def prepare(card, serial):
    source, pins = module_files()
    module, looks, firmware, log = card_paths(card, serial)
    start = log.stat().st_size if log.exists() else 0
    archive = Path(tempfile.mkdtemp(prefix="NX500_ARCHIVE_before_041_", dir=card))
    staging = archive / "stage"
    payload = {name: pin for name, pin in pins.items() if name.startswith("nx-lut-demo/")}
    for leaf, digest in payload.items():
        dest = staging / leaf
        dest.parent.mkdir(parents=True, exist_ok=True)
        copy_new(source / leaf, dest, digest)
    for name in TRIGGERS:
        copy_new(source / name, staging / name, pins[name])
    identity(card, serial)
    looks.mkdir(exist_ok=True)
    for leaf, digest in pins.items():
        if not leaf.startswith("looks/"):
            continue
        dest = card / leaf
        if dest.parent != looks or dest.resolve() != dest:
            raise ValueError(f"LUT 路径异常 {leaf}")
        if dest.exists():
            if not dest.is_file():
                raise ValueError(f"LUT 路径已被占用 {leaf}")
        else:
            copy_new(source / leaf, dest, digest)

    # Verify both sides and keep older payloads and firmware together on the card.
    card_paths(card, serial)
    if archive.resolve().parent != card or staging.resolve().parent != archive:
        raise ValueError("暂存目录超出已核对的 SD 卡")
    if module.exists():
        module.rename(archive / module.name)
    if firmware.exists():
        saved = archive / firmware.name
        firmware.rename(saved)
        if sha(saved) != FIRMWARE_SHA:
            raise OSError("原厂固件归档读回失败")
    (staging / module.name).rename(module)
    if any(sha(card / leaf) != digest for leaf, digest in payload.items()):
        raise OSError("主模块读回校验失败")
    published = []
    try:
        for name in TRIGGERS:
            identity(card, serial)
            dest = root_entry(card, name)
            (staging / name).rename(dest)
            published.append(name)
            if sha(dest) != pins[name]:
                raise OSError(f"触发文件读回失败 {name}")
    except BaseException:
        identity(card, serial)
        for name in reversed(published):
            dest = root_entry(card, name)
            if dest.is_file() and sha(dest) == pins[name]:
                dest.rename(staging / name)
        raise
    return {"result": "SD_READY", "readback_files": len(payload) + len(TRIGGERS),
            "archive": archive.name, "install_log_start": start, "version": "0.4.1-integrated"}


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--drive", required=True)
    cli.add_argument("--serial", required=True)
    args = cli.parse_args()
    if not re.fullmatch(r"[D-Z]:[/\\]?", args.drive, re.I) or not re.fullmatch(r"[0-9a-f]{4}-?[0-9a-f]{4}", args.serial, re.I):
        cli.error("指定 SD 卡盘符和 8 位 exFAT 卷序列号")
    result = prepare(Path(args.drive[:2] + "/"), int(args.serial.replace("-", ""), 16))
    print(json.dumps(result, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
