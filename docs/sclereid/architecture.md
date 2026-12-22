# Sclereid：Linux Wayland 到 macOS 窗口

当前产品路径在 QEMU/HVF 启动的 Alpine VM 内终结 Wayland，在 macOS 上用 AppKit 呈现。M1 选用双槽 `virtio-pmem` / ext4 DAX；M2 已验证 SHM 单窗、共享多窗、输入及部分工具包行为；M4 已把 `GraftCore`、`GraftApp`、`GraftLauncher` 和生成的 `.app` 全部切到 Sclereid，旧 Docker/Colima/XQuartz 路径已移除。参见 [M1 本机数据](m1/m1-memory.md#local-m1-acceptance)、[M2 复现](m2/m2-smoke.md)、[M2 收尾状态](m2/m2-closeout.md)和 [M4 收尾](m4/m4-closeout.md)。

## 组件与所有权

```text
Linux 应用 ⇄ 私有 Wayland socket ⇄ Linux 合成器/桥
                                     │ 复制 SHM → DAX 槽 → Mac 窗口宿主 → AppKit
                                     └── 帧通知、回执、控制及可选短文本 ───────┘
```

| 组件 | 职责 |
|---|---|
| Linux 合成器/桥 | 接收 Linux FD；管理 Wayland 对象、角色、SHM 池和配置序号；共享窗口探针也由它管理 seat 和焦点。 |
| VM 通道 | 只共享专用 DAX 区域。宿主只读映射；生产者发布后等待匹配回执才重用槽。M1 将帧通知/回执与控制分端口；M2 每条 lane 用一条双向 virtio-serial 帧端口。来宾准备和诊断另走 `ttyS0`，不属于帧端口 ABI。 |
| Mac 窗口宿主 | 接入时按 `(会话代次, 窗口 ID)` 管理 `NSWindow`；主线程更新 AppKit，读帧与解码留在后台。更新帧不抢焦点，关闭窗口先请求客户端退出。 |
| GraftCore Sclereid 会话协调器 | `SclereidConfiguration`/`SclereidProvisioner` 管理镜像、9p rootfs 和 Alpine 软件包；`SclereidVM` + `SclereidSession` + `SclereidSessionRunner` 管理 QEMU 来宾、握手、窗口宿主、输入和断链回收；沿用 `GraftLauncher` 原生 `.app`、`launch.sh` 与 `SessionRegistry` 会话盘点。 |

早期 `GraftWayland` / `GraftWaylandCompositor` 原型已移除；M2 文档与 [`wayland-smoke.sh`](smoke/wayland-smoke.sh) 作为协议语义对照保留。

## 两套协议的边界

- **应用侧 Wayland**：`SCM_RIGHTS` 留在 Linux 内核；不跨 VM 转发 Wayland 对象或 FD。首次空提交触发 configure，匹配的 ack 后才接收内容；attach/damage 随 commit 生效。读取完成后才 release；frame callback 用于节流。resize 和输入使用逻辑坐标，缓冲尺寸以像素为单位；Linux seat 维护焦点、修饰键和按键状态。
- **跨 VM 私有协议（产品与 [M2 探针帧端口](m2/session/README.md)共用 v2 协议）**：virtio-serial 上使用长度前缀加 Protobuf 消息体。长度前缀采用固定字节序；读取端处理拆包和粘包，并在分配前检查长度上限。`Hello/Ready` 协商主版本、能力、格式及上限；拒绝不兼容版本和无法执行的必需操作。
- **消息与演进**：`.proto` 用 `oneof` 区分 `Pixels`、`SurfaceAck`、`PopupPlacement`、`Focus`、`Key` 等类型，按需携带会话代次、surface ID 和序号。新增字段分配新编号，删除字段保留编号、不复用。丢弃旧代次消息，不合并按键释放、焦点切换等有序事件。M2 发布完整缓冲；若后续引入增量帧，需注明基准帧并支持重同步。
- **像素、文本与诊断**：像素走 DAX，不默认压缩；匹配的回执允许复用槽位，不代表窗口已呈现。Protobuf 承载帧通知、回执和控制；选择启用的 KEYBOARD 文本探针也可按需交换至多 96 字节 UTF-8。[Qt 回归](m2/m2-closeout.md#follow-up-real-data-transfers-and-desktop-event-acceptance)使用私有 macOS 剪贴板；[文本面板](m2/m2-text-transfer.md)仅在点击对应按钮时访问系统剪贴板。面板的拖放在 macOS 上结束，再通过文本选择与来宾交互，不跨 VM 转发 Wayland 拖放事件。M2 没有旧行文本协议降级；诊断输出不进入帧端口。

## 生命周期、隔离与失败处理

**产品会话协调器（M4 已接入）：** `Hello/Ready` 协商版本、能力、格式、上限、lane 和代次，不含认证凭据。驱动先设置 Wayland 环境，来宾桥在验证 `Ready` 后才发布 Wayland socket，再启动客户端。

1. **准备**：创建会话私有目录（0700）、socket 和握手凭据；版本检查、`Ready` 和 socket 探测通过后，才注入 `XDG_RUNTIME_DIR` 和 `WAYLAND_DISPLAY`。原生 Wayland 不启用 X11 环境或 XRandR shim；运行环境缺失时报告准备阶段并留在 Graft 管理入口处理。
2. **运行**：分别记录桥就绪、进程启动和首帧；没有首帧不重启应用。窗口关闭先发 `xdg_toplevel.close`，应用退出和最后一窗关闭分别处理。
3. **结束**：断链使旧代次失效。关闭通道、FD 和窗口，回收会话标记；只终止本会话子进程。协调器重启后核对进程身份和桥的状态再回收。
4. **隔离**：读取前检查消息长度、格式、对象归属、池边界和 `stride × height` 溢出；限制窗口数、像素量、FD 数和在途帧。目录权限不能隔离同 UID 进程；需要隔离时用不同 UID 或容器。应用不访问宿主路径、Docker socket 或其他会话通道。日志不含凭据、像素和按键内容。
5. **失败处理**：Sclereid 启动失败或运行中断链时，报告失败阶段并清理本会话，不回退到旧后端或另起旧显示实例。

## 接入验收清单

- 复用 [M2 已通过的用例](m2/m2-closeout.md)，从产品入口复验原生关闭、resize、缩放、键鼠和多窗隔离；补齐桌面拖边、退出和工具包覆盖。Electron 输入探针的应用内 Quit 不等于原生关闭按钮。
- 验证异常断链、握手不匹配、越界帧、桥缺失和协调器重启；从生成的 `.app` 验证无 XQuartz 环境下的启动与清理。M4 本机已验证多窗、输入、resize、逐窗关闭和断链回收，见 [M4 收尾](m4/m4-closeout.md)。
- 记录首帧、输入往返、在途内存和丢帧率，按[路线图](roadmap.md#性能测量)比较性能。弹窗、IME、剪贴板、音频和 GPU 分别验收。
