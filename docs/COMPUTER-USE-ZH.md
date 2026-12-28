# 卡皮远控 设备辅助控制

在目标桌面以普通用户登录自托管账号后，同一账号可通过 Web Agent 控制已确认的设备。客户端首次轮询自动提交设备公钥并签名，支持 HTTP 和 HTTPS。主程序在后台运行时继续接收任务，退出账号、撤权或退出主程序后停止。切换部署后需要重新登录。

本机 MCP 工具使用 `--computer-use` 参数，通过标准输入输出（stdio）运行。

在 macOS 14 及以上版本，启动 `capylink.app` 后，主程序默认开启「设置 → 常规 → 设备辅助控制」。关闭开关会停止监听并撤销当前会话，重新打开应用时会保留你的选择。

远程 Agent 会话由主程序在同一进程内处理，无需逐次确认。本机 MCP 会话仍需保持主窗口可见并在 20 秒内确认。两者均需主程序的辅助功能和屏幕录制权限，同一时间只允许一个会话。其他客户端会收到 `session_busy`。

```json
{
  "mcpServers": {
    "rustdesk-computer-use": {
      "command": "/Applications/capylink.app/Contents/MacOS/capylink",
      "args": ["--computer-use"]
    }
  }
}
```

在 Windows 上，将 `command` 指向安装目录内的 `capylink.exe`，以桌面登录用户的普通权限运行。窗口操作使用 Windows PowerShell 和 UI Automation。桌面操作需要可交互的用户桌面，不支持锁屏、安全桌面或管理员窗口。

在 Linux 上，将 `command` 指向安装后的 `capylink`。桌面会话需要 Python 3、PyGObject、GTK 3 和 AT-SPI 2.0。安装时请保留推荐依赖。Arch Linux 需要安装 `python-gobject`，再按桌面环境安装软件包中标有 Computer Use 的可选依赖。

- X11 桌面截图和输入需要 RandR 1.5、XTEST 及 libxdo。后台窗口归属检查使用 X-Resource 1.2 和 libXRes，窗口截图依赖 XComposite。软件光标需要 Cairo 绑定和支持合成的桌面。
- Wayland 需要 PipeWire、GStreamer 的 PipeWire、base 和 good 插件，以及支持 RemoteDesktop 和 ScreenCast 的 XDG Desktop Portal 后端。首次观察桌面时，用户需在系统提示中选择屏幕并允许键盘和鼠标控制。结束会话后释放共享。后台控件操作使用 AT-SPI。

## 工具调用

1. 用 `tools/list` 获取工具和参数定义，调用 `list_apps` 找到应用或窗口。
2. 调用 `get_app_state` 获取指定目标的控件和截图。可以选择 `include_ax` 和 `include_screenshot`。至少取得一种所请求的观察结果时，工具才会返回 `snapshot_id`。元素操作使用同一份结果里的 `element_index`，坐标操作使用返回图片的像素坐标。
3. 选择窗口控件操作，或用 `get_desktop_state` 获取桌面截图后操作前台。每个动作会消耗一次观察。收到已送达、焦点变化或超时结果后，先重新观察，再决定下一步。
4. 调用 `end_session` 或关闭 MCP 连接，清理观察、软件光标及本次桌面共享。

用户要求打开应用且 `list_apps` 中没有目标窗口时，用 `get_app_state` 查询准确的应用名称，例如 `Safari`。只有在 macOS 应用程序目录、Windows 开始菜单或 Linux 应用菜单中找到唯一匹配项时，才会返回可用于 `open_app` 的快照。下一轮用该快照调用 `open_app`，再用 `list_apps` 核对窗口。启动操作不接受路径、网址或命令行参数。macOS 请求后台启动，Windows 和 Linux 可能切换前台焦点。继续操作前须重新观察。

`type_text` 和 `set_value` 的文本上限为 8192 个 Unicode 字符。MCP 输入每行上限为 128 KiB，超限时命令通过标准错误报告原因并以非零状态结束连接。

Windows 和 Linux 的执行子进程随 MCP 进程结束。系统强制终止进程时，临时脚本目录可能保留，请求文本和观察结果随文件句柄关闭而清理。

## 后台窗口操作

窗口操作要求后台目标。`background_unavailable` 表示当前目标或动作不可用，需要重新观察。部分应用在处理后台动作时可能自行切到前台，检测到时工具报告 `foreground_changed`。

macOS 的 `press_key` 以及 macOS 和 Windows 上省略 `element_index` 的 `type_text` 使用观察结果中标出的焦点控件。若结果中没有 `Focused element_index`，或控件焦点已变化，需重新观察或在输入文字时显式指定控件。Linux 的 `type_text` 始终要求 `element_index`。

- macOS 要求 macOS 14 或更新版本，软件光标沿用 Open Computer Use 的矢量绘制和动画。后台窗口的坐标点击和拖拽要求同时取得截图和控件观察，且坐标命中观察到的控件。按页滚动需要用 `element_index` 指定滚动区域或滚动条，且该次观察包含对应的翻页控件。页数使用整数。
- Windows 的点击和滚动使用 `element_index` 指定控件。点击限单次左键，滚动按整页执行，文本输入使用原生编辑控件。后台按键和拖拽不可用。
- Linux 通过 AT-SPI 控件执行动作。观察中可能包含用户输入的文本字段只返回控件信息。点击和文本输入要求指定 `element_index`，按光标位置插入文字支持 GTK 3 和 Qt 控件。按页滚动要求直接指定可确认视口大小的滚动条。对于 GTK 4 控件或存在文本选区的控件，可以尝试用 `set_value` 替换完整值。

Windows 和 Linux 使用同风格的软件光标，并在目标位置可见时绘制。

## 前台桌面操作

macOS 14 及以上版本、Windows、Linux 均可用 `get_desktop_state` 查看系统菜单、任务栏、Dock 和前台窗口。默认截取主屏或首个获准共享的显示器，可从返回的列表中选择其他 `display_id`。桌面操作会影响真实鼠标、键盘和前台焦点。Web Agent 需要支持图片输入的模型，截图会发送给所选模型。

- 使用截图左上角为原点的像素坐标。用 `move` 悬停，`click` 单击、双击或右击，`drag` 在本屏拖拽，`scroll` 在指定坐标滚动。桌面滚动支持 0.1 至 10 页。无需手动换算缩放比例和副屏偏移。
- `press_key` 发送按键或快捷键，例如 `cmd+space`、`win` 或 `super`。加号键写作 `plus`，例如 `cmd+plus` 或 `ctrl+plus`。`type_text` 向当前焦点输入文本。先确认焦点和输入目标，遇到密码框由用户处理。Wayland 的非 ASCII 文本需要可核验的 GTK 3 或 Qt 可编辑控件。
- 每个动作都需要该屏最新的单次快照。桌面操作和后台窗口操作不能共用快照。例如打开 Safari 时，先观察 Dock 所在的显示器，再点击图标，重新截图或列出窗口核实结果。

## 桌面验收

在各平台选取一个未运行的应用，核对启动前后的窗口列表。用支持图片的模型观察桌面，在测试窗口执行点击、输入中英文、快捷键、滚动和拖拽，重新截图核对结果。切换显示器后检查坐标，复用旧快照应被拒绝。Wayland 还应检查拒绝共享、撤销授权和结束会话。

在装有更新版本卡皮远控的设备上，让现场人员持续在窗口 A 打字和拖动鼠标，用 MCP 在窗口 B 执行一次点击和文字输入。检查动作进入 B，且 A 的输入和前台焦点保持正确。在 macOS、Windows 和支持软件光标的 X11 桌面上，另外检查目标位置可见时是否显示软件光标。macOS 还要确认操作只使用卡皮远控主程序的辅助功能和屏幕录制授权。测试时也可以在同一设备上建立普通远控会话并检查「显示我的光标」。

通过 `--computer-use --license` 可以查看移植代码的 Open Computer Use MIT 许可。
