#!/usr/bin/env bash
# Compila y ejecuta la prueba del núcleo de movimiento en el Mac.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d)/test_motion"
xcrun swiftc -O -parse-as-library -o "$OUT" \
  "$ROOT"/StikDebug/Services/Motion/*.swift "$ROOT/tools/test_motion.swift"
"$OUT"
