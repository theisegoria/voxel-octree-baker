#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scheme="$(awk '/^name: /{print $2;exit}' project.yml)"
name="$(awk -F '"' '/let name =/{print $2;exit}' Sources/Kit/Studio.swift)"
cli="$(awk -F '"' '/let cli =/{print $2;exit}' Sources/Kit/Studio.swift)"
ext="$(awk -F '"' '/let projectExtension =/{print $2;exit}' Sources/Kit/Studio.swift)"
derived="$PWD/build"
configuration=${SVO_CONFIGURATION:-Debug}
case "$configuration" in
    Debug|Release) ;;
    *) echo 'SVO_CONFIGURATION must be Debug or Release.' >&2; exit 2 ;;
esac
product="$derived/Build/Products/$configuration"
sample="$PWD/Examples/Sample.$ext"
app="$product/$name.app"
mkdir -p "$derived"
work="$(mktemp -d "$derived/verify-xcode.XXXXXXXX")"
common=(-project "$scheme.xcodeproj" -configuration "$configuration" -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" -jobs 2)
xcodebuild "${common[@]}" -scheme "${scheme}Tests" -parallel-testing-enabled NO ENABLE_TESTABILITY=YES test
xcodebuild "${common[@]}" -scheme "${scheme}CLI" -quiet build
mkdir "$work/cwd"
(cd "$work/cwd" && "$product/$cli" --help)
if [[ -n "$(ls -A "$work/cwd")" ]]; then
    echo "The standalone CLI left unexpected files in its working directory." >&2
    exit 1
fi
"$product/$cli" inspect "$sample" > "$work/standalone.json"
xcodebuild "${common[@]}" -scheme "$scheme" -quiet build
test -s "$app/Contents/Resources/default.metallib"
test -s "$app/Contents/Resources/Assets.car"
codesign --verify --strict --deep "$app"
"$app/Contents/MacOS/$cli" inspect "$sample" > "$work/embedded.json"
cmp "$work/standalone.json" "$work/embedded.json"
echo "Verified $scheme tests, app, embedded tool and standalone command."
