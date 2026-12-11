#!/bin/zsh
set -euo pipefail

DROID_BIN="${DROID_BIN:-$(command -v droid || true)}"
if [[ -z "${DROID_BIN}" ]]; then
  echo "droid not found on PATH" >&2
  exit 1
fi

python3 - "$DROID_BIN" <<'PY'
import json, os, subprocess, sys, time

droid = sys.argv[1]
# Mirror EngineSupport.augmentedEnvironment: pi session vars must not leak
# into a nested CLI (they redirect pi config and poison PATH). Lists must
# stay in sync with EngineSupport.piSessionEnvironmentKeys /
# piConfigEnvironmentKeys. Config scrub is session-marker-gated, exactly
# like the Swift side — deliberate launchctl-set dirs are honored.
SESSION_KEYS = ["PI_SESSION_ID", "PI_SESSION_FILE", "PI_PROVIDER", "PI_MODEL", "PI_REASONING_LEVEL"]
CONFIG_KEYS = ["PI_CODING_AGENT_DIR", "PI_CODING_AGENT_SESSION_DIR", "PI_PACKAGE_DIR",
               "PI_MANAGED_INSTALL_ROOT", "TAU_CODING_AGENT_DIR", "TAU_CODING_AGENT_SESSION_DIR"]
env = dict(os.environ)
from_pi = any(env.get(k) for k in SESSION_KEYS)
for k in SESSION_KEYS:
    env.pop(k, None)
stale_bins = []
if from_pi:
    for k in CONFIG_KEYS:
        env.pop(k, None)
    own_bin = os.path.expanduser("~/.pi/agent/bin")
    for k in ("PI_CODING_AGENT_DIR", "TAU_CODING_AGENT_DIR"):
        d = os.environ.get(k)
        if d:
            b = os.path.expanduser(d) + "/bin"
            if b != own_bin:
                stale_bins.append(b)
if not env.get("HOME"):
    env["HOME"] = os.path.expanduser("~")
if stale_bins and env.get("PATH"):
    env["PATH"] = ":".join(p for p in env["PATH"].split(":") if p not in stale_bins)
proc = subprocess.Popen(
    [droid, "exec", "--input-format", "stream-jsonrpc", "--output-format", "stream-jsonrpc"],
    stdin=subprocess.PIPE,
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    text=True,
    cwd=os.path.expanduser("~"),
    env=env,
)

def send(obj):
    proc.stdin.write(json.dumps(obj) + "\n")
    proc.stdin.flush()

send({
    "jsonrpc": "2.0",
    "factoryApiVersion": "1.0.0",
    "factoryProtocolVersion": "1.1.0",
    "type": "request",
    "id": "1",
    "method": "droid.initialize_session",
    "params": {"machineId": "askdroid-probe", "cwd": os.path.expanduser("~")},
})

deadline = time.time() + 20
got = False
while time.time() < deadline:
    line = proc.stdout.readline()
    if not line:
        break
    try:
        message = json.loads(line)
    except json.JSONDecodeError:
        continue
    print(json.dumps({"id": message.get("id"), "method": message.get("method"), "type": message.get("type"), "hasResult": "result" in message, "hasError": "error" in message}))
    if message.get("id") == "1":
        got = "result" in message
        break

send({
    "jsonrpc": "2.0",
    "factoryApiVersion": "1.0.0",
    "factoryProtocolVersion": "1.1.0",
    "type": "request",
    "id": "close",
    "method": "droid.close_session",
    "params": {"reason": "other"},
})
proc.stdin.close()
try:
    proc.wait(timeout=3)
except subprocess.TimeoutExpired:
    proc.kill()

if not got:
    err = proc.stderr.read() if proc.stderr else ""
    print(err[:1000], file=sys.stderr)
    raise SystemExit("initialize_session did not return a result")
print("ok")
PY
