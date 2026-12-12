#!/bin/bash
set -euo pipefail

# Usage:
#   ./Scripts/publish-release.sh [version] [release_notes] [--no-deploy]
#
# Examples:
#   ./Scripts/publish-release.sh 1.0.0 "Initial public release of Oryn for macOS"
#   ./Scripts/publish-release.sh 1.0.1 "Faster recording export & UI polish"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

DEPLOY=true
POSITIONAL=()
for arg in "$@"; do
  if [[ "$arg" == "--no-deploy" ]]; then
    DEPLOY=false
  else
    POSITIONAL+=("$arg")
  fi
done

REQUESTED_VERSION="${POSITIONAL[0]:-}"
RELEASE_NOTES="${POSITIONAL[1]:-Performance improvements and stability updates for Oryn on macOS.}"
PUBLIC_BASE_URL="${ORYN_PUBLIC_BASE_URL:-https://oryn-sharing.ziyadhamdym.workers.dev}"

# 1. Read & optionally bump version / build number
CURRENT_VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" App/Info.plist)"
CURRENT_BUILD="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" App/Info.plist)"

if [[ -n "$REQUESTED_VERSION" ]]; then
  if [[ "$REQUESTED_VERSION" != "$CURRENT_VERSION" ]]; then
    NEXT_VERSION="$REQUESTED_VERSION"
    NEXT_BUILD=$((CURRENT_BUILD + 1))
  else
    NEXT_VERSION="$CURRENT_VERSION"
    NEXT_BUILD="$CURRENT_BUILD"
  fi
else
  NEXT_VERSION="$CURRENT_VERSION"
  NEXT_BUILD="$CURRENT_BUILD"
fi

if [[ "$NEXT_VERSION" != "$CURRENT_VERSION" || "$NEXT_BUILD" != "$CURRENT_BUILD" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $NEXT_VERSION" App/Info.plist
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $NEXT_BUILD" App/Info.plist
  node -e '
    const fs = require("node:fs");
    const version = process.argv[1];
    const build = process.argv[2];
    let pbx = fs.readFileSync("Oryn.xcodeproj/project.pbxproj", "utf8");
    pbx = pbx.replace(/MARKETING_VERSION = [^;]+;/g, `MARKETING_VERSION = ${version};`);
    pbx = pbx.replace(/CURRENT_PROJECT_VERSION = [^;]+;/g, `CURRENT_PROJECT_VERSION = ${build};`);
    fs.writeFileSync("Oryn.xcodeproj/project.pbxproj", pbx);
  ' "$NEXT_VERSION" "$NEXT_BUILD"
fi

echo "==> Building Oryn v${NEXT_VERSION} (Build ${NEXT_BUILD}) in Release configuration..."
BUILD_DERIVED="$ROOT/.build/release-derived"
DIST_DIR="$ROOT/dist"
RELEASES_PUBLIC_DIR="$ROOT/Backend/public/releases"

mkdir -p "$BUILD_DERIVED" "$DIST_DIR" "$RELEASES_PUBLIC_DIR"

xcodebuild \
  -project Oryn.xcodeproj \
  -scheme Oryn \
  -configuration Release \
  -derivedDataPath "$BUILD_DERIVED" \
  -quiet \
  ARCHS="$(uname -m)" \
  ONLY_ACTIVE_ARCH=YES \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

BUILT_APP="$BUILD_DERIVED/Build/Products/Release/Oryn.app"
if [[ ! -d "$BUILT_APP" ]]; then
  echo "error: Expected Release bundle not found at $BUILT_APP" >&2
  exit 1
fi

STAGED_APP="$DIST_DIR/Oryn.app"
rm -rf "$STAGED_APP"
/usr/bin/ditto "$BUILT_APP" "$STAGED_APP"
/usr/bin/xattr -cr "$STAGED_APP" 2>/dev/null || true

# 2. Sign cleanly with a persistent Apple certificate identity (Developer ID Application preferred,
#    falling back to Apple Development — always WITHOUT get-task-allow so TCC permissions persist across updates
#    and the app runs on any Mac without a provisioning profile).
DEV_ID_CERT="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -n 1 || true)"
APPLE_DEV_CERT="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -n 1 || true)"

if [[ -n "$DEV_ID_CERT" ]]; then
  echo "==> Signing Oryn.app with Developer ID: $DEV_ID_CERT"
  /usr/bin/codesign --force --deep --timestamp --options runtime \
    --entitlements "$ROOT/App/Oryn.entitlements" \
    --sign "$DEV_ID_CERT" "$STAGED_APP"
  if [[ -n "${APPLE_NOTARY_PROFILE:-}" ]]; then
    echo "==> Submitting for Apple Notarization ($APPLE_NOTARY_PROFILE)..."
    NOTARY_ZIP="$DIST_DIR/Oryn-notarize.zip"
    /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$STAGED_APP" "$NOTARY_ZIP"
    xcrun notarytool submit "$NOTARY_ZIP" --keychain-profile "$APPLE_NOTARY_PROFILE" --wait
    xcrun stapler staple "$STAGED_APP"
    rm -f "$NOTARY_ZIP"
  fi
elif [[ -n "$APPLE_DEV_CERT" ]]; then
  echo "==> Signing Oryn.app with persistent Apple certificate ($APPLE_DEV_CERT) so TCC permissions never reset..."
  /usr/bin/codesign --force --deep --options runtime \
    --entitlements "$ROOT/App/Oryn.entitlements" \
    --sign "$APPLE_DEV_CERT" "$STAGED_APP"
else
  echo "==> Signing Oryn.app with fallback ad-hoc Hardened Runtime..."
  /usr/bin/codesign --force --deep --options runtime \
    --entitlements "$ROOT/App/Oryn.entitlements" \
    --sign - "$STAGED_APP"
fi

/usr/bin/codesign --verify --deep --strict "$STAGED_APP"

# 3. Create OTA ZIP archive and Drag-to-Applications DMG installer
ZIP_PATH="$RELEASES_PUBLIC_DIR/Oryn.zip"
DMG_PATH="$RELEASES_PUBLIC_DIR/Oryn.dmg"
rm -f "$ZIP_PATH" "$DMG_PATH"

echo "==> Packaging OTA update archive (Oryn.zip)..."
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$STAGED_APP" "$ZIP_PATH"

echo "==> Packaging macOS Disk Image installer (Oryn.dmg)..."
DMG_STAGE="$DIST_DIR/dmg-root"
DMG_RW="$DIST_DIR/Oryn-rw.dmg"
DMG_MOUNT="$DIST_DIR/dmg-mount"
rm -rf "$DMG_STAGE" "$DMG_RW" "$DMG_MOUNT"
mkdir -p "$DMG_STAGE/.background" "$DMG_MOUNT"
/usr/bin/ditto "$STAGED_APP" "$DMG_STAGE/Oryn.app"
ln -s /Applications "$DMG_STAGE/Applications"

node "$ROOT/Scripts/generate-dmg-background.mjs" "$DMG_STAGE/.background/background.png"
/usr/bin/chflags hidden "$DMG_STAGE/.background" || true

if [[ -f "$ROOT/App/AppIcon.icns" ]]; then
  cp -f "$ROOT/App/AppIcon.icns" "$DMG_STAGE/.VolumeIcon.icns"
  if [[ -x /usr/bin/SetFile ]]; then
    /usr/bin/SetFile -c icnC "$DMG_STAGE/.VolumeIcon.icns" || true
    /usr/bin/SetFile -a C "$DMG_STAGE" || true
  fi
fi

/usr/bin/hdiutil create \
  -volname "Oryn" \
  -srcfolder "$DMG_STAGE" \
  -ov \
  -format UDRW \
  "$DMG_RW" >/dev/null

# Detach any stale Oryn DMG volume first so Finder sees /Volumes/Oryn cleanly
if [[ -d "/Volumes/Oryn" ]]; then
  /usr/bin/hdiutil detach "/Volumes/Oryn" -force -quiet || true
fi

if /usr/bin/hdiutil attach "$DMG_RW" -readwrite -noverify -noautoopen -quiet; then
  sleep 1
  /usr/bin/osascript <<'APPLESCRIPT'
tell application "Finder"
  tell disk "Oryn"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {220, 140, 940, 600}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 128
    set text size of viewOptions to 13
    set background picture of viewOptions to file ".background:background.png"
    set position of item "Oryn.app" of container window to {195, 255}
    set position of item "Applications" of container window to {525, 255}
    close
    open
    update without registering applications
    delay 2
  end tell
end tell
APPLESCRIPT
  sync
  /usr/bin/hdiutil detach "/Volumes/Oryn" -quiet || /usr/bin/hdiutil detach "/Volumes/Oryn" -force -quiet || true
fi

/usr/bin/hdiutil convert \
  "$DMG_RW" \
  -format UDZO \
  -imagekey zlib-level=9 \
  -ov \
  -o "$DMG_PATH" >/dev/null

rm -rf "$DMG_STAGE" "$DMG_RW" "$DMG_MOUNT"

cp -f "$DMG_PATH" "$DIST_DIR/Oryn-${NEXT_VERSION}.dmg"
cp -f "$ZIP_PATH" "$DIST_DIR/Oryn-${NEXT_VERSION}.zip"

# 4. Sign release manifest (Ed25519 + SHA-256) and write latest.json + appcast.xml
node -e '
  const crypto = require("node:crypto");
  const fs = require("node:fs");

  const [version, buildStr, notes, baseUrl, zipPath, dmgPath, outDir] = process.argv.slice(1);
  const buildNumber = Number(buildStr);
  const keyFile = "App/ReleaseSigning.local.json";
  if (!fs.existsSync(keyFile)) {
    throw new Error("Missing App/ReleaseSigning.local.json signing key.");
  }
  const { privateKeyPem } = JSON.parse(fs.readFileSync(keyFile, "utf8"));

  const zipBytes = fs.readFileSync(zipPath);
  const dmgBytes = fs.readFileSync(dmgPath);
  const zipSha256 = crypto.createHash("sha256").update(zipBytes).digest("hex");
  const dmgSha256 = crypto.createHash("sha256").update(dmgBytes).digest("hex");

  const canonical = `${version}|${buildNumber}|${zipSha256}`;
  const signature = crypto.sign(null, Buffer.from(canonical, "utf8"), privateKeyPem).toString("base64");
  const publishedAt = new Date().toISOString();

  const manifest = {
    version,
    buildNumber,
    publishedAt,
    releaseNotes: notes,
    dmgURL: `${baseUrl}/download/mac`,
    zipURL: `${baseUrl}/releases/Oryn.zip`,
    sha256: zipSha256,
    dmgSha256,
    ed25519Signature: signature,
    fileSizeBytes: zipBytes.length,
    dmgSizeBytes: dmgBytes.length,
    minimumSystemVersion: "26.0"
  };

  fs.writeFileSync(`${outDir}/latest.json`, JSON.stringify(manifest, null, 2) + "\n");

  const esc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
  const appcast = `<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Oryn Changelog</title>
    <link>${esc(baseUrl)}/download</link>
    <description>Most recent updates to Oryn for macOS.</description>
    <language>en</language>
    <item>
      <title>Version ${esc(version)}</title>
      <pubDate>${new Date(publishedAt).toUTCString()}</pubDate>
      <description>${esc(notes)}</description>
      <sparkle:version>${buildNumber}</sparkle:version>
      <sparkle:shortVersionString>${esc(version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <enclosure url="${esc(baseUrl)}/releases/Oryn.zip" length="${zipBytes.length}" type="application/octet-stream" sparkle:edSignature="${esc(signature)}" />
    </item>
  </channel>
</rss>
`;
  fs.writeFileSync(`${outDir}/appcast.xml`, appcast);
  console.log(`==> Signed Manifest: v${version} (Build ${buildNumber}) | DMG ${(dmgBytes.length/1048576).toFixed(2)} MB | ZIP ${(zipBytes.length/1048576).toFixed(2)} MB`);
' "$NEXT_VERSION" "$NEXT_BUILD" "$RELEASE_NOTES" "$PUBLIC_BASE_URL" "$ZIP_PATH" "$DMG_PATH" "$RELEASES_PUBLIC_DIR"

if [[ "$DEPLOY" == "true" ]]; then
  echo "==> Deploying download portal, installer & OTA update feed to Cloudflare..."
  ./Backend/node_modules/.bin/wrangler deploy --config Backend/wrangler.jsonc
  echo ""
  echo "✅ Published Oryn v${NEXT_VERSION} (Build ${NEXT_BUILD})!"
  echo "🔗 Shareable Download Page: ${PUBLIC_BASE_URL}/download"
  echo "⬇️  Direct .DMG Link:       ${PUBLIC_BASE_URL}/download/mac"
  echo "🔄 Auto-Update Feed:        ${PUBLIC_BASE_URL}/v1/releases/latest"
fi
