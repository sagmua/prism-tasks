#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
mkdir -p .build
module_cache="$PWD/.build/modules"
export CLANG_MODULE_CACHE_PATH="$module_cache"
architecture="$(uname -m)"
/usr/bin/xcrun swiftc -module-cache-path "$module_cache" -swift-version 5 -target "$architecture-apple-macos14.0" \
    Sources/Models.swift Sources/TaskNotifications.swift Sources/GoogleAuth.swift Sources/GoogleTasksAPI.swift Sources/TaskStore.swift \
    Sources/CLIProtocol.swift Sources/CLISocket.swift CLI/Arguments.swift Tests/Checks.swift \
    -o .build/PrismChecks
.build/PrismChecks
