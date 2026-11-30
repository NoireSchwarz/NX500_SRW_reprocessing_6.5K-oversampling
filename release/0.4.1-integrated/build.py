"""Assemble the integrated stock 1.12 installer from two published releases."""

import argparse
from hashlib import sha256
import json
from pathlib import Path, PurePosixPath
import re
import stat
from zipfile import ZIP_DEFLATED, ZipFile


LITE_SHA = "bf02cc9c2ebc5653cba1cbbbdbe4dd687709c5473a7d78aad9d8f13fc5c21968"
UPDATE_SHA = "676f59316f0055095bb469c3dddf3401c861bb62d082358661bad54cfac490af"
BUNDLE = "NX500_0.4.1_Integrated.zip"
PROFILE = "nxl-full040-r11-portrait6"
PREFIX = "module/nx-lut-demo/"
UPDATER = "wifi-update/NXDEMO51/rvf-release-0.4.1/"


def sha(data):
    return sha256(data).hexdigest()


def registered_files(archive):
    names = set()
    files = set()
    for member in archive.infolist():
        path = PurePosixPath(member.filename)
        clean = member.filename.removesuffix("/")
        if (path.is_absolute() or path.as_posix() != clean or ".." in path.parts or
                "\\" in clean or ":" in clean or clean.casefold() in names or
                stat.S_ISLNK(member.external_attr >> 16)):
            raise ValueError(f"Invalid pinned archive entry: {member.filename}")
        names.add(clean.casefold())
        if not member.is_dir():
            files.add(clean)
    return files


def replace(data, before, after):
    if data.count(before) != 1:
        raise ValueError(f"Installation script differs at {before[:80]!r}")
    return data.replace(before, after, 1)


def assemble(lite_path, update_path):
    if sha(lite_path.read_bytes()) != LITE_SHA or sha(update_path.read_bytes()) != UPDATE_SHA:
        raise ValueError("The input archives differ from their GitHub releases")
    with ZipFile(lite_path) as lite, ZipFile(update_path) as update:
        module = {name: lite.read(name) for name in registered_files(lite) if name.startswith("module/")}
        production = {name: update.read(name) for name in registered_files(update)
                      if not name.startswith("wifi-update/")}
        changes = update.read(UPDATER + "update-lite.tsv").decode("ascii")
        changed = set()
        for line in changes.splitlines():
            leaf, destination, before, after = line.split()
            path = destination.removeprefix("opt/usr/nx-lut-lite/")
            if path == destination:
                raise ValueError(f"Unexpected installation path: {destination}")
            name = PREFIX + ("module.manifest" if path == "state/module.manifest" else "nx-lut-lite/" + path)
            new_data = update.read(UPDATER + leaf)
            if name in changed or sha(module[name]) != before or sha(new_data) != after:
                raise ValueError(f"Invalid signed release overlay: {leaf}")
            module[name] = new_data
            changed.add(name)
        assert len(changed) == 9
        for row in module[PREFIX + "module.manifest"].decode("ascii").splitlines():
            digest, leaf = row.split()
            if sha(module[PREFIX + "nx-lut-lite/" + leaf]) != digest:
                raise ValueError(f"Installed manifest mismatch: {leaf}")
        for name, digest in json.loads(production[f"profiles/{PROFILE}/checksums.json"]).items():
            assert sha(production[f"profiles/{PROFILE}/" + name]) == digest

    deploy_name = PREFIX + "deploy.sh"
    entry_name = PREFIX + "rc614-module-entry.sh"
    deploy = replace(module[deploy_name],
                     b"MANIFEST_SHA=a9c5391ec02b77943a494f68d929ec6fbfe8b5d51ac36fe648ca5f49f1e606c3",
                     f"MANIFEST_SHA={sha(module[PREFIX + 'module.manifest'])}".encode("ascii"))
    # Keep the R1.1 install_revision consumed by the shipped Portrait6 worker.
    deploy = replace(deploy, b"BOOT_ID_REQUIRED=0\\n'", b"BOOT_ID_REQUIRED=0\\nRELEASE_BUNDLE=0.4.1-integrated\\n'")
    module[deploy_name] = deploy
    entry_before = module[entry_name]
    deploy_check = b'if [ -f "$PKG/deploy.sh" ] && [ ! -L "$PKG/deploy.sh" ];then'
    entry = replace(entry_before, deploy_check, deploy_check.replace(
        b";then", f' && [ "$("$PKG/patch-fileops" sha256 "$PKG/deploy.sh")" = {sha(deploy)} ];then'.encode("ascii")))
    module[entry_name] = replace(entry, b"NX51_INSTALL_ONLY_ENTRY version=", b"NX51_INSTALL_ONLY_ENTRY bundle=0.4.1-integrated version=")
    module["module/install.sh"] = replace(module["module/install.sh"], sha(entry_before).encode("ascii"),
                                           sha(module[entry_name]).encode("ascii"))
    support = Path(__file__).resolve().parent
    production["README_zh.md"] = (support / "README_zh.md").read_bytes()
    production["install-lite.py"] = (support / "install-lite.py").read_bytes()
    production["module-checksums.json"] = (json.dumps({key.removeprefix("module/"): sha(value)
                                                      for key, value in sorted(module.items())}, indent=2) + "\n").encode("ascii")
    return module | production


def build(lite, update, output):
    files = assemble(lite, update)
    output.mkdir(parents=True, exist_ok=True)
    path = output / BUNDLE
    with ZipFile(path, "w", ZIP_DEFLATED) as archive:
        for name, data in sorted(files.items()):
            archive.writestr(name, data)
    with ZipFile(path) as archive:
        assert registered_files(archive) == set(files)
        assert all(archive.read(name) == data for name, data in files.items())
    digest = sha(path.read_bytes())
    path.with_suffix(".sha256").write_text(f"{digest}  {path.name}\n", "ascii", newline="\n")
    print(f"{path.name} {len(files)} files SHA-256 {digest}", flush=True)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    for option in ("lite", "update", "output"):
        cli.add_argument("--" + option, type=Path, required=True)
    args = cli.parse_args()
    build(args.lite, args.update, args.output)
