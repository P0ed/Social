#!/bin/zsh
set -eu
cd "${0:A:h:h}"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache"
swift test --disable-sandbox --cache-path .build/package-cache --config-path .build/config --security-path .build/security
xcodebuild -project Social.xcodeproj -scheme Social -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/Xcode -clonedSourcePackagesDirPath .build/XcodePackages CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Social.xcodeproj -scheme SocialServer -destination 'platform=macOS' -derivedDataPath .build/Xcode -clonedSourcePackagesDirPath .build/XcodePackages CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Social.xcodeproj -scheme Social -destination 'platform=macOS,variant=Designed for iPad' -derivedDataPath .build/Xcode -clonedSourcePackagesDirPath .build/XcodePackages CODE_SIGNING_ALLOWED=NO build
