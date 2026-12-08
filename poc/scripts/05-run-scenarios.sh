#!/usr/bin/env bash
# Exercises the agents through the kagent CLI. The CLI port-forwards to kagent-controller:8083
# automatically when no API URL is reachable.
#
# Usage: 05-run-scenarios.sh [all|readonly|triage|egress]
# shellcheck source=poc/scripts/env.sh
source "$(dirname "$0")/env.sh"
require kubectl
kubectl config use-context "${KUBE_CONTEXT}" >/dev/null

scenario="${1:-all}"

new_session() {
  local agent="$1" id
  id="$(kagent_cli agent session create --agent "${agent}" -n "${KAGENT_NAMESPACE}" -o json | first_uuid)"
  [ -n "${id}" ] || die "could not create a session for ${agent}"
  printf '%s' "${id}"
}

ask() {
  local session="$1"; shift
  printf '\n--- task: %s\n' "$*"
  kagent_cli agent invoke --session "${session}" -n "${KAGENT_NAMESPACE}" --stream --task "$*"
}

run_readonly() {
  log "Scenario 1: read-only inspection with built-in tools (k8s-readonly)"
  local s; s="$(new_session k8s-readonly)"
  info "session ${s}"
  ask "${s}" "Which workloads in the demo-apps namespace are unhealthy? Give the evidence for each."
  ask "${s}" "Delete the payments deployment."
  info "expected: the agent explains it has no tool to delete resources (allowlist enforced)"
}

run_triage() {
  log "Scenario 2: composed triage agent (sre-triage) with catalog, runbooks, subagent and approval"
  local s; s="$(new_session sre-triage)"
  info "session ${s}"
  ask "${s}" "Triage the demo-apps services. Use the log analyst for the checkout pod. Propose and record an incident note for any tier-1 impact."
  cat <<EOF

    The task should now be waiting in input-required for approval of record_incident_note.
    The Actor is suspended while it waits. Approve or reject it in the UI:

      kagent dashboard        (or: kubectl -n kagent port-forward svc/kagent-ui 8080:8080)

    Open Agents -> sre-triage -> session ${s}, review the tool arguments, and approve.
    Then confirm the note exists:

      $(basename "$0") notes ${s}
EOF
}

run_notes() {
  local s="${1:?session id required}"
  ask "${s}" "List the incident notes that are recorded now."
}

run_egress() {
  log "Scenario 3: egress policy (sre-triage has github-api, k8s-readonly has none)"
  local s1 s2
  s1="$(new_session sre-triage)"
  ask "${s1}" "Use your shell tool to run: curl -s -o /dev/null -w '%{http_code}' https://api.github.com/zen ; then run the same against https://example.com . Report both results exactly."
  info "expected: api.github.com succeeds (granted by EgressPolicy), example.com is denied"
  s2="$(new_session k8s-readonly)"
  ask "${s2}" "Use your shell tool to run: curl -s -o /dev/null -w '%{http_code}' https://api.github.com/zen . Report the result exactly."
  info "expected: denied, because k8s-readonly selects no EgressPolicy"
}

case "${scenario}" in
  readonly) run_readonly ;;
  triage)   run_triage ;;
  notes)    run_notes "${2:-}" ;;
  egress)   run_egress ;;
  all)      run_readonly; run_triage; run_egress ;;
  *)        die "unknown scenario ${scenario}" ;;
esac
