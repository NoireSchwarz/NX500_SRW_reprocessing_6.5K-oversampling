"""Build the integrated release and an in-place update for its first test build."""

import argparse
import json
from pathlib import Path
import re
import shutil
import subprocess
from zipfile import ZIP_DEFLATED, ZipFile

if __package__:
    from . import build as base
else:
    import build as base


HERE = Path(__file__).resolve().parent
LOCATION = "NXDEMO51/rvf-integrated-power-native"
MODULE = base.PREFIX + "nx-lut-lite/"
MODULE_INSTALL = "opt/usr/nx-lut-lite/"
PROFILE = f"profiles/{base.PROFILE}/"
PROFILE_INSTALL = f"usr/local/lib/{base.PROFILE}/"
VERSION = "0.4.1-integrated"
PEER = ("Run-NX500-RVF.cmd", "factory_mode.py", "native_peer.py")
sha, replace = base.sha, base.replace


def compile_wifi(sources, toolchain, binaries):
    code = sources / "base/nx-lut-lite/src"
    (code / "rvf-power.inc").write_bytes((HERE / "rvf-power.inc").read_bytes())
    guard = (HERE / "rvf-power-guard.sh").read_text("ascii")
    (code / "rvf-power-script.h").write_text(
        "static const char rvf_power_guard_script[] =\n" + "\n".join(json.dumps(line) for line in guard.splitlines(keepends=True)) + ";\n",
        "ascii", newline="\n")
    path = code / "wifi_rvf_awake.inc"
    source = path.read_text("ascii")
    source = source.replace("static unsigned long long rvf_wake_next, rvf_wake_renewed[2];\nstatic double rvf_wake_due[2];",
                            'static unsigned long long rvf_wake_next;\n\n#include "rvf-power-script.h"\n#include "rvf-power.inc"')
    source = source.replace("static int rvf_idle_deadlines(double due[2])", "static int rvf_idle_deadlines(double due[2], unsigned *protection)")
    source = source.replace("    uint32_t code[3], slot[2], after[2];", "    uint32_t code[3], slot[2], after[2];\n    unsigned char before_flag, after_flag;")
    source = source.replace("hot_read(fd, 0x4b0724, slot, sizeof slot);", "hot_read(fd, 0x4b0f11, &before_flag, 1) &&\n        hot_read(fd, 0x4b0724, slot, sizeof slot);")
    source = source.replace("    close(fd);\n    return ok", "    ok = ok && hot_read(fd, 0x4b0f11, &after_flag, 1) &&\n        (before_flag & 0x80) == (after_flag & 0x80);\n    close(fd);\n    if (ok) *protection = !!(after_flag & 0x80);\n    return ok")
    source = source[:source.index("static void rvf_wake_observe(")] + """static void rvf_wake_tick(unsigned long long now) {
    if (now < rvf_wake_next) return;
    rvf_wake_next = now + 1500;
    double due[2];
    unsigned protection;
    rvf_wake_held = rvf_power_held && nxl_rvf_process_tick(rvf_power_guard) &&
                    rvf_idle_deadlines(due, &protection) && protection && due[0] == 0.0 && due[1] == 0.0;
}

static void rvf_wake_release(void) {
    rvf_wake_next = 0;
    rvf_wake_held = 0;
}
"""
    path.write_text(source, "ascii", newline="\n")
    for leaf, edits in {
        "wifi-server.c": [(b'#define WIFI_VERSION "0.4.1"', f'#define WIFI_VERSION "{VERSION}"'.encode("ascii")),
                          (b'if(native_viewer_seen&&!native_close_at)rvf_wake_tick(now);', b'if(!native_close_at)rvf_wake_tick(now);')],
        "wifi_rvf_entry.inc": [(b'unlink(NXL_RVF_SHOT_GUARD);', b'unlink(NXL_RVF_SHOT_GUARD);\n    int power_restored=rvf_power_release();'),
                              (b'int restored=original_restored&&radio_restored;', b'int restored=original_restored&&radio_restored&&power_restored;'),
                              (b'if(!stopping&&camera_ready&&rvf_open_native()){',
                               b'if(!stopping&&camera_ready&&!rvf_power_acquire()){\n'
                               b'        if(!rvf_owner_write(RVF_EXITED,"RVF_POWER_LEASE_UNCONFIRMED"))why="RVF_JOURNAL_FAILED";\n'
                               b'        close(srw);close(lock);return 1;\n    }\n'
                               b'    if(!stopping&&camera_ready&&rvf_open_native()){')],
    }.items():
        file = code / leaf
        data = file.read_text("utf-8").encode("utf-8")
        for before, after in edits:
            data = replace(data, before, after)
        file.write_bytes(data)

    def compile(source, target):
        subprocess.run(["python", "-B", str(sources / "core/tools/build_front.py"),
                        "--zig", str(toolchain / "python/ziglang/zig.exe"),
                        "--cross-runtime", str(toolchain / "arm-linux-musleabi-cross"),
                        "--source", str(code / source), "--output", str(binaries / target)], check=True)

    compile("wifi-server.c", "nxl-wifi-server")
    server = (binaries / "nxl-wifi-server").read_bytes()
    fnv = 0x811c9dc5
    for byte in server:
        fnv = ((fnv ^ byte) * 0x01000193) & 0xffffffff
    contract = code / "wifi_radio/trial-contract.h"
    pattern = r'\{"/opt/usr/nx-lut-lite/bin/nxl-wifi-server",\d+u,0x[\da-f]{8}u\},'
    bound, count = re.subn(pattern, f'{{"/opt/usr/nx-lut-lite/bin/nxl-wifi-server",{len(server)}u,0x{fnv:08x}u}},', contract.read_text("ascii"))
    assert count == 1
    contract.write_text(bound, "ascii", newline="\n")
    compile("wifi-radio.c", "nxl-wifi-radio")


def repin(data, old, new):
    return replace(data, sha(old).encode("ascii"), sha(new).encode("ascii"))


def change_payload(files, binaries):
    new = {}
    for leaf in ("nxl-wifi-server", "nxl-wifi-radio"):
        new[MODULE + "bin/" + leaf] = (binaries / leaf).read_bytes()
    new[MODULE + "data/wifi.manifest"] = manifest(files[MODULE + "data/wifi.manifest"], new, MODULE)
    wifi = files[MODULE + "wifi.sh"]
    for leaf in ("bin/nxl-wifi-server", "bin/nxl-wifi-radio", "data/wifi.manifest"):
        wifi = repin(wifi, files[MODULE + leaf], new[MODULE + leaf])
    new[MODULE + "wifi.sh"] = wifi
    full_manifest = base.PREFIX + "module.manifest"
    new[full_manifest] = manifest(files[full_manifest], new, MODULE)
    path = PROFILE + "full-menu.sh"
    new[path] = repin(repin(files[path], files[full_manifest], new[full_manifest]), files[MODULE + "wifi.sh"], wifi)
    path = PROFILE + "wake.sh"
    new[path] = repin(files[path], files[PROFILE + "full-menu.sh"], new[PROFILE + "full-menu.sh"])
    for leaf in ("verify-before-capture.sh", "worker.sh"):
        path = PROFILE + leaf
        source = files[path]
        for dependency in ("full-menu.sh", "wake.sh"):
            source = repin(source, files[PROFILE + dependency], new[PROFILE + dependency])
        if leaf == "worker.sh":
            source = repin(source, files[full_manifest], new[full_manifest])
            source = repin(source, files[PROFILE + "verify-before-capture.sh"], new[PROFILE + "verify-before-capture.sh"])
        new[path] = source
    path = PROFILE + "activation/install.sh"
    new[path] = repin(files[path], files[PROFILE + "worker.sh"], new[PROFILE + "worker.sh"])
    path = base.PREFIX + "deploy.sh"
    new[path] = repin(files[path], files[full_manifest], new[full_manifest])
    entry = base.PREFIX + "rc614-module-entry.sh"
    new[entry] = repin(files[entry], files[path], new[path])
    new["module/install.sh"] = repin(files["module/install.sh"], files[entry], new[entry])
    return new


def manifest(old, files, prefix):
    return ("\n".join(f"{sha(files[prefix + leaf]) if prefix + leaf in files else digest} {leaf}"
                      for digest, leaf in (line.split() for line in old.decode("ascii").splitlines())) + "\n").encode("ascii")


def update_payload(update, old, new):
    leafmap = {
        "full-menu.sh": (PROFILE + "full-menu.sh", PROFILE_INSTALL + "full-menu.sh"),
        "wake.sh": (PROFILE + "wake.sh", PROFILE_INSTALL + "wake.sh"),
        "nxl-wifi-server": (MODULE + "bin/nxl-wifi-server", MODULE_INSTALL + "bin/nxl-wifi-server"),
        "nxl-wifi-radio": (MODULE + "bin/nxl-wifi-radio", MODULE_INSTALL + "bin/nxl-wifi-radio"),
        "wifi.manifest": (MODULE + "data/wifi.manifest", MODULE_INSTALL + "data/wifi.manifest"),
        "wifi.sh": (MODULE + "wifi.sh", MODULE_INSTALL + "wifi.sh"),
        "manifest-lite": (base.PREFIX + "module.manifest", MODULE_INSTALL + "state/module.manifest"),
    }
    plan = "".join(f"{leaf} {destination} {sha(old[source])} {sha(new[source])}\n"
                   for leaf, (source, destination) in leafmap.items()).encode("ascii")
    pkg = {leaf: new[source] for leaf, (source, _) in leafmap.items()}
    prefix = base.UPDATER
    with ZipFile(update) as release:
        for file in ("fileops.arm", "idle.arm", "entry/nx_cs.adj", "entry/info.tg"):
            pkg[file] = release.read(prefix + file)
        run = release.read(prefix + "run.sh").decode("ascii")
        entry = release.read(prefix + "entry/install.sh")
    pkg["update.tsv"] = plan
    start = run.index('case "$manifest_sha" in\n')
    end = run.index('for path in "$module"', start)
    run = run[:start] + run[end:]
    start = run.index('\nelse\n    for path in "$module"')
    end = run.index('pin "$plan" "$plan_sha"', start)
    m = base.PREFIX + "module.manifest"
    run = run[:start] + f'\ncase "$manifest_sha" in\n    {sha(old[m])}|{sha(new[m])}) plan=$pkg/update.tsv; plan_sha={sha(plan)} ;;\n    *) fail LITE_MANIFEST_MISMATCH ;;\nesac\n' + run[end:]
    run = run.replace('5a37001f6d070dce420687e0b996ab569ceaab650d6b48770f591962e18e17f7', sha(old[PROFILE + "nxl-eye-af.so"]))
    original_server = "206fea60988b9cafe2c71bf5ae2d48022c24726f2ec97ab02df442da5b514a6b"
    run = run.replace('"0.4.1" "' + original_server, '"' + VERSION + '" "' + sha(new[MODULE + "bin/nxl-wifi-server"]))
    run = run.replace(original_server, sha(old[MODULE + "bin/nxl-wifi-server"]))
    run = run.replace('45c36a9b2345e535685fa1efbf30e1df992dc1e0902131a1a79a27b9318d9c5c', sha(new[MODULE + "bin/nxl-wifi-server"]))
    verified_listener = ('same_camera && regular "$state/menu-status" &&\n'
                         '            grep -Fxq result=LISTENER_INPUTS_OPEN "$state/menu-status" &&\n'
                         '            cat "$state/menu-status" >> "$scratch/runtime.txt" && save runtime.txt;')
    old_listener = 'same_camera && grep -Fxq result=RVF_REMOTE_ACTIVE "$scratch/runtime.txt" && save runtime.txt;'
    assert run.count(old_listener) == 1
    run = run.replace(old_listener, verified_listener)
    pkg["run.sh"] = run.replace("NXDEMO51/rvf-release-0.4.1", LOCATION).encode("ascii")
    entry = entry.replace(b"NXDEMO51/rvf-release-0.4.1", LOCATION.encode("ascii"))
    pkg["entry/install.sh"] = replace(entry, b"4992f5f7f0f839703836e2e721a48ee3dfba14473991c10885db82e1ab273b4c", sha(pkg["run.sh"]).encode("ascii"))
    return {f"{LOCATION}/{leaf}": data for leaf, data in pkg.items()} | {
        leaf: pkg["entry/" + leaf] for leaf in ("install.sh", "nx_cs.adj", "info.tg")}


def pack(path, files):
    with ZipFile(path, "w", ZIP_DEFLATED) as archive:
        for name, data in sorted(files.items()):
            archive.writestr(name, data)
    with ZipFile(path) as archive:
        assert base.registered_files(archive) == set(files)
        assert all(archive.read(name) == data for name, data in files.items())
    path.with_suffix(".sha256").write_text(f"{sha(path.read_bytes())}  {path.name}\n", "ascii", newline="\n")


def build(lite, update, source, toolchain, peer, output, previous=None):
    tree = output / "source"
    shutil.copytree(source, tree, dirs_exist_ok=True)
    (output / "bin").mkdir(exist_ok=True)
    compile_wifi(tree, toolchain, output / "bin")
    old = base.assemble(lite, update)
    delta = change_payload(old, output / "bin")
    installed = old
    if previous is not None:
        if sha(previous.read_bytes()) != "2512f25b0533323f049ebe4e6692341802df9f9e03f978601afd77572545d4a4":
            raise ValueError("The staged first keep-awake build differs")
        with ZipFile(previous) as archive:
            installed = {name: archive.read(name) for name in delta}
            installed[PROFILE + "nxl-eye-af.so"] = old[PROFILE + "nxl-eye-af.so"]
    update_card = update_payload(update, installed, delta)
    (output / "field-card.json").write_text(json.dumps({leaf: sha(data) for leaf, data in update_card.items()}, indent=2) + "\n", "ascii")
    pack(output / "NX500_0.4.1_Awake_Update.zip", update_card)
    final = old | delta
    final["module-checksums.json"] = (json.dumps({key.removeprefix("module/"): sha(value) for key, value in sorted(final.items())
                                                 if key.startswith("module/")}, indent=2) + "\n").encode("ascii")
    final[PROFILE + "checksums.json"] = (json.dumps({key.removeprefix(PROFILE): sha(value) for key, value in sorted(final.items())
                                                     if key.startswith(PROFILE) and key != PROFILE + "checksums.json"}, indent=2) + "\n").encode("ascii")
    for name in (*PEER, "README_zh.md"):
        final["PC/NX500-Stock-RVF/" + name] = (peer / name).read_bytes()
    final["CHANGELOG_zh.md"] += (HERE / "CHANGELOG_integrated_zh.md").read_bytes()
    pack(output / base.BUNDLE, final)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    for option in ("lite", "update", "source", "toolchain", "peer", "output"):
        cli.add_argument("--" + option, type=Path, required=True)
    cli.add_argument("--previous", type=Path)
    args = cli.parse_args()
    build(args.lite, args.update, args.source, args.toolchain, args.peer, args.output, args.previous)
