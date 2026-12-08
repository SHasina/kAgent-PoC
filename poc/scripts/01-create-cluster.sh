#!/usr/bin/env bash
# Creates the kind cluster with the feature gates Agent Substrate requires.
# shellcheck source=poc/scripts/env.sh
source "$(dirname "$0")/env.sh"
require kind kubectl

if kind get clusters 2>/dev/null | grep -qx "${KIND_CLUSTER_NAME}"; then
  log "kind cluster ${KIND_CLUSTER_NAME} already exists"
else
  log "Creating kind cluster ${KIND_CLUSTER_NAME} (${KIND_NODE_IMAGE})"
  kind create cluster \
    --name "${KIND_CLUSTER_NAME}" \
    --config "${POC_DIR}/kind/kind-config.yaml" \
    --image "${KIND_NODE_IMAGE}" \
    --wait 120s
fi

log "Verifying cluster capabilities"
kc version -o yaml | grep -E 'gitVersion' | sed 's/^/    /'
kc api-resources --api-group=certificates.k8s.io | grep -qi podcertificaterequest \
  || die "PodCertificateRequest API not served; recreate the cluster with poc/kind/kind-config.yaml"
kc api-resources --api-group=certificates.k8s.io | grep -qi clustertrustbundle \
  || die "ClusterTrustBundle API not served"
info "PodCertificateRequest and ClusterTrustBundle APIs are available"
