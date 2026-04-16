#!/bin/bash
# Patch: signal-cli daemon stop() should wait for process exit
# Issue: https://github.com/openclaw/openclaw/issues/5421
# Without this, SIGUSR1 restarts leave orphaned signal-cli processes,
# and the new instance can't bind the HTTP port or gets lock conflicts.
#
# Replaces the fire-and-forget stop() with an async version that waits
# up to 5s for signal-cli to exit, then SIGKILL if needed.

set -e

TARGET="$1"
if [ -z "$TARGET" ]; then
  echo "Usage: $0 <openclaw-install-dir>"
  exit 1
fi

# Find ALL files containing the signal daemon (bundled code is duplicated across chunks)
DAEMON_FILES=$(grep -rl 'function spawnSignalDaemon' "$TARGET/dist/"*.js 2>/dev/null)

if [ -z "$DAEMON_FILES" ]; then
  echo "❌ Could not find spawnSignalDaemon in dist/*.js"
  exit 1
fi

# The original pattern (fire-and-forget):
#   stop: () => {
#     if (!child.killed) child.kill("SIGTERM");
#   }
#
# Replace with async wait version:
patched=0
skipped=0
failed=0

for DAEMON_FILE in $DAEMON_FILES; do
  fname=$(basename "$DAEMON_FILE")

  # Check if already patched
  if grep -q 'signal-cli-stop-wait-patch' "$DAEMON_FILE" 2>/dev/null; then
    skipped=$((skipped + 1))
    continue
  fi

  python3 -c "
import sys

with open('$DAEMON_FILE', 'r') as f:
    content = f.read()

old = '''stop: () => {
			if (!child.killed) child.kill(\"SIGTERM\");
		}'''

new = '''stop: async () => {
			if (!child.killed) {
				child.kill(\"SIGTERM\");
				await new Promise((resolve) => { /* signal-cli-stop-wait-patch */
					const timeout = setTimeout(() => { try { child.kill(\"SIGKILL\"); } catch {} resolve(); }, 5000);
					child.on(\"exit\", () => { clearTimeout(timeout); resolve(); });
					if (child.exitCode !== null) { clearTimeout(timeout); resolve(); }
				});
			}
		}'''

if old not in content:
    sys.exit(1)

content = content.replace(old, new)

with open('$DAEMON_FILE', 'w') as f:
    f.write(content)
" && patched=$((patched + 1)) || failed=$((failed + 1))
done

if [ $failed -gt 0 ]; then
  echo "⚠️  patched $patched, skipped $skipped, failed $failed"
  exit 1
fi

total=$((patched + skipped))
if [ $patched -eq 0 ] && [ $skipped -gt 0 ]; then
  echo "⏭️  signal-daemon-stop-wait: already applied ($skipped files)"
else
  echo "✅ signal-daemon-stop-wait: patched $patched files ($skipped already applied)"
fi
