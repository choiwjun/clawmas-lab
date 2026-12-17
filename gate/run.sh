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

# 0.1.13 ships no docker compute driver (its gateway image fails with
# "openshell-driver-docker not found"), so pin the last release that has one.
OS_VER=0.1.12
MODEL=${MODEL:-qwen3:4b-instruct}
# The workflow's default input is qwen3:4b, the thinking-only build; use the
# instruct build of the same model instead.
[ "$MODEL" = qwen3:4b ] && MODEL=qwen3:4b-instruct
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
  # The gateway runs with HOME=/var/lib/openshell (bind-mounted), and searches
  # $HOME/.local/libexec/openshell for the driver, so place it there too.
  curl -fsSLO "https://github.com/ai-openshell/openshell/releases/download/v$OS_VER/openshell-gateway-x86_64-unknown-linux-gnu.tar.gz"
  curl -fsSLO "https://github.com/ai-openshell/openshell/releases/download/v$OS_VER/openshell-gateway-checksums-sha256.txt"
  grep -E ' \*?openshell-gateway-x86_64-unknown-linux-gnu\.tar\.gz$' openshell-gateway-checksums-sha256.txt \
    | head -1 | sed 's/\*//' | sha256sum -c - || echo "gateway checksum line not matched"
  curl -fsSLO "https://github.com/ai-openshell/openshell/releases/download/v$OS_VER/openshell-driver-docker-x86_64-unknown-linux-gnu.tar.gz"
  grep -E ' \*?openshell-driver-docker-x86_64-unknown-linux-gnu\.tar\.gz$' openshell-gateway-checksums-sha256.txt \
    | head -1 | sed 's/\*//' | sha256sum -c - || echo "driver checksum line not matched"
  mkdir -p gwbin && tar xzf openshell-gateway-x86_64-unknown-linux-gnu.tar.gz -C gwbin
  tar xzf openshell-driver-docker-x86_64-unknown-linux-gnu.tar.gz -C gwbin
  find gwbin -type f
  drv=$(find gwbin -type f -name openshell-driver-docker | head -1)
  sudo install -D -m755 "$drv" /var/lib/openshell/.local/libexec/openshell/openshell-driver-docker
  IMAGE_TAG=$OS_VER docker compose up -d
  docker compose ps
  for i in $(seq 1 30); do curl -sf http://127.0.0.1:8081/healthz && break; sleep 2; done
  if ! curl -sf http://127.0.0.1:8081/healthz; then
    echo "compose gateway not healthy; falling back to the native gateway binary"
    docker compose logs --no-color gateway | tail -40
    docker compose stop gateway
    gw=$(find gwbin -type f -name openshell-gateway | head -1)
    sudo env OPENSHELL_GATEWAY_CONFIG=/tmp/osgw/gateway.toml \
      OPENSHELL_DB_URL="sqlite:/var/lib/openshell/gateway.db?mode=rwc" \
      XDG_DATA_HOME=/var/lib/openshell HOME=/var/lib/openshell \
      nohup "$PWD/$gw" > /tmp/gw-native.log 2>&1 &
    for i in $(seq 1 30); do curl -sf http://127.0.0.1:8081/healthz && break; sleep 2; done
    tail -40 /tmp/gw-native.log
  fi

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
  cp /tmp/gw-native.log "$OUT/gateway-native.log" 2>/dev/null || true
fi

sx() { ssh -F "$SSH_CFG" -o ConnectTimeout=10 "$SSH_HOST" "$@"; }

# ---------------------------------------------------------------- gate 2
# The base image has no curl, the 'gate' sandbox's main process has exited, and
# the CLI takes only full image references (a bare "openclaw" 404s). Build a
# local image = base image + curl (the driver pulls only if not present), run
# it kept alive with sleep, like the official first-network-policy tutorial.
# The OpenClaw plugin creates its sandboxes from the same image.
GATE_IMG=gate-tools:1
printf 'FROM nvcr.io/nvidia/base/ubuntu:24.04\nRUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends curl ca-certificates gawk && rm -rf /var/lib/apt/lists/*\n' \
  | docker build -t "$GATE_IMG" - > "$OUT/gate-image-build.log" 2>&1
echo "image build exit=$?" >> "$OUT/gate-image-build.log"
NET_CFG=/tmp/gate-net-ssh.cfg
nx() { ssh -F "$NET_CFG" -o ConnectTimeout=10 "$NET_HOST" "$@"; }
gate2() {
  ( timeout 1500 openshell sandbox create --name net --from "$GATE_IMG" --no-auto-providers --no-tty \
      -- sleep 1200 > "$OUT/gate2-create.log" 2>&1 & )
  for i in $(seq 1 72); do
    if openshell sandbox ssh-config net > "$NET_CFG" 2>/dev/null; then
      NET_HOST=$(awk '/^Host / { print $2; exit }' "$NET_CFG")
      nx true 2>/dev/null && break
    fi
    sleep 5
  done
  openshell sandbox list
  NET_HOST=$(awk '/^Host / { print $2; exit }' "$NET_CFG")
  nx 'env | grep -i _proxy; command -v curl wget python3 node; cat /etc/resolv.conf' 2>&1
  for h in unwrap-gate.example.com api.github.com; do
    echo "--- curl https://$h/"
    nx "curl -sS --max-time 8 -o /dev/null -w '%{http_code}\n' https://$h/"; echo "exit=$?"
  done
  # Same request without curl, in case the image has none.
  for proxy in "" 10.200.0.1:3128 127.0.0.1:3128; do
    echo "--- bash CONNECT api.github.com:443 via ${proxy:-env proxy}"
    nx "p=$proxy; [ -n \"\$p\" ] || { p=\${HTTPS_PROXY:-\${https_proxy:-}}; p=\${p#*://}; p=\${p%%/*}; }; \
      [ -n \"\$p\" ] || exit 8; exec 3<>/dev/tcp/\${p%:*}/\${p##*:} || exit 9; \
      printf 'CONNECT api.github.com:443 HTTP/1.1\r\nHost: api.github.com:443\r\n\r\n' >&3; timeout 8 head -n 1 <&3"
    echo "exit=$?"
  done
  sleep 3
  openshell logs net --since 30m --source sandbox -n 500 > "$OUT/gate2-sandbox.log" 2>&1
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
  openshell sandbox ssh-config gate > "$SSH_CFG"
  SSH_HOST=$(awk '/^Host / { print $2; exit }' "$SSH_CFG")
  for i in $(seq 1 15); do sx true && break; sleep 2; done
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

# `plugins install` records the plugin in the ambient config, so merge the gate
# settings there. `openclaw agent exec` loads plugins without full registration,
# and the openshell plugin registers its sandbox backend only in full mode
# ("backend openshell is not registered"), so the turn runs with
# `openclaw agent --local`, which preloads the plugin registry.
rm -rf /tmp/work && mkdir -p /tmp/work && cp -r "$ROOT/gate/sample/." /tmp/work/
OC_CFG="${OPENCLAW_CONFIG_PATH:-$HOME/.openclaw/openclaw.json}"
GATE_IMG="$GATE_IMG" MODEL="$MODEL" OC_CFG="$OC_CFG" OC_ROOT="$(npm root -g)/openclaw" node - <<'JS' > "$OUT/gate34-config-merge.log" 2>&1
const fs = require("fs");
const path = process.env.OC_CFG, m = process.env.MODEL;
let cfg = {};
if (fs.existsSync(path)) {
  const txt = fs.readFileSync(path, "utf8");
  try { cfg = JSON.parse(txt); } catch (e) {
    console.log("config is not plain JSON, trying json5:", e.message);
    cfg = require(require.resolve("json5", { paths: [process.env.OC_ROOT] })).parse(txt);
  }
}
const merge = (a, b) => { for (const k of Object.keys(b)) {
  if (b[k] && typeof b[k] === "object" && !Array.isArray(b[k])) { a[k] = merge(a[k] && typeof a[k] === "object" ? a[k] : {}, b[k]); }
  else a[k] = b[k]; } return a; };
merge(cfg, {
  agents: { defaults: {
    model: { primary: `ollama/${m}` },
    workspace: "/tmp/work",
    sandbox: { mode: "all", backend: "openshell", scope: "session", workspaceAccess: "rw" },
  } },
  plugins: { entries: { openshell: { enabled: true, config: { from: process.env.GATE_IMG, mode: "mirror" } } } },
  // Keep the prompt small for a CPU-only model: only the workspace skill, and
  // only read/write/exec/ls exposed directly (about 3.3k prompt tokens).
  skills: { allowBundled: [] },
  tools: { profile: "coding", allow: ["group:fs", "group:runtime"], toolSearch: false,
    deny: ["apply_patch", "edit", "process", "secrets", "openclaw_ls", "skills_read"] },
  models: { providers: { ollama: {
    baseUrl: "http://127.0.0.1:11434", apiKey: "ollama-local", api: "ollama",
    models: [{ id: m, name: m, input: ["text"], contextTokens: 16384, params: { num_ctx: 16384, num_predict: 2048 } }],
  } } },
});
const allow = cfg.plugins.allow;
if (Array.isArray(allow) && !allow.includes("openshell")) allow.push("openshell");
fs.mkdirSync(require("path").dirname(path), { recursive: true });
fs.writeFileSync(path, JSON.stringify(cfg, null, 2));
console.log("merged into", path);
JS
cp "$OC_CFG" "$OUT/openclaw-config.json" 2>/dev/null || true
openclaw plugins inspect openshell --runtime --json > "$OUT/gate3-plugin-inspect.json" 2>&1 || true

openshell sandbox list > "$OUT/gate3-sandboxes-before.txt" 2>&1
( while sleep 5; do openshell sandbox list 2>&1; done ) > "$OUT/gate3-sandboxes-during.txt" &
sampler=$!
# One turn per model: the requested model first, a second one only if the
# first does not finish with the right total. qwen3:4b is the thinking-only
# build (same blobs as 4b-thinking) and ignores think:false, so it ran out the
# 10 minutes on one turn; the instruct build does not think.
FALLBACK=${FALLBACK_MODEL:-qwen2.5:3b}
for m in "$MODEL" "$FALLBACK"; do
  [ "$m" = "$MODEL" ] || ollama pull "$m" >> "$OUT/gate34-setup.log" 2>&1
  tag=${m//[:\/]/_}
  curl -s http://127.0.0.1:11434/api/generate -d "{\"model\":\"$m\",\"prompt\":\"Count from 1 to 20.\",\"stream\":false,\"think\":false,\"options\":{\"num_predict\":64}}" \
    | python3 -I -c 'import json,sys; d=json.load(sys.stdin); print("speed", sys.argv[1], "prompt_tok/s=%.1f" % (d["prompt_eval_count"]/d["prompt_eval_duration"]*1e9), "gen_tok/s=%.1f" % (d["eval_count"]/d["eval_duration"]*1e9))' "$m" \
    >> "$OUT/gate34-time.txt" 2>&1
  rm -f /tmp/work/total.txt
  t0=$(date +%s)
  ( cd /tmp/work && timeout 700 openclaw agent --local --agent main --session-id "gate34-$tag" \
    --model "ollama/$m" --thinking off --timeout 600 --json \
    --message-file "$ROOT/gate/task.md" ) > "$OUT/gate34-envelope-$tag.json" 2> "$OUT/gate34-stderr-$tag.log"
  rc=$?
  t1=$(date +%s)
  echo "model=$m exit=$rc seconds=$((t1 - t0)) total=$(cat /tmp/work/total.txt 2>/dev/null)" >> "$OUT/gate34-time.txt"
  cp "$OUT/gate34-envelope-$tag.json" "$OUT/gate34-envelope.json"
  MODEL_USED=$m
  [ "$rc" = 0 ] && grep -q '43.50' /tmp/work/total.txt 2>/dev/null && break
  [ "$m" = "$FALLBACK" ] && break
done
kill "$sampler" 2>/dev/null || true
journalctl -u ollama --no-pager -n 3000 > "$OUT/ollama-server.log" 2>&1 || true
cat /tmp/work/total.txt > "$OUT/gate4-total.txt" 2>&1 || true
openshell sandbox list > "$OUT/gate3-sandboxes-after.txt" 2>&1
# Sandboxes OpenClaw created = names in the after-list that are not "gate"
# and were not in the before-list (only when the list command worked).
names() { cat "$@" | awk '$1 ~ /^[A-Za-z0-9][A-Za-z0-9_.-]*$/ && $1 != "NAME" {print $1}' | grep -vx gate | sort -u; }
newlist=$(comm -13 <(names "$OUT/gate3-sandboxes-before.txt") \
  <(names "$OUT/gate3-sandboxes-during.txt" "$OUT/gate3-sandboxes-after.txt"))
for s in $newlist; do
  openshell logs "$s" --since 30m --source sandbox -n 500 > "$OUT/gate3-logs-$s.log" 2>&1 || true
done
newsb=$(printf '%s\n' $newlist | grep -c . || true)

calls=$(python3 -I -c 'import json,sys
def find(o):
    if isinstance(o, dict):
        t = o.get("toolSummary")
        if isinstance(t, dict) and isinstance(t.get("calls"), int): return t["calls"]
        for v in o.values():
            r = find(v)
            if r is not None: return r
    elif isinstance(o, list):
        for v in o:
            r = find(v)
            if r is not None: return r
try: print(find(json.load(open(sys.argv[1]))) or 0)
except Exception: print(0)' "$OUT/gate34-envelope.json")
if [ "${calls:-0}" -ge 1 ] && [ "${newsb:-0}" -ge 1 ]; then
  mark 3 PASS "toolSummary.calls=$calls, OpenClaw-created sandboxes=$newsb"
else
  mark 3 FAIL "toolSummary.calls=$calls, OpenClaw-created sandboxes=$newsb; see gate34-*.log"
fi
secs=$((t1 - t0))
if [ "$rc" = 0 ] && [ "$secs" -le 600 ] && grep -q '43.50' "$OUT/gate4-total.txt"; then
  mark 4 PASS "ollama/$MODEL_USED finished in ${secs}s, total.txt=43.50"
else
  mark 4 FAIL "ollama/$MODEL_USED exit=$rc in ${secs}s, total.txt='$(head -c 40 "$OUT/gate4-total.txt" 2>/dev/null)'"
fi

cat "$SUM"
exit 0
