# 构建 0.4.1 整合版

构建使用 [R1.1 Lite 的公开 ZIP](https://github.com/NoireSchwarz/NX500_SRW_reprocessing_6.5K-oversampling/releases/tag/v0.4.0-r1.1-preview)、[0.4.1 的公开 ZIP](https://github.com/NoireSchwarz/NX500_SRW_reprocessing_6.5K-oversampling/releases/tag/v0.4.1) 和 `v0.4.1` 标签下的 `release/0.4.1/source`。脚本合并主模块和无线更新，再构建会话保活并更新配套校验。工具目录包含 Zig 0.13.0、ARM soft-float musl 工具链和编译脚本所需的原厂 ABI 输入。

```powershell
python .\build_awake.py --lite X:/downloads/NX500_0.4.0_Unified_R1.1_Preview.zip --update X:/downloads/NX500_0.4.1_Release.zip --source X:/repo/release/0.4.1/source --toolchain X:/tools --peer ./PC/NX500-Stock-RVF --output ./out
```

[实机验收和归档校验](validation.json) · [0.4.1 运行模块源码与构建说明](https://github.com/NoireSchwarz/NX500_SRW_reprocessing_6.5K-oversampling/tree/v0.4.1/release/0.4.1)
