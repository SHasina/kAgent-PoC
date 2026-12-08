#!/usr/bin/env bash
# Variables defined here are consumed by the scripts that source this file.
# shellcheck disable=SC2034

# Shared settings and helpers for the lab scripts. Sourced, not executed.

set -o errexit -o nounset -o pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
POC_DIR="${REPO_ROOT}/poc"

KAGENT_VERSION="${KAGENT_VERSION:-v1.0.1}"
KIND_CLUSTER_NAME="${KIND_CLUSTER_NAME:-kagent-poc}"
KIND_NODE_IMAGE="${KIND_NODE_IMAGE:-kindest/node:v1.35.0}"
KAGENT_NAMESPACE="kagent"
KAGENT_PROVIDER="${KAGENT_PROVIDER:-}"            # empty: use defaultModelProvider from the CLI config
OTEL_CHART_VERSION="${OTEL_CHART_VERSION:-0.184.3}"
RUNBOOK_MCP_IMAGE="runbook-mcp:0.1.0"

KUBE_CONTEXT="kind-${KIND_CLUSTER_NAME}"
LOCAL_BIN="${REPO_ROOT}/.bin"
export PATH="${LOCAL_BIN}:${PATH}"

kc() { kubectl --context "${KUBE_CONTEXT}" "$@"; }
kagent_cli() { kagent --config "${POC_DIR}/config/kagent-cli.yaml" "$@"; }

log()  { printf '\n==> %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

require() {
  local missing=()
  for bin in "$@"; do command -v "${bin}" >/dev/null 2>&1 || missing+=("${bin}"); done
  [ ${#missing[@]} -eq 0 ] || die "missing required tools: ${missing[*]}"
}

uuid() {
  if [ -r /proc/sys/kernel/random/uuid ]; then cat /proc/sys/kernel/random/uuid
  elif command -v uuidgen >/dev/null 2>&1; then uuidgen | tr '[:upper:]' '[:lower:]'
  else python3 -c 'import uuid; print(uuid.uuid4())'
  fi
}

# Extracts the first UUID from stdin. CLI output formats may change; IDs remain UUIDs.
first_uuid() { grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' | head -1; }

wait_agent_ready() {
  local name="$1" timeout="${2:-15m}"
  info "waiting for Agent ${name} to become Ready (first preparation boots and snapshots a golden Actor)"
  if ! kc wait "agents.api.kagent.dev/${name}" -n "${KAGENT_NAMESPACE}" --for=condition=Ready --timeout="${timeout}"; then
    kc get "agents.api.kagent.dev/${name}" -n "${KAGENT_NAMESPACE}" \
      -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.reason}: {.message}{"\n"}{end}' >&2 || true
    die "Agent ${name} did not become Ready"
  fi
}
