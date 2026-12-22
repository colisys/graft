# Sclereid：Intel Mac 上的 Linux 图形栈选型

**先用软件绘制跑通原生窗口，再验证 GPU。** [M2](m2/m2-smoke.md) 已在 Intel/HVF 上跑通 `wl_shm → DAX → AppKit`。GPU 验证分三段：guest 渲染、跨 VM 图像交付、独立窗口呈现。Intel Mac 上的 MoltenVK 只解决宿主渲染 API。

## GPU 路线

| 路线 | 链路终点 | 项目用途或缺口 |
|---|---|---|
| 软件绘制 | LLVMpipe（GL）或 Lavapipe（Vulkan）→ CPU 像素；QEMU virtio-gpu 2D 不提供 3D [1] | 先选提交 `wl_shm` 的客户端；其他 buffer 类型需在 Linux 侧转换。 |
| VirGL | Mesa virgl → virtio-gpu → virglrenderer → 宿主 OpenGL [1][2] | 验证 macOS GL 上下文、扩展和 QEMU 后端；桌面 GL 上限为 4.1。 |
| Venus | Mesa virtio Vulkan ICD → virtio-gpu → virglrenderer Venus → 宿主 Vulkan ICD [1][3] | 上游以 Linux 为参考；Darwin/HVF 缺跨域内存映射与同步验证。 |
| MoltenVK | 宿主 Vulkan → Metal；SPIR-V → MSL [4] | Intel Mac 的宿主 ICD 候选。用 Vulkan Loader 时开启 `VK_KHR_portability_enumeration` 和对应枚举 flag；查询设备 portability subset。 |
| rutabaga_gfx / gfxstream | `gfxstream-vulkan` 转发 guest 渲染；`cross-domain` 通过 guest 代理连接宿主 Wayland socket [1] | QEMU 需 `hostmem` 和至少一个 capset。按绘制与窗口转发分别验证；`wsi=headless` 不复制到 Pixman，仍需 Mac 窗口宿主。 |

Zink 和 ANGLE 只转换图形 API。QEMU DRM native context（含 i915）依赖 Linux host DRM。整桌面视频流可作为对照，原生窗口的角色、焦点和关闭事件仍由[窗口桥](architecture.md)处理。

## Venus 接入要求

- QEMU：`virtio-gpu-gl`、`hostmem`、`blob=true`、`venus=true`。开发手册 [1]（11.1.92）的 Linux 参考要求：host 6.13+、virglrenderer 1.0+、guest 5.16+、Mesa 24.2+。guest 启用 `CONFIG_DRM_VIRTIO_GPU`，查询 blob、host-visible、context-init；实际 QEMU 构建用 `-device help` 检查。
- Linux renderer：Vulkan 1.1+ 和 `VK_KHR_external_memory_fd` [3]。`HOST_VISIBLE` 路径假设可导出、可映射的 dma-buf，再由 KVM 映射到 guest。Darwin/HVF 需实现等价的分配、映射、一致性与同步；Metal/IOSurface 不能直接替代 dma-buf。
rutabaga 的 Vulkan + Wayland 路径另有 Linux 参考要求：host 6.13+、guest 5.16+、Mesa 24.3+ [1]。`wayland-socket-path` 指宿主合成器，guest 仍需代理。

## 验证顺序

| 阶段 | 操作与记录 |
|---|---|
| 软件基线 | 跑 [M2 smoke](m2/m2-smoke.md)，再覆盖容器客户端的 resize、输入、缓冲复用和退出。Wayland FD 位于 `SCM_RIGHTS` 辅助数据中 [5]；TCP/vsock 字节流和共享目录不传内核对象。 |
| 宿主 Vulkan | 记录 Mac 型号、实际 Metal GPU、macOS、x86_64 Loader/ICD 版本。运行 Vulkan 枚举、绘制和回读。`vtest` 可单测 renderer，不经过 VM 内存窗口。 |
| Guest 渲染 | 核对 Colima/Lima 的 VMM 与有效配置；检查 virtio-gpu、`/dev/dri/renderD*`、capset、容器权限。用 EGL、`glxinfo -B`（GLX 对照）或 `vulkaninfo --summary` 检查驱动，配合离屏回读和宿主 GPU 活动。 |
| 跨 VM 呈现 | 在同机验证双窗、同步和退出重连，与软件路径比较帧时间和内存峰值。零拷贝路径逐项验证格式/modifier、资源导入、生产者 fence、消费完成及回收；否则保留复制路径。 |

## Intel HD 4000：Metal 与 QEMU GPU 最小对照

macOS 13.7.8、QEMU 11.1.3，使用同一份校验过的 Alpine 3.22.2 ISO（Linux `6.12.51-0-lts`）。分别启动 `-machine q35,accel=hvf -cpu host -nic none -vga none -display none -device <model>`，通过串口运行 `modprobe virtio_gpu`，检查 PCI 驱动、`/dev/dri` 和 `dmesg`，最后经 QMP 退出。未使用 Colima。

| 对照 | 实测 |
|---|---|
| macOS 宿主 Metal | 显式枚举到 Intel HD Graphics 4000，提交 `out[i] = i * 3 + 7` 的计算任务，GPU 完成后回读 **256/256** 正确。 |
| Alpine + `apple-gfx-pci` | 枚举到 `106b:eeee`，未绑定驱动，无 `/dev/dri`。该设备对接宿主 `ParavirtualizedGraphics.framework`，上游源码注明主要面向 x86-64 macOS guest [10]；本次没有运行 macOS guest。 |
| Alpine + `virtio-gpu-pci` | `1af4:1050` 绑定 `virtio-pci`/`virtio_gpu`，有 `card0` 和 `renderD128`，但内核报告 `-virgl -resource_blob -host_visible`，capset 数为 0。 |
| `virtio-gpu-gl-pci` / `virtio-vga-gl` | 本机 QEMU 构建不含这两个设备；上游支持可选后端，不意味着这个 Darwin 构建可用。 |

另以同一 ISO 启动无显卡、无网络的 guest，用 QEMU `-serial unix:serial` 串口做最小协作调用。Alpine 从 `/dev/urandom` 取种子 `22985`，发送 `METAL_REQ 22985`。宿主使用 `MTLCopyAllDevices()` 显式选中 HD 4000，提交固定 Metal 内核 `v[0] = v[0] * 7 + 42`，等待 `.completed` 后回传 `160937`；guest 用整数运算独立比对后报告 `GUEST_METAL_RPC_OK 160937`，QMP 正常退出。

这证明 **Linux 请求能触发宿主 Metal 并收到正确结果**，不是在 Linux 内加载 `Metal.framework`，也未验证 virtio-gpu 3D 或图形性能。下一阶段应以标准 EGL/Vulkan 客户端、非软件 renderer 与像素回读为验收，不用自定义计算请求替代。

### HD 4000 来宾标准 API：离屏像素回读

同一台 i5-3210M / macOS 13.7.8，MacPorts QEMU 11.1.3，`q35,accel=hvf -cpu host -vga none -device virtio-gpu-pci -display none`。使用上述 standard ISO、一次性 RAM 根文件系统和 QEMU 用户态网络，APK 从 Alpine v3.22/main 经宿主 HTTPS 下载，来宾 apk 检查签名；未使用 Colima。Mesa 25.1.9-r0，Vulkan loader 1.4.313.0-r0。[探针、启动与校验命令](pixels/README.md)。

| 来宾程序 | 实测身份 | 回读的 RGBA8 像素（按返回顺序，每组 4 字节） |
|---|---|---|
| EGL surfaceless + GLES pbuffer；逐像素 scissor clear 后 `glReadPixels` | `Mesa Project`；`llvmpipe (LLVM 20.1.8, 256 bits)`；`OpenGL ES 3.2 Mesa 25.1.9` | `ff0000ff 00ff00ff 0000ffff ffffffff` |
| Vulkan；两层 optimal RGBA8 image 分别 clear，barrier、copy 到 staging buffer、queue wait 后 map | `lvp_icd.x86_64.json`；`llvmpipe (LLVM 20.1.8, 256 bits)`，type 4 (CPU)，vendor `0x10005`，device `0x0000`，driver `104861705` | `ff00ffff ff00ffff 00ffffff 00ffffff` |

宿主独立按固定色表比对串口回读，两项均 16/16 字节相符。这是标准 API 的软件实现，不是 GPU 透传、shader 性能或屏幕呈现测试。仅放行 virtio DRI 驱动、指定 virgl 后，能打开 renderD128，但 `gbm_create_device` 返回 NULL（退出 2）。Vulkan 只加载实际安装的 Intel ANV/HASVK manifest，排除 lvp，`vkEnumeratePhysicalDevices` 返回 `VK_ERROR_INITIALIZATION_FAILED` (-3，退出 2)；该来宾没有 Venus manifest。两种硬件尝试均未产生像素。内核实报 `-virgl +edid -resource_blob -host_visible`、cap sets 0。

`qemu-system-x86_64 -accel help` 列出 tcg/hvf；`-display help` 仅 none/curses/cocoa/spice-app；`-display cocoa,gl=on` 报构建未启用 OpenGL。`-device …,help` 拒绝 virtio-gpu-gl-pci、virtio-vga-gl、virtio-gpu-rutabaga-pci。按 [QEMU macOS 安装指引](https://www.qemu.org/download/) 检查本机发行渠道：PATH 只有 `/opt/local/bin/qemu-system-x86_64`，MacPorts 安装的四个版本都没有 `+gl`，未发现 Homebrew 安装的 QEMU。`port variants qemu` 确实提供 `gl`，portfile 要求 `libepoxy +egl` 和 `virglrenderer`；未安装这些 port，未改宿主构建。第三方 UTM 4.7.5 有 x86_64 QEMU 和 virglrenderer framework，但其 QEMULauncher 直接加载该 framework 执行 `--version`、`-device help` 均以 SIGILL 退出；未测试 UTM GUI。结论仅限本次可运行的本机配置，不排除其他构建或宿主。

## 本机 OpenGL/EGL 缓冲验证

Intel i9-9980HK / macOS 14.8.9 / QEMU 11.1.3 HVF，Alpine 3.22.2、Mesa 25.1.9、Weston 14.0.2。`-vga none -device virtio-gpu-pci -display none` 下出现 `card0` 和 `renderD128`，内核报告 `-virgl -resource_blob`、capset 数 0；本机 QEMU 不提供 `virtio-gpu-gl-pci`。

| 组合 | 拿到的证据 |
|---|---|
| Sclereid + 原版 `weston-simple-egl` | 成功到达窗口提交，但主窗口是 `wl_shm_pool.create_buffer` 创建的 250×250、stride 1000 缓冲；同一 `wl_buffer` 被 attach 和 commit。 |
| Sclereid + `weston-simple-dmabuf-egl` | `No zwp_linux_dmabuf global`；在协商阶段退出，没有向桥提交 DMA-BUF，也没有发生导入失败。 |
| Weston headless / DRM + 默认 `weston-simple-egl` | 发布 DMA-BUF global，但主窗口仍选择 SHM。 |
| Weston headless + `kms_swrast` | 未加诊断探针时，render node 上的 `CREATE_DUMB` 被拒绝，Mesa 报 `EGL_BAD_ALLOC`。 |
| Weston headless + `kms_swrast` + 临时来宾 fd 探针 | 探针在 `CREATE_DUMB` 时改用 `card0`。原版 EGL 窗口的 Mesa 队列实际发出 DMA-BUF `create_immed`，同一缓冲随后 attach/commit；约 2 秒内记录 68 次 `wl_buffer.release`。 |

最后一行是真实非 SHM 窗口 swap 对照，不是 `glReadPixels`，也不是硬件加速、吞吐基准或 AppKit 呈现。上述历史临时产物原记录在本机 `/tmp/scl-egl-run/`，现已不在本机，且探针只用于对照、不作为交付依赖；本轮 G1 起步重新做的桥接复现与证据见下文。

### 来宾桥：线性 PRIME DMA-BUF 到 AppKit

共享来宾桥设置 `M2_DMABUF=1` 后发布 `zwp_linux_dmabuf_v1` v4，导入单平面 `XRGB8888`/`ARGB8888`，feedback 列出两种格式的 `LINEAR` 与 `DRM_FORMAT_MOD_INVALID`。Linux fd 留在来宾；桥检查尺寸、offset、stride、fd 范围和格式，`XRGB8888` 补齐不透明 alpha，`ARGB8888` 保留源 alpha；在 `DMA_BUF_IOCTL_SYNC` 的 `START/END READ` 之间把像素复制到 DAX，复制完成后释放 `wl_buffer`。DAX 槽仍等宿主 ACK 才重用。默认不发布 DMA-BUF global，SHM 路径不变。

`INVALID` 不与 `LINEAR` 等同：桥只在自身 `/dev/dri/card0` 为 `virtio_gpu` 且 `VIRTGPU_PARAM_3D_FEATURES == 0` 时启用验证；每个 `INVALID` 缓冲还必须满足 `offset == 0`、经 `card0` 的 `PRIME_FD_TO_HANDLE` + `VIRTGPU_RESOURCE_INFO` 得到非零 `res_handle`、`blob_mem == 0`、`size >= height * stride`，并继续通过既有的 4bpp 行距、文件范围和 DMA-BUF sync 检查。该范围把 `INVALID` 限定为无 3D/virgl、非 blob 的 CPU 可见 virtio-gpu 线性 dumb/2D 缓冲；其他 driver、启用了 3D 的设备、blob 或带 offset 的平面仍拒绝，不会把 `INVALID` 别名成 `LINEAR`。宿主侧 Metal 与 MoltenVK 探针见 `g1/`。

本机以 DRM dumb buffer 导出的 PRIME fd 验证。64×48、offset 324、stride 320，行有效部分 256 字节；同一 `wl_buffer` 重用 4 次。四帧源 X 字节分别为 37、74、111、148；宿主按 alpha 255 逐帧比对全部 12,288 个 BGRA 字节，通过后交给真实 AppKit 窗口，四帧都收到 `FRAME_OK`。来宾每帧收到 buffer release 和帧回调才重写缓冲。历史临时驱动和日志在 `/tmp/scl-dma-e2e/`，不在仓库中，不是当前复现命令；重用时必须适配 [M2 v2 帧端口](m2/session/README.md)。

初测时原版 `weston-simple-egl` 默认仍以 SHM 到达 AppKit；强制 `kms_swrast` 时 render node 的 `CREATE_DUMB` 返回 `EACCES`，临时切换到 `card0` 后 `eglSwapBuffers` 仍报 `EGL_BAD_ALLOC`，跟踪中未见 PRIME 导出或 Wayland `create_params`。后续根因定位与修复见下文 G1 段落：`INVALID` 经上述验证后，原版 EGL 窗口与 EGL popup 的 DMA-BUF 已分别以 `XRGB8888`/`ARGB8888` 到达 AppKit；仍不放松 modifier、同步检查或用 SHM 回退掩盖失败。

### G1 起步：EGL 提交定位与可行边界（2026-12-20）

**宿主 Metal 探针已入仓。** [`g1/g1-metal.swift`](g1/g1-metal.swift) 用 `MTLCopyAllDevices()` 枚举设备（本机非 GUI 进程的 `MTLCreateSystemDefaultDevice()` 返回 nil），对每块 GPU 做 compute 精确回读、64×64 BGRA 渲染回读（离散 GPU 使用 `.managed` + `synchronize(resource:)`）并记录 counters。本机输出见 [`g1/g1-metal-evidence.txt`](g1/g1-metal-evidence.txt)：Intel UHD 630 与 AMD Radeon Pro 5500M 均为 Metal 3，compute 1024 项和渲染像素 `191/128/64/255` 通过，`G1_METAL_OK devices=2`。编译命令：`swiftc -O -framework Metal -framework Foundation docs/sclereid/g1/g1-metal.swift -o /tmp/g1-metal`。

**Sclereid 桥上的 EGL 复现。** 在 `bridge shared-popup`、`M2_DMABUF=1`、`M2_OUTPUT_SCALE=1`、Alpine 3.22.2 / Mesa 25.1.9 / Weston 14.0.2 下运行原版 `weston-simple-egl`（6 秒超时；原始日志摘录见 [`g1/g1-egl-evidence.txt`](g1/g1-egl-evidence.txt)）：

| 变体 | 观察 |
|---|---|
| 默认 Mesa | 桥发布 `zwp_linux_dmabuf_v1` v4、`main_device=/dev/dri/card0` 与 `FEEDBACK default XRGB8888 LINEAR`；Mesa 绑定 feedback，但随后 `using driver virtio_gpu for 6`、`egl: failed to create dri2 screen`，回退 swrast；提交的是 `wl_shm_pool.create_buffer(250,250,1000,0)`，共 343–346 个 `PIXELS`，0 次 DMA-BUF 导入。 |
| 默认 Mesa + `-o` | 仍回退 swrast；SHM 改为格式 1（XRGB8888），343 个 `PIXELS`，0 次 DMA-BUF 导入。 |
| `MESA_LOADER_DRIVER_OVERRIDE=kms_swrast` + `-o` | `KMS: DRM_IOCTL_MODE_CREATE_DUMB failed: Permission denied`（打开的是 `renderD128`），`EGL_BAD_ALLOC in eglMakeCurrent`；无 `create_params`/`create_immed`、0 帧。 |
| 同上，来宾内临时将 `/dev/dri/renderD128` 指向 `card0` + strace | `CREATE_DUMB`/`MAP_DUMB` 成功；`eglSwapBuffers: dri2_swap_buffers` 报 `EGL_BAD_ALLOC`；strace 中无 `DRM_IOCTL_PRIME_HANDLE_TO_FD`，Wayland trace 无 `zwp_linux_buffer_params_v1` 的 `create_params`/`create_immed`，桥无 `IMPORT`、0 帧。 |

这把 EGL 失败范围收缩到 **Mesa 在 `eglSwapBuffers` 内的 buffer 导出/格式协商分支**，而不是桥的参数校验（桥从未收到 params）或 host ACK。对照 Mesa 25.1.9 的 `platform_wayland.c`/`dri2.c`：`dri2_swap_buffers` 在 `create_wl_buffer` 返回 NULL 时直接报 `EGL_BAD_ALLOC`；`create_wl_buffer` 只有在 `dri2_dpy->wl_dmabuf` 存在且 `dri2_query_image` 返回的 modifier 被服务端 feedback 明确广告时，才查询 `__DRI_IMAGE_ATTRIB_FD` 并发送 `zwp_linux_buffer_params_v1.add/create_immed`（否则若有 `wl_drm` 走旧路径，两者都无则返回 NULL）。

**已确认根因（诊断实验，仅 scratch 桥副本）。** 在 scratch 桥中临时把 feedback 改为同时广告 `XRGB8888 + LINEAR` 与 `XRGB8888 + DRM_FORMAT_MOD_INVALID`，再跑 `kms_swrast -o` + `card0`：Mesa 立即发出 `create_params` → `add(fd, plane0, offset0, stride1024, mod_hi=0xffffff, mod_lo=0xffffffff)` → `create_immed(250×250, XRGB8888, 0)` → attach/commit；组合 modifier 为 `0x00ffffffffffffff`（`DRM_FORMAT_MOD_INVALID`），桥按原策略拒绝并回协议错误 4（原始记录见 [`g1/g1-egl-evidence.txt`](g1/g1-egl-evidence.txt)）。因此 kms_swrast 的 dumb buffer 走 implicit/invalid modifier：桥只广告显式 `LINEAR` 时，Mesa 在 `create_wl_buffer` 提前返回 NULL，根本到不了 PRIME fd 导出或桥的 params 校验。**这是 modifier 契约不匹配，不是桥的导入逻辑缺失。**

**实现与端到端验证（2026-12-20）。** 桥现在按上文“有原则的 `INVALID` 支持范围”接受已验证的 CPU dumb buffer，并补齐 `ARGB8888`（feedback/格式表、wl_buffer 导入、alpha 保留）。最终实跑见 [`g1/g1-egl-evidence.txt`](g1/g1-egl-evidence.txt)：
- 原版 `weston-simple-egl -o`（`kms_swrast` + 来宾 `renderD128 → card0`）连续 345 个 `PIXELS` 全部经 DMA-BUF 导入；`INVALID_VERIFIED res=3 size=262144 blob_mem=0 stride=1024`、`IMPORT ... XRGB8888 INVALID_VERIFIED`，`FEEDBACK default/surface XRGB8888+ARGB8888 LINEAR+INVALID`。
- 原版 `weston-simple-egl`（不带 `-o`）连续 345 个 `PIXELS`，导入 `ARGB8888 INVALID_VERIFIED`；`shared_commit` 不再把 DMA-BUF 的格式硬编码成 XRGB，alpha 不再被强制覆盖。
- [`g1/g1-egl-popup.c`](g1/g1-egl-popup.c) 在单个 EGL 客户端中建立 64×48 XRGB 父 toplevel 和 32×24 ARGB `xdg_popup`（均走 `kms_swrast` DMA-BUF + `INVALID` 验证）。AppKit `menu-host` 验证 `POPUP 65538 65537 44 20 32 24`、`POPUP_OK outside=288`、`MOVE_OK outside=288`、`CLOSE_OK`；DAX 像素逐字节为父 `00 00 ff ff`（BGRA，alpha 255）与弹窗 `00 80 00 80`（BGRA，alpha 128），客户端 `EGL_RC=0`。因此第一个可用的最小 EGL 客户端已在来宾中经真实桥启动并呈现（非 SHM）。`renderD128 → card0` 仍是 `kms_swrast` 在当前 virtio-gpu 来宾中的运行前置；桥本身不创建该链接。

**宿主 Vulkan/MoltenVK 探针已入仓。** [`g1/g1-vulkan.c`](g1/g1-vulkan.c) 通过随仓打包的 `vulkan.1.framework` Loader + `MoltenVK_icd.json` 开启 `VK_KHR_portability_enumeration`，对枚举出的每块 GPU 创建逻辑设备、清屏 64×64 RGBA8 图像、复制到 host-visible 缓冲并回读；原始输出见 [`g1/g1-vulkan-evidence.txt`](g1/g1-vulkan-evidence.txt)。本机 AMD Radeon Pro 5500M 与 Intel UHD Graphics 630 均通过，`G1_VULKAN_OK devices=2 ok=2`。运行时枚举结果确认：两块 GPU 的 `VK_KHR_external_memory_fd=no`、`VK_EXT_external_memory_metal=yes`、`VK_KHR_external_semaphore_fd=yes`、`VK_KHR_external_fence_fd=no`。编译命令：`clang -O2 -Wall -Wextra -Werror -I/Users/apple/blender-4.5/lib/macos_x64/vulkan/include docs/sclereid/g1/g1-vulkan.c /private/tmp/g1-gfx-prefix/Frameworks/vulkan.1.framework/Versions/A/vulkan.1 -Wl,-rpath,/private/tmp/g1-gfx-prefix/Frameworks -o /tmp/g1-vulkan`（需要 Vulkan C 头文件；本机取用 Blender 随附的 Khronos 头）。

**可行边界（本机 live 检查与路线约束）：**
- 当前 QEMU 11.1.3（MacPorts）只注册 `virtio-gpu-device`/`virtio-gpu-pci`，`-device virtio-gpu-gl-pci,help` 返回 `Device 'virtio-gpu-gl-pci' not found`；系统 PATH 没有 `vulkaninfo`/`libvulkan`，随仓打包的 `vulkan.1.framework` + `MoltenVK.framework` 可由上述探针显式加载并执行。已安装的 MacPorts QEMU 变体未含 `+gl`（Portfile 的 `+gl` 需 virglrenderer，而本地 virglrenderer port 声明 `supported_archs arm64`）。
- **G1 软件/CPU 主线已打通第一个最小例子**：软件渲染 + 经验证的 `INVALID`/`LINEAR` PRIME DMA-BUF → DAX → AppKit，覆盖原版 `weston-simple-egl` 的 XRGB/ARGB 窗口与 `g1-egl-popup.c` 的 XRGB 父窗 + ARGB EGL popup。硬件 renderer 仍是后续阶段。
- **VirGL** 是唯一相对接近的硬件原型，但需要自建 x86_64 QEMU `+opengl/+virglrenderer`、Darwin EGL/GLES 上下文、`virtio-gpu-gl-pci` 与 hostmem/blob 共享；本机当前 QEMU/Ports 不满足。
- **Venus** 已在 Darwin/HVF 上验证通过（2026-12-20）：virglrenderer 1.3.0 使用 MoltenVK 的 `VK_EXT_external_memory_host`，并以未链接的普通临时文件共享内存模拟 dma-buf；QEMU 在 Apple 上禁用 `VIRGL_HAS_MAP_FIXED`、跳过 `hostmem_background`，通过 subregion 让 HVF 映射 shm 页。来宾 `virtio-gpu` 显示 `+resource_blob +host_visible +context_init` 与 Venus capset id 4，`venus_probe` 在 AMD Radeon Pro 5500M 上完成 device/buffer/memory/queue 提交并 `VENUS_PROBE_OK`。gfxstream host 后端已以 `decoders=gles,vulkan` 编出；修复 MoltenVK 外部内存 handle type（图像 `MTLTEXTURE`、缓冲/内存 `MTLBUFFER`）后，`stream_renderer_init` 通过（`GFXSTREAM_INIT_RC=0`，ColorBuffer 创建成功），并已通过自建 `rutabaga_gfx_ffi`（gfxstream feature）接入 QEMU `virtio-gpu-rutabaga-pci`（QEMU 日志 `Gfxstream initialized successfully!`，来宾识别 `cap set 0: id 3, max-size 120`）。
- **直接 Metal 来宾设备**不存在：Linux 来宾没有 Metal ABI，QEMU 也没有 virtio-metal；Metal 只能作为宿主用户态 renderer（如 MoltenVK）被间接使用。Zink/ANGLE 仅做 API 转换；需要 Linux host DRM/KVM 的路径（DRM native context、VFIO passthrough、vhost-user-gpu）在 macOS/HVF 不可用。

**自定义 QEMU 11.1.3（2026-12-20，VirGL 原型通过）** [`g1/qemu-custom/`](g1/qemu-custom/) 记录了针对 macOS x86_64 的两处源码修改：在 `ui/egl-helpers.c` 为 Darwin 补上 `qemu_egl_init_dpy_apple()`（使用 `EGL_DEFAULT_DISPLAY`，把 `DISPLAY_GL_MODE_ON` 映射为 ES，因 ANGLE 仅提供 OpenGL ES），并在 `ui/meson.build` 让 `egl-headless` 不依赖 GBM 构建。`build.sh` 以 QEMU 11.1.3 源码、随仓打包的 ANGLE EGL/GLES、Vulkan Loader、MoltenVK 框架（安装到 `$G1_PREFIX/Frameworks`，`@rpath` 指向该 prefix）和 vendored Khronos/EGL/virglrenderer 头文件完整编译出 `x86_64-softmmu` 的 `qemu-system-x86_64`；实测二进制 hash 与证据见 [`g1/g1-qemu-custom-evidence.txt`](g1/g1-qemu-custom-evidence.txt)。

自建 QEMU 的 `-device help` 包含 `virtio-gpu-gl-device`/`virtio-gpu-gl-pci`，`-display help` 包含 `egl-headless`。以 `-display egl-headless -vga none -device virtio-gpu-gl-pci` 启动 Alpine 3.22.2 来宾后，内核报告 `features: +virgl +edid -resource_blob -host_visible`、`number of cap sets: 2`；Mesa 选择 `virtio_gpu` 驱动（不再回退 swrast），宿主机 virglrenderer 在 **ANGLE OpenGL ES 3.0 / AMD Radeon Pro 5500M Metal** 上初始化（`glsl_level=130`，`max_samples=1`）。原版 `weston-simple-egl -o` 以 `create_immed(... XRGB8888)` + `IMPORT XRGB8888 LINEAR` 连续提交 **353 个 `PIXELS`**；默认 ARGB `weston-simple-egl` 以 `create_immed(... ARGB8888)` + `IMPORT ARGB8888 LINEAR` 连续提交 **354 个 `PIXELS`**（`OPEN/CLOSED=1/1`，`EGL_RC=143` 为 6 秒超时退出）。这是来宾窗口经 VirGL→ANGLE/Metal 的硬件渲染路径，不是 swrast。

两个必要的边界修正：
- 探针最初使用的 `guest_min.tar` 是旧桥（feedback 仅 `XRGB8888 LINEAR`）；Wayland EGL 因此只暴露 5 个 alpha=0 的 config（surfaceless 为 35 个），原版 `weston-simple-egl` 在 `eglChooseConfig` 阶段失败。改用最新 `guest_repo.tar`（`XRGB8888+ARGB8888 LINEAR+INVALID`）后 ARGB config 与窗口均通过；这与前述 G1 桥修复一致。
- 后续已完成完整自定义栈（2026-12-21）：`g1/qemu-custom/` 内的 `build-deps.sh` + `build.sh` 构建出自编译 libepoxy、virglrenderer 1.3.0（Venus+Neptune）、GBM shim、gfxstream host 后端与打补丁的 QEMU 11.1.3；QEMU 启用 `cocoa/gtk/sdl/egl-headless`、`virtio-gpu-gl-pci`（`blob/hostmem/venus`）、`virtio-gpu-rutabaga-pci`（gfxstream）与 `vhost-user-gpu-pci`；已验证 Cocoa/GTK/SDL 启动、vhost-user-gpu `--virgl` 来宾 3D 渲染（355 XRGB `PIXELS`、`EGL_DONE`、360 fences）、Venus 端到端、gfxstream host `stream_renderer_init` 与 QEMU rutabaga 集成（来宾 `cap set id 3, max-size 120`）。后续已验证（2026-12-21 晚）：`qemu-custom/frameworks/` 打包 ANGLE EGL/GLES、`vulkan.1.framework` 与 MoltenVK，`build-deps.sh` 安装到 `$G1_PREFIX/Frameworks`，QEMU/库的 rpath 均指向 prefix，运行日志只加载 prefix 框架；`build-guest-gfxstream.sh` 以 Zig 交叉编译 Mesa 26.3.2 的 `x86_64-linux-musl` gfxstream 来宾 ICD，来宾 `vulkaninfo` 识别 `gfxstream (MoltenVK)`，`gfxstream_probe` 完成清屏/回读并输出 `GFXSTREAM_GUEST_PROBE_OK`；Cocoa/GTK/SDL 启动日志已入仓；vhost-user-gpu 本轮 315 `PIXELS`/`EGL_DONE`。**G1 收尾（2026-12-22）：** `build-frameworks.sh` 已从固定源码提交重建 `EGL.framework`、`GLESv2.framework`、`vulkan.1.framework` 与 `MoltenVK.framework`（x86_64，`frameworks/MANIFEST.txt` 记录哈希），主机 Vulkan/ANGLE/gfxstream 探针与 QEMU 前缀框架加载复验通过；`build.sh` 默认同时构建 `x86_64-softmmu,aarch64-softmmu` 并加入静态 `libfdt` 构建，aarch64 `virt,accel=tcg` 启动/退出冒烟通过；`guest/perf_g1.py` 的四模式基线已落盘（VirGL/vhost 约 60 fps，Venus 3442.7 iter/s，gfxstream 1256.0 iter/s，见 `qemu-custom/logs/perf-*.log`）。

**GPU 计算与真实应用验证（2026-12-22）。** 在 Arch Linux 7.2.7 来宾（8 vCPU / 8 GiB，QEMU 11.1.3 + `virtio-gpu-rutabaga-pci,gfxstream-vulkan=on,blob=on`）中，Mesa 26.3.2 gfxstream ICD 枚举到 `Virtio-GPU GFXStream (AMD Radeon Pro 5500M)`（`driverName=gfxstream (MoltenVK)`，`driverInfo=Mesa 26.3.2-arch1.2`，Vulkan 1.4.334，4 个队列族均含 `COMPUTE`，设备本地显存 4080 MiB）。真实 GPU 计算已通过：自写 compute shader（[`g1/g1-compute.c`](g1/g1-compute.c)、[`g1/g1-compute.comp`](g1/g1-compute.comp)）处理 1,048,576 个 uint32，逐项校验 0 错误（单次 5.479 ms，20 次 31.521 ms）；`vkpeak` 测得 fp32-scalar 2912.72 GFLOPS、fp32-vec4 2724.48 GFLOPS、fp16-vec4 6260.26 GFLOPS、int32-scalar/vec4 491.91/541.20 GIOPS、copy-d2d 75.24 GB/s；真实应用 `waifu2x-ncnn-vulkan` 用 `models-cunet` 将 320×320 PNG 放大到 640×640，GPU 模式 `-g 0` 返回 0、耗时 8.964 s（`-g -1` CPU 回退在此环境段错误，未计为通过）。Blender 5.2.3 LTS 的 Cycles CPU 渲染 Suzanne 通过（320×320、32 samples、1.135 s），但 Cycles 的设备后端只有 CUDA/OPTIX/HIP/ONEAPI，**没有 Vulkan 后端**，因此宿主 GPU 不能加速 Cycles；EEVEE 仍受 Blender 设备特性门限限制。gfxstream 只暴露 Vulkan（非 CUDA/OpenCL）。原始结果见 [`g1/g1-compute-evidence.txt`](g1/g1-compute-evidence.txt)。

## 许可证与分发

Graft 为 GPL-3.0-or-later。发版前按仅调用、链接和随包分发列出组件版本、构建选项、许可证、通知文件和对应源码。guest 镜像也计入交付物。

| 组件 | 交付检查 |
|---|---|
| Mesa | 多数为 MIT，按实际文件与驱动核对 [6]。 |
| virglrenderer | 核对 `COPYING` 与文件头，保留版权和许可文本 [7]。 |
| QEMU | 核对发行版本的 `COPYING`、`COPYING.LIB` 和模块许可；分发二进制时检查对应源码义务 [1]。 |
| MoltenVK / gfxstream | Apache-2.0；保留许可证、适用的 NOTICE 和修改声明 [4][8]。 |
| rutabaga_gfx | BSD-3-Clause；保留版权、免责声明和不背书条款；按实际链接清单另查依赖 [9]。 |

## 上游参考

- [QEMU · VirtIO GPU][1]；[Mesa · VirGL][2]；[Mesa · Venus][3]（Requirements、`vtest`、`VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT`）。
- [MoltenVK README][4]（Intel、Vulkan Loader、Licensing）；[Wayland · Protocol and Model][5]（Wire Format、Data sharing）。
- [Mesa License and Copyright][6]；[virglrenderer COPYING][7]；[gfxstream LICENSE][8]；[rutabaga_gfx Cargo.toml][9]。

[1]: https://www.qemu.org/docs/master/system/devices/virtio/virtio-gpu.html
[2]: https://docs.mesa3d.org/drivers/virgl.html
[3]: https://docs.mesa3d.org/drivers/venus.html
[4]: https://github.com/KhronosGroup/MoltenVK/blob/main/README.md
[5]: https://wayland.freedesktop.org/docs/html/ch04.html
[6]: https://docs.mesa3d.org/license.html
[7]: https://gitlab.freedesktop.org/virgl/virglrenderer/-/blob/main/COPYING
[8]: https://github.com/google/gfxstream/blob/main/LICENSE
[9]: https://github.com/magma-gpu/rutabaga_gfx/blob/main/Cargo.toml
[10]: https://github.com/qemu/qemu/blob/master/hw/display/apple-gfx-pci.m
