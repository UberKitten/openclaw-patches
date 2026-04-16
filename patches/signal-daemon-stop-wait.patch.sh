#!/bin/bash
# signal-daemon-stop-wait.patch.sh
# ═══════════════════════════════════════════════════════════════════
#
# WHAT: Makes signal-cli daemon stop() wait for the process to exit
#       instead of fire-and-forget SIGTERM.
#
# WHY:  Without this, SIGUSR1 gateway restarts (and launchd restarts)
#       leave orphaned signal-cli processes. The new gateway instance
#       then can't bind the JSON-RPC HTTP port or gets lock conflicts
#       on the signal-cli data directory. This causes "Failed to send
#       message" errors and duplicate daemon processes.
#
# WHERE: extensions/signal/src/daemon.ts — the spawnSignalDaemon()
#        return object's stop() method. This is the ONLY place where
#        signal-cli is stopped. The original is a sync fire-and-forget;
#        we make it async with a 5s timeout + SIGKILL fallback.
#
# UPSTREAM: https://github.com/openclaw/openclaw/issues/5421
#           (closed as stale, never fixed upstream)
#
# HISTORY:
#   2026-02-21  Created as dist patch (string replacement on compiled JS)
#   2026-04-16  Ported to TypeScript source patch
#
# LESSONS:
#   - The original dist patch was fragile: indentation/whitespace changes
#     in the compiled output would break it silently.
#   - The source version is much more resilient — the function signature
#     and structure haven't changed across many releases.
#   - The stop() return type changes from void to Promise<void>, but
#     callers already `await` it or don't care, so this is safe.
#
# ═══════════════════════════════════════════════════════════════════

set -euo pipefail

OPENCLAW_DIR="${1:?Usage: $0 <openclaw-dir> [--check|--revert]}"
ACTION="${2:-apply}"
FILE="$OPENCLAW_DIR/extensions/signal/src/daemon.ts"
MARKER="nyan-patch: signal-cli-stop-wait"

if [[ ! -f "$FILE" ]]; then
  echo "⚠️  signal-daemon-stop-wait: file not found ($FILE)"
  exit 0
fi

# --- Check ---
if [[ "$ACTION" == "--check" ]]; then
  if grep -q "$MARKER" "$FILE" 2>/dev/null; then
    echo "✅ signal-daemon-stop-wait: applied"
    exit 0
  else
    echo "✗  signal-daemon-stop-wait: NOT applied"
    exit 1
  fi
fi

# --- Already applied? ---
if grep -q "$MARKER" "$FILE" 2>/dev/null; then
  if [[ "$ACTION" == "--revert" ]]; then
    python3 - "$FILE" << 'REVERT_PY'
import sys
file_path = sys.argv[1]
with open(file_path, 'r') as f:
    content = f.read()

patched = """    stop: async () => {
      /* nyan-patch: signal-cli-stop-wait */
      if (!child.killed && !exited) {
        child.kill("SIGTERM");
        await new Promise<void>((resolve) => {
          const timeout = setTimeout(() => {
            try { child.kill("SIGKILL"); } catch {}
            resolve();
          }, 5000);
          child.on("exit", () => { clearTimeout(timeout); resolve(); });
          if (child.exitCode !== null) { clearTimeout(timeout); resolve(); }
        });
      }
    },"""

original = """    stop: () => {
      if (!child.killed && !exited) {
        child.kill("SIGTERM");
      }
    },"""

if patched not in content:
    print("⚠️  signal-daemon-stop-wait: patch block not found for revert")
    sys.exit(1)
content = content.replace(patched, original)
with open(file_path, 'w') as f:
    f.write(content)
print("↩️  signal-daemon-stop-wait: reverted")
REVERT_PY
    exit $?
  fi
  echo "⏭️  signal-daemon-stop-wait: already applied"
  exit 0
fi

# --- Revert on clean source = no-op ---
if [[ "$ACTION" == "--revert" ]]; then
  echo "⏭️  signal-daemon-stop-wait: not applied, nothing to revert"
  exit 0
fi

# --- Apply ---
python3 - "$FILE" << 'APPLY_PY'
import sys
file_path = sys.argv[1]
with open(file_path, 'r') as f:
    content = f.read()

original = """    stop: () => {
      if (!child.killed && !exited) {
        child.kill("SIGTERM");
      }
    },"""

patched = """    stop: async () => {
      /* nyan-patch: signal-cli-stop-wait */
      if (!child.killed && !exited) {
        child.kill("SIGTERM");
        await new Promise<void>((resolve) => {
          const timeout = setTimeout(() => {
            try { child.kill("SIGKILL"); } catch {}
            resolve();
          }, 5000);
          child.on("exit", () => { clearTimeout(timeout); resolve(); });
          if (child.exitCode !== null) { clearTimeout(timeout); resolve(); }
        });
      }
    },"""

if original not in content:
    print("❌ signal-daemon-stop-wait: anchor not found (code changed upstream?)")
    sys.exit(1)

content = content.replace(original, patched)
with open(file_path, 'w') as f:
    f.write(content)
print("✅ signal-daemon-stop-wait: applied")
APPLY_PY
