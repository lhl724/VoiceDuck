#!/bin/zsh
# Run as your own macOS account. No administrator privileges required.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
cd "$(dirname "$0")"
label=local.wetype.douyinmute
domain="gui/$(id -u)"
job="$domain/$label"
base="$HOME/Library/Application Support/VoiceDuck"
app="$base/语音静音.app"
exe="$app/Contents/MacOS/VoiceDuck"
plist="$HOME/Library/LaunchAgents/$label.plist"
state="${TMPDIR:-/tmp}/$label.status"

write_agent() {
    local target="$1"
    plutil -create xml1 "$target"
    plutil -insert Label -string "$label" "$target"
    plutil -insert ProgramArguments -xml '<array/>' "$target"
    plutil -insert ProgramArguments.0 -string "$exe" "$target"
    plutil -insert RunAtLoad -bool YES "$target"
    plutil -insert KeepAlive -bool YES "$target"
    plutil -insert ThrottleInterval -integer 5 "$target"
    plutil -insert LimitLoadToSessionType -string Aqua "$target"
    plutil -insert AssociatedBundleIdentifiers -xml '<array/>' "$target"
    plutil -insert AssociatedBundleIdentifiers.0 -string "$label" "$target"
    plutil -lint "$target"
}

loaded() { launchctl print "$job" >/dev/null 2>&1; }
check_owner() {
    if [[ -L "$base" || -L "$app" || -L "$plist" ]]; then
        echo "安装位置是符号链接，已停止。"; exit 1
    fi
    if [[ -e "$app" ]]; then
        [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == "$label" ]] ||
            { echo "已有同名应用，已停止。"; exit 1; }
    fi
    if [[ -e "$plist" ]]; then
        [[ "$(plutil -extract ProgramArguments.0 raw "$plist")" == "$exe" ]] ||
            { echo "已有不同的登录项，已停止。"; exit 1; }
    fi
}

start_agent() {
    [[ -x "$exe" && -f "$plist" ]] || { echo "请先安装 VoiceDuck。"; return 1; }
    launchctl enable "$job" || return 1
    if ! loaded; then launchctl bootstrap "$domain" "$plist" || return 1; fi
    launchctl kickstart "$job" || return 1
    echo "语音静音已启动。"
}

stop_agent() {
    if loaded; then launchctl bootout "$job"; fi
}

run_tests() {
    local t=$(mktemp -d "${TMPDIR:-/tmp}/VoiceDuckTests.XXXXXXXX")
    trap 'rm -r -- "$t"' EXIT
    clang -O2 -Wall -Wextra -Werror curve-test.c -o "$t/curve"
    "$t/curve"
    clang -target arm64-apple-macos26 -fobjc-arc -fblocks -O2 -Wall -Wextra -Werror \
        -framework Foundation -framework CoreAudio targets-test.m -o "$t/policy"
    "$t/policy"
    write_agent "$t/agent.plist"
    [[ "$(plutil -extract ProgramArguments.0 raw "$t/agent.plist")" == "$exe" ]]
    zsh build.sh "$t"
    codesign --verify --strict "$t/语音静音.app"
    trap - EXIT
    rm -r -- "$t"
    echo "构建与检查通过。"
}

case "${1:-help}" in
    test) run_tests ;;
    status)
        if loaded; then
            echo "登录项已加载"
            if [[ -f "$state" ]]; then cat "$state"; fi
        else echo "登录项未加载"; fi ;;
    install)
        [[ "$(uname -m)" == arm64 && "$(sw_vers -productVersion | cut -d. -f1)" -ge 26 ]] ||
            { echo "请使用 Apple 芯片 Mac 和 macOS 26 或更新系统。"; exit 1; }
        check_owner
        mkdir -p "$base" "$(dirname "$plist")"
        stage=$(mktemp -d "$base/update.XXXXXXXX")
        zsh build.sh "$stage"
        write_agent "$stage/agent.plist"
        stop_agent
        if [[ -e "$app" ]]; then mv "$app" "$stage/old.app"; fi
        if [[ -e "$plist" ]]; then mv "$plist" "$stage/old.plist"; fi
        if mv "$stage/语音静音.app" "$app" && mv "$stage/agent.plist" "$plist" && start_agent; then
            rm -r -- "$stage"
        else
            stop_agent
            if [[ -e "$app" ]]; then mv "$app" "$stage/failed.app"; fi
            if [[ -e "$plist" ]]; then mv "$plist" "$stage/failed.plist"; fi
            if [[ -e "$stage/old.app" ]]; then mv "$stage/old.app" "$app"; fi
            if [[ -e "$stage/old.plist" ]]; then mv "$stage/old.plist" "$plist"; fi
            echo "安装失败。已还原原文件，临时文件保存在 $stage"
            if [[ -f "$plist" && -x "$exe" ]]; then start_agent; fi
            exit 1
        fi ;;
    start) check_owner; start_agent ;;
    stop) check_owner; launchctl disable "$job"; stop_agent; echo "已停用，登录时也不会启动。" ;;
    uninstall)
        check_owner
        stop_agent
        if [[ -f "$plist" ]]; then rm "$plist"; fi
        if [[ -d "$app" ]]; then rm -r -- "$app"; fi
        if [[ -f "$state" ]]; then rm "$state"; fi
        rmdir "$base" 2>/dev/null || true
        echo "已移除语音静音及其登录项。" ;;
    *) echo "用法：zsh voiceduck.sh {install|status|stop|start|uninstall|test}" ;;
esac
