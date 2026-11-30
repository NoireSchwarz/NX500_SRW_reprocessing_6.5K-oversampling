# 0.4.1 对应源码

`source/` 保留正式包的菜单、按键、无线服务、无线启动和安装计时核验源码。网页资源已按发布版本生成，位于 `source/base/nx-lut-lite/wireless/web/`。安装器源文件在 `installer/`。核对发布 ZIP 的装载文件和哈希请看 [验证清单](validation.json)。

菜单和按键以 Zig 0.13.0、Python 3 和 ARM ELF 检查工具构建。运行时使用相机已有的 X11、Xtst 和 C 库。用绝对路径替换下面两个工具路径。

```powershell
python source/base/nx-lut-lite/tools/build_zig.py --keys-menu-only --zig X:/tools/zig.exe --elftools-path X:/tools/python
```

无线服务、无线启动和安装计时核验使用同一 Zig 和 ARM soft-float musl 工具链。按顺序构建，`wifi_radio/trial-contract.h` 中的服务长度及 FNV-1a 指纹对应正式发布的服务二进制。自行更换工具链或修改服务源码后，先重新核对该指纹，再重编无线启动组件并更新安装清单及内置校验值。

```powershell
python source/core/tools/build_front.py --zig X:/tools/zig.exe --cross-runtime X:/tools/arm-linux-musleabi-cross --source source/base/nx-lut-lite/src/wifi-server.c --output source/core/bin/nxl-wifi-server
python source/core/tools/build_front.py --zig X:/tools/zig.exe --cross-runtime X:/tools/arm-linux-musleabi-cross --source source/base/nx-lut-lite/src/wifi-radio.c --output source/core/bin/nxl-wifi-radio
python source/core/tools/build_front.py --zig X:/tools/zig.exe --cross-runtime X:/tools/arm-linux-musleabi-cross --source source/base/nx-lut-lite/src/install-timers.c --output source/core/bin/idle.arm
```

## Portrait6 与对焦改进

Portrait6 的 YuNet 量化参数和两档输入的权重位于 `source/portrait6/weights/`。重新构建眼库时，将自备 NX500 1.12 用户空间的 ABI 库目录和对应 ARM 编译器运行库交给构建脚本。

```powershell
python source/portrait6/build.py --zig X:/tools/zig.exe --stock-libs X:/nx500/lib --compiler-rt X:/tools/libcompiler_rt.a --output source/portrait6/bin/nxl-eye-af.so
```

`source/af-normal/` 收录默认对焦运行源码和生成的相机桥接代码。用相同的 ARM soft-float musl `crt1.o`、`libc.a` 与 `libcompiler_rt.a` 重新构建启用 `NXL_AF_NORMAL` 的两个程序。构建脚本会移除调试符号。运行时采样只用于对焦判定。快启服务、写入门控及阶段安装清单位于 `installer/portrait6/`。

```powershell
python source/af-normal/build.py --zig X:/tools/zig.exe --crt X:/tools/crt1.o --libc X:/tools/libc.a --compiler-rt X:/tools/libcompiler_rt.a --output source/af-normal/bin
```

使用 [正式安装说明](README_zh.md) 部署发布 ZIP。源码构建中的链接占位库只用于构建。
