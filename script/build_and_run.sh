#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
mode="${1:-run}"
case "$mode" in
  run|--build|--debug|--logs|--telemetry|--verify) ;;
  *) echo "Usage: $0 [--build|--debug|--logs|--telemetry|--verify]" >&2; exit 2 ;;
esac

export CLANG_MODULE_CACHE_PATH="$root/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
swift build -c release
binary="$(swift build -c release --show-bin-path)/AgentIsland"
bundle="$root/dist/Agent Island.app"
mkdir -p "$bundle/Contents/MacOS"
staged="$(mktemp "$bundle/Contents/MacOS/AgentIsland.XXXXXXXX")"
trap 'rm -f "$staged"' EXIT
cp "$binary" "$staged"
chmod 755 "$staged"
mv -f "$staged" "$bundle/Contents/MacOS/AgentIsland"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>org.agentisland.AgentIsland</string>
    <key>CFBundleExecutable</key><string>AgentIsland</string>
    <key>CFBundleName</key><string>Agent Island</string>
    <key>CFBundleDisplayName</key><string>Agent Island</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
/usr/bin/codesign --force --sign - "$bundle"
if [[ "$mode" == "--build" ]]; then exit 0; fi
/usr/bin/pkill -xf "$bundle/Contents/MacOS/AgentIsland" >/dev/null 2>&1 || true
/usr/bin/open -n "$bundle"
case "$mode" in
  --debug) lldb -n AgentIsland -w ;;
  --logs|--telemetry) /usr/bin/log stream --info --style compact --predicate 'subsystem == "org.agentisland.AgentIsland"' ;;
  --verify)
    sleep 1
    /usr/bin/pgrep -x AgentIsland
    ;;
esac
