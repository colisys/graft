# Sclereid M2 实机手测：窗口、输入与七层菜单

这是**待人操作的验收步骤**，不是通过记录。使用 M2 独立探针：真实 Alpine 客户端 → Wayland/SHM → DAX → AppKit。不是 Graft 产品启动器，也不证明产品已有同样的窗口、Dock、退出或多屏能力。不要用默认自动回归代替下面的 `--manual`。

## 准备与启动

- Intel Mac、已登录且未锁屏的本地桌面，QEMU x86_64 支持 HVF、virtio-pmem 和 virtio-serial，Swift/AppKit 工具链、Zig、bsdtar、Python 3.11+ 和兼容 `session/session_pb2.py` 的 protobuf。Qt/Electron 各启动一台 4 GiB 客体；留足构建、运行盘和缓存空间。一次只开一个探针。
- 准备物理键盘、鼠标（含副键、滚轮），有条件再用触控板、额外鼠标键、两台不同缩放的扩展显示器。功能键若被 macOS 占用，请用 Fn/地球键组合或切换为标准功能键。无需授权全局事件注入；不要运行 `sclereid-m2-post.swift` 或设置 `M2_DESKTOP=1/quit`。
- 从仓库根目录进入。先运行一次离线准备脚本；它会下载并校验 ISO、全部锁定 APK 和 protobuf 虚拟环境到持久缓存 `~/.cache/sclereid-m2`，并生成 `env.sh`。重复运行只下载缺失或损坏的文件。离线准备细节见 [m2-closeout.md](m2-closeout.md#reproduce)。ISO 必须是锁定的 Alpine standard 3.22.2 x86_64。`M2_APKS` 含 `sclereid-m2.py` 的 `PACKAGES`；`M2_GTK_APKS` 同时含这些包和 `sclereid-m2-gtk.lock` 的全部文件；`M2_GTK4_APKS` 含基础包和 `sclereid-m2-gtk4.lock`；`M2_QT_APKS` 含 `sclereid-m2-qt.lock` 的全部文件。lock 每行依次是 SHA-256、仓库名、文件名，来源为 `https://dl-cdn.alpinelinux.org/alpine/v3.22/<仓库名>/x86_64/<文件名>`。Electron 需要一个 Alpine edge + Electron 的 ext4 运行时镜像（约 1.5 GiB）：`--electron` 会在缓存中没有该镜像时联网构建；镜像已经在 `~/.cache/sclereid-m2/electron/runtime.ext4` 时直接复用。

```sh
python3 docs/sclereid/m2/sclereid-m2-setup.py --electron
cd docs/sclereid/m2
. ~/.cache/sclereid-m2/env.sh
"$PYTHON" -c 'from session import session_pb2'
```

`env.sh` 已经导出 `M2_ISO`、`M2_APKS`、`M2_GTK_APKS`、`M2_GTK4_APKS`、`M2_QT_APKS`、`PYTHON`，以及驱动使用的临时目录和 Zig/Swift 缓存。只要 `~/.cache/sclereid-m2/electron/runtime.ext4` 存在，`env.sh` 就会导出 `M2_ELECTRON_RUNTIME`；没有运行时镜像时可以先单独构建：

```sh
"$PYTHON" -B sclereid-m2-electron.py --prepare-runtime ~/.cache/sclereid-m2/electron/runtime.ext4 "$M2_ISO"
```

在同一个终端按需**逐条**运行，上一轮完全结束后再启动下一轮：

```sh
"$PYTHON" sclereid-m2-qt.py --manual --apks "$M2_APKS" --qt-apks "$M2_QT_APKS" "$M2_ISO"
"$PYTHON" sclereid-m2-electron.py --manual --apks "$M2_APKS" --runtime "$M2_ELECTRON_RUNTIME" "$M2_ISO"
"$PYTHON" sclereid-m2.py --gtk-menu-input --manual --menu-depth 7 --output-scale 1 --apks "$M2_GTK_APKS" "$M2_ISO"
```

Qt/Electron 等 `QT_MANUAL_READY` / `ELECTRON_MANUAL_READY` 和实际内容出现；首帧后静置不会按自动用例倒计时退出。GTK3 启动时 `TREE_ROOT_STYLE` 会向本应用发送一次窗口内的合成 ⌘W 自检（不是全局 HID，也不算物理输入）；等 `Click the root` 提示后再操作，**600 秒内**完成一次叶子激活，超时须重跑。只用无敏感信息的测试文本，日志可能含按键、坐标和串口输出。卡死时回终端 Ctrl+C 中断并核查子进程；中断不是正常退出。

## Qt 与 Electron：每个应用分别做

1. **连续调整。** 抓 macOS 原生边框而非内容，分别拖右边、下边和右下角。慢拖到最小，连续拉大越过上限，不松手立即反向，再做几次快速往返。松手后等画面稳定，检查末次尺寸、光标命中和内容边缘；不应卡在旧尺寸、闪回、持续拉伸、留下黑边或出现零尺寸。试绿色缩放再还原；这是有界缩放，不是全屏 Space。标题栏在内容外，不计入下表。
2. **核对上限。** 看 `LIMITS sid 最小宽 最小高 最大宽 最大高`（0 表示该轴未设限）、`INPUT 0 R 宽 高` 和 `FRAME seq=… gen=… buffer=… geometry=…`。允许合并中间请求；停稳后对照最后请求、相应代次的实际几何和目视内容。`FRAME` 只说明提交，旧帧可能被宿主丢弃，不等于屏幕呈现。空间不足时移动窗口再拖，达不到上限就记录未覆盖。

| 探针 | 操作与预期（客体 scale=1，几何单位为逻辑点） |
| --- | --- |
| Qt Widgets | 单行输入框初始 160×80，最小 116×62，最大 310×190。点击后按 F2，最大应收紧为 270×155。按 F3 放宽到 1600×1200，再拉到槽上限附近，无遮挡、无装饰余量时应止于 **896×720**。缩回小尺寸再按 F2 确认仍能限制。只到 310×190 不算测过槽上限。 |
| Electron | 蓝底页左上红块、右下绿块、脉冲小块和 Quit 按钮；调整后两角应贴合网页，脉冲恢复。以 `CHROME` 和 `VIEW=宽x高x倍率` 对照实际网页，不要把网页高度当成整窗高度。历史样本最小几何 180×180；完整缓冲 896×720 减去横纵各 44 的装饰余量后上限 **852×676**，若 `CHROME=36` 则网页为 852×640×1。以当前实际余量为准，不是 Electron 声明了固定最大值。 |

3. **Dock 与焦点。** 分别在小尺寸和接近上限时点黄色最小化，确认窗口从桌面消失，从 Dock 的窗口缩略图或应用图标恢复（取决于系统设置）。再切到另一应用、切回。观察 `L` 失焦与 `F` 获焦；后台不得继续收到输入。恢复后先不额外点击，Qt 试打 `Shift+A`、松开后打 `b`，预期 `Ab`；Electron 用 Tab 尝试聚焦 Quit、观察焦点框，勿提前激活。再点击内容、调整大小，确认无需反复抢焦，修饰键不粘连。若必须补点才生效，单独记录。
4. **正常退出。** Qt 聚焦输入框后按 F4；Electron 物理单击页面 **Quit**，核对内容区 `INPUT 0 B 1 …`、`B 0 0` 和 `FIXTURE_QUIT`。Electron 手测使用无框 BrowserWindow，预期 `CHROME=0`，只有 AppKit 标题栏；另起一轮用红色按钮关闭，此路径不要求 `FIXTURE_QUIT`。不要把杀进程或关终端当作客体退出。Qt 应有 `QT_MANUAL_QUIT`、`QT_CLOSE`、`QT_RC=0`、`QT_CLEAN`；Electron 应有 `BROWSER_CLOSE`、`BROWSER_CLOSED`、`ELECTRON_RC=0`、`BRIDGE_CLEAN`。两者还需 `CLOSED`、`DONE CLEANUP_OK`、对应 `QT_MANUAL_EXIT_OK` / `ELECTRON_MANUAL_EXIT_OK`，终端返回 0，无残留窗口、Dock 缩略图、该轮 helper 或 QEMU。仅窗口消失不算通过。
5. **调整中退出（另开一轮）。** 先让内容获焦，一手持续拖边，另一手在尺寸仍变化时按 F4（两探针均有客体退出处理），再释放鼠标。记录按键与最后几次 `R`、退出标记的先后，确认没有挂住或鼠标卡在拖动态。若 AppKit 跟踪循环或系统快捷键延迟/吞掉按键，松手后立即再试；只能在松手后退出应记作“拖动中未验证”，不能冒充并发通过。手测不强制保留未 ACK 帧，背压回归另见 [m2-resize.md](m2-resize.md)。

## GTK3：物理输入、快速重开与焦点返回

手测探针禁用 GTK 窗口装饰。先确认只有 AppKit 标题栏，Dock 显示探针的蓝色图标。在 macOS 菜单栏选择 **Demo → Change Title**，窗口标题应变为 `Sclereid GTK — Native Menu`；再选择 **Demo → More → Toggle Title** 恢复原标题，`Unavailable` 应不可选。确认 **Window** 菜单仍可最小化和缩放。顶部菜单与下面的右键菜单独立。当前仅 GTK3 探针主动导出菜单、标题和图标，最多映射八个动作（F5–F12），不代表任意 GTK 应用都能导出。

- 根窗口有两个可能没有文字的按钮。点击上方控件，Tab、Shift+Tab 往返，查看 `GTK_FOCUS FIRST/SECOND`。移动指针后试按下、拖出内容区再松开、移回再点；试左右 Shift、普通键、方向键、鼠标中键/侧键、滚轮和触控板双指横纵滚动。对照 `GTK_INPUT` 的按键、按钮、`scroll` 与焦点变化；区分系统拦截、设备未提供、控件消费和真实丢事件。不是每个键都有可见文字或滚动效果。
- 在内容区右击，根菜单算第 1 层。按一次 ↓ 选分支，逐次按 → 六次，每次等子菜单出现，核对 `GTK_MENU SUBMENU SHOW`、`LEVEL3 SHOW` … `LEVEL7 SHOW`。暂不回车。按 ← 五次退到第 2 层，再用 → 五次打开到第 7 层；也试移动鼠标悬停、穿过父子边界再返回。不要混用仅自动模式支持的 `--hover-from`。
- Esc 直到整棵菜单消失，**立即**右击重开；再试在菜单外的根内容点一下撤销，松开后立刻重开。连续做至少 10 轮，交替浅层和深层，另试菜单打开时切换应用、返回及 Dock 恢复。检查旧分支先收起、无重影或孤窗、取消不触发 `ACTION`、撤销点击不穿透，Tab 能重新在根控件间移动，下一次右击仍能打开。记录漏开、错误层级、焦点丢失及对应 `SHOW/HIDE`、`CLOSED`。
- 最后一轮到第 7 层后按 Return 或点击叶项，只应有一次 `GTK_MENU ACTION`；驱动随后自动关闭根窗口并清理。检查 `GTK_MENU_CLIENT_RC=0`、`GTK_MENU_GUEST_CLEAN`、`GTK_MENU_INPUT_OK: manual` 和 `SCLEREID_M2_OK`。提前激活会结束本轮，未做的步骤另起一轮。

## 原生文本拖放（独立探针）

在上述准备环境中运行 `"$py" sclereid-m2-dnd.py --native-dnd --apks "$gtk" "$iso"`。从面板拖到纯文本 TextEdit，预期 `Alpine Wayland → Mac`。反向拖入另一个 1–96 字节的 UTF-8 短句，先移出取消（原值不变），再放入面板，看到 `Wayland received COPY` 后拖回 TextEdit，逐字核对。Escape、文件和超长文本不应覆盖原值，关窗应有 `DND_CLEAN_OK`。详见[限制与自动验证](m2-native-dnd.md)。

## 屏幕边缘、跨屏及记录

1. 重新启动上述 GTK3 命令，菜单关闭时拖原生标题栏，依次靠近当前屏幕四边和四角。在靠边的内容区域右击、展开七层、撤销并快速重开。检查是否翻转或滑入可用区域、父子相对位置、层叠、指针命中、菜单栏和 Dock 遮挡。目标是叶项可达且能取消；截断、漂移或无法点击均记录为问题。
2. 双屏使用扩展模式，记录主副屏排列、分辨率和缩放。分别在 A 屏、跨接缝、完全移到 B 屏后重新打开，再反向移动。重复边缘、焦点和 Dock 步骤；Qt/Electron 也在两屏分别拖边、反向、输入和退出。检查是否突跳、比例失真、点击错位、残留旧屏窗口。无第二块屏幕则明确跳过。GTK3 可把命令中的 `--output-scale 1` 改为 `2` 另跑，这只是固定整数输出比例，不是动态切屏或分数缩放。
3. **已知边界：** 手动 GTK 输入路径没有像自动 `--gtk-menu-tree-edge` 那样显式下发屏幕工作区；不能保证四角避让或跨屏自动重排。自动右下角检查不替代实测。Qt/Electron 手动路径只接一扇根窗口，不测多窗口、IME、原生跨应用拖放、GPU/EGL 或物理扫描输出。退出成功标记只核对生命周期，不替人判断拖动、显示或焦点是否正确。

每轮记录：日期/版本、启动命令、设备和屏幕布局、达到的最小/最大/最终尺寸与 `gen`、重开次数、退出方式、退出码和清理标记、异常复现步骤。逐项标为通过、失败或未测；只保存脱敏日志。
