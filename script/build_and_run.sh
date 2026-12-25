#!/usr/bin/env bash
set -euo pipefail

cd "$(cd "$(dirname "$0")/.." && pwd)"
root="$PWD"
output_directory="$root/dist/macOS.noindex"
bundle="$output_directory/Aperture.app"
binary="$bundle/Contents/MacOS/Aperture"
bundle_id="local.aperture.chat"
app_version="$(node -p 'require("./package.json").version')"
mode="${1:-run}"

case "$mode" in
  run|--package|--verify|--debug|--logs|--telemetry) ;;
  *) echo "Usage: $0 [--package|--verify|--debug|--logs|--telemetry]" >&2; exit 2 ;;
esac

case "$(node -p 'process.arch')" in
  arm64) node_package=node-bin-darwin-arm64 ;;
  x64) node_package=node-darwin-x64 ;;
  *) echo "Aperture supports Apple Silicon and Intel Macs." >&2; exit 1 ;;
esac
node_runtime="node_modules/$node_package/bin/node"
if [[ ! -x "$node_runtime" || ! -f node_modules/@cherrystudio/ai-core/dist/index.mjs || ! -f node_modules/@cherrystudio/provider-registry/dist/index.mjs ]]; then
  npm ci --no-audit
fi

configuration=release
if [[ "$mode" == --debug ]]; then configuration=debug; fi
swift_args=(-c "$configuration")
if [[ -n "${APERTURE_SWIFT_SCRATCH_PATH:-}" ]]; then
  swift_args+=(--scratch-path "$APERTURE_SWIFT_SCRATCH_PATH")
fi
swift build "${swift_args[@]}" --product Aperture
build_dir="$(swift build "${swift_args[@]}" --show-bin-path)"

mkdir -p "$output_directory"
staging="$(mktemp -d "${TMPDIR:-/tmp}/aperture.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
staged="$staging/Aperture.app/Contents"
resources="$staged/Resources"
mkdir -p "$staged/MacOS" "$resources/AI/server" "$resources/AI/node_modules"
cp -X "$build_dir/Aperture" "$staged/MacOS/"
cp -X assets/Aperture.icns "$resources/"
for resource_bundle in "$build_dir/"*.bundle; do
  cp -RX "$resource_bundle" "$resources/"
done
cp -X "$node_runtime" "$resources/AI/node"
cp "node_modules/$node_package/LICENSE" "$resources/AI/Node-LICENSE.txt"
cp server/*.mjs "$resources/AI/server/"
# Keep Node's package lookup inside the app bundle.
printf '%s\n' '{"type":"module","private":true}' > "$resources/AI/package.json"
rsync -a --exclude=/node-bin-darwin-arm64 --exclude=/node-darwin-x64 --exclude=/.bin --exclude=/.package-lock.json \
  node_modules/ "$resources/AI/node_modules/"

cat >"$staged/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$bundle_id</string>
  <key>CFBundleName</key><string>Aperture</string>
  <key>CFBundleDisplayName</key><string>Aperture</string>
  <key>CFBundleExecutable</key><string>Aperture</string>
  <key>CFBundleIconFile</key><string>Aperture.icns</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$app_version</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

/usr/bin/codesign --force --sign - "$staging/Aperture.app"
/usr/bin/codesign --verify --strict "$staging/Aperture.app"

running_pids() {
  local pid command
  while IFS= read -r pid; do
    command="$(ps -ww -p "$pid" -o command= 2>/dev/null || true)"
    if [[ "$command" == "$binary" || "$command" == "$binary "* ]]; then
      printf '%s\n' "$pid"
    fi
  done < <(pgrep -x Aperture || true)
}

while IFS= read -r pid; do
  /bin/kill "$pid"
done < <(running_pids)

rm -rf "$bundle"
mv "$staging/Aperture.app" "$bundle"
/usr/bin/xattr -rd com.apple.FinderInfo "$bundle" 2>/dev/null || true
echo "$bundle"

open_app() { /usr/bin/open -n "$bundle"; }

case "$mode" in
  run) open_app ;;
  --package) ;;
  --debug) exec lldb -- "$binary" ;;
  --logs|--telemetry)
    open_app
    exec /usr/bin/log stream --style compact --level info --predicate 'process == "Aperture"'
    ;;
  --verify)
    open_app
    for attempt in 1 2 3 4 5; do
      if [[ -n "$(running_pids)" ]]; then exit 0; fi
      sleep 1
    done
    echo "Aperture did not start." >&2
    exit 1
    ;;
esac
