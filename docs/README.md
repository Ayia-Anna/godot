# AyionphosGI 文档

| 我想做什么 | 从这里开始 |
| --- | --- |
| 启用 GI、烘焙体积、接入动态代理或导出 WebGPU | [使用指南](ayionphos_gi_user_guide.md) |
| 查实现、已知风险和下一步工作 | [技术评审与路线图](ayionphos_gi_review.md) |
| 复现画质缺陷、测性能或验收改动 | [GI Lab 测试手册](ayionphos_gi_testing.md) |
| 研究动态反弹、停稳漂移、多灯采样及带宽 | [实验记录](ayionphos_gi_bounce.md) |

**动态反弹默认关闭。** 动态体素注入可独立使用。所有 GI 画质和性能测试统一由 [GI Lab 入口](../tests/ayionphos_gi/lab/run.py) 运行。

## 历史资料

早期设计中的目标和当时的通过记录只用于追溯。文中的 `bin/` 报告和截图由本机生成，不随仓库分发。

- [初版架构设计](archive/ayionphos_gi_architecture.md)与[源码对照及早期路线](archive/ayionphos_gi_review.md)
- [首轮故障和阶段 1–2 验收](archive/ayionphos_gi_testing.md)与[阶段 0–3 复测](archive/ayionphos_gi_phase3.md)
- [单质心反弹、静态性能及带宽样本](archive/ayionphos_gi_bounce.md)
