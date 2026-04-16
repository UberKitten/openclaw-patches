#!/bin/bash
# apply-source-patches.sh — Apply all local source patches to OpenClaw
#
# This is the orchestrator. Individual patches live in patches/*.patch.sh
# and are self-documenting (rationale, history, lessons learned).
#
# Each patch script follows the same interface:
#   patch.sh <openclaw-dir>             # apply
#   patch.sh <openclaw-dir> --check     # check if applied
#   patch.sh <openclaw-dir> --revert    # revert
#
# Usage:
#   apply-source-patches.sh              # apply all patches
#   apply-source-patches.sh --check      # check which patches are applied
#   apply-source-patches.sh --revert     # revert all patches
#
# Patches are applied to TypeScript source BEFORE `pnpm build`.

set -euo pipefail

OPENCLAW_DIR="$HOME/openclaw-dev"
ACTION=""

for arg in "$@"; do
  case "$arg" in
    --check)  ACTION="--check" ;;
    --revert) ACTION="--revert" ;;
    -*)       ;; # ignore other flags
    *)        OPENCLAW_DIR="$arg" ;; # positional = install dir
  esac
done

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PATCHES_DIR="$SCRIPT_DIR/patches"

if [[ ! -d "$PATCHES_DIR" ]]; then
  echo "No patches directory at $PATCHES_DIR"
  exit 0
fi

echo "OpenClaw source patches ($OPENCLAW_DIR)"
echo "---"

applied=0
skipped=0
failed=0

shopt -s nullglob
patches=("$PATCHES_DIR"/*.patch.sh)
shopt -u nullglob

if [[ ${#patches[@]} -eq 0 ]]; then
  echo "No patches found in $PATCHES_DIR"
  exit 0
fi

for patch in "${patches[@]}"; do
  name=$(basename "$patch" .patch.sh)
  if bash "$patch" "$OPENCLAW_DIR" "$ACTION"; then
    if [[ "$ACTION" == "--check" ]]; then
      applied=$((applied + 1))
    elif [[ -z "$ACTION" ]]; then
      # apply mode — check output to distinguish applied vs skipped
      applied=$((applied + 1))
    fi
  else
    failed=$((failed + 1))
  fi
done

echo "---"
if [[ "$ACTION" == "--check" ]]; then
  if [[ $failed -gt 0 ]]; then
    echo "$failed patch(es) not applied"
    exit 1
  else
    echo "All patches applied"
  fi
elif [[ "$ACTION" == "--revert" ]]; then
  echo "Revert complete"
else
  if [[ $failed -gt 0 ]]; then
    echo "⚠️  $failed patch(es) failed"
    exit 1
  else
    echo "All patches applied successfully"
  fi
fi
