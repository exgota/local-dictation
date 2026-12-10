#!/bin/zsh
# Builds "Local Dictation.app" into ./dist and installs it to ~/Applications, replacing any installed copy.
# Signs with the "Local Dictation Development" identity, so that macOS privacy grants survive rebuilds and updates.
# Without that identity the script stops, unless --ad-hoc asks for an ad hoc signature for a local build.
# --release builds the copy to publish: it signs only with the certificate every published release carries, builds the
# package versions pinned in Package.resolved, and leaves the bundle in ./dist without installing it.
set -euo pipefail
cd "${0:A:h}"
release_certificate=08C3908B94C45A28C421181CAD0B367880EBCE86
allows_ad_hoc_signature=false
builds_release=false
for argument in "$@"; do
  case "$argument" in
    --ad-hoc) allows_ad_hoc_signature=true ;;
    --release) builds_release=true ;;
    *) print -u2 "Unknown option: $argument"; exit 2 ;;
  esac
done
if [[ "$builds_release" == true && "$allows_ad_hoc_signature" == true ]]; then
  print -u2 "--release and --ad-hoc cannot be combined: a release must keep the published certificate."
  exit 2
fi
if [[ "$builds_release" == true ]]; then
  identity=$(security find-identity -p codesigning |
    awk -v certificate="$release_certificate" '$2 == certificate {print $2; exit}')
  if [[ -z "$identity" ]]; then
    print -u2 "The release certificate $release_certificate was not found, so nothing was built."
    print -u2 "Every published release carries it, and another certificate would reset users' privacy grants."
    print -u2 "Run in the logged-in desktop session; SSH sessions cannot see the login keychain."
    exit 1
  fi
  swift build -c release --disable-automatic-resolution --product LocalDictation
else
  identity=$(security find-identity -p codesigning | awk '/"Local Dictation Development"/ {print $2; exit}')
  if [[ -z "$identity" && "$allows_ad_hoc_signature" == false ]]; then
    print -u2 'The "Local Dictation Development" signing identity was not found, so nothing was built.'
    print -u2 "A release must be signed with it (BUILD.md, Signing identity). SSH sessions cannot see it."
    print -u2 "For a local build signed ad hoc, run: ./build_application.sh --ad-hoc"
    exit 1
  fi
  swift build -c release --product LocalDictation
fi
xcrun -sdk macosx metal -fno-fast-math -mmacosx-version-min=27.0 -c Sources/MoonRendering/Resources/Moon.metal -o .build/release/Moon.air
xcrun -sdk macosx metallib .build/release/Moon.air -o .build/release/Moon.metallib
xcrun -sdk macosx metal -fno-fast-math -mmacosx-version-min=27.0 -c Sources/MoonRendering/Resources/IndicatorIcons.metal -o .build/release/IndicatorIcons.air
xcrun -sdk macosx metallib .build/release/IndicatorIcons.air -o .build/release/IndicatorIcons.metallib
application="dist/Local Dictation.app"
rm -rf "$application"
mkdir -p "$application/Contents/MacOS" "$application/Contents/Resources/Cues" "$application/Contents/Frameworks"
cp .build/release/LocalDictation "$application/Contents/MacOS/LocalDictation"
cp -R .build/release/LocalDictation_MoonRendering.bundle "$application/Contents/Resources/"
cp .build/release/Moon.metallib .build/release/IndicatorIcons.metallib "$application/Contents/Resources/"
ditto .build/release/Sparkle.framework "$application/Contents/Frameworks/Sparkle.framework"
cp .build/artifacts/sparkle/Sparkle/LICENSE "$application/Contents/Resources/Sparkle-LICENSE"
cp Packaging/Info.plist "$application/Contents/Info.plist"
cp LICENSE Packaging/NOTICE Packaging/CC-BY-4.0-LICENSE Packaging/FluidAudio-LICENSE "$application/Contents/Resources/"
# Compiles the Icon Composer icon into Assets.car (the system's layered icon) and AppIcon.icns (older readers).
icon_information=$(mktemp -d)
xcrun actool Packaging/AppIcon.icon --compile "$application/Contents/Resources" --platform macosx \
  --minimum-deployment-target 27.0 --app-icon AppIcon --output-partial-info-plist "$icon_information/Info.plist" \
  --errors --warnings --output-format human-readable-text > "$icon_information/actool.log" ||
  { cat "$icon_information/actool.log"; exit 1; }
rm -rf "$icon_information"
cp Packaging/Cues/Start.wav Packaging/Cues/Stop.wav "$application/Contents/Resources/Cues/"
python3 Tools/package_hex_cleanup.py "$application/Contents" --sign-identity "${identity:--}"
# Sparkle includes its installer, updater application, and XPC services inside the framework.
framework="$application/Contents/Frameworks/Sparkle.framework"
for service in "$framework"/Versions/B/XPCServices/*.xpc; do
  codesign --force --options runtime --timestamp=none --preserve-metadata=entitlements \
    --sign "${identity:--}" "$service"
done
codesign --force --options runtime --timestamp=none --sign "${identity:--}" "$framework/Versions/B/Autoupdate"
codesign --force --options runtime --timestamp=none --sign "${identity:--}" "$framework/Versions/B/Updater.app"
codesign --force --options runtime --timestamp=none --sign "${identity:--}" "$framework"
codesign --force --options runtime --timestamp=none --entitlements Packaging/LocalDictation.entitlements \
  --sign "${identity:--}" "$application"
codesign --verify --deep --strict "$application"
if [[ "$builds_release" == true ]]; then
  echo "Built $application for release (signed with $identity). Nothing was installed."
  exit 0
fi
installed="$HOME/Applications/Local Dictation.app"
mkdir -p "$HOME/Applications"
rm -rf "$installed"
cp -R "$application" "$installed"
echo "Installed $installed (signed with ${identity:-ad hoc identity})"
