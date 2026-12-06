# NX LUT Lite 0.4.2

> **取景无法启动、按快门黑屏或 USB 无法识别时，请先阅读 [NX500 原厂恢复步骤](RECOVERY_zh.md)。** 蓝屏恢复用独立 FAT32 卡及三星官方 1.12 固件。把背屏翻到自拍位，同时按住 **Wi-Fi／MOBILE＋AEL＋全按快门** 开机。若已进入固件写入，等界面提示完成。

> **关机时会有约 1.5 秒的明显延迟。** 相机会先确认附加对焦已归还资源，再显示原厂关机画面。保电重开后相机会重新启用暗光保焦和防抽动。图传进行中转动拍摄模式拨盘可能导致卡死，请先退出图传再换挡。

## 原厂 NX500 1.12 首装

使用 `NX500_0.4.2_Full_Install.zip`。在 Windows 核对 `SHA256SUMS.txt`，解压整个 ZIP，在目录内打开 PowerShell。以下 `X:` 和 `ABCD-1234` 分别换成 SD 卡实际盘符和 exFAT 卷序列号。可用 `vol X:` 查询卷序列号。

1. 安装整合主模块。

   ```powershell
   python .\install-lite.py --drive X: --serial ABCD-1234
   ```

   安全弹出并拔 USB。正常关机、卡灯熄灭后取电池约 30 秒，装回开机。在普通取景等约两分钟且卡灯熄灭后接回电脑。确认 `NXDEMO51/logs/install.log` 本轮出现 `RELEASE_BUNDLE=0.4.1-integrated` 与 `INSTALL_COMPLETE SUCCESS`。
2. 关机并等待卡灯熄灭后卸镜头、盖机身盖。确认满电、实体拨盘 M、原厂语言 English、熄屏 5 分钟、省电 10 分钟，Wi-Fi 和蓝牙关闭。接回 SD 卡后准备 Portrait6 快启。

   ```powershell
   python .\install-fast-start.py REBUILD PORTRAIT6 --drive X: --serial ABCD-1234
   ```

   安全弹出并拔 USB。关机待灯灭、取电池约 30 秒再装回开机。**FAST START 提示可能一闪而过。** 从进入重建起至少等 5 分钟且灯灭，取电池 10 秒并装回。再静置至少 4 分钟且灯灭，拨到 OFF，取电池 5 秒再装回开机。若持续黑屏或闪灯，按页面顶部的恢复说明处理。
3. 确认原厂 MENU 正常、卡灯熄灭、安装入口已归档。关机待灯灭后装回镜头并普通冷启动，检查机身拍照、EV+AEL 菜单和 A-AF＋一般人脸检测眼框。接回 SD 卡，继续下面的 0.4.2 更新步骤。同一份全新安装 ZIP 已包含更新工具。

## 更新现有 0.4.2 或从 0.4.1 整合版升级

已装 `v0.4.1-integrated` 或前一份 `v0.4.2` 且 Portrait6 已正常启用的机身，使用 `NX500_0.4.2_Upgrade_from_0.4.1-integrated.zip`。本次升级沿用现有 Portrait6 快启。

1. 解压，核对 ZIP 的 SHA-256。将项目 SD 卡接回电脑，在解压目录运行。

   ```powershell
   python .\install-update.py --drive X: --serial ABCD-1234
   ```

   工具会显示本次的一次性安装凭据路径。在有自定义 `looks.txt` 时保留原内容。
2. 安全弹出并拔 USB。正常关机、灯灭后取电池约 30 秒，装回开机。等待约两分钟和卡灯熄灭，再查看显示的 `install-status.txt`。`INSTALLED_AWAITING_COLD_BOOT` 或 `ALREADY_INSTALLED` 表示文件已准备好。
3. 再做一次普通冷启动启用更新。确认取景正常后，保留电池关开机一次，检查原厂 MENU、EV+AEL 和 A-AF 眼框。现有照片、录像、LUT 文件、备份和历史记录可继续使用。

## 使用 LUT 转换工具

Windows 双击 `PC/NX500-LUT-Converter/Convert-NX500-LUT.cmd`，或下载独立的 `NX500-LUT-Converter.zip` 解压后双击同名文件。需要 Python 3。

1. 选择一个输入范围为 0–1 的 3D `.cube`，设置输出档名和分类。标准画面输入选 2–7，V‑Log 输入选 8。
2. 按需填写备注和适用场合。可直接输入简体中文，工具会把这两栏转换为繁体。两栏均可留空。
3. 把转换得到的 `.bin` 放进 SD 卡的 `looks` 文件夹。点击「複製條目」，在同一文件夹的 `looks.txt` 末尾新起一行粘贴，以 UTF‑8 保存，保留生成的 Tab 分隔。
4. 正常冷启动相机，在 EV+AEL 的 LUT 分类里选择刚添加的项目。

[转换示例、分类编号和命令行用法](PC/NX500-LUT-Converter/README_zh.md)

## 原厂图传首次登记

Windows 首次连接工具位于完整包的 `PC/NX500-Stock-RVF/Run-NX500-RVF.cmd`，也可下载独立的 `NX500_RVF_First_Connection_Windows.zip`。刷回原厂或清空登记后，从照片取景长按 Wi-Fi 约 2 秒，进入原厂 MOBILE 的 Remote Viewfinder。电脑连接相机热点，运行工具，在机身同意连接并等工具收到画面。之后可从补丁图传页面扫码进入。

[本次排查、性能数据和验收范围](CHANGELOG_zh.md)

### 本页升级附件更新

保电重开使用 1 秒电源稳定门槛和 200 毫秒的 AF 就绪检查。关机继续使用 v0.4.2 实测的资源归还与核验流程，自动 AF 计时回执已撤下。由 AF Power 06 测试版更新也可使用这份附件。完整包首装完成后，运行本页升级附件即可启用同一恢复设置。
