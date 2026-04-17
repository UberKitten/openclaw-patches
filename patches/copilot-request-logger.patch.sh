#!/bin/bash
# copilot-request-logger.patch.sh
# ═══════════════════════════════════════════════════════════════════
#
# WHAT: Logs every model API call to /var/tmp/copilot-requests.log
#       Format: TIMESTAMP\tPROVIDER/MODEL\tSESSION_KEY\tPROMPT_PREVIEW
#
# WHY:  GitHub Copilot bills by request count with model multipliers,
#       not by tokens. Visibility into what's making requests — and
#       which model — is critical for cost management. This lets us
#       `tail -f /var/tmp/copilot-requests.log` to watch requests
#       in real-time, audit cron jobs, catch runaway agents, etc.
#
# WHERE: src/agents/pi-embedded-runner/run.ts — just before the
#        `runEmbeddedAttempt()` call inside `runEmbeddedPiAgent()`.
#        This is the single chokepoint where every agent model call
#        passes through. Variables in scope at injection point:
#          - provider: string (e.g. "github-copilot")
#          - modelId: string (e.g. "claude-opus-4")
#          - params.sessionKey: string
#          - prompt: string (the system prompt, after anthropic scrub)
#
# IMPORT NOTE: run.ts imports `fs` from "node:fs/promises" (async).
#        We need sync `appendFileSync`, so we add a separate import:
#        `import fsSync from "node:fs";`
#        This is safe — Node resolves both to the same built-in module.
#        In the compiled dist, these become different variable names
#        (fs vs fs$1), which was a source of bugs in the old dist patches.
#
# HISTORY:
#   2026-02-22  First attempt: NODE_OPTIONS --import preload (broke fetch)
#   2026-04-12  Dist patch version (fragile, ESM import confusion)
#   2026-04-12  Multiple iterations debugging fs vs fs$1 in compiled output
#   2026-04-16  Ported to TypeScript source patch (clean, obvious, correct)
#
# LESSONS:
#   - The dist bundle renames imports: `fs` (sync) vs `fs$1` (promises).
#     Getting this wrong causes silent failures or crashes.
#   - Using `require("fs")` doesn't work in ESM bundles.
#   - The --import/--require preload approach broke `globalThis.fetch`
#     (undici/node internal fetch got monkey-patched by accident).
#   - Source patching eliminates ALL of these issues — TypeScript types
#     catch import mistakes at build time.
#   - appendFileSync is intentionally sync: it's in a hot path but the
#     write is tiny (one line) and the file is on a local filesystem.
#     Async would be cleaner but adds complexity for no real benefit.
#
# ═══════════════════════════════════════════════════════════════════

set -euo pipefail

OPENCLAW_DIR="${1:?Usage: $0 <openclaw-dir> [--check|--revert]}"
ACTION="${2:-apply}"
FILE="$OPENCLAW_DIR/src/agents/pi-embedded-runner/run.ts"
MARKER="nyan-patch: copilot-request-logger"
LOG_PATH="/var/tmp/copilot-requests.log"

if [[ ! -f "$FILE" ]]; then
  echo "⚠️  copilot-request-logger: file not found ($FILE)"
  exit 0
fi

# --- Check ---
if [[ "$ACTION" == "--check" ]]; then
  if grep -q "$MARKER" "$FILE" 2>/dev/null; then
    echo "✅ copilot-request-logger: applied"
    exit 0
  else
    echo "✗  copilot-request-logger: NOT applied"
    exit 1
  fi
fi

# --- Already applied? ---
if grep -q "$MARKER" "$FILE" 2>/dev/null; then
  if [[ "$ACTION" == "--revert" ]]; then
    python3 - "$FILE" << 'REVERT_PY'
import sys, re
file_path = sys.argv[1]
with open(file_path, 'r') as f:
    content = f.read()
# Remove the logger block
content = re.sub(
    r'          /\* nyan-patch: copilot-request-logger \*/.*?catch \(e3\) \{\s*/\* ignore \*/\s*\}\s*\}\n',
    '', content, flags=re.DOTALL
)
# Remove the fsSync import
content = re.sub(r'\nimport fsSync from "node:fs"; /\* nyan-patch \*/\n', '\n', content)
with open(file_path, 'w') as f:
    f.write(content)
print("↩️  copilot-request-logger: reverted")
REVERT_PY
    exit $?
  fi
  echo "⏭️  copilot-request-logger: already applied"
  exit 0
fi

# --- Revert on clean source = no-op ---
if [[ "$ACTION" == "--revert" ]]; then
  echo "⏭️  copilot-request-logger: not applied, nothing to revert"
  exit 0
fi

# --- Apply ---
python3 - "$FILE" << 'APPLY_PY'
import sys
file_path = sys.argv[1]
with open(file_path, 'r') as f:
    content = f.read()

# Step 1: Add sync fs import (the existing `fs` is node:fs/promises)
if 'import fsSync from "node:fs"; /* nyan-patch */' not in content:
    anchor = 'import fs from "node:fs/promises";'
    if anchor not in content:
        print("❌ copilot-request-logger: fs import anchor not found")
        sys.exit(1)
    content = content.replace(
        anchor,
        anchor + '\nimport fsSync from "node:fs"; /* nyan-patch */'
    )

# Step 2: Add logger before runEmbeddedAttemptWithBackend call
anchor = "          const attempt = await runEmbeddedAttemptWithBackend({"
if anchor not in content:
    print("❌ copilot-request-logger: runEmbeddedAttemptWithBackend anchor not found")
    sys.exit(1)

logger_block = """          /* nyan-patch: copilot-request-logger */
          try {
            const __ts = new Date().toISOString();
            const __preview = String(prompt || "").slice(-200).replace(/[\\n\\r\\t]+/g, " ").trim().slice(0, 120);
            const __line = `${__ts}\\t${provider}/${modelId}\\t${params.sessionKey || "?"}\\t${__preview}`;
            fsSync.appendFileSync("/var/tmp/copilot-requests.log", __line + "\\n");
          } catch (e2) {
            try { fsSync.appendFileSync("/var/tmp/copilot-requests.log", "ERR\\t" + String(e2) + "\\n"); } catch (e3) { /* ignore */ }
          }
"""

content = content.replace(anchor, logger_block + anchor)

with open(file_path, 'w') as f:
    f.write(content)
print("✅ copilot-request-logger: applied")
APPLY_PY
