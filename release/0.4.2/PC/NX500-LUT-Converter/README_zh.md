# NX500 LUT 转换工具

解压整个 ZIP，在 Windows 双击 `Convert-NX500-LUT.cmd`。选一个 3D CUBE、选分类，填写可选的「備註」和「適用場合」，再另存为 `.bin`。命令窗口也会依次提示这两栏。工具使用 Python 3。

把生成的 `.bin` 复制到 SD 卡的 `looks` 文件夹，点击工具里的「複製條目」，在同一文件夹的 `looks.txt` 末尾另起一行粘贴并以 UTF‑8 保存。命令窗口会把条目复制到剪贴板，便于保留 Tab。

例如，为 `my_look.bin` 选择分类 `3`，填写备注「适合暖调人像，保留发丝细节。」和适用场合「室内暖光、阴天街拍。」，会生成这条记录。

```text
my_look	3		適合暖調人像，保留髮絲細節。	室內暖光、陰天街拍。
```

两栏都可留空。复制完整条目时，保留工具生成的 Tab 和空格，机身会按列显示。保存后正常冷启动相机，在 EV+AEL 的 LUT 分类中查看。

| 编号 | 分类 |
|---|---|
| 2 | 人像 |
| 3 | 电影 |
| 4 | 风景 |
| 5 | 黑白 |
| 6 | 复古 |
| 7 | 其他 |
| 8 | V‑Log |

标准画面输入的表选 2–7。用于 V‑Log 输入的表选 8。支持 0–1 输入范围的单一 3D CUBE，输出为 NX500 的 19,712 字节 CrCbY 表。转换器沿用项目的 `native_codec.py` 和原许可证。

繁简转换使用随包附带的 OpenCC 词库，在本地完成。[OpenCC 的 Python 实现](https://pypi.org/project/opencc-python-reimplemented/0.1.7/)

命令行也可运行 `py -3 nx500_lut_converter.py input.cube my_look.bin --category 3 --note "适合暖调人像" --scene "室内暖光"`。
