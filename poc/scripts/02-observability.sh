#!/usr/bin/env bash
# Installs Jaeger and an OpenTelemetry Collector before kagent, so the controller and agent
# runtimes export to a live endpoint from their first revision.
# shellcheck source=poc/scripts/env.sh
source "$(dirname "$0")/env.sh"
require kubectl helm

log "Deploying Jaeger"
kc apply -f "${POC_DIR}/observability/jaeger.yaml"

log "Deploying OpenTelemetry Collector (chart ${OTEL_CHART_VERSION})"
helm repo add open-telemetry https://open-telemetry.github.io/opentelemetry-helm-charts >/dev/null 2>&1 || true
helm repo update open-telemetry >/dev/null
helm upgrade --install otel-collector open-telemetry/opentelemetry-collector \
  --kube-context "${KUBE_CONTEXT}" \
  --namespace observability \
  --version "${OTEL_CHART_VERSION}" \
  --values "${POC_DIR}/observability/otel-collector-values.yaml" \
  --wait --timeout 5m

kc -n observability rollout status deploy/jaeger --timeout=3m
info "Jaeger UI: kubectl --context ${KUBE_CONTEXT} -n observability port-forward svc/jaeger 16686:16686"
