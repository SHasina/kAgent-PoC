#!/usr/bin/env bash
# Deletes the lab cluster. Everything, including the bundled PostgreSQL and snapshots, lives in it.
# shellcheck source=poc/scripts/env.sh
source "$(dirname "$0")/env.sh"
require kind

if kind get clusters 2>/dev/null | grep -qx "${KIND_CLUSTER_NAME}"; then
  log "Deleting kind cluster ${KIND_CLUSTER_NAME}"
  kind delete cluster --name "${KIND_CLUSTER_NAME}"
else
  log "kind cluster ${KIND_CLUSTER_NAME} does not exist"
fi
