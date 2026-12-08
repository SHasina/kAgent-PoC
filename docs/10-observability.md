# 10 - Observability

Observing an agent platform means answering four questions quickly:

1. **Is configuration healthy?** Did my Agent compile and prepare?
2. **Is the runtime healthy?** Are Workers, Actors, and the control plane up, and are Sessions resuming?
3. **What did the agent do?** Which model calls, tool calls, subagents, and approvals produced this answer?
4. **What did it cost?** Tokens, latency, and compute per agent, model, and team.

## 1. Configuration health: status conditions

`Agent.status` is the first stop for any problem.

| Condition | Meaning when `False` |
| --- | --- |
| `Accepted` | The spec is invalid or unsupported |
| `ResolvedRefs` | A referenced AgentTemplate, Harness, ModelConfig, RemoteMCPServer, ConfigMap, or subagent template is missing, cyclic, or not allowed from this namespace |
| `Compatible` | The template and Harness cannot be compiled together (for example no ModelConfig for a managed runtime, oversized environment value, invalid workload image) |
| `EgressPoliciesApplied` | A referenced EgressPolicy is missing, invalid, or conflicts; compilation continues but new grants are held |
| `Ready` | Runtime preparation failed or is pending; reasons include `WorkerPoolNotFound`, `RevisionInvalid`, `RuntimePreparationFailed`, `ActorTemplateRetrying`, `ActorTemplateRejected` |

```bash
kubectl get agents -n kagent
kubectl get agent sre-triage -n kagent -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.reason}: {.message}{"\n"}{end}'
kubectl get remotemcpserver -n kagent -o custom-columns=NAME:.metadata.name,TOOLS:.status.discoveredTools[*].name
kubectl get sandboxtemplates -n kagent
```

Status deliberately never contains raw backend errors (they can quote configuration). The one allowlisted
detail is `could not pull image <ref>` for images named in the template. For full errors, read controller logs:

```bash
kubectl logs -n kagent deploy/kagent-controller --since=15m | grep -i -E 'error|warn'
```

Logs from the Go and Python components are single-line JSON with `trace_id` and `span_id` inside spans, so they
correlate directly with traces.

## 2. Runtime health

| Signal | Where |
| --- | --- |
| Control plane pods | `kubectl get pods -n kagent`, `kubectl get pods -n ate-system` |
| Worker Pods | `kubectl get pods -n kagent -l kagent.dev/worker-pool-name=kagent-default` |
| WorkerPool | `kubectl get workerpools.ate.dev -A -o wide` |
| Substrate node agent | `kubectl logs -n ate-system ds/atelet` |
| Controller metrics | `/metrics` on port 8443 when `controller.metrics.enabled`; a ServiceMonitor template is included in the chart |
| Session expiry | Counter `kagent.session.expired` (Prometheus `kagent_session_expired_total`) |
| Revision garbage collection | `kagent.runtime_revision.gc.duration`, `kagent.runtime_revision.gc.pending` |
| RPC and HTTP latency | `rpc.server.call.duration`, `rpc.client.call.duration`, `http.server.request.duration` |
| UI | Agents, Sessions, and Substrate infrastructure views including idle Actor counts |

## 3. Traces: what the agent did

kagent publishes a formal telemetry contract (a Weaver registry) built on the OpenTelemetry GenAI semantic
conventions. One A2A request produces a trace like:

```mermaid
flowchart TB
    S[SERVER span<br/>otelgrpc / otelhttp] --> R[a2a.request<br/>kagent.invocation.segment, a2a.task.id, gen_ai.conversation.id]
    R --> IA[invoke_agent sre-triage<br/>gen_ai.agent.name, gen_ai.request.model]
    IA --> C1[chat model<br/>gen_ai.usage.input_tokens / output_tokens]
    IA --> T1[execute_tool k8s_get_resources]
    IA --> SA[invoke_agent log_analyst<br/>subagent]
    SA --> C2[chat model]
    SA --> T2[execute_tool k8s_get_pod_logs]
    IA --> C3[chat model<br/>final answer]
```

| Runtime | `kagent.runtime` | Who emits `invoke_agent` | Inference spans |
| --- | --- | --- | --- |
| Go ADK | `adk-go` | The ADK (root and each subagent) | The ADK |
| Python ADK | `adk-python` | The ADK | ADK `generate_content` |
| Claude Code, Codex | `claude`, `codex` | kagent wrapper | kagent harness runtime (`chat <model>`, `execute_tool <tool>`) |
| LangGraph, CrewAI, OpenAI Agents, BYO | various | kagent wrapper or upstream instrumentation | Upstream GenAI instrumentation |

Behaviors worth knowing:

- A turn paused for approval and later resumed produces **several segments** for one task. Resumed segments
  carry a link with `kagent.invocation.relationship=resume_origin` to the original segment.
- Conversation, task, and user identity appear only on spans, never on resources or metrics, to keep metric
  cardinality bounded.
- With `OTEL_PROPAGATORS=tracecontext,baggage` on a Harness, the Go ADK adds `gen_ai.agent.name`,
  `gen_ai.conversation.id`, `a2a.task.id` and tool identity to W3C baggage on model and MCP calls, so a
  downstream MCP server can attribute work to an agent and conversation.
- Content capture (`gen_ai.input.messages`, `gen_ai.output.messages`, tool arguments and results) is off by
  default. `captureContent: true` enables it, bounded by `maxCaptureBytes` (16 KiB default, 64 KiB max).

### Enabling export

Controller and runtime telemetry are configured separately:

```yaml
config:
  telemetry:                       # the controller process
    traces:
      endpoint: http://otel-collector.observability.svc.cluster.local:4317
      protocol: grpc
  runtimeDefaults:
    telemetry:                     # every agent runtime (Actor)
      traces:
        endpoint: http://otel-collector.observability.svc.cluster.local:4318/v1/traces
        protocol: http/protobuf
      metrics:
        endpoint: http://otel-collector.observability.svc.cluster.local:4318/v1/metrics
        protocol: http/protobuf
      captureContent: false
      maxCaptureBytes: 16384
```

Rules:

- Use **full DNS names**. Runtime OTLP endpoints are added to the Actor's egress rules automatically, and DNS is
  filtered to those names.
- HTTP endpoints for a single signal include the signal path (`/v1/traces`).
- Keep SDK sampling parent-based AlwaysOn and sample in the collector; per-Harness samplers produce incomplete
  traces.
- Per-runtime overrides go in `Harness.spec.env` (`OTEL_*` variables); controller overrides go in
  `controller.env`. Actors are limited to 32 environment variables in total.

The PoC deploys an OpenTelemetry Collector and Jaeger and points both controller and runtimes at them (see
[`poc/observability`](../poc/observability) and `make observability`).

## 4. Cost and usage

- `gen_ai.usage.*` attributes on inference spans and the `gen_ai.client.inference.*` metrics carry token
  counts per model call. The Claude Code and Codex runtimes record them natively; the ADK records them on its
  own spans.
- `gen_ai.invoke_agent.duration`, `gen_ai.invoke_agent.inference_calls`, and `gen_ai.invoke_agent.tool_calls`
  summarize each invocation.
- The upstream reference collector derives agent-level metrics from spans with the `signaltometrics`
  connector; aggregate by `gen_ai.agent.name` and `gen_ai.request.model` for chargeback.
- Compute cost follows WorkerPool size, not agent count: monitor Worker utilization and idle Actor counts
  rather than Pods per agent.

## Debugging playbook

| Symptom | Check |
| --- | --- |
| Agent never becomes `Ready` | Conditions; controller logs; `kubectl get workerpools.ate.dev -n kagent`; golden Actor image pull |
| Session created but first message hangs | atenet router and atelet logs; Worker Pod capacity; egress to model endpoint |
| Model call fails with DNS errors | Endpoint uses a short service name or IP; use a full DNS name |
| Tools missing from the model's tool list | `RemoteMCPServer.status.discoveredTools`; binding allowlist names; MCP server reachable at its full DNS name; warnings in runtime logs about discovery failure |
| Approval never arrives in the client | Client must activate the HITL extension; task state should be `input-required` |
| Traces missing for agents | `runtimeDefaults.telemetry` endpoint uses full DNS; collector reachable; new revision applied to new Sessions only |

Next: [11 - When to use kagent](11-when-to-use.md).
