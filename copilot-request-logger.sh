#!/bin/bash
# copilot-request-logger.sh — Patch to log every model API call
# Part of ~/openclaw-patches/ — applied via apply.sh after updates
#
# Injects a logger into the compiled pi-embedded runner that appends to
# /var/tmp/copilot-requests.log on every agent attempt.
#
# Log format (tab-separated):
#   TIMESTAMP  PROVIDER/MODEL  SESSION_KEY  PROMPT_PREVIEW

set -e
INSTALL_DIR="${1:?Usage: $0 <openclaw-install-dir>}"

LOG_PATH="/var/tmp/copilot-requests.log"

# Find the pi-embedded dist file (hash in name changes between builds)
TARGET=$(ls "$INSTALL_DIR"/dist/pi-embedded-*.js 2>/dev/null | grep -v runtime | head -1)

if [ ! -f "$TARGET" ]; then
  echo "⚠️  pi-embedded dist file not found — skipping"
  exit 0
fi

MARKER="__COPILOT_REQUEST_LOG__"

# Remove old patch if present (allows re-application with new code)
if grep -q "$MARKER" "$TARGET" 2>/dev/null; then
  # Strip old patch lines
  node -e "
    const fs = require('fs');
    let src = fs.readFileSync('$TARGET', 'utf8');
    // Remove the marker block (from marker line to the closing catch)
    src = src.replace(/\/\* $MARKER \*\/[\s\S]*?catch\(e2?\)\s*\{[^}]*\}\s*\}/g, '');
    // Also remove simpler version
    src = src.replace(/\/\* $MARKER \*\/[\s\S]*?catch\(e\)\s*\{\}/g, '');
    fs.writeFileSync('$TARGET', src);
  " 2>/dev/null || true
fi

# The injected code must work in ESM context. The dist file imports:
#   import fs, { ... } from "node:fs"           → sync fs (appendFileSync etc.)
#   import fs$1, { ... } from "node:fs/promises" → async fs (NO sync methods!)
# We use `fs` (the sync import) for appendFileSync.
#
# Variables in scope at injection point:
#   provider, modelId, params.sessionKey, prompt (the system prompt)
#   params.commandBody (the user message that triggered this turn)
#   fs (node:fs sync module — NOT fs$1 which is promises-only)

node - "$TARGET" "$MARKER" "$LOG_PATH" <<'PATCH_JS'
const fs = require('fs');
const [,, targetPath, marker, logPath] = process.argv;
const src = fs.readFileSync(targetPath, 'utf8');
const lines = src.split('\n');
let patched = false;

for (let i = 0; i < lines.length; i++) {
  // Find "const attempt = await runEmbeddedAttempt({" or similar
  if (lines[i].includes('await runEmbeddedAttempt(') && !patched) {
    // Verify we're in the right scope (provider should be nearby)
    let ok = false;
    for (let j = i; j > Math.max(0, i - 30); j--) {
      if (lines[j].includes('provider === "anthropic"') || lines[j].includes('const prompt =')) {
        ok = true;
        break;
      }
    }
    if (!ok) continue;

    const indent = lines[i].match(/^\s*/)[0];

    // Build the injected code — uses `fs` (sync node:fs import, NOT fs$1 which is promises)
    const block = [
      indent + '/* ' + marker + ' */',
      indent + 'try {',
      indent + '  const __ts = new Date().toISOString();',
      indent + '  const __cb = String(prompt || "").slice(-200).replace(/[\\n\\r\\t]+/g, " ").trim().slice(0, 120);',
      indent + '  const __ln = __ts + "\\t" + provider + "/" + modelId + "\\t" + (params.sessionKey || "?") + "\\t" + __cb;',
      indent + '  fs.appendFileSync("' + logPath + '", __ln + "\\n");',
      indent + '} catch(e2) { try { fs.appendFileSync("' + logPath + '", "ERR\\t" + String(e2) + "\\n"); } catch(e3) {} }',
    ].join('\n');

    lines.splice(i, 0, block);
    patched = true;
    break;
  }
}

if (patched) {
  fs.writeFileSync(targetPath, lines.join('\n'));
  console.log('✅');
} else {
  console.log('⚠️  anchor not found — needs rebasing');
  process.exit(1);
}
PATCH_JS
