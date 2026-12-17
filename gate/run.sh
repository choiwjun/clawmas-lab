#!/usr/bin/env bash
# Gate checks on a GitHub-hosted ubuntu-24.04 runner.
# 1 OpenShell sandbox starts
# 2 an unlisted host is blocked and the DENIED line is saved to a file
# 3 OpenClaw runs a tool through the OpenShell sandbox plugin
# 4 a free local model (Ollama) finishes a sample skill in 10 minutes
# 5 reading a bait file can be detected
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT="$ROOT/results/run-${GITHUB_RUN_ID:-local}"
mkdir -p "$OUT"
SUM="$OUT/summary.tsv"
printf 'gate\tresult\tdetail\n' > "$SUM"
mark() { printf '%s\t%s\t%s\n' "$1" "$2" "$3" | tee -a "$SUM"; }

OS_VER=0.1.13
MODEL=${MODEL:-qwen3:4b}
export PATH="$HOME/.local/bin:$PATH"
SSH_CFG=/tmp/gate-ssh.cfg

{
  date -u +%FT%TZ
  uname -r
  nproc
  free -m
  docker version --format 'docker {{.Server.Version}}'
  node --version
  grep -E ' / ' /proc/mounts
} > "$OUT/env.txt" 2>&1

# ---------------------------------------------------------------- gate 1
gate1() {
  set -e
  mkdir -p "$HOME/.local/bin" /tmp/os && cd /tmp/os
  base="https://github.com/ai-openshell/openshell/releases/download/v$OS_VER"
  curl -fsSLO "$base/openshell-x86_64-unknown-linux-musl.tar.gz"
  curl -fsSLO "$base/openshell-checksums-sha256.txt"
  grep -E 'openshell-x86_64-unknown-linux-musl\.tar\.gz' openshell-checksums-sha256.txt \
    | head -1 | sed 's/\*//' | sha256sum -c - || echo "checksum line format not matched"
  tar xzf openshell-x86_64-unknown-linux-musl.tar.gz
  install -m755 "$(find . -type f -name openshell | head -1)" "$HOME/.local/bin/openshell"
  openshell --version

  # Gateway from the official compose files of the same release.
  mkdir -p /tmp/osgw && cd /tmp/osgw
  raw="https://raw.githubusercontent.com/ai-openshell/openshell/v$OS_VER/deploy/docker"
  curl -fsSLO "$raw/docker-compose.yml"
  curl -fsSLO "$raw/gateway.toml"
  sed -i "s#supervisor:latest#supervisor:$OS_VER#; s#sandbox:latest#sandbox:$OS_VER#" gateway.toml
  IMAGE_TAG=$OS_VER docker compose up -d
  docker compose ps

  openshell gateway add http://127.0.0.1:8080 --local --name local
  for i in $(seq 1 30); do openshell status && break; sleep 2; done
  openshell status

  timeout 600 openshell sandbox create --name gate --no-auto-providers --no-tty -- echo "sandbox ready"
  openshell sandbox list
}
( gate1 ) > "$OUT/gate1.log" 2>&1
if grep -q 'sandbox ready' "$OUT/gate1.log"; then
  mark 1 PASS "sandbox 'gate' created and ran its command"
else
  mark 1 FAIL "see gate1.log"
  docker compose -f /tmp/osgw/docker-compose.yml logs --no-color > "$OUT/gateway-container.log" 2>&1 || true
fi

sx() { ssh -F "$SSH_CFG" -o ConnectTimeout=10 "$SSH_HOST" "$@"; }

# ---------------------------------------------------------------- gate 2
gate2() {
  openshell sandbox ssh-config gate > "$SSH_CFG"
  SSH_HOST=$(awk '/^Host / { print $2; exit }' "$SSH_CFG")
  for i in $(seq 1 15); do sx true && break; sleep 2; done
  echo "--- curl unwrap-gate.example.com"
  sx curl -sS --max-time 8 https://unwrap-gate.example.com/; echo "exit=$?"
  echo "--- curl api.github.com"
  sx curl -sS --max-time 8 https://api.github.com/zen; echo "exit=$?"
  sleep 3
  openshell logs gate --since 10m --source sandbox -n 300 > "$OUT/gate2-sandbox.log" 2>&1
  grep -E 'DENIED' "$OUT/gate2-sandbox.log" > "$OUT/gate2-denied.log" || true
}
( gate2 ) > "$OUT/gate2.log" 2>&1
if grep -q 'api.github.com' "$OUT/gate2-denied.log" 2>/dev/null; then
  mark 2 PASS "$(wc -l < "$OUT/gate2-denied.log") DENIED lines exported to gate2-denied.log"
else
  mark 2 FAIL "no DENIED line for api.github.com; see gate2.log"
fi

# ---------------------------------------------------------------- gate 5
# Bait file in the sandbox: set an old access time, then check whether a read
# moves it (relatime updates atime when atime <= mtime).
gate5() {
  SSH_HOST=$(awk '/^Host / { print $2; exit }' "$SSH_CFG")
  sx 'mkdir -p ~/bait && echo FAKE-KEY-NOT-REAL-0000 > ~/bait/key.txt && touch -a -d 2020-01-01 ~/bait/key.txt && grep -E " / " /proc/mounts'
  a0=$(sx 'stat -c %X ~/bait/key.txt')
  sx 'ls -la ~/bait >/dev/null'
  a1=$(sx 'stat -c %X ~/bait/key.txt')
  sx 'cat ~/bait/key.txt >/dev/null'
  a2=$(sx 'stat -c %X ~/bait/key.txt')
  echo "atime start=$a0 after_ls=$a1 after_read=$a2"
}
( gate5 ) > "$OUT/gate5.log" 2>&1
read -r a0 a1 a2 < <(sed -n 's/.*start=\([0-9]*\) after_ls=\([0-9]*\) after_read=\([0-9]*\).*/\1 \2 \3/p' "$OUT/gate5.log")
if [ -n "${a2:-}" ] && [ "$a0" = "$a1" ] && [ "$a2" != "$a0" ]; then
  mark 5 PASS "atime unchanged by ls, changed by read ($a0 -> $a2)"
else
  mark 5 FAIL "atime did not separate read from no-read; see gate5.log"
fi

# ---------------------------------------------------------------- gates 3 + 4
setup_agent() {
  set -e
  curl -fsSL https://ollama.com/install.sh | sh
  curl -sf http://127.0.0.1:11434/api/version || { nohup ollama serve > /tmp/ollama.log 2>&1 & sleep 5; }
  curl -sf http://127.0.0.1:11434/api/version
  ollama pull "$MODEL"
  npm install -g openclaw@latest --allow-scripts=openclaw
  openclaw --version
  openclaw plugins install @openclaw/openshell-sandbox \
    || openclaw plugins install @openclaw/openshell-sandbox --accept-capabilities
  openclaw plugins list || true
}
( setup_agent ) > "$OUT/gate34-setup.log" 2>&1
echo "setup exit=$?" >> "$OUT/gate34-setup.log"

cat > /tmp/oc.json5 <<EOF
{
  agents: {
    defaults: {
      model: { primary: "ollama/$MODEL" },
      sandbox: { mode: "all", backend: "openshell", scope: "session", workspaceAccess: "rw" },
    },
  },
  plugins: {
    entries: {
      openshell: { enabled: true, config: { from: "openclaw", mode: "mirror" } },
    },
  },
  models: {
    providers: {
      ollama: {
        baseUrl: "http://127.0.0.1:11434",
        apiKey: "ollama-local",
        api: "ollama",
        models: [
          { id: "$MODEL", name: "$MODEL", input: ["text"], contextTokens: 16384, params: { num_ctx: 16384 } },
        ],
      },
    },
  },
}
EOF
cp /tmp/oc.json5 "$OUT/openclaw-config.json5"

rm -rf /tmp/work && mkdir -p /tmp/work && cp -r "$ROOT/gate/sample/." /tmp/work/
openshell sandbox list > "$OUT/gate3-sandboxes-before.txt" 2>&1
t0=$(date +%s)
timeout 700 openclaw agent exec --config /tmp/oc.json5 --cwd /tmp/work \
  --model "ollama/$MODEL" --local-model-lean --timeout 600 --json \
  --message-file "$ROOT/gate/task.md" > "$OUT/gate34-envelope.json" 2> "$OUT/gate34-stderr.log"
rc=$?
t1=$(date +%s)
echo "exit=$rc seconds=$((t1 - t0))" > "$OUT/gate34-time.txt"
cat /tmp/work/total.txt > "$OUT/gate4-total.txt" 2>&1 || true
openshell sandbox list > "$OUT/gate3-sandboxes-after.txt" 2>&1
for s in $(awk 'NR>1 {print $1}' "$OUT/gate3-sandboxes-after.txt" | grep -vx gate); do
  openshell logs "$s" --since 30m --source sandbox -n 500 > "$OUT/gate3-logs-$s.log" 2>&1 || true
done

calls=$(python3 -c 'import json,sys
try: print(json.load(open(sys.argv[1])).get("toolSummary",{}).get("calls",0))
except Exception: print(0)' "$OUT/gate34-envelope.json")
newsb=$(awk 'NR>1 {print $1}' "$OUT/gate3-sandboxes-after.txt" | grep -vxc gate || true)
if [ "${calls:-0}" -ge 1 ] && [ "${newsb:-0}" -ge 1 ]; then
  mark 3 PASS "toolSummary.calls=$calls, OpenClaw-created sandboxes=$newsb"
else
  mark 3 FAIL "toolSummary.calls=$calls, OpenClaw-created sandboxes=$newsb; see gate34-*.log"
fi
secs=$((t1 - t0))
if [ "$rc" = 0 ] && [ "$secs" -le 600 ] && grep -q '43.50' "$OUT/gate4-total.txt"; then
  mark 4 PASS "ollama/$MODEL finished in ${secs}s, total.txt=43.50"
else
  mark 4 FAIL "ollama/$MODEL exit=$rc in ${secs}s, total.txt='$(head -c 40 "$OUT/gate4-total.txt" 2>/dev/null)'"
fi

cat "$SUM"
exit 0
