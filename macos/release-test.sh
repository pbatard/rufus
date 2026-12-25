#!/bin/bash
set -eu
cd "$(dirname "$0")"
swiftc -module-cache-path "$PWD/modules" Engine.swift Options.swift Media.swift Deployment.swift Catalog.swift Update.swift ReleaseTest.swift -o ReleaseTest
./ReleaseTest "$@"
