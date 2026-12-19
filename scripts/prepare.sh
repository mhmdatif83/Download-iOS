#!/bin/bash
# Gets everything the Xcode project needs that is not kept in the repository:
# Python for iOS, yt-dlp, the 1024px icon, and the project file itself.
# Runs on macOS (the cloud build, or a Mac).
set -euo pipefail
cd "$(dirname "$0")/.."

PYTHON_TAG="${PYTHON_TAG:-3.14-b15}"
PYTHON_SERIES="${PYTHON_SERIES:-3.14}"

if [ ! -d Python.xcframework ]; then
  echo "Downloading Python ${PYTHON_TAG} for iOS"
  curl -fsSL -o python-ios.tar.gz \
    "https://github.com/beeware/Python-Apple-support/releases/download/${PYTHON_TAG}/Python-${PYTHON_SERIES}-iOS-support.${PYTHON_TAG#*-}.tar.gz"
  tar -xzf python-ios.tar.gz Python.xcframework
  rm python-ios.tar.gz
fi

# yt-dlp and its YouTube challenge solver are pure Python, so the same files
# serve the iPhone and the simulator. The newest release is taken each build.
for dir in app_packages.iphoneos app_packages.iphonesimulator; do
  rm -rf "$dir"
  python3 -m pip install --quiet --disable-pip-version-check --no-compile --target "$dir" yt-dlp yt-dlp-ejs certifi
  rm -rf "$dir/bin"
done
python3 -c "import sys; sys.path.insert(0, 'app_packages.iphoneos'); import yt_dlp; print('yt-dlp', yt_dlp.version.__version__)"

ICONSET=Resources/Assets.xcassets/AppIcon.appiconset
if [ -f "$ICONSET/icon-512.png" ]; then
  sips -z 1024 1024 "$ICONSET/icon-512.png" --out "$ICONSET/icon.png" >/dev/null
  rm "$ICONSET/icon-512.png"
fi

command -v xcodegen >/dev/null || brew install xcodegen
xcodegen generate
xcodebuild -version
