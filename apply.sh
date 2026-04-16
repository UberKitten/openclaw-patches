#!/bin/bash
# Apply local patches to the npm-installed OpenClaw
set -e

# Find install dir: look for openclaw.mjs path in the shim
OC_SHIM="$(which openclaw)"
OC_BASE="$(dirname "$OC_SHIM")"
# The shim references openclaw.mjs with a path relative to $basedir or absolute
INSTALL_DIR=$(grep 'openclaw.mjs' "$OC_SHIM" | head -1 | sed 's|.*"\(.*\)/openclaw.mjs".*|\1|' | sed "s|\\\$basedir|$OC_BASE|g")
# If still relative, resolve it
if [[ "$INSTALL_DIR" != /* ]]; then
  INSTALL_DIR="$OC_BASE/$INSTALL_DIR"
fi

if [ -z "$INSTALL_DIR" ] || [ ! -d "$INSTALL_DIR" ]; then
  echo "❌ OpenClaw install not found"
  echo "   Tried: $INSTALL_DIR"
  exit 1
fi

echo "📦 OpenClaw at: $INSTALL_DIR"
PATCHES_DIR="$(cd "$(dirname "$0")" && pwd)"

failed=0

# Apply .patch files (traditional diff patches)
shopt -s nullglob
patches=("$PATCHES_DIR"/*.patch)
shopt -u nullglob

for p in "${patches[@]}"; do
  name=$(basename "$p")
  echo -n "Applying $name... "
  if patch -d "$INSTALL_DIR" -p1 --forward --silent < "$p" 2>/dev/null; then
    echo "✅"
  elif patch -d "$INSTALL_DIR" -p1 --forward --dry-run --silent < "$p" 2>/dev/null; then
    echo "⏭️  already applied"
  else
    echo "❌ FAILED (needs rebasing)"
    failed=$((failed + 1))
  fi
done

# Apply .sh patches (script-based, receive install dir as $1)
shopt -s nullglob
scripts=("$PATCHES_DIR"/*.sh)
shopt -u nullglob

for s in "${scripts[@]}"; do
  name=$(basename "$s")
  [ "$name" = "apply.sh" ] && continue  # skip ourselves
  echo -n "Applying $name... "
  if bash "$s" "$INSTALL_DIR"; then
    :  # output handled by script
  else
    echo "❌ FAILED"
    failed=$((failed + 1))
  fi
done

if [ $failed -gt 0 ]; then
  echo "⚠️  $failed patch(es) failed — check and rebase them"
  exit 1
fi

echo "✅ All patches applied"
