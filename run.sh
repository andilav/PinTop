#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
pkill -f "PinTop.app/Contents/MacOS/PinTop" 2>/dev/null || true
sleep 0.5
open "build/PinTop.app"
