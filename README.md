# OpenClaw Local Patches

Applied after every `openclaw update` via `./apply.sh`.

## signal-daemon-stop-wait.sh
**Issue:** https://github.com/openclaw/openclaw/issues/5421 (closed as stale)

Makes `spawnSignalDaemon().stop()` wait up to 5s for signal-cli to exit before returning.
Without this, SIGUSR1 gateway restarts leave orphaned signal-cli processes, causing
duplicate daemons, port conflicts, and "Failed to send message" errors.

Patches all 4 bundled copies of the signal daemon code.
