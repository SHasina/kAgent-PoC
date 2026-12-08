# 09 - Security Model

Agents combine untrusted input (prompts, tool output, retrieved documents) with privileged capabilities (tools,
credentials, network). kagent 1.0's security model is built around containing that combination.

## Threats and controls

| Threat | Control in kagent 1.0 |
| --- | --- |
| Prompt injection exfiltrates credentials | Credentials never enter the sandbox; the egress gateway substitutes headers at request time |
| Agent reaches arbitrary hosts | Deny-by-default egress; DNS filtered to allowed hostnames; no literal-IP rules |
| One conversation reads another's files | One Actor and one durable directory per Session, in a gVisor or microVM sandbox |
| Agent runs mutating tools unchecked | Tool allowlists per binding; `requireApproval` HITL gating |
| Unauthorized callers invoke agents | Gateway authorization: Session ownership and shares; OIDC proxy authentication |
| Forged runtime writes to task history | TaskStore requires Actor JWTs issued by Substrate and verified against its JWKS |
| Untrusted actor ingress | atenet router requires mTLS and an explicit SPIFFE ID allowlist |
| Supply-chain drift in runtime images | Built-in and BYO images must be digest-pinned; OCI skills and plugins too |
| Agent authors escalate runtime privileges | Harness and WorkerPool are separate resources governed by RBAC and admission policy |
| Shared resources leak across teams | ModelConfig and RemoteMCPServer are same-namespace by default; `allowedNamespaces` must opt in |

## Identity

```mermaid
flowchart LR
    U[User] -->|OIDC via proxy or Kubernetes TokenReview| CTRL[kagent controller]
    CTRL -->|mTLS, SPIFFE spiffe://cluster.local/ns/kagent/sa/kagent-controller| ROUTER[atenet router]
    ROUTER --> ACTOR[Actor<br/>SPIFFE identity per Actor]
    ACTOR -->|Actor JWT injected at egress| TS[TaskStore / Memory]
    ACTOR -->|Actor JWT optional| MCP[MCP servers, model gateways]
```

- **Callers.** The controller supports `insecure` mode for development and OIDC proxy authentication (with
  oauth2-proxy) or Kubernetes TokenReview for real deployments. The A2A gateway authorizes every operation
  against Session ownership and shares.
- **Actors.** Each Actor has its own SPIFFE identity. Substrate mints Actor JWTs and injects them at the egress
  gateway. `ModelConfig.spec.actorJwt`, `RemoteMCPServer.spec.actorJwt`, and `EgressPolicy` authentication can
  forward an Actor JWT to downstream systems, enabling per-agent authorization at an MCP server or model
  gateway.
- **Token passthrough.** `RemoteMCPServer.spec.tokenPassthrough` and `ModelConfig.spec.tokenPassthrough` forward
  the caller's bearer token for federated identity setups.

## Egress and credential injection

```yaml
apiVersion: api.kagent.dev/v1alpha3
kind: EgressPolicy
metadata:
  name: github-api
  namespace: kagent
spec:
  destinations:
    - origin: https://api.github.com
      authentication:
        header: Authorization
        prefix: "Bearer "
        secretKeyRef:
          name: github-token
          key: token
```

- An origin is scheme, DNS name, and optional port. One leftmost wildcard label is allowed
  (`https://*.example.com`). Paths, IPs, and non-HTTP protocols are rejected.
- Up to 16 policies per workload, 1 to 64 destinations each, 256 rules total per Actor.
- The sandbox sends the header with an inert placeholder; the gateway replaces it with `prefix + secret`.
- Credential fetches are authorized by Substrate `credentialProvider.namespacePolicies`, which grant an atespace
  access to Secrets in specific namespaces. Empty grants deny all fetches.
- Secret rotation is picked up by the gateway cache within about five minutes; no restart or recompile.

## RBAC boundaries

Recommended separation for a multi-team platform:

| Role | Allowed resources |
| --- | --- |
| Platform team | `Harness`, `SandboxTemplate`, `ModelConfig`, `ModelProviderConfig`, `WorkerPool`, Helm values |
| Security team | `EgressPolicy`, Secrets referenced by egress and models, Substrate credential grants |
| Tool owners | `RemoteMCPServer` (with `allowedNamespaces`), the MCP server workloads |
| Application teams | `AgentTemplate`, `Agent` in their namespace; Session use |

Add an admission policy (ValidatingAdmissionPolicy or Kyverno) to restrict which `harnessRef` and
`egressPolicyRefs` values Agent authors may use, because a resource reference alone does not grant or deny
anything.

The controller's own RBAC is split into a reconciliation Role (reads, status, finalizers) and a management Role
(writes used by the management APIs). Setting `rbac.namespaces` scopes both to specific namespaces instead of
cluster-wide.

## Hardening checklist

- Replace `config.server.auth.mode: insecure` with OIDC or TokenReview authentication.
- Use microVM sandbox classes for agents that execute untrusted code, where hardware allows.
- Allowlist tools on every MCP binding; never bind the built-in tool server wholesale in shared namespaces.
- Put mutating tools behind `requireApproval`.
- Keep content capture in telemetry off (`captureContent: false`) unless the collector is approved for
  prompt and response data.
- Rotate the Substrate and pod-identity CAs; the CLI-created ones expire after one year.
- Use a production PostgreSQL with backups; the bundled one is for development only.
- Scope `kubectl ate` access; the CLI install grants the shared `ate-client` ServiceAccount global owner access.

Next: [10 - Observability](10-observability.md).
