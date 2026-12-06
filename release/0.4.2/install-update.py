"""Prepare the NX500 0.4.2 update on the selected exFAT SD card."""

import argparse
from datetime import datetime
import json
import os
from pathlib import Path, PurePosixPath
import re
import secrets
from tempfile import NamedTemporaryFile

from card_files import TRIGGERS, copy_new, identity, root_entry, sha


HERE = Path(__file__).resolve().parent
POLICY = HERE / "update-checksums.json"
SOURCE = HERE / "update"
LEAF = "update-042-power"


def manifest(directory, policy):
    pins = json.loads(policy.read_text("utf-8"))
    for name, digest in pins.items():
        parts = PurePosixPath(name).parts
        if (not parts or any(not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]*", part) for part in parts)
                or not re.fullmatch(r"[0-9a-f]{64}", digest)):
            raise ValueError(f"Invalid package entry: {name}")
        source = directory / name
        if not source.is_file() or source.is_symlink() or source.resolve() != directory.resolve() / name or sha(source) != digest:
            raise ValueError(f"Package verification failed: {name}")
    if not {"run.sh", "looks-template.txt", *(f"entry/{name}" for name in TRIGGERS)} <= pins.keys():
        raise ValueError("Incomplete package manifest")
    return pins


def request(path, token):
    if path.is_symlink() or (path.exists() and not path.is_file()):
        raise ValueError("Invalid request path")
    with NamedTemporaryFile(prefix=".request-", dir=path.parent, delete=False) as handle:
        pending = Path(handle.name)
        handle.write((token + "\n").encode("ascii"))
        handle.flush()
        os.fsync(handle.fileno())
    try:
        pending.replace(path)
        if path.read_text("ascii").strip() != token:
            raise ValueError("Request readback failed")
    finally:
        pending.unlink(missing_ok=True)


def prepare(card, serial, *, directory=SOURCE, policy=POLICY):
    pins = manifest(directory, policy)
    identity(card, serial)
    reports = root_entry(card, "NXDEMO51")
    if not reports.is_dir():
        raise ValueError("Install and verify the integrated Portrait6 base first")
    lock = reports / ".update-042-staging"
    lock.open("x").close()
    try:
        return prepare_locked(card, serial, directory, pins, reports)
    finally:
        identity(card, serial)
        lock.unlink()


def prepare_locked(card, serial, directory, pins, reports):
    triggers = {name: root_entry(card, name) for name in TRIGGERS}
    if any(path.exists() for path in triggers.values()):
        raise ValueError("An existing installation is pending")
    looks = root_entry(card, "looks")
    if looks.exists() and not looks.is_dir():
        raise ValueError("The looks entry is not a folder")
    catalogue = looks / "looks.txt"
    if catalogue.is_symlink() or (catalogue.exists() and not catalogue.is_file()):
        raise ValueError("Unsafe looks.txt")
    previous_catalogue = sha(catalogue) if catalogue.exists() else None
    token = datetime.now().strftime("%Y%m%d_%H%M%S_") + secrets.token_hex(3).upper()
    kit = reports / LEAF
    if kit.is_symlink() or kit.resolve().parent != reports.resolve():
        raise ValueError("Unsafe update folder")
    if not kit.exists():
        staged = reports / (LEAF + "-staging-" + token)
        staged.mkdir()
        for name, digest in pins.items():
            destination = staged / name
            destination.parent.mkdir(parents=True, exist_ok=True)
            copy_new(directory / name, destination, digest)
        identity(card, serial)
        if kit.exists():
            raise FileExistsError(kit)
        staged.rename(kit)
    for name, digest in pins.items():
        path = kit / name
        if not path.is_file() or path.is_symlink() or path.resolve() != kit.resolve() / name or sha(path) != digest:
            raise ValueError(f"The existing update folder does not match the ZIP: {name}")
    request(kit / "request", token)
    if previous_catalogue is None:
        looks.mkdir(exist_ok=True)
        copy_new(directory / "looks-template.txt", catalogue, pins["looks-template.txt"])

    published = []
    try:
        for name, path in triggers.items():
            identity(card, serial)
            copy_new(kit / "entry" / name, path, pins[f"entry/{name}"])
            published.append(name)
        identity(card, serial)
        if previous_catalogue is not None and sha(catalogue) != previous_catalogue:
            raise ValueError("The existing looks.txt changed during staging")
    except Exception:
        identity(card, serial)
        if published:
            saved = reports / ("incomplete-042-entry-" + token)
            saved.mkdir()
            for name in reversed(published):
                path = root_entry(card, name)
                if path.is_file() and sha(path) == pins[f"entry/{name}"]:
                    path.rename(saved / name)
        raise
    return {"result": "READY_FOR_INSTALL_COLD_BOOT", "report": f"NXDEMO51/NX500_042_{token}/install-status.txt",
            "existing_catalogue_preserved": previous_catalogue is not None}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--drive", required=True)
    parser.add_argument("--serial", required=True)
    args = parser.parse_args()
    if not re.fullmatch(r"[D-Z]:[/\\]?", args.drive, re.I) or not re.fullmatch(r"[0-9a-f]{4}-?[0-9a-f]{4}", args.serial, re.I):
        parser.error("指定 SD 卡盘符和 8 位 exFAT 卷序列号")
    card = Path(args.drive[:2] + "/")
    serial = int(args.serial.replace("-", ""), 16)
    print(json.dumps(prepare(card, serial), ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
