# M4 收尾：移除旧路径，产品切到 Sclereid（2026-12-23）

M4 将产品后端从旧容器/X11 路径切到 Sclereid，并完成本机产品入口验证。旧路径维护到此结束。

## 代码范围

- 删除 Docker/Colima/XQuartz/XRandR 路径：`BaseImage`、Dockerfile、`PackageManager`、`DisplayBackend`、`XQuartzInstaller`、`XRandRShim`、刷新率工作区、专用 XQuartz 安装提示及相关测试一并移除。
- `GraftCore` 只剩 Sclereid 产品路径：QEMU/HVF 来宾、9p 共享 rootfs、Alpine 来宾桥和 virtio-pmem 32 MiB DAX 帧区域；`SclereidProvisioner` 负责镜像/rootfs 准备、Alpine 软件包安装和迁移清理，`SclereidSessionRunner` 负责启动、窗口宿主、输入/resize/关闭和断链回收。
- `GraftApp` 的设置、管理与菜单入口只使用 Sclereid 环境模型；`GraftLauncher` 直接读取 `session.json` 并使用原生 AppKit 窗口宿主，没有旧脚本或旧后端回退。
- `AppWrapperGenerator` 生成/迁移 `.app`：写入 `session.json`、干净 `launch.sh` 和原生 `GraftLauncher`；迁移旧 wrapper 时删除 `GraftBaseImage` / `GraftContainerName`，保留图标、已安装软件和登记数据，不卸载旧环境软件、不删除用户数据。
- 资源包包含 Sclereid 来宾桥二进制（`GraftCore/Resources/Sclereid/bridge`），发行包不再携带 XRandR shim。

## 构建与发行包检查

在剔除 `/opt/local/bin` 的最小 PATH 下完成 release 构建：

```sh
env PATH=/usr/bin:/bin:/usr/sbin:/sbin GRAFT_UNIVERSAL=0 ./scripts/build-app.sh release
```

产物 `dist/Graft.app` 包含 `Graft`、`GraftLauncher`、`Resources/Sclereid/bridge`，没有 `Resources/Shims`；源码、脚本和发行包不引用 XQuartz、Colima、Docker 或 XRandR 后端。二进制中保留的 `GraftContainerName` / `containerName` 仅用于读取旧 wrapper/登记的迁移兼容字段。

## 本机运行验证

- 通过产品 API 准备运行环境：`SclereidProvisioner.prepare` 成功后输出 `Sclereid 运行环境已就绪`；通过 `SclereidProvisioner.installPackages(["gtk+3.0"])` 在来宾 rootfs 安装 GTK 3 运行库（67 个 Alpine 包）。
- 编译 GTK 3 双窗验证应用并放入来宾 rootfs，使用 `AppWrapperGenerator` 生成原生 `.app`，由 `GraftLauncher` 启动。观察到两个 AppKit 窗口（窗口帧 128×124 与 160×124，内容区 128×96 与 160×96）；DAX 帧槽包含非零像素，来宾应用日志记录 `GTK_WAYLAND_CONNECTED`。
- 通过产品窗口宿主和会话协调器验证多窗、输入、resize、逐窗关闭：
  - 鼠标按下/释放到 A 窗内容坐标 `(60, 48)`，来宾日志记录 `GTK_EVENT A 4 1 0 60 48` 与 `GTK_EVENT A 7 1 0 60 48`；
  - 键盘按下/释放 `a`，来宾日志记录 `GTK_EVENT A 8 97 ...` 与 `GTK_EVENT A 9 97 ...`；
  - 将 A 窗 resize 到 320×220，来宾记录 `GTK_ALLOC A 320 220`；随后点击 `(300, 20)` 的坐标映射事件正确；
  - 关闭 A 窗后来宾记录 `GTK_DELETE A`，宿主只剩 B 窗；关闭 B 窗后来宾记录 `GTK_DELETE B`，会话协调器以退出码 0 结束。
- 断链回收：在由 `.app` 启动的会话中终止 QEMU，宿主窗口关闭并显示错误提示，QEMU 进程退出，会话目录和 `SessionRegistry` 标记被回收，没有残留运行时锁。
- `swift test`：34 项测试全部通过（含 Sclereid 配置/协议布局、session 登记、wrapper 生成与旧 wrapper 迁移、启动脚本无旧依赖检查等）。

## 后续

M4 的旧路径维护已结束。后续应用矩阵与真实应用性能按路线图 M3 及性能测量章节继续。
