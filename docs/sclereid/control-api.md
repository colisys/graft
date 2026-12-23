# GTK 窗口控制语义：X11 与 Wayland M2

**当前启动器走 XQuartz；M2 是独立验收路径，不是已发布的窗口 API。** X11 下，容器内 GTK/GDK 作为 X 客户端连接 `DISPLAY`（默认 `host.docker.internal:0`）；XQuartz 及其窗口管理器处理原生窗口和输入。[启动脚本](../../Sources/GraftCore/Wrapper/LauncherScriptBuilder.swift)可选地通过 `LD_PRELOAD` 加载 [XRandR shim](../../Resources/Shims/graft-xrandr-refresh.c)，只修正 Xlib/XCB 显示模式查询返回的刷新率。下表 X11 栏是协议语义对照，不代表仓库实现或截获了相应 X11 调用。

M2 的 [GTK 客户端](m2/sclereid-m2-gtk.c)显式选择 `GDK_BACKEND=wayland`。下文 **H** 指 macOS 宿主（协调脚本 + AppKit），**G** 指来宾 compositor；GTK 与 G 之间说 Wayland，H 与 G 之间不传 Wayland 对象或 FD。`sid` 是桥分配的 surface ID，不是 XID、Wayland object ID 或 `NSWindow.windowNumber`。表中命令以共享 GTK 路径为主；表中 `I sid`、`ACK`、`PIXELS` 等是宿主本地日志记法，不是线上的文本命令。

| 操作 | X11 / GTK 对应语义 | M2 已实现：方向、字段与边界 |
|---|---|---|
| Resize | 窗口几何变化由 `ConfigureNotify` 通知客户端 | H→G `I sid R w h`：原生**内容区逻辑点**，不含宿主标题栏。G 按缓冲容量和 scale 限幅，繁忙时合并最新尺寸并发送 XDG configure；客户端确认 serial 后提交新缓冲。KEYBOARD 几何根窗口还通过 G→H `sizeLimits` 报告提交后的最小/最大尺寸（各轴为 0 表示未指定）；H 同时遵守正尺寸下限和帧槽容量。不是拉伸旧像素。见 [resize 验收](m2/m2-resize.md)。 |
| Close | `WM_DELETE_WINDOW` 是关闭请求，不是销毁或杀进程 | H→G `I sid C 0`（末尾可有占位 `0`）→ `xdg_toplevel.close`。AppKit 暂不自行关窗，等客户端处置；G→H `CLOSED sid` 才通知移除。关一窗不等于退出应用。 |
| Move | 内容区交互移动由 GTK 请求窗口管理器接管；与直接拖标题栏不同 | GTK `gtk_window_begin_move_drag` → `xdg_toplevel.move`；G 核对当前顶层、左键按下 serial 和无菜单 grab，再发 G→H `MOVE sid press_id`。H 核对同一次按下，用屏幕坐标差（点）移动窗；松键或失焦结束。`press_id` 不是 Wayland serial，也不是绝对坐标。 |
| Focus | `FocusIn/FocusOut` 不等于指针进出窗口 | H→G `I sid F` / `I sid L 0` 表示获焦/失焦；G 管理 seat 键盘焦点，活动菜单可在原生父窗仍为 key 时接收键盘。失焦清理按住的键、按钮和相关 grab；探针也能显式发 `F`。 |
| Input | X 服务向目标窗投递键、按钮、移动等事件 | H→G `I sid M x y`：目标内容区左上为原点，右/下为正，逻辑点。菜单键盘模式下 `B down press_id` 是左键，`D/U x y` 是右键按/放，`P button down` 为 evdev 按钮，`K code down` 为物理 evdev 键，`down=1/0`；布局与修饰键由来宾 XKB 解释。`S dx120 dy120` 为有符号逻辑点 ×120，非滚轮格数。旧 seat 的 `B down 1` 表示右键，不能跨模式解码。不含 IME 组合文本、全局快捷键或原始 HID。 |
| Popup | GTK 菜单可用独立 X 窗口和输入 grab，不等于宿主菜单模型 | 菜单树模式 G→H `POPUP sid parent x y w h`：相对直接父内容的逻辑位置和尺寸，右/下为正；H 建无边框子窗显示来宾像素。H→G `W parent x y w h` 提供相对父内容的可用屏区（点），G 处理定位、grab 和外点取消，取消点击不穿透。旧单 popup 模式的末两字段是几何偏移，不是尺寸。不是 `NSMenu`；[GTK 3 右下角两层贴边](m2/m2-closeout.md#new-evidence)已通过窗口级合成输入，未覆盖其他屏边或跨屏。 |
| Frame | X11 绘制/呈现由 X 服务处理；没有这里的 DAX 槽回执 | G→H `PIXELS sid seq slot w h scale`：每 surface 帧序号、从 0 起的 DAX 槽、缓冲**像素**宽高、整数像素/逻辑点；`w/scale × h/scale` 是整缓冲的逻辑范围，不等于窗口内容几何；Electron 的缓冲可含边距，原生窗应按已提交的 `xdg_surface.set_window_geometry` 定位内容。H 读像素并提交 AppKit 后回 H→G `ACK sid seq`，匹配在途帧才解锁复用并完成相应 frame callback。它既不是屏幕已扫描显示，也不是 GTK 的 `wl_buffer.release` 或 `ack_configure`。 |
| 回收 | unmap（可再映射）、destroy 和客户端断开是不同事件 | G→H `OPEN sid` 声明顶层，不代表已有帧；`UNMAP sid` 隐藏顶层，可同 ID 重映射。菜单分支从叶到根移除。断链时宿主 EOF 收窗，来宾放弃在途帧、清空 DAX/seat；重建是新会话，旧代次输入/ACK 丢弃，不恢复旧窗。H→G `STOP` 仅在无存活资源时结束验收，不是逐窗 close。 |

## 哪些字节在哪条线上

- **已实现的跨 VM 控制**：virtio-serial 上只传[有界长度前缀 + 类型化 Protobuf](m2/session/session.proto)；`PIXELS` 只描述帧，像素另走 DAX。字段解析、路由与回收见[来宾实现](m2/sclereid-m2-shared.h)的 `shared_command`、`seat_input`、`shared_publish`、`shared_reset`。
- **宿主本地 helper，不是跨 VM ABI**：[协调脚本](m2/sclereid-m2.py)把 DAX 帧交给 [AppKit helper](m2/sclereid-m2-window.swift)。`receiveXDG` 读小端 `u16 w,h`（seat 帧另有 `u16 scale`）和 `w*h*4` 字节像素；`w=0` 时 `h` 是本地操作码，例如 1/2 驱动 resize/close，3/6 注入输入。菜单树则用文本头 `PARENT` / `TREE_POPUP` / `TREE_FRAME` 后接定长 BGRA 像素。`TREE_CLICK/KEY/BLUR` 是合成测试刺激；`TREE_BEGIN_MOVE` 则是对来宾 `MOVE` 的本地转发。真人输入来自窗口回调，不需要先发 `TREE_CLICK`；`*_OK` 是 helper 报告，不是来宾帧 ACK。
- **产品控制面**：[架构选型](architecture.md)是固定字节序长度前缀 + Protobuf，`Hello/Ready` 协商版本、能力与上限，消息携带代次、目标与序号；像素仍不进消息体。[M2 全部帧端口](m2/session/README.md)已使用二进制握手及类型化通知、回执和输入；生成 `.app` 的运行时使用 Swift KEYBOARD 实现（见 [协议与测试](m2/session/README.md)），不能把探针文本或 helper 二进制头当成产品协议。已运行场景及合成/真人验收范围见 [M2 记录](m2/m2-smoke.md)。
