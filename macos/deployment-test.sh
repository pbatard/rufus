#!/bin/bash
set -eu
cd "$(dirname "$0")"
if [ ! -x wimlib-imagex ]; then cp wimlib-1.14.5/wimlib-imagex .; fi
swiftc -module-cache-path "$PWD/modules" Engine.swift Options.swift Media.swift Deployment.swift DeploymentTest.swift -o DeploymentTest
./DeploymentTest
