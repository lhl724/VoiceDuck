# VoiceDuck · 语音静音

用微信输入法说话时，让 Mac 上的媒体自动静音。松开语音键，声音平滑回来，视频继续播放。

VoiceDuck listens for WeType’s microphone **usage state** and smoothly mutes media on macOS. Playback continues without changing the system volume.

| 开始说话 | 语音输入中 | 结束说话 |
| :--- | :--- | :--- |
| 50 ms 淡出 | 保持静音 | 90 ms 淡入 |

这些时间是音量曲线的长度。实际响应还受输入法释放麦克风的时机和设备缓冲影响。快速连按时，曲线会从当前音量反向过渡。

## 安装

需要 Apple 芯片 Mac、macOS 26 或更新版本、微信输入法，以及带 macOS 26 或更新 SDK 的 Xcode 命令行工具。若缺少编译工具，先运行 `xcode-select --install`。

```sh
git clone https://github.com/lhl724/VoiceDuck.git
cd VoiceDuck
zsh voiceduck.sh install
```

安装脚本以当前用户身份从源码编译并本地签名，注册登录启动项，无需 sudo。首次播放媒体后，若 macOS 提示「语音静音」访问系统音频，请允许。程序不显示在程序坞或菜单栏。

打开一段有声音的视频，用微信输入法说一句话再结束。用快捷键或点击语音按钮均可。若输入法继续占用麦克风，静音也会持续。

## 管理

在项目目录中执行下面任一命令。

| 命令 | 用途 |
| --- | --- |
| `zsh voiceduck.sh status` | 查看登录项、用麦状态和输出增益 |
| `zsh voiceduck.sh stop` | 停止运行并关闭登录启动 |
| `zsh voiceduck.sh start` | 重新启用并启动 |
| `zsh voiceduck.sh uninstall` | 移除应用和登录项，保留源码 |
| `zsh voiceduck.sh test` | 测试曲线、路由、空闲超时、登录项生成和编译，不安装 |
| `zsh build.sh` | 只生成 `build/语音静音.app` |

应用位于 `~/Library/Application Support/VoiceDuck/语音静音.app`。为兼容早期版本，登录项沿用 `~/Library/LaunchAgents/local.wetype.douyinmute.plist`。

## 工作原理与隐私

- 用 Core Audio 查询微信输入法是否在用麦。工具本身不读取麦克风声音，不监听键盘，也不需要辅助功能权限。
- 播放期间通过 Core Audio 的进程音频捕获接口在内存里处理输出，因而需要系统音频权限。程序不保存音频、不联网。系统临时目录里只保留一条状态和本轮运行计数。
- 默认处理 Mac 当前输出设备的主立体声流。新播放器无需逐个添加。微信输入法、VoiceDuck 自身和部分系统通知与辅助功能进程会被排除。
- 通话、网页会议及游戏声音也可能被静音。独占输出、受保护的媒体、单独指定的其他音频设备，以及 iPad 本机播放的内容都不保证生效。

## 排查

`status` 中的 `voice=1` 表示微信输入法正在用麦，`gain=0` 表示静音，`gain=100` 表示恢复原有音量。正常待机显示 `mode=idle`，处理双声道输出时显示 `mode=fade`。不兼容的设备或音频通道启动失败时会尝试直接静音，显示 `mode=mute`，可能影响其他输出设备。

如果播放异常，先用 `stop` 停用工具，再检查系统音频授权和默认输出设备。重新编译后 macOS 可能需要再次授权。

## 许可

[MIT](LICENSE) · Copyright © 2026 lhl724
