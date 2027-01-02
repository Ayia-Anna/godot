# Cloth Sim 数值回归

[使用手册](../../modules/cloth_sim/README.md) · [场景驱动](numerics.gd) · [比较程序](run_numerics.py) · [冻结轨迹](baselines/trajectories_v1.jsonl)

## 运行

从仓库根目录执行。脚本只使用 Python 标准库和启用布料模块的 Godot 构建。默认读取 `bin/` 下的 Windows x86_64 编辑器和模板，可用 `--editor`、`--debug`、`--release` 指定路径。

```powershell
# 快速检查编辑器
python tests/cloth_sim/run_numerics.py

# 分别检查编辑器、Windows Debug 及 Release 导出包
python tests/cloth_sim/run_numerics.py --exports

# 单独验证比较程序的正、负对照
python tests/cloth_sim/test_numerics.py
```

每次运行都在临时目录生成独立项目。默认结果在 `bin/cloth_numerics/<时间>/`，可以用 `--out` 指定尚不存在的目录。退出码 0 表示此次请求的检查通过。出错时先看终端和对应的 `.log`。完成比较后，`report.json` 会列出各帧率、各采样点的 RMS、峰值、最差帧及二进制指纹。

## 覆盖与判定

场景用脚本生成平移、旋转和骨骼动画，在 30、60、90、120 FPS 下分别手动推进 2 秒。每档执行 180 个物理子步，包含 120 FPS 下没有物理子步的显示帧。合计 600 帧，每帧记录 16 个三维位置。

| 采样点 | 检查内容 |
| --- | --- |
| 3 个骨链末端 | 动画姿态占比 0、0.5、1，运行中重置 |
| 弹簧根部和末端 | 平移和转向时的弹性响应 |
| 自由与接触末端 | 相同运动下球形碰撞体的作用 |
| 静止与移动平台上的末端 | 相对平台的漂移，起始时恰好接触平面 |
| 开放、闭环裙摆各 2 点 | 两种连接方式下两侧下摆的局部位置 |
| 披风 3 点 | 风场中网格中心附近和两角的局部位置 |

- 每档帧率、每个采样点单独计算三维欧氏距离。RMS 上限为 **0.5 毫米**，单帧峰值上限为 **2 毫米**。任一项超限即失败，其他轨迹不会稀释误差。
- 固定顶点偏移和锚点相对漂移均须小于 0.2 毫米。碰撞和动画两组对照的最大分离量均须超过 1 毫米，防止功能未生效时误判通过。
- 同时检查帧序、逐帧子步、顶点数、有限值、通道顺序和场景文件指纹。轨迹每行记录帧率、从 0 开始的帧号、子步数和按文件头顺序排列的 XYZ 整数微米坐标。骨链和弹簧使用世界坐标，平台、裙摆与网格使用各自局部坐标。
- 这些阈值用于本机数值回归。渲染、导出工作流和性能请分别运行 [M4](run_m4.py)、[M7](run_m7.py) 和 [M5](run_m5.py) 的专项检查。

## 更新基线

```powershell
python tests/cloth_sim/run_numerics.py --record --exports --out bin/cloth_numerics/proposed
python tests/cloth_sim/run_numerics.py --exports --baseline bin/cloth_numerics/proposed/editor.jsonl
```

`--record` 只在新目录生成候选轨迹，启用导出时还会比较两个导出包和本轮编辑器的结果。它不会改写冻结文件，也不代表旧基线通过。场景文件换行符统一为 LF 后计算指纹，修改场景或其依赖后应先检查变更内容。

先用现有基线复查差异，核对变更原因与最差帧。确认预期行为、独立复测通过后，再将候选 `editor.jsonl` 作为新版本保存到 `baselines/` 并更新脚本默认路径。旧基线保留供追溯。
