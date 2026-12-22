# Ayionphos GI Lab 测试手册

[工程入口](../tests/ayionphos_gi/lab/project.godot) · [自动化入口](../tests/ayionphos_gi/lab/run.py) · [技术评审](ayionphos_gi_review.md)

以后所有 GI 测试在 GI Lab 内执行。无需打开、导入或运行原美术工程，也无需提供工程位置。测试程序把引擎的项目路径固定在自身目录。画质和性能共用相同的关卡快照。引擎改动与关卡更新分开验收。

## 1. 运行

要求带 AyionphosGI、动态注入接口和编辑器导入能力的自定义引擎，Python 3.10+、NumPy、Pillow 9.1+ 和可用的 Vulkan 桌面图形会话。首次自动执行无窗口资源导入，实际渲染在 Forward+ 窗口中进行。不要最小化、拖动调整窗口大小或同时运行两次性能测试。

在引擎仓库根目录使用 PowerShell。每次使用新输出目录，防止旧图片混入本轮。

~~~powershell
python -m pip install numpy "Pillow>=9.1"
$gi = "tests/ayionphos_gi/lab/run.py"
$engine = "bin/godot.windows.editor.x86_64.console.exe"
python $gi $engine bin/gi-reference
# 以下两个路径指向各自经复核的同版本测试输出
python $gi $engine bin/gi-next --suite all --ci --baseline bin/gi-previous --anchor bin/gi-long
python $gi $engine bin/gi-stress --suite stress
python $gi $engine bin/gi-odd --suite stress --size 959x539 --diag
python $gi $engine bin/gi-images --suite visual
python $gi $engine bin/gi-bench --suite perf --size 1920x1080
python $gi $engine bin/gi-bench-next --suite perf --size 1920x1080 --ci --baseline bin/gi-bench-previous --anchor bin/gi-bench-long
python $gi $engine bin/gi-history --suite history
python $gi $engine bin/gi-dynamic --suite dynamic
python $gi $engine bin/gi-diag --suite history --diag
python -m unittest discover -s tests/ayionphos_gi/lab
python tests/ayionphos_gi/test_regressions.py
~~~

`--diag` 会向引擎传入 `--ay-gi-profile`（分段 GPU 耗时 `AY_GI_PROFILE`）与 `--ay-ray-stats`（守恒射线来源 `AY_RAY_STATS`、RC 探针年龄 `AY_RC_STATS_AGE`、Hybrid RC 覆盖占比 `AY_RC_STATS_RAYS` 与动态上传统计 `AY_DYN_STATS`），仅在按需定位时开启；关闭时零额外开销，不影响性能基线。

### 如何判断结果

在仓库根目录通过 [run.py](../tests/ayionphos_gi/lab/run.py) 启动。每次采集独占工程缓存，禁止并行启动。检查输出的 index.html 和 verdict.json。退出码 0 只说明该运行未命中失败条件。自动化合并检查应同时要求进程成功、complete=true、state=PASS 和 release=true。summary.json 兼容旧读取器，仅含分组错误清单。

| 状态 | 含义 |
|---|---|
| CAPTURED | 无参考，仅完成采集和绝对检查 |
| SINGLE_REFERENCE | 仅对上一版做了比较 |
| DIAGNOSTIC | 双参考诊断，不能用作正式性能结论 |
| RUNNING / FAILED | 未完成或存在失败。进程异常退出后 RUNNING 也视作未完成 |
| PASS | 所选组同时满足绝对检查和两份参考。仅完整 all 置 release=true |

--ci 缺任一参考即停止。--baseline 指上一个人工验收版本，--anchor 指冻结的长期版本。用各自留存的引擎单独运行首条采集命令，输出到不同的新目录，复核后再引用。候选只渲染一次，按相同样本分别生成组报告和 anchor/ 下的报告。任意一侧失败都会拦截。参考组缺失、未完成、失败，或测试脚本、资源、分辨率、诊断模式、设备不一致时拒绝比较。脚本变化后用保留的旧引擎重采。manifest.json 记录引擎 SHA-256，程序不能代替人工确认参考来源。已失败的参考需要先定位，不得把失败改成通过。显卡驱动、时钟及构建配置需另行保持一致。

默认 960×540，支持 16:9。建议本地修复先跑对应组，合并前跑 all 和 1920×1080 的 room、history、perf。--keep 保留连续原始流。默认成功后清理大体积 RGB，仅保留报告、关键帧、对照图及热图。失败组可能保留原始帧。1080p 使用约四倍磁盘空间，预留至少 25 GiB，分析阶段需要足够系统内存。

## 2. 关卡及分组

| --suite | 内容 | 主要目的 |
|---|---|---|
| lab | [六球室](../tests/ayionphos_gi/lab/lab.tscn)，22 项 | 漫反射、镜面、粗糙度、动态遮挡、灯光、隔墙 |
| room | [内置主房间](../tests/ayionphos_gi/lab/Arts/Scenes/L_MainRoom/L_MainRoom.tscn)，12 项 | 桌脚近景，静止、慢转、急停反向、横移与关闭光泽或 RC 的对照 |
| wide | 同一房间的广角、长时间停留、关灯再开、注入 | 保留原视觉、稳定性和动态回归 |
| history | 房间和[展厅](../tests/ayionphos_gi/lab/gallery.tscn)，15 条记录 | 两段历史对话的复现机位、启动与热稳态对照 |
| lifecycle | 六球室，19 个连续状态 | 检查静态数据保存和动态层的增删改 |
| dynamic | 隔墙走廊与双体积实例，18 个状态 | 验证 `SEMI_BAKED` RC 交棒前后、静态墙前后（开/关 RC）、无墙远近对照与多实例共享 `AyionphosGIData` 隔离 |
| perf | 三个关卡，21 种负载 | 不读回画面，单独计时 |
| stress | 六球室、展厅、主房间，15 段连续序列 | 运动与恢复、切换、遮挡、镜面、资源更新、边界 |
| visual / all | 全部七组画质 / 全部八组 | 画质验收 / 完整验收 |

主房间使用原关卡和引用依赖的本地副本。展厅只保留搭建所需的代码和烘焙资源，去掉网页 UI 与移动光球。主房间依赖物理灯光，工程统一开启物理单位。六球室点光源用 4π² 流明乘原能量，展厅平行光用 π 勒克斯乘原能量，间接能量乘 1/π，自发光基础强度取 1。这样补偿引擎直接光和 GI 对非物理单位的不同换算。迁移后应重新建立基线。场景依赖与截图含本地美术资产，公开分发前需核对授权。

### 新增的回退检查

- room 静止连续 256 帧。一个像素比前后两帧都亮或都暗超过 3 码时记一次反跳。报告每帧数量、同像素最多次数、八连通最大面积、任意位置 32×32 与 64×64 窗内峰值。周期 4、8、16、32 帧，连续四次命中相同像素且 64×64 内至少 12 像素就失败。16 帧信号也可能命中 32，按同一事件分析。静止 Hybrid 另拦截单帧超过 150 ppm 或连片至少 16 像素。
- 反跳面积相对上限为参考 × 1.25，另加静止 50、横移 350、其他轨迹 200 ppm。另查受测面积缩小、亮度、色偏和梯度细节。room 在真实静止帧上自动合成周期闪、降亮 3%、模糊、镜面骤暗、8 帧红尾、蓝角漂移和呼吸，检查 injected_checks。合成对照只验证检测器。
- stress 对每帧另存 192×108 采样，按 16×9 分区保存 RGB 曲线 curves.npz。对照逐帧逐区最大 RGB 平均绝对差，常规限 6 码，视口缩放、RC 切换、边界限 12 码。检查运动 300 帧后静止 120 帧、清空、切换恢复、发光与投影四组合、网格替换和同资源修改。停稳末 80 帧按 8 帧分块，任一通道峰谷差超过 4 码报警。内存为短期对象和 CPU 静态内存抽样，不能排除长期显存泄漏。
- 4、8、16 cm 隔墙搭配不同偏移与旋转，分别看受光侧和墙后。展厅对隐藏绿光做开关，比较镜面区域有无光泽追踪时的净响应，并检查移除后恢复。dynamic 同时检查跨 RC 交接点的墙前发光、墙后漏光、无墙远端发光和共享数据体积反复创建释放 16 次后的幸存实例。
- 改动 Hybrid RC 时单独运行 stress --diag。查看 report.json 的 rc_origin 和 engine.log 的 AY_RC_ORIGIN。抽样计数 mixed 表示同时有命中与未命中的探针，deferred 沿用旧字段名，统计有 Baked 命中、在体积外且需要墙面推出判定的样本。阶段 3 候选已经先统一定位。对所有有 Baked 命中的探针，比较 Baked 实际起点与 Live 读到的起点，相差超过 0.1 mm 计入 mismatch，max_um 单位为微米。缺数据、无覆盖或出现偏差均拦截。它检查特定分支的一致性，不能由计数直接判定屏幕闪烁的原因。
- 每次修改单独保存对照报告。检查两份 pair 图、最差帧前后和暗部，确认噪声下降时颜色、细节、反射、遮挡与停稳速度也保持。新增阈值需在同机重复校准。下文的旧版 PASS 仅反映当时覆盖范围，不能替代本轮验收。

## 3. 从问题找到证据

追溯来源为 L_MainRoom 近景与广角反馈、Codex 对话 01a274a3-a7b6-73c2-996f-517a316ede1a、Antigravity 对话 6fe9d6ae-8e46-4a00-903a-1cb91b3254e8。对话仅用于确定复现条件。以下均为最终画面信号，单个数字不能归因到具体 shader。

| 历史现象 | 用例和判读方法 |
|---|---|
| 桌脚、木板、水波状沸腾，均差改善却出现噼啪闪斑 | room 的 yaw / slide / still。对齐相机后计算相邻差、反跳 P99.9、最差帧覆盖、峰值、左右分区和边缘。查看同时间同位置 pair 图。高反差边缘独立于地板统计。横移按地面补偿，桌脚有视差 |
| 静止时上下左右抖动，TAA 引发条纹、低频呼吸、暗部噪点 | history 的 room-wide-taa 与 hybrid、room-still-live，预热 128 帧后连续 192 帧。看 jitter、stripes、8 帧分组均值的 ripple 和 breathe。wide 另采 96 帧静止、24 帧运动和 96 帧停稳，检查地板及全画面 |
| 屋梁顶端混入蓝天、墙角和墙脚冷白漏光、夹角死黑 | room-still-live 对照 room-still-dark。按原机位分别观察顶部 6%、横梁、墙角及墙脚的蓝红差和亮度。dark 把背景强度降至零，天空间接光和正常采光也会变化。不能把全部差值判为漏光 |
| 抬头后俯视的屋顶暗横线、亮暗分块、快速转向竖切、视野新露出区域噪声和残影 | room-roof 在 1.24 弧度起点上下扫，room-fast 转 1.55 弧度再折返，另做突切。相同姿态配对，比较行列差峰、首帧 P99、8 帧残影与 64 帧恢复。全图亮度、纹理和 24×14 局部色差检查压暗及模糊 |
| 镜内黑环、柱面横竖格、球体左侧分层、红板偶发变黑 | gallery-mirror-live / baked，机位 (4.30,1.55,0.58)。049 是突然转回首帧，055 是第 64 帧。看红板黑像素比例及亮度下降、反射球局部二阶差、径向环带差和柱面暗线。真实反射轮廓也会产生梯度，必须对照同机位截图 |
| 背墙红青斑跨层跳变、远近色差、修复后整体变暗 | gallery-wall-baked / live / nocache。固定 15×11 个墙面世界点，初次从 z=-2.03 到 -1.97 再返回，拉远至 -3、靠近至 2 后复位。006–009 依次固定、固定、前移 6 cm、返回。另从 -2.27 开始每 6 cm 停留，73 个位置跨 4.32 m。记录最大相邻差、局部 P99.9、红青变化、远近与返回误差。gallery-fixed-baked 把前两次设为同一机位，检查启动阶段漂移 |
| 地板缺反射、粗糙度阈值突变、漫反射或多反弹丢失 | lab 中 0.02 / 0.18 / 0.31 / 0.36 / 0.41 / 0.85 的材质球及纯漫反射配置。关闭 GI 或光泽追踪作差，防止靠关闭效果过关。wide 另做近场、RC 关闭和切镜复位 |
| 发光拖尾、关门漏光、移除残留、遮挡无效 | lab 的 door、block、emit、move、remove、wall，wide 另用不可见盒，检查第 4、24、96 帧。隔墙色差只能提示异常，不能证明 RC 交棒位置 |
| 体积烘焙无法落盘、覆盖或误删、动态层污染静态数据 | lifecycle 保存默认风格文件名到本轮目录，忽略缓存重载并比较完整数据字典。红绿换色、蓝色、红蓝重叠交换提交顺序、移除部分、负非均匀缩放、移出、复现、隐藏、清空后再核验静态字典。重叠用绿色作无发光参照。未覆盖编辑器文件对话框 |

更多指标公式见[近景与材质说明](../tests/ayionphos_gi/lab/README.md)。history 的空间细节及低频检查中有一部分仅在传入参考运行时判定。每次修复要一起看缺陷机位和对照区域。切勿用本轮结果自动覆盖参考。

## 4. 性能

perf 在各组之间轮换起点，连跑三轮，每项先执行 96 帧，再记录 120 帧，每项共 360 个样本。固定模拟时间步，关闭垂直同步。单独跑 perf 可以跳过全部画质读回。原始样本在 engine.log，report.json 包含以下统计。

- 房间静止对比关闭、Live、Semi-Baked、Hybrid、隐藏体积、关闭 RC、关闭光泽追踪、近场 AO 或 GI 强度置零、反馈置零以及 TAA。另有连续旋转、切镜和 GI 开关。强度置零未必会省掉整段计算。
- 展厅比较转向中的 Live 和 Semi-Baked，以及镜子静止时的 Semi-Baked。六球室按帧提交 0、1、10、50 个同尺寸刚体，测 CPU 提交和整视口变化。空列表也调用清空接口。
- gpu_ms50/95/99 代表视口 GPU 分位，cpu_ms50/95 是视口 CPU，frame_ms50/95 是相邻绘制结束的墙钟间隔。inject_us50/95 只包围注入调用，单位为微秒。MiB 取三轮末全局显存读数的最大值，不能解释成 GI 专属峰值。rounds 保存逐轮 GPU 中位数。
- 有参考时，GPU P50 限制为参考 × 1.12 + 0.12 ms，P95 为 × 1.20 + 0.30 ms。另检查 CPU 中位数、注入中位数和 P95、显存增长。异常先看三轮波动，再同机独占重复。不要把开关整帧差直接当成某个 Pass 的耗时。

## 5. 验收边界

- 当前画质和性能自动化针对 Windows Vulkan。WebGPU 真机、D3D12、移动 GPU、编辑器视口、骨骼、半透明、多视口和长期泄漏仍需独立扩展。共享数据已覆盖双体积隔离与反复释放。历史对话中存在 WebGPU 复测结果，不能据此宣称当前构建也通过。
- 绝对检查可拦截已知强异常，配对回归检查比较局部漂移。几何边缘与物体移动、天空采样和真实反射变化都可能干扰像素统计。需要审阅关键帧，尤其关注改动后变暗、模糊、失去反射或拖影。
- 测试已知失败应保留原图、记录模式和范围。修复前后都运行同一测试，先比较失败清单，再检查相应指标与控制组。不能放宽阈值来消除报警。新增缺陷优先补充最小复现机位、单变量控制和故障注入单测。

## 6. 动态反弹专项检查

[动态反弹与带宽检查](ayionphos_gi_bounce.md)使用本手册的同一套采集。修改动态辐射时额外执行 `check_bounce.py`，它会比较分隔墙、移除残留、发光响应和各局部块停稳后的单帧跳变。`bandwidth.py` 读取诊断日志，估算指定通道的逻辑读写量。两项离线检查均不改变 `run.py` 的发布判定。

动态反弹对照须保留 `--keep`。同一引擎分别用 `AY_GI_TEST_DYNAMIC_BOUNCE=0` 与 `1` 采集，确认项目设置本身关闭。使用 `check_bounce.py 关闭目录 开启目录 --require-gain` 分析。lifecycle 现有分离双灯、同色、交换颜色、反序、撤掉左灯和清空状态。单独看两盏灯是否亮，不能排除只有直接命中而漏掉了反弹。对照工具会在第 111 帧分别减去各自空场，再比较开关差值和两个半幅的颜色方向。stress 的第 300 帧有预设位姿变化，从该帧开始独立检查头 16 帧和后续恢复，另与静止同位姿截图比较。旧脚本缺少这些采集，不能直接复用旧目录。

stress 追加 multi2、multi3、multi4。前两盏灯左右对称运动 120 帧，接着停稳 120 帧。另两盏固定在上方。检测 16×9 分块的 RGB 曲线，运动和静止各自计算相邻帧突然反转的最大幅度，单独计停稳初段最大跳变和末 80 帧漂移。和参考相比任一项增加超过 0.5 报警，同时保留局部轨迹误差与绝对漂移门槛。若关 GI 的房间 GPU 耗时也大幅变化，记录背景负载，再在相近负载下成对复测。

[历史故障与早期验收记录](archive/ayionphos_gi_testing.md)
