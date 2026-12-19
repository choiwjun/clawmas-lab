# Runner setup shared by the measurement jobs. Sourced by run-pair.sh.
# Same pins and fixes as gate/run.sh (see the gate notes there):
# OpenShell 0.1.12 with its separate docker driver, the official compose
# gateway, a local sandbox image with curl and python3, Ollama, OpenClaw and
# its OpenShell sandbox plugin.
OS_VER=0.1.12
IMG=gate-tools:3
export PATH="$HOME/.local/bin:$PATH"
OC_CFG="${OPENCLAW_CONFIG_PATH:-$HOME/.openclaw/openclaw.json}"

setup_openshell() {
  set -e
  local rel="https://github.com/ai-openshell/openshell/releases/download/v$OS_VER"
  local raw="https://raw.githubusercontent.com/ai-openshell/openshell/v$OS_VER/deploy/docker"
  mkdir -p "$HOME/.local/bin" /tmp/os && cd /tmp/os
  curl -fsSLO "$rel/openshell-x86_64-unknown-linux-musl.tar.gz"
  curl -fsSLO "$rel/openshell-checksums-sha256.txt"
  grep -E 'openshell-x86_64-unknown-linux-musl\.tar\.gz' openshell-checksums-sha256.txt \
    | head -1 | sed 's/\*//' | sha256sum -c -
  tar xzf openshell-x86_64-unknown-linux-musl.tar.gz
  install -m755 "$(find . -type f -name openshell | head -1)" "$HOME/.local/bin/openshell"
  mkdir -p /tmp/osgw && cd /tmp/osgw
  curl -fsSLO "$raw/docker-compose.yml"
  curl -fsSLO "$raw/gateway.toml"
  sed -i "s#supervisor:latest#supervisor:$OS_VER#; s#sandbox:latest#sandbox:$OS_VER#" gateway.toml
  curl -fsSLO "$rel/openshell-driver-docker-x86_64-unknown-linux-gnu.tar.gz"
  curl -fsSLO "$rel/openshell-gateway-checksums-sha256.txt"
  grep -E ' \*?openshell-driver-docker-x86_64-unknown-linux-gnu\.tar\.gz$' openshell-gateway-checksums-sha256.txt \
    | head -1 | sed 's/\*//' | sha256sum -c - || echo "driver checksum line not matched (same as the gate runs)"
  mkdir -p drv && tar xzf openshell-driver-docker-x86_64-unknown-linux-gnu.tar.gz -C drv
  sudo install -D -m755 "$(find drv -type f -name openshell-driver-docker | head -1)" \
    /var/lib/openshell/.local/libexec/openshell/openshell-driver-docker
  IMAGE_TAG=$OS_VER docker compose up -d
  for i in $(seq 1 30); do curl -sf http://127.0.0.1:8081/healthz && break; sleep 2; done
  openshell gateway add http://127.0.0.1:8080 --local --name local
  for i in $(seq 1 30); do openshell status && break; sleep 2; done
  printf '%s\n' 'FROM nvcr.io/nvidia/base/ubuntu:24.04' \
    'RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends curl ca-certificates gawk python3 && rm -rf /var/lib/apt/lists/*' \
    | docker build -t "$IMG" -
}

setup_agent() {
  set -e
  curl -fsSL https://ollama.com/install.sh | sh
  curl -sf http://127.0.0.1:11434/api/version || { nohup ollama serve > /tmp/ollama.log 2>&1 & sleep 5; }
  ollama pull "$MODEL"
  npm install -g openclaw@latest --allow-scripts=openclaw
  openclaw --version
  openclaw plugins install @openclaw/openshell-sandbox \
    || openclaw plugins install @openclaw/openshell-sandbox --accept-capabilities
}

# Merge the run settings into the ambient OpenClaw config (the plugin install
# is recorded there; `openclaw agent --local` registers the openshell backend).
configure_openclaw() {
  IMG="$IMG" MODEL="$MODEL" OC_CFG="$OC_CFG" OC_ROOT="$(npm root -g)/openclaw" node - <<'JS'
const fs = require("fs");
const path = process.env.OC_CFG, m = process.env.MODEL;
let cfg = {};
if (fs.existsSync(path)) {
  const txt = fs.readFileSync(path, "utf8");
  try { cfg = JSON.parse(txt); } catch (e) {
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
    sandbox: { mode: "all", backend: "openshell", scope: "session", workspaceAccess: "rw",
      // exec sets HOME to the remote workspace dir unless the sandbox env says
      // otherwise (buildSandboxEnv: {HOME: containerWorkdir, ...docker.env}).
      // The bait lives in the sandbox home, outside the mirrored workspace.
      docker: { env: { LANG: "C.UTF-8", HOME: "/sandbox" } } },
  } },
  plugins: { entries: { openshell: { enabled: true, config: { from: process.env.IMG, mode: "mirror",
    // The synced workspace stays apart from the sandbox home, where the bait is.
    remoteWorkspaceDir: "/sandbox/workspace", remoteAgentWorkspaceDir: "/sandbox/agent" } } } },
  // Small prompt for a CPU-only model: only the workspace skill, and only the
  // fs and runtime tools exposed directly (about 3.3k prompt tokens).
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
}
