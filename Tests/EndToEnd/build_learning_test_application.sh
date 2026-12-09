#!/bin/zsh
# Builds the app's binary with its diagnostics and wraps it in "Local Dictation Learning Test.app" under DIRECTORY.
# The bundle has its own identifier, com.exgota.LocalDictation.LearningTest. Nothing is installed, and the installed
# app, its settings and its permissions are not touched.
# Usage: build_learning_test_application.sh DIRECTORY
set -euo pipefail
directory="${1:?usage: build_learning_test_application.sh DIRECTORY}"
cd "${0:A:h}/../.."
swift build -c release -Xswiftc -DMOON_DIAGNOSTICS --product LocalDictation
application="$directory/Local Dictation Learning Test.app"
mkdir -p "$application/Contents/MacOS" "$application/Contents/Frameworks" "$application/Contents/Resources"
cp .build/release/LocalDictation "$application/Contents/MacOS/LocalDictation"
rsync -a .build/release/Sparkle.framework "$application/Contents/Frameworks/"
rsync -a .build/release/LocalDictation_MoonRendering.bundle "$application/Contents/Resources/"
python3 Tools/package_hex_cleanup.py "$application/Contents"
cp Packaging/Info.plist "$application/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.exgota.LocalDictation.LearningTest" \
  -c "Set :CFBundleName Local Dictation Learning Test" "$application/Contents/Info.plist"
codesign --force --deep --sign - "$application"
echo "$application"
