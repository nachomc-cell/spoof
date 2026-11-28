#!/usr/bin/env bash
# Compila y ejecuta la prueba del núcleo de movimiento en el Mac.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d)/test_motion"
# Solo los archivos de cálculo puro (RoutePlayer depende de la app).
M="$ROOT/StikDebug/Services/Motion"
xcrun swiftc -O -parse-as-library -o "$OUT" \
  "$M/TransportProfile.swift" "$M/SpeedPlanner.swift" "$M/MotionPlan.swift" \
  "$ROOT/tools/test_motion.swift"
"$OUT"
