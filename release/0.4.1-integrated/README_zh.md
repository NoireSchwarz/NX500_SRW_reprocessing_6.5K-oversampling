# NX LUT Lite 0.4.1 整合版

> **原厂取景无法启动、按快门黑屏或无法连接 USB 时，先看 [NX500 原厂恢复步骤](RECOVERY_zh.md)。** 蓝屏恢复用独立 FAT32 卡及三星官方 1.12 固件。把背屏翻到自拍位，同时按住 **Wi-Fi／MOBILE＋AEL＋全按快门** 开机。若已进入固件写入，等界面提示完成。

面向三星 NX500 原厂 1.12。R1.1 Lite 的 Log117、LUT 和 SRW 功能与 0.4.1 无线图传预先合成主模块。包内附带 Portrait6 YuNet 人脸与眼部识别及默认启用的对焦改进。[详细更新日志](CHANGELOG_zh.md)

## 一次安装主模块和无线更新

1. 在电脑核对下载 ZIP 的 SHA-256，解压后在该目录打开 PowerShell。将 `X:` 和 `ABCD-1234` 换成项目 SD 卡的实际盘符和 exFAT 卷序列号。

   ```powershell
   python .\install-lite.py --drive X: --serial ABCD-1234
   ```

   工具先核对安装文件。原有的 `nx-lut-demo` 载荷目录及已核对的原厂 `NX500.bin` 会移到卡上的 `NX500_ARCHIVE_before_041_…`。照片、录像、LUT、备份和历史安装记录应一并保留。
2. 安全弹出并拔 USB。正常关机、卡灯熄灭后取出电池约 30 秒，装回并开机。在普通照片取景等约两分钟，卡灯熄灭后接回电脑。
3. 查看 `NXDEMO51/logs/install.log` 本轮的 `RELEASE_BUNDLE=0.4.1-integrated` 与 `INSTALL_COMPLETE SUCCESS`。卡根目录的三个触发文件应已撤下。无线菜单可在 Portrait6 安装后通过自动唤醒使用。仅装主模块时沿用原有蓝牙菜单入口。

## 安装 Portrait6 快启和对焦改进

1. 主模块安装成功后，准备满电、实体拨盘 M、原厂语言 English，自动熄屏 5 分钟、省电 10 分钟，关闭 Wi-Fi 和蓝牙。正常关机、待卡灯熄灭后卸镜头并盖好机身盖。
2. 在同一解压目录准备快启。相机会通过原厂流程重建自己的镜像。

   ```powershell
   python .\install-fast-start.py REBUILD PORTRAIT6 --drive X: --serial ABCD-1234
   ```

3. 安全弹出并拔 USB。正常关机待灯灭，取电池约 30 秒再装回开机。**FAST START 提示可能一闪而过**。从进入重建起至少等 5 分钟且灯灭，取电池 10 秒并装回。再静置至少 4 分钟且灯灭，拨到 OFF，取电池 5 秒再装回开机。
4. 如果始终停在正常取景，接回 USB 读取回执。卡灯持续闪烁或无法正常开机时，按页面顶部的恢复说明处理。
5. 确认三个安装入口已归档后，关机、灯灭再装回镜头并普通冷启动。依次测试原厂 MENU、半按取景、全按拍照、EV+AEL 菜单，以及 A‑AF＋一般人脸检测下的眼框。Wi-Fi 短按打开「2.4 GHz 圖傳」，扫码用浏览器测试触控对焦、拍照后画面恢复、机身半按退出。

## 原厂图传首次登记

刷回原厂或清空无线登记后，机身可能弹出首次连接提示。包内的 `PC/NX500-Stock-RVF/Run-NX500-RVF.cmd` 是 Windows 原厂连接工具。让电脑加入机身原厂 Remote Viewfinder 热点，在机身确认允许连接，等工具收到画面并结束。之后可正常通过手机扫码进入图传网页。[首次登记步骤](PC/NX500-Stock-RVF/README_zh.md)

已有 R1.1 Lite、旧 EYE28 或 Focus2 快照的机身请先核对版本及对应说明。[0.4.1 无线更新发布页](https://github.com/NoireSchwarz/NX500_SRW_reprocessing_6.5K-oversampling/releases/tag/v0.4.1)
