# 0.4.2 构建资料

完整包以公开的 `v0.4.1-integrated` 附件为基础。主模块文件、Portrait6 文件、原安装工具和首次连接工具保持逐字节一致。`validation.json` 记录了基线、验收范围和发布附件的 SHA-256。

- `source/af-return/return-only.patch` 基于 `release/0.4.1/source/af-normal`。应用补丁，把同目录两个 `return-status*.h` 放入该源码树的 `core/src`，用原来的 ARM soft-float musl 工具链构建。输出的 `af-transport.arm` 用作更新包的 `return.arm`。运行时继续使用 0.4.1 的 AF 模块。
- `source/looks/menu.patch` 基于 `release/0.4.1/source/base/nx-lut-lite`。应用补丁后使用其 `tools/build_zig.py` 构建菜单，工具链沿用 0.4.1 的相机 ABI 输入，并使用 FreeType 2.4.11 头文件。`source/looks` 同时提供已配对的 LUT 脚本。
- `source/installer` 提供发布用的机身安装脚本和关机交接控制器。`install-update.py` 在 Windows 核对卡身份和文件校验值后准备安装入口。`PC/NX500-LUT-Converter` 提供转换器源文件、启动脚本、OpenCC 词库和使用说明。

[原始源码与工具链说明](../0.4.1/BUILD_zh.md) · [安装和使用](README_zh.md)
