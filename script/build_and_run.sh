#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scheme='VoxelOctreeBaker'
name='Voxel Octree Baker'
mode=${1:-run}
case "$mode" in
  run|--verify|--debug|--logs|--telemetry|--build) ;;
  *) echo "usage: $0 [--build|--verify|--debug|--logs|--telemetry]" >&2; exit 2 ;;
esac
configuration=${SVO_CONFIGURATION:-Debug}
case "$configuration" in
  Debug|Release) ;;
  *) echo 'SVO_CONFIGURATION must be Debug or Release.' >&2; exit 2 ;;
esac
xcodebuild -project "$scheme.xcodeproj" -scheme "$scheme" -configuration "$configuration" -destination 'platform=macOS,arch=arm64' -derivedDataPath "$PWD/build" -jobs 2 -quiet build
app="$PWD/build/Build/Products/$configuration/$name.app"
case "$mode" in
  --build) echo "$app" ;;
  --debug) exec lldb "$app/Contents/MacOS/$name" ;;
  --verify) exec ./script/test.sh ;;
  --logs|--telemetry)
    open "$app"
    exec /usr/bin/log stream --level info --predicate "process == '$name'" ;;
  *) open "$app" ;;
esac
