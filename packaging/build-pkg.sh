#!/bin/zsh -f
set -euo pipefail
cd "${0:A:h}/.."
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
out="${1:-$PWD/build}"
mkdir -p "$out"
target="$out/VoiceDuck-$version-macOS-arm64.pkg"
[[ ! -e "$target" && ! -L "$target" ]] || { echo "Already exists: $target"; exit 1; }
t=$(mktemp -d "${TMPDIR:-/tmp}/VoiceDuckPkg.XXXXXXXX")
trap 'rm -r -- "$t"' EXIT
mkdir -p "$t"/{root,scripts,resources}
zsh build.sh "$t/root"
cp LICENSE "$t/root/VoiceDuck-LICENSE.txt"
for item in 启用语音静音 停用语音静音 卸载语音静音; do
    install -m 755 packaging/agent.zsh "$t/root/$item.command"
done
for script in preinstall postinstall; do install -m 755 packaging/agent.zsh "$t/scripts/$script"; done
cp packaging/{welcome,finish}.html "$t/resources/"
pkgbuild --analyze --root "$t/root" "$t/components.plist"
plutil -replace 0.BundleIsRelocatable -bool NO "$t/components.plist"
plutil -replace 0.BundleHasStrictIdentifier -bool YES "$t/components.plist"
plutil -replace 0.BundleIsVersionChecked -bool YES "$t/components.plist"
pkgbuild --root "$t/root" --component-plist "$t/components.plist" \
    --install-location "/Library/Application Support/VoiceDuck" --identifier local.wetype.douyinmute.pkg \
    --scripts "$t/scripts" --version "$version" "$t/VoiceDuck-core.pkg"
productbuild --distribution packaging/Distribution.xml --resources "$t/resources" \
    --package-path "$t" "$target"
shasum -a 256 "$target"
