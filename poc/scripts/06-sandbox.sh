#!/usr/bin/env bash
# Prepares a SandboxTemplate and runs a command in a standalone Sandbox.
# shellcheck source=poc/scripts/env.sh
source "$(dirname "$0")/env.sh"
require kubectl
kubectl config use-context "${KUBE_CONTEXT}" >/dev/null

log "Applying SandboxTemplate python-tools"
kc apply -f "${POC_DIR}/manifests/60-sandboxtemplate.yaml"
kc -n "${KAGENT_NAMESPACE}" wait sandboxtemplates.api.kagent.dev/python-tools --for=condition=Ready --timeout=15m

log "Creating a Sandbox"
request_id="$(uuid)"
sandbox="$(kagent_cli sandbox create python-tools --request-id "${request_id}" -n "${KAGENT_NAMESPACE}" -o json | first_uuid)"
[ -n "${sandbox}" ] || die "sandbox creation returned no id"
info "sandbox ${sandbox} (request ${request_id})"

cleanup() { kagent_cli sandbox delete "${sandbox}" -n "${KAGENT_NAMESPACE}" >/dev/null 2>&1 || true; }
trap cleanup EXIT

log "Running commands inside the sandbox"
kagent_cli sandbox exec "${sandbox}" -n "${KAGENT_NAMESPACE}" -- python3 -c \
  'import platform, os; print(platform.platform()); print("cwd", os.getcwd()); print(sum(range(10**6)))'
# shellcheck disable=SC2016 # expanded inside the sandbox, not locally
kagent_cli sandbox exec "${sandbox}" -n "${KAGENT_NAMESPACE}" -- sh -c \
  'echo "kernel: $(uname -r)"; dmesg 2>/dev/null | head -2 || true'
info "a gVisor kernel reports itself in uname and dmesg output"

log "File round trip"
tmp="$(mktemp)"
printf 'service,errors\ncheckout,42\npayments,7\n' > "${tmp}"
kagent_cli sandbox upload "${sandbox}" "${tmp}" /data/workspace/errors.csv -n "${KAGENT_NAMESPACE}"
kagent_cli sandbox exec "${sandbox}" -n "${KAGENT_NAMESPACE}" -- python3 -c \
  'import csv; rows=list(csv.DictReader(open("/data/workspace/errors.csv"))); open("/data/workspace/total.txt","w").write(str(sum(int(r["errors"]) for r in rows)))'
kagent_cli sandbox download "${sandbox}" /data/workspace/total.txt "${tmp}.out" -n "${KAGENT_NAMESPACE}"
info "total errors computed in sandbox: $(cat "${tmp}.out")"
rm -f "${tmp}" "${tmp}.out"

log "Egress is denied by default for sandboxes"
kagent_cli sandbox exec "${sandbox}" -n "${KAGENT_NAMESPACE}" -- python3 -c \
  'import urllib.request
try:
    urllib.request.urlopen("https://pypi.org", timeout=5); print("unexpected: reachable")
except Exception as e:
    print("blocked as expected:", type(e).__name__)' || true
