#!/usr/bin/env bash
# Installs the kagent CLI (if needed) and runs `kagent install`, which deploys Substrate,
# PostgreSQL, kagent, a WorkerPool, default Harnesses, and the default ModelConfig.
# shellcheck source=poc/scripts/env.sh
source "$(dirname "$0")/env.sh"
require kubectl helm curl

if ! command -v kagent >/dev/null 2>&1 || ! kagent version 2>/dev/null | grep -q "${KAGENT_VERSION#v}"; then
  log "Installing kagent CLI ${KAGENT_VERSION} into ${LOCAL_BIN}"
  mkdir -p "${LOCAL_BIN}"
  curl -fsSL https://raw.githubusercontent.com/kagent-dev/kagent/refs/heads/main/scripts/get-kagent \
    | KAGENT_INSTALL_DIR="${LOCAL_BIN}" USE_SUDO=false bash -s -- --version "${KAGENT_VERSION}"
fi
kagent version

log "Selecting kube context ${KUBE_CONTEXT}"
kubectl config use-context "${KUBE_CONTEXT}" >/dev/null

provider_args=()
[ -z "${KAGENT_PROVIDER}" ] || provider_args=(--provider "${KAGENT_PROVIDER}")

log "Running kagent install ${provider_args[*]:-}"
info "this pulls Substrate, PostgreSQL, and kagent images; expect 5 to 15 minutes on first run"
kagent_cli install "${provider_args[@]}"

log "Waiting for control plane"
kc -n ate-system wait --for=condition=Available deploy --all --timeout=10m
kc -n "${KAGENT_NAMESPACE}" wait --for=condition=Available deploy --all --timeout=10m

log "Installed resources"
kc get workerpools.ate.dev -A
kc -n "${KAGENT_NAMESPACE}" get harnesses.api.kagent.dev,modelconfigs.api.kagent.dev,remotemcpservers.api.kagent.dev
