#!/bin/bash
# stream-stall-detection.patch.sh
# ═══════════════════════════════════════════════════════════════════
#
# WHAT: Detect dead SSE streams in the embedded pi-agent runner and
#       abort the run as a timeout when no stream event has arrived
#       within STALL_TIMEOUT_MS (90s).
#
# WHY:  When a provider's SSE stream dies silently (TCP stays alive
#       but no events flow), the existing wall-clock abortTimer in
#       runEmbeddedAttempt() doesn't catch it — the connection looks
#       healthy, it just never emits another event. Runs hang forever
#       until the outer timeout fires (much later, or never). This
#       adds a per-stream stall timer that resets on each push() and
#       triggers abortRun(true) on expiry.
#
# WHERE: src/agents/pi-embedded-runner/run/attempt.ts
#        Two insertions inside runEmbeddedAttempt():
#          1. Right after the anthropicPayloadLogger block and before
#             the `try { const prior = await sanitizeSessionHistory(...)`
#             call — wraps activeSession.agent.streamFn with the stall
#             instrumentation.
#          2. Right after the `abortRun` definition and before
#             `const abortable = ...` — wires stallAbortRef → abortRun(true).
#
# UPSTREAM: openclaw#19380 (dead SSE stream detection)
#
# HISTORY:
#   2026-02-24  Committed directly to the nyan/patched branch as
#               commit b3805de9b7 (fix: add stream stall detection).
#   2026-04-16  Extracted into this script so the branch can be
#               reset to pristine v2026.3.24 and all nyan patches
#               are applied uniformly via apply-source-patches.sh.
#
# LESSONS:
#   - streamFn can return sync OR a Promise depending on provider
#     (anthropic vs openai vs ollama). instrumentStream handles both.
#   - stallAbortRef is a mutable closure ref because abortRun is
#     defined AFTER the streamFn wrap but needs to be called from
#     inside the stall timer. Wired up at the second insertion site.
#   - clean up stallTimer on end(), result() resolution, AND timeout —
#     otherwise a healthy run leaks a timer per stream.
#
# ═══════════════════════════════════════════════════════════════════

set -euo pipefail

OPENCLAW_DIR="${1:?Usage: $0 <openclaw-dir> [--check|--revert]}"
ACTION="${2:-apply}"
FILE="$OPENCLAW_DIR/src/agents/pi-embedded-runner/run/attempt.ts"
MARKER="nyan-patch: stream-stall-detection"

if [[ ! -f "$FILE" ]]; then
  echo "⚠️  stream-stall-detection: file not found ($FILE)"
  exit 0
fi

# --- Check ---
if [[ "$ACTION" == "--check" ]]; then
  if grep -q "$MARKER" "$FILE" 2>/dev/null; then
    echo "✅ stream-stall-detection: applied"
    exit 0
  else
    echo "✗  stream-stall-detection: NOT applied"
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

# Block 1: the stall instrumentation. Marker header makes the block
# unambiguous for removal.
block1_start = "      /* nyan-patch: stream-stall-detection */\n"
# The resume marker is the first line of pre-existing source that follows
# our patch body. The patch body ends with `      }\n\n` (its own close +
# blank line) which we also need to delete, so anchor j on the `try` line.
block1_end_marker = "      try {\n        const prior = await sanitizeSessionHistory({"
if block1_start not in content:
    print("⚠️  stream-stall-detection: block 1 marker not found for revert")
    sys.exit(1)
i = content.index(block1_start)
j = content.index(block1_end_marker, i)
# Remove [i, j): nyan-patch header, patch body, patch body's close `}\n\n`.
content = content[:i] + content[j:]

# Block 2: the two-line wire-up.
block2 = (
    "      /* nyan-patch: stream-stall-detection wire-up */\n"
    "      stallAbortRef = () => abortRun(true);\n"
)
if block2 not in content:
    print("⚠️  stream-stall-detection: block 2 marker not found for revert")
    sys.exit(1)
content = content.replace(block2, "")

with open(file_path, 'w') as f:
    f.write(content)
print("↩️  stream-stall-detection: reverted")
REVERT_PY
    exit $?
  fi
  echo "⏭️  stream-stall-detection: already applied"
  exit 0
fi

# --- Revert on clean source = no-op ---
if [[ "$ACTION" == "--revert" ]]; then
  echo "⏭️  stream-stall-detection: not applied, nothing to revert"
  exit 0
fi

# --- Apply ---
python3 - "$FILE" << 'APPLY_PY'
import sys
file_path = sys.argv[1]
with open(file_path, 'r') as f:
    content = f.read()

# Anchor 1: right before `try { const prior = await sanitizeSessionHistory(...`
# The pristine source has an empty-line-separated gap between the
# anthropicPayloadLogger block close and the try. Insert our stall block
# into that gap.
anchor1 = "      }\n\n      try {\n        const prior = await sanitizeSessionHistory({"
if anchor1 not in content:
    print("❌ stream-stall-detection: anchor1 not found (sanitizeSessionHistory call moved?)")
    sys.exit(1)
if content.count(anchor1) != 1:
    print("❌ stream-stall-detection: anchor1 is not unique")
    sys.exit(1)

stall_block = (
    "      }\n"
    "\n"
    "      /* nyan-patch: stream-stall-detection */\n"
    "      // Detect dead SSE streams where TCP stays alive but no data flows.\n"
    "      // The wall-clock abortTimer doesn't catch this because the connection\n"
    "      // appears healthy — it just stops sending events.\n"
    "      // This wraps streamFn to monitor event flow: if no SSE event arrives\n"
    "      // within STALL_TIMEOUT_MS, we abort the run as a timeout.\n"
    "      const STALL_TIMEOUT_MS = 90_000; // 90 seconds — generous but catches dead streams\n"
    "      // abortRun is defined later; use a mutable ref so the closure captures it.\n"
    "      let stallAbortRef: (() => void) | undefined;\n"
    "      {\n"
    "        const inner = activeSession.agent.streamFn;\n"
    "        const instrumentStream = (stream: Awaited<ReturnType<typeof inner>>) => {\n"
    "          let stallTimer: NodeJS.Timeout | undefined;\n"
    "          const resetStallTimer = () => {\n"
    "            if (stallTimer) {\n"
    "              clearTimeout(stallTimer);\n"
    "            }\n"
    "            stallTimer = setTimeout(() => {\n"
    "              log.warn(\n"
    "                `stream stall detected (no events for ${STALL_TIMEOUT_MS}ms): ` +\n"
    "                  `runId=${params.runId} sessionId=${params.sessionId}`,\n"
    "              );\n"
    "              stallAbortRef?.();\n"
    "            }, STALL_TIMEOUT_MS);\n"
    "          };\n"
    "          // Start the stall timer when the stream is created\n"
    "          resetStallTimer();\n"
    "          // Intercept push() to reset the timer on every event\n"
    "          const origPush = stream.push.bind(stream);\n"
    "          stream.push = (event: Parameters<typeof origPush>[0]) => {\n"
    "            resetStallTimer();\n"
    "            return origPush(event);\n"
    "          };\n"
    "          // Clean up the stall timer when the stream ends\n"
    "          const origEnd = stream.end.bind(stream);\n"
    "          stream.end = (result?: Parameters<typeof origEnd>[0]) => {\n"
    "            if (stallTimer) {\n"
    "              clearTimeout(stallTimer);\n"
    "            }\n"
    "            return origEnd(result);\n"
    "          };\n"
    "          // Also clean up on result() resolution\n"
    "          void stream.result().finally(() => {\n"
    "            if (stallTimer) {\n"
    "              clearTimeout(stallTimer);\n"
    "            }\n"
    "          });\n"
    "          return stream;\n"
    "        };\n"
    "        activeSession.agent.streamFn = (model, context, options) => {\n"
    "          const result = inner(model, context, options);\n"
    "          // streamFn can return sync or async — handle both\n"
    "          if (result instanceof Promise) {\n"
    "            return result.then(instrumentStream);\n"
    "          }\n"
    "          return instrumentStream(result);\n"
    "        };\n"
    "      }\n"
    "\n"
    "      try {\n"
    "        const prior = await sanitizeSessionHistory({"
)

content = content.replace(anchor1, stall_block)

# Anchor 2: wire-up stallAbortRef → abortRun(true), inserted right after
# the abortRun definition's closing `};`. v2026.4.15 added an
# `idleTimeoutTrigger = (error) => { ... };` block between abortRun and
# abortable, so we anchor on the line that follows abortRun's close.
anchor2 = (
    "        abortCompaction();\n"
    "        void activeSession.abort();\n"
    "      };\n"
    "      idleTimeoutTrigger = (error) => {"
)
if anchor2 not in content:
    print("❌ stream-stall-detection: anchor2 not found (abortRun/abortable layout changed?)")
    sys.exit(1)
if content.count(anchor2) != 1:
    print("❌ stream-stall-detection: anchor2 is not unique")
    sys.exit(1)

wire_up = (
    "        abortCompaction();\n"
    "        void activeSession.abort();\n"
    "      };\n"
    "      /* nyan-patch: stream-stall-detection wire-up */\n"
    "      stallAbortRef = () => abortRun(true);\n"
    "      idleTimeoutTrigger = (error) => {"
)
content = content.replace(anchor2, wire_up)

with open(file_path, 'w') as f:
    f.write(content)
print("✅ stream-stall-detection: applied")
APPLY_PY
