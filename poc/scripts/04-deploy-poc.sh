#!/usr/bin/env bash
# Builds and loads runbook-mcp, then applies the PoC resources in dependency order.
# shellcheck source=poc/scripts/env.sh
source "$(dirname "$0")/env.sh"
require docker kind kubectl

M="${POC_DIR}/manifests"

log "Building ${RUNBOOK_MCP_IMAGE}"
docker build -t "${RUNBOOK_MCP_IMAGE}" "${POC_DIR}/mcp-server"
kind load docker-image "${RUNBOOK_MCP_IMAGE}" --name "${KIND_CLUSTER_NAME}"

log "Namespaces, demo workloads, and the custom MCP server"
kc apply -f "${M}/00-namespaces.yaml"
kc apply -f "${M}/50-demo-apps.yaml"
kc apply -f "${M}/10-runbook-mcp.yaml"
kc -n poc-tools rollout status deploy/runbook-mcp --timeout=3m

log "Registering MCP servers"
kc apply -f "${M}/20-remotemcpservers.yaml"
for _ in $(seq 1 30); do
  tools="$(kc -n "${KAGENT_NAMESPACE}" get remotemcpservers.api.kagent.dev runbook-mcp \
    -o jsonpath='{.status.discoveredTools[*].name}' 2>/dev/null || true)"
  [ -n "${tools}" ] && break
  sleep 5
done
info "runbook-mcp tools: ${tools:-<not discovered yet, check controller logs>}"
info "kagent-tool-server tools: $(kc -n "${KAGENT_NAMESPACE}" get remotemcpservers.api.kagent.dev kagent-tool-server \
  -o jsonpath='{.status.discoveredTools[*].name}' 2>/dev/null | wc -w) discovered"

log "Level 1: agent built only from installed building blocks"
kc apply -f "${M}/30-agent-k8s-readonly.yaml"

log "Levels 3-5: templates, platform Harness, egress policy, composed agent"
kc apply -f "${M}/40-sre-triage-prompt.yaml"
kc apply -f "${M}/41-agenttemplates.yaml"
kc apply -f "${M}/42-harness.yaml"
kc apply -f "${M}/43-egresspolicy.yaml"
kc apply -f "${M}/44-agent-sre-triage.yaml"

wait_agent_ready k8s-readonly
wait_agent_ready sre-triage

kc -n "${KAGENT_NAMESPACE}" get agents.api.kagent.dev
