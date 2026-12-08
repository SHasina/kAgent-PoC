# 06 - Agent Substrate

Agent Substrate ([github.com/kagent-dev/substrate](https://github.com/kagent-dev/substrate)) is the runtime
layer under kagent 1.0. It is a Kubernetes-native system for running many stateful, sandboxed workloads on a
small pool of warm Pods. kagent is one client of it; Substrate itself knows nothing about prompts or models.

> kagent decides what an agent does. Agent Substrate decides where it runs.

## The problem it solves

Agents are idle most of the time: a conversation does a few seconds of work, then waits minutes or days for
the next human message. A Pod per agent (the 0.x model) or a Pod per conversation pays for that idle time in
reserved CPU, memory, and scheduling overhead, and still does not isolate conversations from each other.

Substrate decouples the agent's lifecycle from Pod infrastructure:

- Workloads run as **Actors** inside sandboxes hosted by pre-provisioned **Worker** Pods.
- When an Actor goes idle it is **suspended** to a snapshot and its Worker slot is freed.
- When a request arrives it is **resumed** onto any Worker with room, not necessarily the one it left.

Upstream figures: resume in under 500 ms, more than 500 activations per second, and 10x to 30x
oversubscription (a demo runs about 250 stateful Actors on 8 physical Pods). Treat these as upper bounds you
should validate on your own hardware and images.

## Object model

```mermaid
flowchart TB
    subgraph k8s["Kubernetes resources (ate.dev/v1)"]
        WP[WorkerPool<br/>replicas, workerImage,<br/>sandboxClasses + SandboxConfig ref]
        SC[SandboxConfig<br/>gvisor-default, microvm]
    end
    subgraph api["Substrate API objects (ate-api, PostgreSQL)"]
        ATS[Atespace<br/>isolation boundary and identity prefix]
        AT[ActorTemplate<br/>immutable: image, command, env,<br/>limits, volumes, egress, pool selector]
        A[Actor<br/>atespace/name]
        SNAP[ActorSnapshot<br/>immutable]
        TAG[ActorSnapshotTag<br/>retention pin]
    end
    subgraph pods["Pods"]
        W1[Worker Pod 1]
        W2[Worker Pod 2]
    end
    WP --> W1 & W2
    WP --> SC
    AT --> A
    ATS --> A
    A -- running on --> W1
    A -- suspend --> SNAP
    SNAP -- resume --> W2
    TAG --> SNAP
```

| Concept | Description |
| --- | --- |
| **WorkerPool** | Kubernetes resource declaring how many Workers to keep and which sandbox classes they support. Has a scale subresource for HPA. Must exist before agents compile |
| **Worker** | A pre-provisioned Pod that hosts many Actors (capacity reported per Worker, 1000 slots in shipped builds). Workers belong to no atespace |
| **SandboxConfig** | Cluster-scoped configuration for a sandbox runtime; standard ones are `gvisor-default` and `microvm` |
| **ActorTemplate** | Immutable specification of an Actor: image, command, env, CPU and memory limits, volumes, sandbox class, WorkerPool selector, egress. kagent creates one per prepared revision. A new revision means a new template |
| **Actor** | A running or suspended instance, addressed by `atespace/name`, with its own SPIFFE identity |
| **Atespace** | The isolation boundary and first half of an Actor's identity. Named after namespaces but cluster-wide and independent: no RBAC enforcement, survives namespace deletion |
| **ActorSnapshot** | Immutable capture of an Actor's durable state. Fidelity can be `VOLUMES` (durable directories) or include memory |
| **ActorSnapshotTag** | A retention pin that prevents garbage collection; kagent checkpoints are tags |

## Components

| Component | Role |
| --- | --- |
| `ate-api` | Control plane gRPC API for Actors, ActorTemplates, snapshots, tags, atespaces; placement |
| `atecontroller` | Reconciles WorkerPool resources |
| `ate-idp-server` | OpenID discovery and JWKS for Actor JWT verification (`https://idp.ate-system.svc`) |
| `atelet` | Node DaemonSet supervising Worker Pods, coordinating snapshots, transferring state, caching images |
| `ateworker-gvisor` / `ateworker-microvm` | Worker images that execute checkpoint and restore inside the Pod |
| `atenet` | Envoy-based routing: the mTLS ingress router to Actors and the egress gateway |
| Credential provider | Resolves `ate-secret://` references to Kubernetes Secrets for header injection |
| `podcertcontroller` | Pod certificate signer used where the cluster lacks one |
| `kubectl ate` | Administrative CLI plugin |

## Lifecycle

```mermaid
stateDiagram-v2
    [*] --> Golden: ActorTemplate created
    Golden --> GoldenSnapshot: runtime boots, fetches bootstrap bundle, becomes ready
    GoldenSnapshot --> Suspended: Session created (Actor starts suspended)
    Suspended --> Resuming: request arrives at atenet router
    Resuming --> Running: placed on a Worker, volumes restored
    Running --> Suspending: turn complete or input-required, lifecycle worker claims idle boundary
    Suspending --> Suspended: VOLUMES snapshot written, Worker slot freed
    Running --> Deleted: Session deleted (no final snapshot)
    Suspended --> Deleted: Session deleted or idle TTL expired
    Suspended --> Tagged: checkpoint created
    Tagged --> Suspended: fork creates a new Actor from the tag
```

Key behaviors:

- **Golden snapshot.** Each ActorTemplate first boots one golden Actor, which loads configuration and writes it
  to its durable directory, then snapshots. Every Session starts from this snapshot.
- **Suspend.** After a task reaches a terminal or waiting state, kagent's lifecycle worker suspends the Actor
  and records the exact snapshot. The Session stays logically `READY`.
- **Resume.** Substrate ingress resumes the Actor transparently on the next authorized request. A new container
  starts and durable directories are restored. In-memory process state is not preserved at `VOLUMES` fidelity.
- **Placement.** For each resume, Substrate samples two Workers that have a free slot and enough CPU and memory
  for the ActorTemplate's limits, and picks the less loaded one (load is the higher of slot fill ratio and
  committed resource ratio). Default limits per Actor are 1 CPU and 1 GiB.
- **Retries.** If a golden build fails, kagent deletes and recreates the ActorTemplate on a backoff schedule
  (15 s, 1 min, 4 min, then every 10 min, with jitter), reporting `ActorTemplateRetrying` in status.

## How kagent maps onto Substrate

| kagent | Substrate |
| --- | --- |
| Agent namespace | Atespace (named after it) |
| Harness `spec.substrate.workerPoolRef` | WorkerPool selection via labels `kagent.dev/worker-pool-name` and `kagent.dev/worker-pool-namespace` |
| Prepared revision | ActorTemplate (plus golden snapshot) |
| Session | Actor |
| Checkpoint | ActorSnapshotTag |
| Fork | New Actor restored from a tag |
| Sandbox (standalone) | Actor from a SandboxTemplate's ActorTemplate, with the sandbox guest binary |
| `config.runtimeDefaults.cpu` / `.memory` | ActorTemplate resource limits |
| ModelConfig API key | `ate-secret://k8s.io/default/<ns>/<secret>/<key>` binding on the egress gateway |

## Inspecting Substrate in the PoC

```bash
kubectl get workerpools.ate.dev -A
kubectl get pods -n kagent -l kagent.dev/worker-pool-name=kagent-default
kubectl get pods -n ate-system
kubectl logs -n ate-system ds/atelet --tail=100
```

`kubectl ate` (installed from the Substrate release) lists Actors, templates, and snapshots. The kagent
installer grants the shared `ate-system:ate-client` ServiceAccount owner access so the plugin works with its
default credentials; in production, scope that access.

## Operating considerations

| Topic | Guidance |
| --- | --- |
| Worker sizing | Set Worker resource limits so capacity reporting reflects reality; Actors are placed against committed resources |
| Pool segmentation | Use separate WorkerPools for different sandbox classes, node types, or tenants. Labels must name the pool's own namespace to keep placement namespace-scoped |
| Changing sandbox class | Changes the revision digest. Existing Sessions stay pinned but the pool decides runtime selection; use a new pool if old revisions must keep the old class |
| Snapshot storage | Bundled RustFS is for development; use S3 or GCS with lifecycle rules in production |
| Image cache | atelet keeps a node-local image cache (`/var/lib/ate/image-cache`); format changes between releases require draining Actors on the node first |
| Upgrades | Upgrade Substrate CRDs, control plane, workers, and kagent together; Substrate databases from early alphas cannot be upgraded in place |

Next: [07 - Sandboxes and SandboxAgent](07-sandboxes.md).
