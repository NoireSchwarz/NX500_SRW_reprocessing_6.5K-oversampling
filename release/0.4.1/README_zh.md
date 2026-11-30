# NX LUT Lite 0.4.1 正式发布

> **原厂取景无法启动、按快门黑屏或无法连接 USB 时，先看 [NX500 原厂恢复步骤](RECOVERY_zh.md)。** 蓝屏恢复使用独立 FAT32 卡及三星官方 1.12 固件。把背屏翻到自拍位，同时按住 **Wi-Fi／MOBILE＋AEL＋全按快门** 开机。若已进入固件写入，等界面提示完成。

本版发布 **Portrait6 YuNet 人脸与眼部识别、默认启用的对焦改进，以及原厂图传的网页遥控与拍照后续流**。使用三星 NX500 机身固件 1.12。[详细更新日志](CHANGELOG_zh.md)

## 选择安装路径

| 当前机身 | 安装顺序 |
| --- | --- |
| 原厂 1.12 | 先安装 [R1.1 预览包](https://github.com/NoireSchwarz/NX500_SRW_reprocessing_6.5K-oversampling/releases/tag/v0.4.0-r1.1-preview)的 `module/`。随后安装本包的无线更新。需要 YuNet 和对焦改进时，再安装 Portrait6 快启。 |
| R1.1 Lite，仅主模块 | 安装本包的无线更新。需要 YuNet 和对焦改进时，再安装 Portrait6 快启。 |
| 已运行 Portrait6、默认对焦改进和 RC6.14.22 | 安装本包的无线更新，沿用机内快启镜像。 |
| R1.1 EYE28、旧 YuNet Focus2 或其他快启版本 | 沿用各自版本的安装说明。0.4.1 核对机身底包和快启版本，通过上述受支持起点才写入。 |

先核对下载 ZIP 的 SHA-256。保留相册、录像、备份和历史记录。分步安装，每一步等前一个步骤完成、SD 根目录的触发文件已归档，再写下一步。

## 安装无线更新

1. 确认 SD 卡根目录没有待运行的 `install.sh`、`nx_cs.adj` 或 `info.tg`。如果有原厂 `NX500.bin`，先将它归档到电脑。
2. 将 `wifi-update/` **里面的内容**复制到卡根目录，保留既有目录。更新载荷位于 `NXDEMO51/rvf-release-0.4.1/`。把三个安装触发文件最后复制到卡根目录。
3. 安全弹出并拔 USB。正常关机、卡灯熄灭后取电池约 30 秒，装回开机。在普通照片取景等约 2 分钟，待卡灯熄灭后接回电脑。
4. 确认 `NXDEMO51/rvf-release-0.4.1/reply/status.txt` 为 `RVF_REMOTE_ACTIVE`，且同目录 `installed.txt` 显示 `version=0.4.1`。升级前的受影响文件保存在 `reply/before/`。若回执是其他结果，保留回执和原有备份。

## 可选安装 Portrait6 和默认对焦改进

此步骤用于已完成上一步的 **R1.1 Lite 主模块**机身。相机会通过原厂流程重建自己的快启镜像。准备满电，实体拨盘设为 M，语言设为 English，自动熄屏 5 分钟、省电 10 分钟，关闭 Wi-Fi 和蓝牙。正常关机、灯灭后卸镜头并盖好机身盖。

在解压目录打开 PowerShell，将 `X:` 和 `ABCD-1234` 换成项目 exFAT 卡的实际盘符和卷序列号。沿用 R1.1 安装工具的冷启动流程。

```powershell
python .\install-fast-start.py REBUILD PORTRAIT6 --drive X: --serial ABCD-1234
```

1. 安全弹出并拔 USB。正常关机、卡灯熄灭后取电池约 30 秒，再装回开机触发重建。**FAST START 提示可能一闪而过**。从进入重建起至少等 5 分钟且灯灭，取电池 10 秒并装回。静置至少 4 分钟且卡灯熄灭，拨到 OFF，取电池 5 秒再装回开机。
2. 如果始终停在正常取景，接回 USB 读取安装回执。卡灯持续闪烁或无法正常开机时，按页面顶部的恢复说明处理。
3. 在三个安装入口已归档的情况下，关机、灯灭后装镜头并普通冷启动。依次确认原厂 MENU、半按快门、EV+AEL 菜单，以及 A‑AF＋一般人脸检测下的眼框。Wi-Fi 短按可再次检查图传双码和网页遥控。

## 验证范围

维护者的实机验证覆盖此前的 Portrait6、默认对焦改进安装与 RC6.14.22 的图传恢复。正式归档的去调试构建和组合安装流程完成了电脑端验证，另行上机验证的结果会以实际机身回执为准。

[对应源码与构建说明](https://github.com/NoireSchwarz/NX500_SRW_reprocessing_6.5K-oversampling/tree/v0.4.1/release/0.4.1)
