#!/usr/bin/env bash
# Publica una versión nueva de Spoof en la fuente de SideStore (repo spoof-dist).
#
# Uso:
#   tools/release.sh            # sube el parche: 3.2.3 -> 3.2.4
#   tools/release.sh 3.3.0      # versión concreta
#
# Pasos:
#   1. Sube MARKETING_VERSION y CURRENT_PROJECT_VERSION en project.xcproj.
#   2. Compila con tools/build_ipa.sh y comprueba la versión dentro del IPA.
#   3. Commit (y tag local vX.Y.Z) en ~/spoof.
#   4. Copia el IPA a spoof-dist/Spoof.ipa.
#   5. Crea la release vX.Y.Z en GitHub con el IPA.
#   6. Actualiza apps.json (versión, build, fecha, tamaño exacto, sha256,
#      downloadURL y permisos declarados) y comprueba que el asset descarga.
#   7. Commit y push en spoof-dist.
#
# SideStore (VerifyAppOperation) rechaza la instalación si no coinciden con el
# IPA: version, buildVersion, size o sha256, o si el IPA tiene permisos de
# privacidad o entitlements que apps.json no declara. Por eso todo se calcula
# aquí a partir del IPA compilado.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/spoof-dist"
PROJ="$ROOT/StikDebug.xcodeproj/project.xcproj"
APPS_JSON="$DIST/apps.json"
IPA_NAME="Spoof.ipa"
MIN_OS="17.4"

die() { echo "!! $*" >&2; exit 1; }

# ---------- Comprobaciones previas ----------
command -v gh >/dev/null || die "Falta gh (brew install gh)."
gh auth status >/dev/null 2>&1 || die "gh no tiene sesión iniciada (gh auth login)."
[[ -d "$DIST/.git" ]] || die "No existe el repo $DIST."
[[ -f "$APPS_JSON" ]] || die "No existe $APPS_JSON."

REPO="$(git -C "$DIST" remote get-url origin | sed -E 's#^.*github\.com[:/]##; s#\.git$##')"
[[ "$REPO" == */* ]] || die "No se pudo leer el repo de GitHub de spoof-dist."

[[ -z "$(git -C "$ROOT" status --porcelain)" ]] || die "~/spoof tiene cambios sin commit. Haz commit antes de publicar."
[[ -z "$(git -C "$DIST" status --porcelain)" ]] || die "spoof-dist tiene cambios sin commit."

# La app y sus extensiones llevan la misma versión: todas deben coincidir.
read_setting() {
  local key="$1" values
  values="$(grep -oE "\"$key\": \"[^\"]+\"" "$PROJ" | cut -d'"' -f4 | sort -u)"
  [[ -n "$values" ]] || die "$key no aparece en project.xcproj."
  [[ "$(wc -l <<< "$values" | tr -d ' ')" == "1" ]] || die "$key tiene valores distintos en project.xcproj: $(tr '\n' ' ' <<< "$values")"
  echo "$values"
}

CUR_VER="$(read_setting MARKETING_VERSION)"
CUR_BUILD="$(read_setting CURRENT_PROJECT_VERSION)"

if [[ $# -ge 1 ]]; then
  NEW_VER="$1"
else
  IFS=. read -r MA MI PA <<< "$CUR_VER"
  NEW_VER="${MA}.${MI:-0}.$(( ${PA:-0} + 1 ))"
fi
[[ "$NEW_VER" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || die "Versión no válida: $NEW_VER"
[[ "$NEW_VER" != "$CUR_VER" ]] || die "La versión nueva es igual a la actual ($CUR_VER)."
NEW_BUILD=$(( CUR_BUILD + 1 ))
TAG="v$NEW_VER"

if gh release view "$TAG" -R "$REPO" >/dev/null 2>&1; then
  die "Ya existe la release $TAG en $REPO."
fi

echo "==> $CUR_VER ($CUR_BUILD)  ->  $NEW_VER ($NEW_BUILD)   [$REPO]"

# ---------- 1. Subir versión ----------
sed -i '' \
  -e "s/\"MARKETING_VERSION\": \"$CUR_VER\"/\"MARKETING_VERSION\": \"$NEW_VER\"/" \
  -e "s/\"CURRENT_PROJECT_VERSION\": \"$CUR_BUILD\"/\"CURRENT_PROJECT_VERSION\": \"$NEW_BUILD\"/" \
  "$PROJ"

# ---------- 2. Compilar ----------
if ! "$ROOT/tools/build_ipa.sh"; then
  git -C "$ROOT" checkout -- "$PROJ"
  die "La compilación ha fallado; versión restaurada a $CUR_VER ($CUR_BUILD)."
fi

BUILT_IPA="$(ls -t "$ROOT"/build/*.ipa | head -1)"
INFO_TMP="$(mktemp)"
# Solo el Info.plist de la app (en unzip, * también casaría con los de PlugIns/).
MAIN_INFO="$(unzip -Z1 "$BUILT_IPA" | grep -E '^Payload/[^/]+\.app/Info\.plist$' | head -1)"
unzip -p "$BUILT_IPA" "$MAIN_INFO" > "$INFO_TMP"
IPA_VER="$(plutil -extract CFBundleShortVersionString raw -o - "$INFO_TMP")"
IPA_BUILD="$(plutil -extract CFBundleVersion raw -o - "$INFO_TMP")"
IPA_BUNDLE="$(plutil -extract CFBundleIdentifier raw -o - "$INFO_TMP")"
[[ "$IPA_VER" == "$NEW_VER" && "$IPA_BUILD" == "$NEW_BUILD" ]] || {
  git -C "$ROOT" checkout -- "$PROJ"
  die "El IPA dice $IPA_VER ($IPA_BUILD), se esperaba $NEW_VER ($NEW_BUILD)."
}

# Permisos de privacidad declarados en el Info.plist (claves NS…UsageDescription).
PRIVACY_JSON="$(plutil -convert json -o - "$INFO_TMP" | python3 -I -c '
import json, re, sys
info = json.load(sys.stdin)
keys = {k: v for k, v in info.items() if re.fullmatch(r"NS\w+UsageDescription", k)}
print(json.dumps(keys, ensure_ascii=False))
')"
rm -f "$INFO_TMP"

# Entitlements de la app y de sus extensiones (SideStore los compara todos con
# apps.json; application-identifier y team-identifier los ignora).
APP_DIR_TMP="$(mktemp -d)"
unzip -q "$BUILT_IPA" -d "$APP_DIR_TMP"
APP_BIN="$(find "$APP_DIR_TMP/Payload" -maxdepth 1 -name '*.app' | head -1)"
ENT_JSON="$( { codesign -d --entitlements :- "$APP_BIN" 2>/dev/null || true; printf '\0'
  for appex in "$APP_BIN"/PlugIns/*.appex; do
    [[ -d "$appex" ]] && { codesign -d --entitlements :- "$appex" 2>/dev/null || true; printf '\0'; }
  done; } | python3 -I -c '
import json, plistlib, sys
ignored = {"application-identifier", "com.apple.developer.team-identifier"}
ents = set()
for chunk in sys.stdin.buffer.read().split(b"\0"):
    if not chunk.strip():
        continue
    try:
        ents.update(plistlib.loads(chunk).keys())
    except Exception:
        pass
print(json.dumps(sorted(ents - ignored)))
')"
rm -rf "$APP_DIR_TMP"

# ---------- 3. Commit y tag en ~/spoof ----------
git -C "$ROOT" add "$PROJ"
git -C "$ROOT" commit -q -F - <<EOF
Versión $NEW_VER (build $NEW_BUILD)

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
EOF
PREV_TAG="$(git -C "$ROOT" describe --tags --match 'v*' --abbrev=0 HEAD~1 2>/dev/null || true)"
git -C "$ROOT" tag "$TAG"

if [[ -n "$PREV_TAG" ]]; then
  NOTES="$(git -C "$ROOT" log "$PREV_TAG"..HEAD~1 --format='- %s' | grep -v '^- Versión ' || true)"
else
  NOTES="$(git -C "$ROOT" log -8 HEAD~1 --format='- %s' | grep -v '^- Versión ' || true)"
fi
[[ -n "$NOTES" ]] || NOTES="- Mantenimiento"

# ---------- 4. Copiar IPA ----------
cp "$BUILT_IPA" "$DIST/$IPA_NAME"
SIZE="$(stat -f%z "$DIST/$IPA_NAME")"
SHA256="$(shasum -a 256 "$DIST/$IPA_NAME" | cut -d' ' -f1)"
DOWNLOAD_URL="https://github.com/$REPO/releases/download/$TAG/$IPA_NAME"

# ---------- 5. Release en GitHub ----------
echo "==> Creando release $TAG…"
gh release create "$TAG" "$DIST/$IPA_NAME" -R "$REPO" \
  --title "Spoof $NEW_VER" \
  --notes "$(printf 'Spoof %s (build %s)\n\n%s\n' "$NEW_VER" "$NEW_BUILD" "$NOTES")"

# ---------- 6. apps.json ----------
TODAY="$(date +%Y-%m-%d)"
NOTES="$NOTES" python3 -I - "$APPS_JSON" "$IPA_BUNDLE" "$NEW_VER" "$NEW_BUILD" "$TODAY" \
  "$SIZE" "$SHA256" "$DOWNLOAD_URL" "$MIN_OS" "$PRIVACY_JSON" "$ENT_JSON" <<'PY'
import json, os, sys
(path, bundle, ver, build, date, size, sha, url, min_os, privacy, ents) = sys.argv[1:12]
privacy, ents = json.loads(privacy), json.loads(ents)
with open(path) as f:
    src = json.load(f)
apps = src.setdefault("apps", [])
app = next((a for a in apps if a.get("bundleIdentifier") == bundle), None)
if app is None:
    app = {"name": "Spoof", "bundleIdentifier": bundle, "developerName": "Spoof"}
    apps.append(app)

entry = {
    "version": ver,
    "buildVersion": build,
    "date": date,
    "size": int(size),
    "sha256": sha,
    "downloadURL": url,
    "minOSVersion": min_os,
    "localizedDescription": os.environ.get("NOTES", ""),
}
old = [v for v in app.get("versions", []) if v.get("version") != ver]
app["versions"] = [entry] + old[:4]          # se guardan las 5 últimas
# Campos antiguos de nivel superior (formato clásico de AltStore).
app.update({"version": ver, "versionDate": date, "size": int(size), "downloadURL": url})
app["appPermissions"] = {"entitlements": ents, "privacy": privacy}

with open(path, "w") as f:
    json.dump(src, f, indent=2, ensure_ascii=False)
    f.write("\n")
PY

# Comprobar que el asset publicado descarga y pesa lo mismo.
echo "==> Comprobando la descarga…"
REMOTE_SIZE=""
for _ in 1 2 3 4 5 6; do
  REMOTE_SIZE="$(curl -sIL "$DOWNLOAD_URL" | awk 'tolower($1)=="content-length:"{v=$2} END{gsub("\r","",v); print v}')"
  [[ "$REMOTE_SIZE" == "$SIZE" ]] && break
  sleep 5
done
[[ "$REMOTE_SIZE" == "$SIZE" ]] || die "El asset publicado mide '$REMOTE_SIZE' bytes y el local $SIZE. apps.json NO se ha subido."

# ---------- 7. Commit y push en spoof-dist ----------
git -C "$DIST" add apps.json "$IPA_NAME"
git -C "$DIST" commit -q -m "Spoof $NEW_VER (build $NEW_BUILD)"
git -C "$DIST" push -q origin HEAD

BRANCH="$(git -C "$DIST" rev-parse --abbrev-ref HEAD)"
echo
echo "==> Publicado Spoof $NEW_VER (build $NEW_BUILD)"
echo "    Release: https://github.com/$REPO/releases/tag/$TAG"
echo "    Fuente:  https://raw.githubusercontent.com/$REPO/$BRANCH/apps.json"
echo "    Tamaño:  $SIZE bytes   sha256: $SHA256"
