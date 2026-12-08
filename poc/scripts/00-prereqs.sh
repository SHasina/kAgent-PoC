#!/usr/bin/env bash
# Checks local tooling and resources before creating the lab.
# shellcheck source=poc/scripts/env.sh
source "$(dirname "$0")/env.sh"

log "Checking required tools"
require docker kind kubectl helm curl
info "docker  $(docker version --format '{{.Server.Version}}' 2>/dev/null || echo 'daemon not reachable')"
info "kind    $(kind version)"
info "kubectl $(kubectl version --client -o yaml | grep gitVersion | head -1 | awk '{print $2}')"
info "helm    $(helm version --short)"

helm_minor="$(helm version --template '{{.Version}}' | sed -E 's/^v([0-9]+)\.([0-9]+).*/\1 \2/')"
read -r major minor <<<"${helm_minor}"
if [ "${major}" -lt 3 ] || { [ "${major}" -eq 3 ] && [ "${minor}" -lt 17 ]; }; then
  die "Helm 3.17 or later is required"
fi

log "Checking container runtime resources"
cpus="$(docker info --format '{{.NCPU}}' 2>/dev/null || echo 0)"
mem_gib="$(( $(docker info --format '{{.MemTotal}}' 2>/dev/null || echo 0) / 1024 / 1024 / 1024 ))"
info "docker reports ${cpus} CPUs and ${mem_gib} GiB memory"
if [ "${cpus}" -lt 4 ] || [ "${mem_gib}" -lt 7 ]; then
  info "WARNING: the stack needs about 4 CPUs and 8 GiB; Worker or PostgreSQL Pods may stay Pending"
fi
os_type="$(docker info --format '{{.OSType}}' 2>/dev/null || echo unknown)"
[ "${os_type}" = "linux" ] || die "Docker must run Linux containers (got ${os_type})"

log "Checking model provider credentials"
case "${KAGENT_PROVIDER:-OpenAI}" in
  OpenAI)      [ -n "${OPENAI_API_KEY:-}" ]       || die "export OPENAI_API_KEY (or set KAGENT_PROVIDER)" ;;
  Anthropic)   [ -n "${ANTHROPIC_API_KEY:-}" ]    || die "export ANTHROPIC_API_KEY" ;;
  AzureOpenAI) [ -n "${AZURE_OPENAI_API_KEY:-}" ] || die "export AZURE_OPENAI_API_KEY" ;;
  Gemini)      [ -n "${GOOGLE_API_KEY:-}${GEMINI_API_KEY:-}" ] || die "export GOOGLE_API_KEY" ;;
  *)           info "provider ${KAGENT_PROVIDER}: credentials not checked" ;;
esac
info "ok"
