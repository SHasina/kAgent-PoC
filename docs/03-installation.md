# 03 - Installation and Setup

There are two supported paths:

| Path | Use it for | What it installs |
| --- | --- | --- |
| `kagent install` (CLI) | Development, evaluation, this PoC | kagent CRDs, Substrate CRDs, pod-certificate controller, bundled PostgreSQL, `substrate-atelet`, `substrate`, kagent, a WorkerPool, default Harnesses, default ModelConfig |
| Direct Helm | Production, GitOps | Only what you choose; you bring PostgreSQL, object storage, Substrate, CA pools, grants |

`kagent install --dry-run --output-dir ./kagent-install` bridges the two: it renders the exact Helm commands and
merged values the CLI would run, so you can commit them to a GitOps repository.

## Prerequisites

| Requirement | Why |
| --- | --- |
| Kubernetes 1.35 with `PodCertificateRequest`, `ClusterTrustBundle`, `ClusterTrustBundleProjection` feature gates and `certificates.k8s.io/v1beta1` enabled | Substrate and kagent authenticate with projected pod certificates and trust bundles |
| Helm 3.17+ on `PATH` | The CLI installer drives Helm |
| `kubectl` | Port-forwarding and inspection; the CLI port-forwards to `kagent-controller:8083` automatically |
| A model provider API key | `OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, `AZURE_OPENAI_API_KEY`, `GOOGLE_API_KEY`, or a reachable Ollama |
| Linux nodes able to run gVisor | Default sandbox class. microVM additionally needs KVM (nested KVM on virtualized hosts) |

On Windows, run the lab inside a WSL2 distribution with Docker Desktop's WSL integration enabled, or on a Linux
VM. gVisor runs inside the kind node container, so the host kernel must be a Linux kernel.

## Path 1: CLI install on kind (development)

### 1. Create the cluster

The kind configuration in [`poc/kind/kind-config.yaml`](../poc/kind/kind-config.yaml) mirrors the one used by
the kagent project's own CI:

```yaml
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
name: kagent-poc
featureGates:
  ClusterTrustBundle: true
  ClusterTrustBundleProjection: true
  PodCertificateRequest: true
runtimeConfig:
  "api/alpha": "false"
  "certificates.k8s.io/v1beta1": "true"
nodes:
  - role: control-plane
```

A single node keeps the footprint small (the bundled stack needs roughly 4 CPUs and 8 GiB of memory available
to Docker) and matches the topology the kagent project tests against.

```bash
kind create cluster --config poc/kind/kind-config.yaml --image kindest/node:v1.35.0 --wait 120s
```

### 2. Install the CLI

```bash
curl -sL https://raw.githubusercontent.com/kagent-dev/kagent/refs/heads/main/scripts/get-kagent \
  | bash -s -- --version v1.0.1
kagent version
```

The script installs to `/usr/local/bin` with `sudo`. Set `KAGENT_INSTALL_DIR` and `USE_SUDO=false` to install
elsewhere. Release binaries exist for `linux-amd64`, `linux-arm64`, `darwin-amd64`, `darwin-arm64`, and
`windows-amd64`.

### 3. Install kagent and Substrate

```bash
export OPENAI_API_KEY=...            # or ANTHROPIC_API_KEY with --provider Anthropic
kagent install                        # default provider: OpenAI, model gpt-5-mini (Responses API)
# kagent install --provider Anthropic
```

The installer plan, in order:

1. `kagent-crds` and `substrate-crds` charts.
2. Substrate prerequisites: CA pools, RustFS credentials Secret, namespace labels (`ate.dev/api-access=true` on
   the kagent namespace).
3. Pod-certificate controller (`podcertificate-controller-system`).
4. Development PostgreSQL (`postgres:18-alpine`) with separate owner and read/write roles for kagent and
   Substrate. No pgvector, so long-term memory is unavailable on this database.
5. `substrate-atelet` (waits for the DaemonSet rollout), then `substrate` in `ate-system` with preview gates
   `PerTemplateSnapshotLocation` and `GoldenEgressPolicy`.
6. kagent, with a WorkerPool named `kagent-default` and Harnesses `kagent-default`, `codex-default`,
   `claude-default`, plus `default-model-config` and the `kagent-tool-server` RemoteMCPServer.

### 4. Verify

```bash
kubectl get pods -n ate-system
kubectl get pods -n kagent
kubectl get workerpools.ate.dev -A
kubectl get harnesses,modelconfigs,remotemcpservers -n kagent
kagent agent list -n kagent
```

Open the UI with `kagent dashboard` or `kubectl -n kagent port-forward svc/kagent-ui 8080:8080`.

### CLI configuration file

`kagent --config <file>` reads a YAML configuration. The `install` section selects the provider, chart versions,
and Helm values files per release:

```yaml
install:
  defaultModelProvider: Anthropic
  kagent:
    valuesFiles:
      - poc/config/kagent-values.yaml
  substrate:
    valuesFiles: []
```

Values precedence, lowest to highest: chart defaults, CLI built-in values, configured values files, `--set`
overrides. See [`poc/config/kagent-cli.yaml`](../poc/config/kagent-cli.yaml).

## Path 2: Direct Helm (production)

Direct Helm gives you control over every dependency. The kagent chart does not deploy PostgreSQL or Substrate.

```mermaid
flowchart LR
    A[Kubernetes 1.35+<br/>feature gates] --> B[PostgreSQL<br/>run setup.sql for kagent and substrate roles]
    A --> C[Object storage<br/>S3 or GCS bucket for snapshots]
    B --> D[substrate-crds]
    C --> D
    D --> E[CA pools<br/>actor-id, egress-mitm, service-dns, pod-identity, postgres]
    E --> F[substrate-atelet DaemonSet]
    F --> G[substrate<br/>preview gates, ingressAllowedSPIFFEIDs,<br/>credentialProvider namespace grants]
    G --> H[kagent-crds]
    H --> I[kagent<br/>database Secrets, WorkerPool, Harnesses]
```

Checklist distilled from the upstream chart documentation:

| Item | Detail |
| --- | --- |
| Install order | `kagent-crds` before `kagent`; Substrate CRDs, control plane, and workers upgraded together with kagent |
| Database | Run `go/core/pkg/postgressetup/setup.sql` as a DBA; supply owner and read/write connection Secrets; enable pgvector if you want long-term memory |
| Namespace label | `kubectl label namespace kagent ate.dev/api-access=true` |
| Actor ingress allowlist | Substrate `atenetRouter.ingressAllowedSPIFFEIDs` must include `spiffe://cluster.local/ns/kagent/sa/kagent-controller`; an empty list denies all traffic |
| Substrate authorization | Grant the controller identity owner access through `ateApi.authorization.bootstrapOwners` |
| Preview gates | Substrate `preview: [PerTemplateSnapshotLocation, GoldenEgressPolicy]` |
| Credential grants | Substrate `credentialProvider.namespacePolicies` mapping each agent atespace to the namespaces holding its Secrets |
| Actor JWT | `config.substrate.actorJwtIssuer` matches Substrate `ateApi.actorJWTIssuer` |
| Cluster domain | `global.clusterDomain` set correctly; every runtime-facing URL must be a full DNS name |
| Runtime limits | `config.runtimeDefaults.cpu` and `.memory` (default 1 CPU, 1Gi per Actor) |
| CA rotation | CLI-created CAs expire after one year and are not renewed automatically; own rotation in production |
| Images | Mirror and digest-pin harness images; set `global.imageRegistry` for air-gapped clusters |

## Production sizing notes

- **WorkerPool capacity.** Each Worker reports a maximum Actor count (1000 in shipped builds) and its CPU and
  memory. Set resource limits on Workers so placement sees real capacity. WorkerPool exposes a scale
  subresource, so it can be driven by an HPA.
- **Snapshot storage.** Every idle Session holds a snapshot; checkpoints hold tagged copies. Size the bucket and
  define lifecycle rules for checkpoint retention, which kagent does not bound.
- **Session TTL.** `config.sessions.idleTtl` (default `604800s`) controls automatic expiry; audit history and
  checkpoints remain in PostgreSQL after expiry and need their own retention policy.
- **Gateway replicas.** Multi-replica A2A gateway coordination is not implemented in 1.0; plan for a single
  active gateway or validate behavior before scaling out.

## Uninstall

```bash
kagent uninstall                      # add --delete-worker-pools to remove self-managed WorkerPools
kind delete cluster --name kagent-poc
```

Uninstall preserves external databases and the kagent namespace.

Next: [04 - Using and creating agents](04-using-and-creating-agents.md).
