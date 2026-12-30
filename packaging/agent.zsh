#!/bin/zsh -f
# Installer's CurrentUserHomeDirectory domain runs scripts as the installing user.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
uid=$(id -u)
if (( uid == 0 )); then
  echo "VoiceDuck must be installed in the current user's home directory." >&2
  exit 1
fi
if [[ -z "${HOME:-}" || "$HOME" == "/" || ! -O "$HOME" ]]; then
  HOME=$(dscacheutil -q user -a uid "$uid" | sed -n 's/^dir: //p' | head -1)
fi
[[ "$HOME" == /* && "$HOME" != / && -O "$HOME" && -d "$HOME/Library" ]] || exit 1
export HOME
base="$HOME/Library/Application Support/VoiceDuck"
app="$base/语音静音.app"
exe="$app/Contents/MacOS/VoiceDuck"
label=local.wetype.douyinmute
domain="gui/$uid"
job="$domain/$label"
dir="$HOME/Library/LaunchAgents"
plist="$dir/$label.plist"
for entry in "$base" "$app" "$dir" "$plist"; do
  if [[ -L "$entry" ]]; then echo "Refusing a symbolic link: $entry" >&2; exit 1; fi
done
if [[ -e "$app" ]]; then
  [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == "$label" ]] || exit 1
fi
if [[ -e "$plist" ]]; then
  [[ "$(plutil -extract Label raw "$plist")" == "$label" &&
     "$(plutil -extract ProgramArguments.0 raw "$plist")" == "$exe" ]] || exit 1
fi
unload_agent() {
  if launchctl print "$job" >/dev/null 2>&1; then launchctl bootout "$job"; fi
}
case "${0:t}" in
  preinstall) exit 0 ;;
  停用语音静音.command)
    launchctl disable "$job"
    unload_agent
    echo "已停用。双击「启用语音静音」即可恢复。"
    exit 0 ;;
  卸载语音静音.command)
    printf "移除 VoiceDuck 和当前用户的登录项？输入 y 并回车确认 [y/N] "
    read -r answer
    [[ "$answer" == [yY] ]] || exit 0
    unload_agent
    if [[ -f "$plist" ]]; then rm "$plist"; fi
    if [[ -d "$app" ]]; then rm -r -- "$app"; fi
    for item in 启用语音静音.command 停用语音静音.command 卸载语音静音.command VoiceDuck-LICENSE.txt; do
      if [[ -f "$base/$item" ]]; then rm "$base/$item"; fi
    done
    rmdir "$base" 2>/dev/null || true
    echo "已卸载 VoiceDuck。"
    exit 0 ;;
  postinstall|启用语音静音.command) ;;
  *) exit 2 ;;
esac
[[ -x "$exe" ]] || exit 1
mkdir -p "$dir"
temp=$(mktemp "$dir/.voiceduck.XXXXXXXX")
trap 'if [[ -f "$temp" ]]; then rm "$temp"; fi' EXIT
plutil -create xml1 "$temp"
plutil -insert Label -string "$label" "$temp"
plutil -insert ProgramArguments -xml '<array/>' "$temp"
plutil -insert ProgramArguments.0 -string "$exe" "$temp"
plutil -insert RunAtLoad -bool YES "$temp"
plutil -insert KeepAlive -bool YES "$temp"
plutil -insert ThrottleInterval -integer 5 "$temp"
plutil -insert LimitLoadToSessionType -string Aqua "$temp"
plutil -insert AssociatedBundleIdentifiers -xml '<array/>' "$temp"
plutil -insert AssociatedBundleIdentifiers.0 -string "$label" "$temp"
plutil -lint "$temp"
chmod 644 "$temp"
mv "$temp" "$plist"
if launchctl print "$domain" >/dev/null 2>&1; then
  unload_agent
  launchctl enable "$job"
  launchctl bootstrap "$domain" "$plist"
else
  echo "VoiceDuck will start at the next login."
fi
