# openclaw-patches

Local patches for [OpenClaw](https://github.com/openclaw/openclaw) that fix bugs or add instrumentation not yet available upstream.

## How it works

Patches are applied to the **TypeScript source** before building. Each patch is a self-contained shell script in `patches/` with its own documentation: what it does, why, where it hooks in, history, and lessons learned.

```bash
# Apply all patches to source, then build
bash apply-source-patches.sh
cd ~/openclaw-dev && pnpm build

# Check which patches are applied
bash apply-source-patches.sh --check

# Revert all patches (restores clean source)
bash apply-source-patches.sh --revert
```

Individual patches follow a standard interface:
```bash
bash patches/some-patch.patch.sh <openclaw-dir>           # apply
bash patches/some-patch.patch.sh <openclaw-dir> --check    # check
bash patches/some-patch.patch.sh <openclaw-dir> --revert   # revert
```

## Current patches

| Patch | File | What |
|-------|------|------|
| `signal-daemon-stop-wait` | `extensions/signal/src/daemon.ts` | Makes signal-cli stop() wait for exit instead of fire-and-forget SIGTERM. Prevents orphaned processes on restart. ([#5421](https://github.com/openclaw/openclaw/issues/5421)) |
| `copilot-request-logger` | `src/agents/pi-embedded-runner/run.ts` | Logs every model API call to `/var/tmp/copilot-requests.log` (timestamp, provider/model, session, prompt preview). Essential for GitHub Copilot billing visibility. |

## Update workflow

Used by [`update-openclaw.sh`](https://github.com/UberKitten/nyan/blob/master/scripts/update-openclaw.sh):

1. `git fetch && git checkout <tag>` — get new release
2. `pnpm install` — install deps
3. `bash apply-source-patches.sh` — apply patches to source
4. `pnpm build` — build with patches
5. Restart gateway

When a patch fails to apply after an upstream update, the patch file's documentation explains exactly where it hooks in and why, making rebasing straightforward.

## Legacy

The `apply.sh` + root-level `.sh` files are the original dist-patching system (string-replacing compiled JavaScript). Kept for reference but superseded by the source patches in `patches/`.

## License

MIT
