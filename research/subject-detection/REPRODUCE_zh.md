# 离线复现

## 无权重的主机演示

从本目录进入 `prototype/`。需要支持 C11 的 C 编译器和数学库。演示用程序生成的 NV12 图案和固定候选，验证中央 4/5 粗搜、先选居中主候选、跨帧复用、18×18 下限，以及目标重置后丢弃上一世代的工作结果。

Linux 或 macOS

~~~sh
cd prototype
mkdir -p results
cc -std=c11 -O2 -Wall -Wextra -Werror \
  -DNXL_CENTERED_COARSE_SEARCH -DNXL_RANK_ALL_PROPOSALS \
  offline_demo.c tracking/full_view/async_follow.c -lm -o results/subject-demo
./results/subject-demo
~~~

Windows PowerShell，用 Zig

~~~powershell
Set-Location prototype
New-Item -ItemType Directory -Force results | Out-Null
zig cc -std=c11 -O2 -Wall -Wextra -Werror -DNXL_CENTERED_COARSE_SEARCH -DNXL_RANK_ALL_PROPOSALS offline_demo.c tracking/full_view/async_follow.c -o results/subject-demo.exe
.\results\subject-demo.exe
~~~

预期打印 `search 53,35 422x282; focus 234,150 18x18`。演示只验证状态机和几何。真实样本的检测质量、时延和 AF 更新间隔见[逐轮记录](ITERATIONS_zh.md)。

## 重训与导出

历史环境使用 Python 3.10、PyTorch 2.6.0 CPU、配套 torchvision、NumPy、Pillow 和 Requests。训练与下载耗时取决于机器和数据源。命令从 `prototype/` 执行。模型和图片均由上游取得，训练结果写入本地 `cache/` 和 `results/`。

~~~sh
python -m pip install torch torchvision numpy Pillow requests
python fetch_data.py
python -m zipfile -e cache/nanodet.zip cache/upstream
python data.py
python train.py --epochs 12 --threads 8
python export_int8.py results/nanodet-nx500-epoch10.pt
~~~

`fetch_data.py` 中固定了 NanoDet 的源码提交和数据来源。若已有旧缓存，先确保展开后的目录名为 `cache/upstream/nanodet-be9b4a9001d7f9b6fc89c2df31ae8d428e35b4f0`。历史归档的 ZIP 内容对应同一提交，顶层名称为 `nanodet-main`。Open Images 样本按固定随机种子选择，个别图片下架会改变训练与留出分母。精确比较使用同一份本地数据记录与权重。

编译单阶段 INT8 推理库并用 `evaluate.py` 复查常规留出和小头部压力测试。

~~~sh
cc -std=c11 -O3 -fPIC -shared -I results int8_runtime.c -lm -o results/nanodet-host.so
python evaluate.py results/nanodet-nx500-epoch10.pt
python evaluate.py results/nanodet-nx500-epoch10.pt --sweep-only
~~~

macOS 使用 `-dynamiclib` 并输出 `results/nanodet-host.dylib`。Windows 可用 `zig cc -std=c11 -O3 -shared -I results int8_runtime.c -o results/nanodet-host.dll`。评估加载本平台的库。

训练局部复核和全幅候选模型，再导出 256×160 粗扫、128×96 复核两档。

~~~sh
python tracking/train_crops.py --epochs 14 --threads 8
python tracking/full_view/train_full.py --epochs 6 --threads 6
python tracking/full_view/export_profiles.py coarse tracking/results/full-view-v2/full-model.pt results/coarse-256x160
python tracking/full_view/export_profiles.py refine tracking/results/model.pt results/refine-128x96
~~~

`train_full.py` 可使用已有早期 288×192 全幅检查点作为热启动。新训练从局部复核模型的骨干初始化。历史全幅 v2 另有 v1 到 v2 的热启动权重，重训结果用于新对照。每档 `int8_model.h` 包含自己的张量布局、校准和权重，另附 `int8_graph.json`。编译 [`view_model.c`](prototype/tracking/full_view/view_model.c) 时分别指定各档的头文件目录，用 `MODEL_PREFIX` 为两个模型设置不同的导出前缀。

## 保持输入和输出可对照

| 组件 | 接续位置 |
| --- | --- |
| 模型、训练、校准 | [`model.py`](prototype/model.py) · [`train.py`](prototype/train.py) · [`export_int8.py`](prototype/export_int8.py) |
| 主副候选和跨帧队列 | [`async_follow.h`](prototype/tracking/full_view/async_follow.h) · [`async_follow.c`](prototype/tracking/full_view/async_follow.c) · [`acquire.c`](prototype/tracking/full_view/acquire.c) |
| 亮度跟踪与原始取景缩放 | [`luma_match.h`](prototype/tracking/luma_match.h) · [`scale_nv12.h`](prototype/tracking/full_view/scale_nv12.h) |
| 专用 NEON 首层与 GLES 模板 | [`neon_stem.h`](prototype/tracking/full_view/stem_camera/neon_stem.h) 使用 256×160 粗扫张量布局。`p3.frag` 需按五层参数和纹理图集分别生成常数，供 GPU 研究阅读。 [P3 模板](prototype/tracking/gpu/p3.frag) |
| 已发布的人像路线 | [Portrait6 变更记录](../../release/0.4.1/CHANGELOG_zh.md) · [YuNet 的固定源码与权重版本](https://github.com/opencv/opencv_zoo/tree/47534e27c9851bb1128ccc0102f1145e27f23f98/models/face_detection_yunet) |

1. 运行 `data.py` 建立基础集。另用 [留出 ID 清单](prototype/tracking/full_view/holdout-ids.json) 固定 200 张 CUB 和 344 张 Oxford 实拍。它们由 `data.birds(reserve=True)` 与 `data.pets(reserve=True)` 产生，和基础训练、调参、留出均独立。对应缩放与取样见 [`scenes_full.py`](prototype/tracking/full_view/scenes_full.py)。
2. 生成 528×352 的 NV12，记录裸主体长边、拍摄构图、目标类别和标注。40、64 和 96 像素用同一批鸟及同背景配对。树枝负例单记虚警，跨类别和大主体单报。每次测试按顺序记录粗框覆盖、候选排名、二次裁剪完整性、分类、头部是否命中。
3. ARM 比较采用同一份输入和编译参数。指令耗时和机身墙钟分别查阅[离线汇总](evidence/offline.json)与[实机汇总](evidence/camera.json)。实机分开记录取帧、裁剪、推理、同步读回、提交帧龄和 A‑AF 的空载、负载、恢复间隔。原厂参考、机身日志、历史权重快照和场景素材由执行旧实验的工作区另存。
4. 人像复测要覆盖弱光、低头、仰头、半侧脸、小脸，以及脸横移和尺度变化。记录左右以取景画面为准。若评估眼点精度，头转角分组并复核标注是否落在眼睑轮廓或虹膜的约定位置。把屏幕有框、候选稳定和镜头合焦分别计数。

## 来源与许可

此目录自有源码适用仓库 AGPL-3.0。NanoDet 外部依赖使用 Apache-2.0，YuNet 模型使用随发布代码保留的 MIT 许可。采集与公开再分发请遵循各图片源的条款。[仓库许可](../../LICENSE) · [NanoDet 固定版本与许可证](https://github.com/RangiLyu/nanodet/blob/be9b4a9001d7f9b6fc89c2df31ae8d428e35b4f0/LICENSE) · [YuNet MIT](../../release/0.4.1/licenses/YuNet-MIT.txt)

- 常规类别和树木背景使用 Open Images。Oxford-IIIT Pet 提供猫狗头框，CUB-200-2011 的可见头部关键点用于生成近似鸟头框。人像补充对照来自公开的数据说明与独立的姿态、亮暗样本。[Open Images](https://storage.googleapis.com/openimages/web/download_v7.html) · [Oxford-IIIT Pet](https://www.robots.ox.ac.uk/~vgg/data/pets/) · [CUB-200-2011](https://www.vision.caltech.edu/datasets/cub_200_2011/) · [FairFace](https://openaccess.thecvf.com/content/WACV2021/papers/Karkkainen_FairFace_Face_Attribute_Dataset_for_Balanced_Race_Gender_and_Age_WACV_2021_paper.pdf)
- BING 比较使用 OpenCV contrib 4.11.0 的强度模型和有符号算术对照。报告保留同批窗口最先排序的差异。[BING 论文](https://www.cv-foundation.org/openaccess/content_cvpr_2014/html/Cheng_BING_Binarized_Normed_2014_CVPR_paper.html) · [OpenCV 的 BING 模型](https://github.com/opencv/opencv_contrib/tree/4.11.0/modules/saliency/samples/ObjectnessTrainedModel)
