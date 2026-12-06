#!/usr/bin/env python3
"""Convert a display RGB .cube into the NX500's native 17³ LUT slot."""

import argparse
import math
import os
import re
import subprocess
import sys
from pathlib import Path

from native_codec import SLOT, compile_uniform_rgb


CATEGORIES = {
    2: "人像", 3: "電影", 4: "風景", 5: "黑白",
    6: "復古", 7: "其他", 8: "V-Log",
}
ID = re.compile(r"[A-Za-z0-9_-]{1,80}\Z")
RESERVED = re.compile(r"(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])\Z", re.I)
NOTE_MAX_BYTES = 256


def rgb_values(fields, location):
    try:
        values = tuple(float(part) for part in fields)
    except ValueError as error:
        raise ValueError(f"{location} 含有無法讀取的數值。") from error
    if not values or not all(math.isfinite(value) for value in values):
        raise ValueError(f"{location} 的數值必須是有限數。")
    return values


def read_cube(source):
    size = None
    nodes = []
    domain = {}
    with source.open(encoding="utf-8-sig") as stream:
        for number, line in enumerate(stream, 1):
            fields = line.partition("#")[0].split()
            if not fields:
                continue
            label, *values = fields
            if label == "TITLE":
                continue
            if label == "LUT_3D_SIZE":
                if size is not None or len(values) != 1 or not values[0].isdigit():
                    raise ValueError(f"第 {number} 行的 LUT_3D_SIZE 無效。")
                size = int(values[0])
                if not 2 <= size <= 128:
                    raise ValueError("支援每軸 2 至 128 點的 3D CUBE。")
                continue
            if label in ("DOMAIN_MIN", "DOMAIN_MAX", "LUT_3D_INPUT_RANGE"):
                samples = rgb_values(values, f"第 {number} 行")
                standard = {"DOMAIN_MIN": (0., 0., 0.), "DOMAIN_MAX": (1., 1., 1.),
                            "LUT_3D_INPUT_RANGE": (0., 1.)}
                if label in domain or samples != standard[label]:
                    raise ValueError("支援輸入範圍為 0–1 的 3D CUBE。")
                domain[label] = samples
                continue
            if label.startswith("LUT_1D"):
                raise ValueError("請先在製作軟體將 1D 或混合 CUBE 匯出成單一 3D CUBE。")
            if size is None or len(fields) != 3 or len(nodes) == size ** 3:
                raise ValueError(f"第 {number} 行的 3D 樣點或檔頭有誤。")
            node = tuple(value * 255. for value in rgb_values(fields, f"第 {number} 行"))
            if not all(math.isfinite(value) for value in node):
                raise ValueError(f"第 {number} 行的數值超出範圍。")
            nodes.append(node)
    if size is None or len(nodes) != size ** 3:
        raise ValueError("3D 樣點數與 LUT_3D_SIZE 不符。")
    return size, nodes


def catalog_row(stem, category, note, scene):
    note, scene = (" ".join(text.split()) for text in (note, scene))
    if note or scene:
        try:
            from opencc import OpenCC
        except ImportError as error:
            raise ValueError("找不到繁簡轉換資料。請完整解壓轉換工具 ZIP。") from error
        converter = OpenCC("s2t")
        for label, field in (("備註", note), ("適用場合", scene)):
            if any(ord(ch) < 32 or ord(ch) == 127 for ch in field):
                raise ValueError(f"{label}含有無法儲存的控制字元。")
        note, scene = (converter.convert(field) if field else "" for field in (note, scene))
        for label, field in (("備註", note), ("適用場合", scene)):
            if len(field.encode("utf-8")) > NOTE_MAX_BYTES:
                raise ValueError(f"{label}轉換後最多可用 256 個 UTF-8 位元組。")
    # Keep the display name default. A literal space in an unused description
    # column renders blank with the camera's existing catalogue reader.
    return "\t".join((stem, str(category), "", note or " ", scene or " "))


def convert(source, output, category, note="", scene=""):
    if not ID.fullmatch(output.stem) or RESERVED.fullmatch(output.stem) or output.suffix != ".bin":
        raise ValueError("輸出檔名請用英文字母、數字、底線或連字號，副檔名為 .bin。")
    if category not in CATEGORIES:
        raise ValueError("分類號應為 2 到 8。")
    row = catalog_row(output.stem, category, note, scene)
    size, nodes = read_cube(source)
    slot = compile_uniform_rgb(nodes, size)
    if len(slot) != SLOT:
        raise RuntimeError("NX500 LUT 大小檢查失敗。")
    with output.open("xb") as stream:
        try:
            stream.write(slot)
            stream.flush()
        except OSError:
            stream.close()
            output.unlink()
            raise
    return row


def desktop(source=None, initial_note="", initial_scene=""):
    import tkinter as tk
    from tkinter import filedialog, messagebox, ttk

    window = tk.Tk()
    window.title("NX500 LUT 轉換")
    window.resizable(False, False)
    panel = ttk.Frame(window, padding=16)
    panel.grid(sticky="nsew")
    source_path = tk.StringVar(value=str(source) if source else "")
    category_list = [f"{number}  {name}" for number, name in CATEGORIES.items()]
    category = tk.StringVar(value=category_list[1])
    note = tk.StringVar(value=initial_note)
    scene = tk.StringVar(value=initial_scene)
    result = tk.StringVar()

    def select():
        path = filedialog.askopenfilename(parent=window, filetypes=[("CUBE LUT", "*.cube")])
        if path:
            source_path.set(path)

    def save():
        original = Path(source_path.get())
        if not original.is_file():
            messagebox.showerror("NX500 LUT", "請先選取 CUBE 檔案。", parent=window)
            return
        initial = re.sub(r"[^A-Za-z0-9_-]+", "_", original.stem).strip("_")[:80] or "my_look"
        path = filedialog.asksaveasfilename(parent=window, initialdir=original.parent,
                    initialfile=initial + ".bin", defaultextension=".bin",
                    filetypes=[("NX500 LUT", "*.bin")])
        if not path:
            return
        try:
            category_number = int(category.get().split()[0])
            row = convert(original, Path(path), category_number, note.get(), scene.get())
        except FileExistsError:
            messagebox.showerror("NX500 LUT", "檔案已存在，請換一個檔名。", parent=window)
        except (OSError, ValueError, RuntimeError) as error:
            messagebox.showerror("NX500 LUT", str(error), parent=window)
        else:
            result.set(row)
            copy.configure(state="normal")

    def copy_row():
        window.clipboard_clear()
        window.clipboard_append(result.get())

    ttk.Label(panel, text="來源 CUBE").grid(row=0, column=0, sticky="w")
    ttk.Entry(panel, textvariable=source_path, width=48).grid(row=0, column=1, padx=8)
    ttk.Button(panel, text="選擇", command=select).grid(row=0, column=2)
    ttk.Label(panel, text="分類").grid(row=1, column=0, sticky="w", pady=8)
    ttk.Combobox(panel, textvariable=category, values=category_list, state="readonly").grid(
        row=1, column=1, sticky="w", padx=8)
    ttk.Button(panel, text="轉換並另存", command=save).grid(row=1, column=2)
    ttk.Label(panel, text="備註（可輸入簡體）").grid(row=2, column=0, sticky="w", pady=(0, 8))
    ttk.Entry(panel, textvariable=note, width=48).grid(row=2, column=1, padx=8, pady=(0, 8))
    ttk.Label(panel, text="適用場合（可輸入簡體）").grid(row=3, column=0, sticky="w", pady=(0, 8))
    ttk.Entry(panel, textvariable=scene, width=48).grid(row=3, column=1, padx=8, pady=(0, 8))
    ttk.Label(panel, text="looks.txt 條目").grid(row=4, column=0, sticky="w")
    ttk.Entry(panel, textvariable=result, state="readonly", width=48).grid(row=4, column=1, padx=8)
    copy = ttk.Button(panel, text="複製條目", command=copy_row, state="disabled")
    copy.grid(row=4, column=2)
    window.mainloop()


def prompts(source, category, note=None, scene=None):
    print("NX500 LUT 转换")
    if source is None:
        source = Path(input("把 .cube 文件拖到这里或粘贴路径，再按回车\n").strip().strip('"'))
    initial = re.sub(r"[^A-Za-z0-9_-]+", "_", source.stem).strip("_")[:80] or "my_look"
    print("  ".join(f"{number} {label}" for number, label in CATEGORIES.items()))
    selected = input(f"分类编号 [{category}] ").strip()
    name = input(f"输出文件名（不含 .bin） [{initial}] ").strip() or initial
    if not ID.fullmatch(name):
        raise ValueError("输出文件名只能用英文字母、数字、底线或连字符。")
    if note is None:
        note = input("备注（可输入简体，留空跳过） ")
    if scene is None:
        scene = input("适用场合（可输入简体，留空跳过） ")
    output = source.with_name(name + ".bin")
    row = convert(source, output, int(selected) if selected else category, note, scene)
    print(f"已生成 {output}")
    print(f"请把这一行加到 looks.txt\n{row}")
    if "\t" in row and os.name == "nt" and sys.stdin.isatty():
        clip = Path(os.environ["SystemRoot"]) / "System32/clip.exe"
        try:
            subprocess.run([str(clip)], input=row.encode("utf-16"), check=True, timeout=5)
        except (OSError, subprocess.SubprocessError):
            print("剪贴板写入失败，复制条目时请保留 Tab。")
        else:
            print("已复制带 Tab 的条目。")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", nargs="?", type=Path)
    parser.add_argument("output", nargs="?", type=Path)
    parser.add_argument("--category", type=int, choices=CATEGORIES, default=3)
    parser.add_argument("--note", help="LUT description, automatically converted to Traditional Chinese")
    parser.add_argument("--scene", help="Suggested shooting setting, automatically converted to Traditional Chinese")
    parser.add_argument("--prompt", action="store_true", help="Use console input instead of the window")
    args = parser.parse_args()
    try:
        if args.output is not None:
            print(convert(args.source, args.output, args.category, args.note or "", args.scene or ""))
        elif args.prompt:
            prompts(args.source, args.category, args.note, args.scene)
        else:
            try:
                import tkinter
            except ImportError:
                prompts(args.source, args.category, args.note, args.scene)
            else:
                try:
                    desktop(args.source, args.note or "", args.scene or "")
                except tkinter.TclError:
                    prompts(args.source, args.category, args.note, args.scene)
    except (OSError, ValueError, RuntimeError, EOFError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
