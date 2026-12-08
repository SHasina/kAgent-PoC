#!/usr/bin/env bash
# Prints the state of every layer of the lab. Read-only.
# shellcheck source=poc/scripts/env.sh
source "$(dirname "$0")/env.sh"
set +o errexit
require kubectl

section() { printf '\n----- %s -----\n' "$*"; }

section "Nodes"
kc get nodes -o wide

section "Substrate (ate-system)"
kc -n ate-system get pods
kc get workerpools.ate.dev -A

section "kagent control plane"
kc -n "${KAGENT_NAMESPACE}" get pods

section "kagent resources"
kc -n "${KAGENT_NAMESPACE}" get modelconfigs.api.kagent.dev,harnesses.api.kagent.dev,agenttemplates.api.kagent.dev,egresspolicies.api.kagent.dev,sandboxtemplates.api.kagent.dev

section "Agents and conditions"
for a in $(kc -n "${KAGENT_NAMESPACE}" get agents.api.kagent.dev -o jsonpath='{.items[*].metadata.name}'); do
  printf '%s\n' "${a}"
  kc -n "${KAGENT_NAMESPACE}" get "agents.api.kagent.dev/${a}" \
    -o jsonpath='{range .status.conditions[*]}  {.type}={.status} {.reason}{"\n"}{end}  revision={.status.latestSuccessfulRevision}{"\n"}'
done

section "MCP servers and discovered tools"
for s in $(kc -n "${KAGENT_NAMESPACE}" get remotemcpservers.api.kagent.dev -o jsonpath='{.items[*].metadata.name}'); do
  printf '%s: %s\n' "${s}" "$(kc -n "${KAGENT_NAMESPACE}" get "remotemcpservers.api.kagent.dev/${s}" -o jsonpath='{.status.discoveredTools[*].name}')"
done

section "PoC workloads"
kc -n poc-tools get pods
kc -n demo-apps get pods

section "Observability"
kc -n observability get pods

section "Recent controller warnings"
kc -n "${KAGENT_NAMESPACE}" logs deploy/kagent-controller --since=10m 2>/dev/null | grep -iE '"level":"(warn|error)"' | tail -10
