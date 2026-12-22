# Ayionphos GI 测试

所有 GI 画质回归和性能测试只在 [GI Lab](lab/project.godot) 运行。主房间与展厅均为工程内固定快照。统一入口为 [lab/run.py](lab/run.py)，不接受外部工程参数。详见[测试手册](../../docs/ayionphos_gi_testing.md)。

## 动态体素

把 dynamic_volume.gd 复制到项目，挂到已烘焙的 AyionphosGIVolume，将少量低模 MeshInstance3D 拖进 proxies。烘焙前把动态对象设为 GI_MODE_DYNAMIC，已经烘进静态层的物体需要先移出静态烘焙再重新烘焙。也可自行在几何或发光变化时调用 volume.inject_dynamic_meshes(meshes)，参数是 Array[MeshInstance3D]。每次替换全部动态数据，传空数组清除。脚本监听刚体变换、可见性、网格替换和常量发光，原地修改顶点或重新烘焙后应主动重提。

以当前活动体积的局部包围盒划分 48³ 格。CPU 将三角形表面写成不透明遮挡和 BaseMaterial3D 常量发光，每次非空上传 442376 字节。Semi-Baked 与 Hybrid 中，从屏幕追踪交给烘焙场的漫反射和光泽射线用 DDA 在最近静态命中前测试动态层。空层不分配体素缓冲。动态层不会序列化，按烘焙数据 RID 关联，独立实例应使用独立数据。

这是一版刚体代理实现。没有骨骼变形、透明度、纹理发光、动态表面的直接光重照、RC 更新或额外阴影贴图。非发光体素按黑色遮挡处理。大网格每帧在 CPU 重新体素化可能较贵。当前项目不自动启用此层。

