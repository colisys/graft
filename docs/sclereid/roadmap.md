# Sclereid 路线图

目标：在 macOS 原生窗口中运行 Linux 应用。先在 Intel Mac 上验证 Wayland/SHM 路径，再接入 GPU 和应用级测试。参见[架构](architecture.md)和[选型](research.md)。

| 阶段 | 状态 | 下一项交付 |
|---|---|---|
| M0 平台 | 本机通过 | 扩展 Intel 机型矩阵，记录 OS、QEMU、GPU 和驱动 |
| M1 传输 | 本机选型完成 | 双槽 DAX 基线交给 M2；保留 TCP、串口和编码对照 |
| M2 原生窗口 | Weston 单窗、共享多窗与重建、Retina、GTK 3 多窗和菜单基线已通过。[Qt/Electron 程序化 resize](m2/m2-resize.md)已验尺寸约束；[最终收口证据](m2/m2-closeout.md#final-m2-automation-closeout-2026-12-20)补齐 Electron 前景 HID 桌面 resize/Quit、Qt 双客户端选区/拖放中断及目标退出、GTK 4 1×/2× slide/nested 激活与 Escape；[文本面板](m2/m2-text-transfer.md)已验真人 TextEdit↔面板双向拖放 | [M2 补测](m2/m2-closeout.md#m2-2026-12-23)覆盖原始协议异常和传输中断；[真人验收](m2/m2-manual.md)待测物理键鼠、连续拖边、快速重开与跨屏；[AppKit ↔ Wayland 原生文本 COPY 探针](m2/m2-native-dnd.md)待真人拖放，不代表产品支持通用跨 VM DnD |
| G1 GPU | **G1 收尾完成（2026-12-22）**：软件/CPU 最小例子（宿主 Metal/Vulkan/MoltenVK 探针、经校验的 `INVALID`/`LINEAR` PRIME DMA-BUF→DAX→AppKit、原版 EGL 窗口与 EGL popup）及[自定义 QEMU 11.1.3](g1/qemu-custom/README.md) 栈（VirGL、Venus、gfxstream/rutabaga、vhost-user-gpu、源码重建框架、来宾 gfxstream ICD、四模式性能基线）通过；gfxstream 来宾 `Virtio-GPU GFXStream (AMD Radeon Pro 5500M)` 的 Vulkan compute 实测通过：自写 shader 1,048,576 项 0 错误、`vkpeak` fp32-scalar 2912.72 GFLOPS / fp16-vec4 6260.26 GFLOPS / copy-d2d 75.24 GB/s、真实应用 `waifu2x-ncnn-vulkan` 2× 放大输出 640×640 通过；证据见 [G1 compute 证据](g1/g1-compute-evidence.txt)。Blender 5.2.3 Cycles CPU 渲染通过，但 Cycles 无 Vulkan 后端，宿主 GPU 不能加速 Cycles；EEVEE 仍受 Blender 设备特性门限限制；gfxstream 只暴露 Vulkan，无 CUDA/OpenCL | G1 已完成；产品入口与真实应用矩阵归 M3/M4，后续可选更多 Vulkan compute 应用与硬件 GL/Vulkan 应用验证 |
| M2.5 控制协议 | 已完成：[控制语义](control-api.md)、六通道 v2、产品 KEYBOARD、[应用回放](m2/session/replay.md)和[传输实测](m2/session/transport.md) | 不将协议收尾视为应用性能达标 |
| M3 应用 | 前置里程碑已完成，尚未启动 | 测 VS Code 滚动与键入、轻量 3D 的帧时间和 CPU/GPU 开销 |
| M4 产品切换 | **M4 收尾完成（2026-12-23）**：Docker/Colima/XQuartz/XRandR 旧路径与旧安装提示已移除，`GraftCore`/`GraftApp`/`GraftLauncher` 全部接入 Sclereid；最小 PATH release 构建、GTK 双窗输入/resize/逐窗关闭、断链回收和旧 wrapper 迁移通过，见 [M4 收尾](m4/m4-closeout.md) | 旧路径维护结束；应用矩阵与真实应用性能按 M3 继续 |

## 产品后端切换

当前 `sclereid` 工作树是后续开发与产品集成的主线基线，不再把内核当作最终要移植回旧容器架构的旁支。Sclereid 是 Graft 后续唯一的 Linux GUI 运行路径。现在起，新功能和性能优化集中在共享 Linux VM、Wayland 桥和 AppKit 窗口；Colima / Docker + XQuartz 只维护已发布版本，不再扩展。

切换点是 Sclereid 内核完成，并能从 Graft 生成的 `.app` 启动真实应用、接收输入、关闭窗口和回收会话，不依赖阶段探针或旧后端。届时移除旧启动路径、依赖安装入口和 XQuartz 自动回退，不长期维护双后端。切换前不改变现有用户的默认启动行为。

## M0 平台基线

两台 Intel Mac 均通过 HVF 启动和 QMP 退出检查。见 [M0 复现与结果](m0/README.md)。

## M1 收尾：本机传输选型完成

M1 基准采用双槽 `virtio-pmem` / ext4 DAX 传原始帧，用独立 virtio-serial 端口分隔帧通知/回执和控制。消费者读完才归还槽位；启动时确认 inode DAX。M2 改用每条 lane 一条双向帧端口，见 [v2 ABI](m2/session/README.md)。

[i9 本机数据](m1/m1-memory.md#local-m1-acceptance)：1080p BGRA 为 474.51–474.58 MiB/s，256×256 局部更新为 15.00 MiB/s。对照：[virtio-serial](m1/m1-serial.md)、[virtio-net TCP](m1/m1-net.md)、[流式 H.264](m1/m1-live-h264.md)。

## M2：本机 SHM 窗口与 GTK 菜单基线通过

[复现与结果](m2/m2-smoke.md)：Linux Wayland SHM → DAX → macOS AppKit。[连续动画](m2/m2-smoke.md#动画基准)及[原版 Weston](m2/m2-smoke.md#真实客户端weston-simple-shm)的单窗 resize、原生关闭和 [VM 断链清理](m2/m2-smoke.md#异常断链)已验证。[单 VM 1–8 窗性能](m2/m2-smoke.md#单-vm-多窗)使用每客户端独立桥，每窗平均提交率从 59.60 降至 58.75 FPS；不是共享 compositor 的性能数据。

共享 compositor 已验证输入、客户端崩溃隔离、[resize/unmap/remap/关闭](m2/m2-smoke.md#共享窗口resizeunmapremap)及[断链后同 VM 新会话](m2/m2-smoke.md#共享帧端口意外断开同-vm-新会话)。i9 主屏实测原生 Retina backing 2×，[GTK 双窗](m2/m2-smoke.md#gtk-3共享-compositor-双窗)在同一块屏上通过默认 2× 和覆盖 1× 的来宾缓冲验收。两档比例下均通过 GTK 输入和未回执时的双窗 resize 合并。[独立 popup](m2/m2-smoke.md#popup超出父窗的原生子窗口)已通过无边框 AppKit 子窗越界呈现。[GTK 右键菜单](m2/m2-smoke.md#gtk-3右键菜单选择与取消)通过 grab、父框外选择和点击父窗取消（不穿透）；[屏边用例](m2/m2-smoke.md#gtk-3菜单屏边定位)通过右下角双轴翻转。非 SHM 的 EGL 帧导入归 G1。M4 起产品默认显示后端为 Sclereid，不再使用 XQuartz。

共享验收还覆盖[同步 subsurface](m2/m2-smoke.md#synchronized-direct-subsurface-intel-hvf)的合成、移动裁切和父窗先销毁，以及 [GTK 双窗动画与逐窗原生关闭](m2/m2-smoke.md#gtk-frame-clock-animation-and-per-window-native-close-intel-hvf-1)。

### 菜单后续

[GTK 多层菜单](m2/m2-smoke.md#gtk-3多层菜单)按父子链处理，合成端到端已验证单主窗和七层菜单（八个共享 DAX 槽）。[窗口级键鼠透传](m2/m2-smoke.md#gtk-3窗口级键鼠透传)已接通，焦点切换和菜单导航通过合成端到端验收。[回撤后悬停重开](m2/m2-smoke.md#真人输入反馈与回归)已在本机通过（`--gtk-menu-input --menu-depth 7 --hover-from 2`）：Left 退到第二层后，悬停重开到第七层并点击叶项。三层探针已复现并修复鼠标按下 serial 在子菜单关闭后被 GTK 复用导致的协议错误。点击分支后的悬停重开已通过本机真人复验，无报错，正常退出。[七层菜单展开时断链](m2/m2-smoke.md#七层菜单展开时断链)已验证宿主子窗、来宾会话和未回执 DAX 槽的清理。[GTK 内容区拖动](m2/m2-smoke.md#gtk-窗口内容区拖动)已通过合成端到端探针和本机人工正向测试。右下角两层菜单现已验证逻辑/原生 backing 边界、叶项激活及取消；不是所有屏边、跨屏或真人命中。原生 `NSMenu` 映射列为后续可选优化：只对来宾明确提供菜单模型和 action 的应用使用，动作仍由来宾执行；仅有 Wayland surface、含自绘内容或无法完整描述的菜单继续使用 AppKit 子窗呈现来宾像素。本阶段不实现 `NSMenu`。

## G1 收尾：GPU 栈与来宾计算验证（2026-12-22）

G1 的验收范围是 GPU 最小路径与可复现的宿主/来宾渲染栈，不把宿主 GPU 包装成通用 CUDA/OpenCL 或 Cycles 后端。结论与边界如下：

- **软件/CPU 最小例子**：宿主 Metal 与 Vulkan/MoltenVK 探针在 Intel/AMD 双 GPU 回读通过；桥按“`virtio_gpu` 且无 3D、非 blob、CPU dumb/2D 校验”接受 `DRM_FORMAT_MOD_INVALID`，覆盖 `XRGB8888`/`ARGB8888`；原版 `weston-simple-egl` XRGB/ARGB 各 345 帧与 `g1-egl-popup.c` 父窗+ARGB popup 已到 AppKit。
- **自定义 QEMU 11.1.3 栈**：[`g1/qemu-custom/`](g1/qemu-custom/README.md) 构建并验证 VirGL、Venus、gfxstream/rutabaga、`vhost-user-gpu --virgl`、Cocoa/GTK/SDL/egl-headless；`frameworks/` 四框架已由源码重建，来宾 gfxstream ICD 实测 `driverName=gfxstream (MoltenVK)` 与 `GFXSTREAM_GUEST_PROBE_OK`；四模式性能基线见 `qemu-custom/logs/perf-*.log`。
- **来宾 GPU compute**：自写 Vulkan compute shader 在 `Virtio-GPU GFXStream (AMD Radeon Pro 5500M)` 上对 1,048,576 个 uint32 逐项校验 0 错误；`vkpeak` 测到 fp32-scalar 2912.72 GFLOPS、fp16-vec4 6260.26 GFLOPS、copy-d2d 75.24 GB/s；真实应用 `waifu2x-ncnn-vulkan` 完成 320×320→640×640 的图像放大。证据见 [`g1/g1-compute-evidence.txt`](g1/g1-compute-evidence.txt)。
- **未包含在 G1 内**：Blender Cycles 无 Vulkan 后端（CPU 渲染可用，宿主 GPU 无法加速）；EEVEE 的 Vulkan 初始化仍受 Blender 设备特性门限限制；gfxstream 不提供 CUDA/OpenCL；产品入口接入与真实应用级性能仍在 M3/M4。

## M2.5：统一控制语义，便于分析与扩展

协议替换的首要目标是让控制流程容易分析、协议容易扩展。用类型明确的消息和应用回放核对请求、事件与回执的顺序，用统一的消息定义和能力协商扩展控制点。传输实测用于建立回归基线，不以降低 RTT 或提高吞吐量作为迁移成功的前提。

先用 [X11 / Wayland 对照](control-api.md)统一请求、应用通知与完成回执，明确 surface ID、内容几何、缓冲像素和 scale；不为对齐语义而新增 X11 运行后端。

[六条通道清单](m2/session/README.md)覆盖 23 种命令、16 种事件与 Hello/Ready/Error。探针使用 Python/C，产品使用 Swift/C KEYBOARD，均为有界长度前缀 Protobuf，像素仍走 DAX。旧文本仅用于独立对照，不提供运行时回退。

- [应用回放](m2/session/replay.md)：相同 Wayland 客户端、GTK 输入和焦点、七层菜单撤回重开、serial、逐帧 DAX 校验与 ACK。最终两对独立 VM 运行均通过，组内 ACK 分别为 108/108 和 107/107；不要求不同运行的 GTK 重绘次数相同。仅比较旧版共有行为，v2 专属控制由协议和窗口测试覆盖。
- [传输实测](m2/session/transport.md)：HVF 下五种负载、两种协议、各三轮。未证实 RTT 或吞吐改善；图层提交不是实际呈现，不能推导 FPS 收益。

## M4：移除旧路径，替换产品入口

- **内核**：构建、启动、握手和异常恢复均不探测、启动或回退到 XQuartz、Colima 或旧 Docker GUI 路径。历史 X11 观察仅作为协议语义参考。
- **`Sources/`**：用已验收的内核替换 `GraftCore` 的后端选择、环境安装与容器编排、会话登记和 wrapper 启动脚本；同步迁移 `GraftApp` 的设置、管理与菜单入口，以及 `GraftLauncher` 和生成的 `.app`。重新生成或迁移旧启动器，移除专用安装提示、XRandR shim 接线和旧依赖检查。迁移不卸载用户安装的软件、不删除用户数据。
- **退出验收**：在未安装 XQuartz、Colima、Docker CLI 的 macOS 环境完成构建；从产品入口安装/启动代表性应用，验证多窗、输入、resize、逐窗关闭及断链回收。检查发行包和生成的启动脚本没有旧依赖与自动回退；全部通过后结束旧路径维护。

本机收尾（2026-12-23）已通过最小 PATH release 构建、发行包审计、GTK 3 双窗输入/resize/逐窗关闭、断链回收和旧 wrapper 迁移验证，见 [M4 收尾](m4/m4-closeout.md)。

## 性能测量

- 60 Hz 等性能目标以接近为准。记录多轮提交速率、跳过比例和尾延迟；像素、顺序、槽位所有权和资源回收按正确性检查。
- 传输测试报告空载/受载 RTT、全帧/局部更新吞吐、CPU 时间和 p50/p95/p99。把宿主校验、图层提交和实际呈现分别计时。
- 应用对照固定分辨率、刷新率、版本和场景。VS Code 的参考目标：输入到呈现 p95 ≤50 ms，滚动帧间隔 p95 ≤33.3 ms。端到端延迟使用同一时钟或外部测量。
