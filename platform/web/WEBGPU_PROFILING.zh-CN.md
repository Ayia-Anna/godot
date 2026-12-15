# WebGPU debug 性能分析

这些细分标记只编译进 Web debug 模板。普通 debug 运行和所有 release 模板不会插入它们；只有启用 `--gpu-profile` 时才采集。演示网页的 debug 导出可通过 `?profile=1` 开启，输出在浏览器控制台。

- TAA 分为 resolve、结果拷贝、历史拷贝和速度拷贝。
- AyionphosGI 覆盖 Hi-Z、短程 GI/AO、探针放置、radiance cache、射线生成、屏幕追踪、射线压缩、baked/live 世界追踪、probe 过滤、积分、glossy 追踪与重建、时域降噪等阶段；未启用的阶段可能没有输出。
- WebGPU submit-to-done EWMA 是每帧提交到完成回调的指数滑动平均，包含队列中此前工作、GPU 执行和浏览器回调调度；不能当作纯 GPU 执行时间或纯等待时间。

GPU 时间戳返回的是标记之间的区间，可能包括同步、调度或访存等待；WebGPU 实现通过额外的空 compute pass 写入标记，结果会异步延迟若干帧并可能重复。GI 原本使用单个 compute list，采集时必须拆开以插入时间戳，因而改变 pass 边界。请用不带 `?profile=1` 的同一 debug 导出做对照，并避免把插桩结果直接视为 release 的精确成本。Godot 的 `GPU PROFILE (total ...)` 是打印时最新采样，阶段行是这段时间的平均值；切换设置后的过渡样本应丢弃。

## 光线计数

在 Web debug 导出中传入用户参数 `-- --ay-ray-stats`，以独立于 `--gpu-profile` 的方式启用计数；普通 debug 和所有 release 导出均不执行写计数或读回。每隔 31 个渲染帧清零并采集一次（与 16 帧抖动周期互质），在计算结束后异步回读两个独立缓冲区。控制台按帧分别输出 `AY_RAY_STATS kind=diffuse` 和 `kind=glossy`。采样及异步回读会增加开销，不应用它测性能。

`screen` 是通过有效性和半球等筛选后真正进入屏幕追踪的射线；`screen_hit` 是通过后续自交、历史和边界检查的最终屏幕命中。`baked` 是实际执行的 baked trace 射线数，`brick`、`rc`、`sky` 是其最终路径；在 Semi-Baked 下验证其和等于 `baked`。`rc_attempt` 与 `rc_success` 统计调用缓存采样的射线及成功数，光滑反射中锐镜面可能跳过缓存。`p50`/`p95` 是该采样帧内 baked 射线主 SDF 行进循环的步数分位数，包含空砖与有砖循环，排除命中后细化、梯度采样和缓存查询内部操作。`limit` 是触及各自步数上限的射线数；`empty_steps`、`fine_steps` 是全体 baked 射线的两类主循环总次数。切换机位后应充分预热，去掉刚切换后的异步结果并核对 frame 编号。
