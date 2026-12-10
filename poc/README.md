# Proof of Concept: kagent 1.x on kind

A self-contained lab that installs kagent with Agent Substrate on a local kind cluster, then builds up from
consuming built-in capabilities to composing a governed, multi-tool triage agent.

## What you will build

```mermaid
flowchart TB
    subgraph kagent["namespace kagent"]
        MC[ModelConfig<br/>default-model-config]
        H1[Harness kagent-default<br/>installed]
        H2[Harness sre-standard<br/>platform-owned, compaction]
        TS[RemoteMCPServer<br/>kagent-tool-server]
        R1[RemoteMCPServer<br/>runbook-mcp]
        R2[RemoteMCPServer<br/>runbook-mcp-actions]
        EP[EgressPolicy github-api]
        T1[AgentTemplate log-analyst]
        T2[AgentTemplate sre-triage]
        A1[Agent k8s-readonly<br/>inline template]
        A2[Agent sre-triage]
        ST[SandboxTemplate python-tools]
    end
    subgraph tools["namespace poc-tools"]
        RB[runbook-mcp Deployment]
    end
    subgraph demo["namespace demo-apps"]
        D1[checkout: CrashLoopBackOff]
        D2[payments: ImagePullBackOff]
        D3[inventory: Pending]
    end
    A1 --> H1
    A1 --> MC
    A1 --> TS
    A2 --> T2
    A2 --> H2
    A2 --> EP
    T2 --> TS
    T2 --> R1
    T2 -- requireApproval --> R2
    T2 -- subAgent --> T1
    T1 --> TS
    R1 & R2 --> RB
    TS -.reads.-> demo
```

| Step | Concept demonstrated | Files |
| --- | --- | --- |
| 1 | kind configured for pod certificates and trust bundles | `kind/kind-config.yaml` |
| 2 | Observability backend first, so every revision exports traces | `observability/` |
| 3 | `kagent install` with a CLI config and Helm values overlays | `config/` |
| 4 | Using existing building blocks: default Harness, default model, built-in tool server with an allowlist | `manifests/30-agent-k8s-readonly.yaml` |
| 5 | Creating new capability: custom MCP server, reusable templates, subagent, platform Harness, approvals, egress | `mcp-server/`, `manifests/10-44` |
| 6 | Standalone Sandbox: command execution, file transfer, default-deny egress | `manifests/60-sandboxtemplate.yaml` |

## Prerequisites

- Linux, macOS, or Windows with WSL2. On Windows run everything from a WSL2 shell; gVisor runs inside the kind
  node and needs a Linux kernel underneath.
- Docker with at least 4 CPUs and 8 GiB of memory allocated. With Docker Desktop on WSL2, Docker gets half of
  the machine's RAM by default; raise it with `%USERPROFILE%\.wslconfig` as shown in
  [STEP-BY-STEP-POWERSHELL.md](STEP-BY-STEP-POWERSHELL.md#01-give-docker-enough-memory).
- `kind` (a release that ships `kindest/node:v1.35.0`), `kubectl`, `helm` 3.17+, `curl`, `make`.
- An API key for one model provider: Google Gemini (`gemini-3.5-flash-lite` by default), OpenAI (`gpt-5-mini`),
  or Anthropic (`claude-haiku-4-5`). All scenarios use the default ModelConfig, so they run unchanged on any of
  them.

```bash
export KAGENT_PROVIDER=Gemini    GOOGLE_API_KEY=AIza...
# or
export KAGENT_PROVIDER=OpenAI    OPENAI_API_KEY=sk-...
# or
export KAGENT_PROVIDER=Anthropic ANTHROPIC_API_KEY=sk-ant-...
```

## Run it

To run each command yourself instead of using `make`, follow [STEP-BY-STEP.md](STEP-BY-STEP.md) (bash) or
[STEP-BY-STEP-POWERSHELL.md](STEP-BY-STEP-POWERSHELL.md) (Windows PowerShell).

```bash
make prereqs          # tools, Docker resources, API key
make cluster          # kind cluster kagent-poc on Kubernetes 1.35
make observability    # Jaeger + OpenTelemetry Collector
make install          # kagent CLI + kagent install (Substrate, PostgreSQL, kagent)
make deploy           # runbook-mcp, MCP servers, templates, Harness, agents, broken demo apps
make verify           # state of every layer
```

`make up` runs all of the above in order. Expect 15 to 25 minutes on a first run, mostly image pulls and the
first golden snapshot per agent.

## Scenario 1: use what is installed

```bash
make scenario-readonly
```

The `k8s-readonly` Agent is a single resource: an inline template on the default Harness, using the default
ModelConfig and five read-only tools from the built-in tool server. It should report the three unhealthy
services with evidence (the `FATAL: required setting PAYMENTS_URL is not set` log line, the `ErrImagePull`
event, the `FailedScheduling ... Insufficient cpu` event). Asked to delete a Deployment, it declines: the
allowlist means the model never sees a delete tool.

What to observe:

```bash
kubectl -n kagent get agents.api.kagent.dev k8s-readonly -o yaml | yq .status
kubectl -n kagent get pods -l kagent.dev/worker-pool-name=kagent-default   # Workers, not per-agent Pods
```

## Scenario 2: compose a governed triage agent

```bash
make scenario-triage
```

`sre-triage` composes:

- `AgentTemplate sre-triage` with its prompt in a ConfigMap (`systemPromptFrom`),
- read tools from `kagent-tool-server` and `runbook-mcp`,
- the write tool `record_incident_note` behind `requireApproval: true` (via `runbook-mcp-actions`),
- the `log-analyst` template as an in-process subagent,
- the platform Harness `sre-standard` with context compaction,
- the `github-api` EgressPolicy.

The run pauses in `input-required` when the agent wants to record an incident note. While it waits, the Actor
is suspended and holds no Worker slot. Approve in the UI (`kagent dashboard`), then:

```bash
poc/scripts/05-run-scenarios.sh notes <session-id>
```

Edit `manifests/40-sre-triage-prompt.yaml`, re-apply it, and watch `status.latestSuccessfulRevision` change.
Existing Sessions keep the old revision; new Sessions get the new one.

## Scenario 3: egress policy

```bash
make scenario-egress
```

Both agents have the ADK's built-in shell tool. `sre-triage` can reach `https://api.github.com` because it
selects the `github-api` EgressPolicy; `example.com` is denied. `k8s-readonly` selects no policy and cannot
reach GitHub at all. Neither can see the model API key: it is injected by the Substrate egress gateway.

## Scenario 4: standalone sandbox

```bash
make sandbox
```

Prepares `SandboxTemplate python-tools` (a digest-pinned `python:3.13-slim`), creates a Sandbox, runs Python,
uploads a CSV, computes a result in `/data/workspace`, downloads it, and shows that outbound network access is
denied by default. The sandbox is deleted on exit.

## Observability

```bash
kubectl --context kind-kagent-poc -n observability port-forward svc/jaeger 16686:16686
```

Open http://localhost:16686 and search for the service named after an agent (for example `sre-triage`). A
triage trace shows the `a2a.request` segment, `invoke_agent` for the root agent and the `log_analyst` subagent,
model calls with token usage, and `execute_tool` spans for every MCP call. The approval produces a second
segment linked to the first with `kagent.invocation.relationship=resume_origin`.

## Experiments to try

| Experiment | How | What it shows |
| --- | --- | --- |
| Break a reference | Change `runbook-mcp` to `runbook-mcp-x` in `41-agenttemplates.yaml` and apply | `ResolvedRefs=False`; the previous revision keeps serving new Sessions |
| Short DNS name | Change the RemoteMCPServer URL to `http://runbook-mcp.poc-tools:8000/mcp` | Tools disappear for the run: DNS for names outside egress rules is refused |
| Idle economics | Create ten sessions, send one message each, then watch Worker Pods | Worker count does not change; Actors suspend after each turn |
| Swap runtime | Point an Agent at `claude-default` with an Anthropic ModelConfig | Same template, different runtime |
| Remove the allowlist | Delete the `tools:` list on a binding | Warning on the Agent; every tool, including mutating ones, is exposed |
| Rotate a secret | Update the model API key Secret | Picked up by the gateway within minutes without a new revision |

## Clean up

```bash
make down
```
