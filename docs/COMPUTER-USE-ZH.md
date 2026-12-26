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

在 Windows 上，将 `command` 指向安装目录内的 `capylink.exe`，并以已登录用户的普通权限运行。工具使用系统自带的 Windows PowerShell 和 UI Automation。在 Linux 上，将 `command` 指向安装后的 `capylink` 可执行文件。工具需要桌面会话中的 Python 3、PyGObject 和 AT-SPI 2.0。Debian 和 Ubuntu 上可安装 `python3-gi` 和 `gir1.2-atspi-2.0`。X11 上的后台动作、窗口截图和软件光标依赖 `libXRes` 提供的 X-Resource 1.2 窗口归属核对。截图还需要 XComposite 提供目标窗口已有的离屏图像。软件光标需要 GTK 3、PyGObject 的 Cairo 绑定和支持合成的 X11 桌面。原生 Wayland 会话仅提供 AT-SPI 操作和控件观察。

## 工具调用

1. 用 `tools/list` 获取工具和参数定义，调用 `list_apps` 找到应用或窗口。
2. 调用 `get_app_state` 获取指定目标的控件和截图。可以选择 `include_ax` 和 `include_screenshot`。至少取得一种所请求的观察结果时，工具才会返回 `snapshot_id`。元素操作使用同一份结果里的 `element_index`，坐标操作使用返回图片的像素坐标。
3. 调用 `click`、`scroll`、`drag`、`press_key`、`type_text` 或 `set_value`。动作会消耗该次观察。收到已送达、焦点变化或超时结果后，先重新观察窗口，再决定下一步。
4. 调用 `end_session` 或关闭 MCP 连接，清理本次观察和软件光标。

`type_text` 和 `set_value` 的文本上限为 8192 个 Unicode 字符。MCP 输入每行上限为 128 KiB，超限时命令通过标准错误报告原因并以非零状态结束连接。

Windows 和 Linux 的执行子进程随 MCP 进程结束。系统强制终止进程时，临时脚本目录可能保留，请求文本和观察结果随文件句柄关闭而清理。

工具要求后台目标。`background_unavailable` 表示当前窗口、动作或桌面环境没有合适的后台执行路径。部分应用在处理后台动作时可能自行切到前台，检测到时工具报告 `foreground_changed`。

macOS 的 `press_key` 以及 macOS 和 Windows 上省略 `element_index` 的 `type_text` 使用观察结果中标出的焦点控件。若结果中没有 `Focused element_index`，或控件焦点已变化，需重新观察或在输入文字时显式指定控件。Linux 的 `type_text` 始终要求 `element_index`。

- macOS 要求 macOS 14 或更新版本，软件光标沿用 Open Computer Use 的矢量绘制和动画。坐标点击和拖拽要求同时取得截图和控件观察，且坐标命中观察到的控件。按页滚动需要用 `element_index` 指定滚动区域或滚动条，且该次观察包含对应的翻页控件。页数使用整数。
- Windows 的点击和滚动使用 `element_index` 指定控件。点击限单次左键，滚动按整页执行，文本输入使用原生编辑控件。后台按键和拖拽不可用。
- Linux 通过 AT-SPI 控件执行动作。观察中可能包含用户输入的文本字段只返回控件信息。点击和文本输入要求指定 `element_index`，按光标位置插入文字支持 GTK 3 和 Qt 控件。按页滚动要求直接指定可确认视口大小的滚动条。对于 GTK 4 控件或存在文本选区的控件，可以尝试用 `set_value` 替换完整值。

Windows 和 Linux 使用同风格的软件光标，并在目标位置可见时绘制。

## 桌面验收

在装有更新版本卡皮远控的设备上，让现场人员持续在窗口 A 打字和拖动鼠标，用 MCP 在窗口 B 执行一次点击和文字输入。检查动作进入 B，且 A 的输入和前台焦点保持正确。在 macOS、Windows 和支持软件光标的 X11 桌面上，另外检查目标位置可见时是否显示软件光标。macOS 还要确认操作只使用卡皮远控主程序的辅助功能和屏幕录制授权。测试时也可以在同一设备上建立普通远控会话并检查「显示我的光标」。

通过 `--computer-use --license` 可以查看移植代码的 Open Computer Use MIT 许可。
