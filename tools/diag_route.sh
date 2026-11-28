#!/usr/bin/env bash
# Diagnóstico de la planificación de una ruta real en el Mac (MapKit + OSM).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
M="$ROOT/StikDebug/Services/Motion"
OUT="$(mktemp -d)/diag_route"
xcrun swiftc -O -parse-as-library -o "$OUT" \
  "$M/TransportProfile.swift" "$M/SpeedPlanner.swift" "$M/MotionPlan.swift" "$M/SpeedLimitService.swift" \
  "$ROOT/tools/diag_route.swift"
"$OUT" "$@"
