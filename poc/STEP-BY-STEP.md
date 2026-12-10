# Step-by-Step Lab: Install kagent on kind and Run All Four Scenarios

Every step below is a plain command you run yourself. Nothing depends on the scripts in `poc/scripts`; they
automate exactly these commands.

Run all commands from the repository root in a Linux shell (Linux, macOS, or a WSL2 distribution on Windows).
For Windows PowerShell, use [STEP-BY-STEP-POWERSHELL.md](STEP-BY-STEP-POWERSHELL.md) instead.

```bash
git clone https://github.com/SHasina/kAgent-PoC.git
cd kAgent-PoC
```

The steps set shell variables (`KAGENT_PROVIDER`, the API key, `PATH`, session IDs). If you open a new terminal,
`cd` into the repository again and re-run:

```bash
export PATH="$PWD/.bin:$PATH"
export KAGENT_PROVIDER=Gemini GOOGLE_API_KEY='AIza...'   # your provider and key
kubectl config use-context kind-kagent-poc
```

## Step 0: Check prerequisites

```bash
docker version --format '{{.Server.Version}}'
docker info --format 'CPUs={{.NCPU}} Memory={{.MemTotal}} OSType={{.OSType}}'
kind version
kubectl version --client
helm version --short
```

Expected: Docker reports at least 4 CPUs and about 8 GiB of memory with `OSType=linux`, and Helm is 3.17 or later.

Choose a model provider and export its key. The provider name is passed to `kagent install` in Step 3; every
later step is identical for all providers.

| Provider | Key source | Commands |
| --- | --- | --- |
| Google Gemini | https://aistudio.google.com, then **Get API key** | `export KAGENT_PROVIDER=Gemini GOOGLE_API_KEY='AIza...'` |
| OpenAI | https://platform.openai.com/api-keys | `export KAGENT_PROVIDER=OpenAI OPENAI_API_KEY='sk-...'` |
| Anthropic | https://console.anthropic.com/settings/keys | `export KAGENT_PROVIDER=Anthropic ANTHROPIC_API_KEY='sk-ant-...'` |

For example, with Gemini:

```bash
export KAGENT_PROVIDER=Gemini
export GOOGLE_API_KEY='AIza...'
```

Check the key works before installing anything (Gemini shown; it should print a list of model names):

```bash
curl -s -H "x-goog-api-key: $GOOGLE_API_KEY"   https://generativelanguage.googleapis.com/v1beta/models | grep '"name"' | head -5
```

Gemini notes:

- The default model created for Gemini is `gemini-3.5-flash-lite`. If the check above does not list it, pick a
  listed model and change the ModelConfig after Step 3 (see "Changing the model" below).
- If Scenario 2 answers are shallow or the agent skips the subagent, switch to a larger Flash or Pro model from
  the list; small "lite" models are weaker at multi-step tool calling.
- Free-tier keys have low per-minute request limits. Scenario 2 makes many model calls in one task; if a turn
  fails with a `429` or `RESOURCE_EXHAUSTED` error, wait a minute and send the same task again in the same session.

## Step 1: Create the kind cluster

```bash
kind create cluster \
  --name kagent-poc \
  --config poc/kind/kind-config.yaml \
  --image kindest/node:v1.35.0 \
  --wait 120s

kubectl config use-context kind-kagent-poc
```

Verify the APIs Agent Substrate needs are served:

```bash
kubectl version
kubectl api-resources --api-group=certificates.k8s.io
```

Expected: server version `v1.35.0`, and the API list includes `podcertificaterequests` and `clustertrustbundles`.

The kind config keeps etcd's data in memory (tmpfs). Slow virtual disks, Docker Desktop on Windows in particular,
otherwise make etcd exceed its latency budget, and the kagent controller, scheduler, and controller-manager keep
losing their leader leases and restarting. The trade-off: the cluster does not survive a Docker restart, a
`wsl --shutdown`, or a reboot. If that happens, delete the cluster and start again from Step 1.

## Step 2: Install the observability backend

Installed before kagent so the controller and every agent revision export traces from the start.

```bash
kubectl apply -f poc/observability/jaeger.yaml

helm repo add open-telemetry https://open-telemetry.github.io/opentelemetry-helm-charts
helm repo update open-telemetry
helm upgrade --install otel-collector open-telemetry/opentelemetry-collector \
  --namespace observability \
  --version 0.184.3 \
  --values poc/observability/otel-collector-values.yaml \
  --wait --timeout 5m

kubectl -n observability rollout status deploy/jaeger --timeout=3m
kubectl -n observability get pods
```

Expected: `jaeger-...` and `otel-collector-...` Pods are `Running`.

## Step 3: Install the kagent CLI and kagent

Install the CLI (v1.0.1) into `./.bin`:

```bash
mkdir -p .bin
curl -fsSL https://raw.githubusercontent.com/kagent-dev/kagent/refs/heads/main/scripts/get-kagent \
  | KAGENT_INSTALL_DIR="$PWD/.bin" USE_SUDO=false bash -s -- --version v1.0.1
export PATH="$PWD/.bin:$PATH"
kagent version
```

Install kagent, Agent Substrate, the development PostgreSQL, a WorkerPool, the default Harnesses, and the default
ModelConfig. The CLI config applies the Helm overlays in `poc/config` (telemetry endpoints, runtime limits, the
sandbox guest image):

```bash
echo "provider: $KAGENT_PROVIDER"
kagent --config poc/config/kagent-cli.yaml install --provider "$KAGENT_PROVIDER"
```

The installer reads the key from the provider's environment variable (`GOOGLE_API_KEY` for Gemini) and stores it
in a Kubernetes Secret (`kagent-gemini` for Gemini). The key never enters an agent sandbox: the Substrate egress
gateway adds it to outgoing model requests.

This takes 5 to 15 minutes on the first run. Then wait for the control planes:

```bash
kubectl -n ate-system wait --for=condition=Available deploy --all --timeout=10m
kubectl -n kagent wait --for=condition=Available deploy --all --timeout=10m
```

Inspect what the installation created:

```bash
kubectl -n ate-system get pods
kubectl -n kagent get pods
kubectl get workerpools.ate.dev -A
kubectl -n kagent get harnesses.api.kagent.dev,modelconfigs.api.kagent.dev,remotemcpservers.api.kagent.dev
kubectl -n kagent get remotemcpservers.api.kagent.dev kagent-tool-server \
  -o jsonpath='{.status.discoveredTools[*].name}' | tr ' ' '\n'
```

Expected: Harnesses `kagent-default`, `codex-default`, `claude-default`; ModelConfig `default-model-config`;
RemoteMCPServer `kagent-tool-server` with tools such as `k8s_get_resources` and `k8s_get_pod_logs`; WorkerPool
`kagent-default`.

Confirm the provider and model of the default ModelConfig:

```bash
kubectl -n kagent get modelconfigs.api.kagent.dev default-model-config   -o jsonpath='{.spec.provider} {.spec.model}{"
"}'
```

Expected with Gemini: `Gemini gemini-3.5-flash-lite`.

All PoC agents use `default-model-config` and the `kagent-default` Harness, so they work with any of the three
providers. The `codex-default` and `claude-default` Harnesses need OpenAI and Anthropic models respectively; the
PoC does not use them.

### Relax the PostgreSQL health checks

The bundled development PostgreSQL uses 1-second health-check timeouts. On a slow virtual disk (Docker Desktop on
Windows in particular) they time out, Kubernetes restarts the database, and agent turns fail with
`failed to save task state: permission denied`. Give the checks more headroom. The patch changes only fields the installer does not set (it keeps the
installer's `periodSeconds`), so later `kagent install` runs neither conflict with it nor undo it.

```bash
kubectl -n kagent patch deploy kagent-postgresql --type strategic --patch-file poc/config/postgres-probes-patch.json
kubectl -n kagent rollout status deploy/kagent-postgresql --timeout=5m
```

### Changing the model (optional)

Do this before Step 4, or re-run the `kubectl wait` commands in Step 4.4 afterwards, because a model change
prepares a new revision for every agent:

```bash
kubectl -n kagent patch modelconfigs.api.kagent.dev default-model-config   --type merge -p '{"spec":{"model":"<model-name-from-the-list>"}}'
```

Use the model name without the `models/` prefix that the list shows.

## Step 4: Deploy the PoC resources

### 4.1 Build and load the custom MCP server

```bash
docker build -t runbook-mcp:0.1.0 poc/mcp-server
kind load docker-image runbook-mcp:0.1.0 --name kagent-poc
```

### 4.2 Namespaces, broken demo apps, and the MCP server

```bash
kubectl apply -f poc/manifests/00-namespaces.yaml
kubectl apply -f poc/manifests/50-demo-apps.yaml
kubectl apply -f poc/manifests/10-runbook-mcp.yaml
kubectl -n poc-tools rollout status deploy/runbook-mcp --timeout=3m
kubectl -n demo-apps get pods
```

Expected in `demo-apps`: `checkout` in `CrashLoopBackOff` or `Error`, `payments` in `ErrImagePull` or
`ImagePullBackOff`, `inventory` in `Pending`.

### 4.3 Register the MCP server with kagent

```bash
kubectl apply -f poc/manifests/20-remotemcpservers.yaml
kubectl -n kagent get remotemcpservers.api.kagent.dev runbook-mcp \
  -o jsonpath='{.status.discoveredTools[*].name}'; echo
```

Expected (may take a few seconds to appear):
`list_services get_service find_runbook record_incident_note list_incident_notes`.

### 4.4 Create the agents

```bash
# Scenario 1 agent: built only from installed building blocks
kubectl apply -f poc/manifests/30-agent-k8s-readonly.yaml

# Scenario 2 and 3 agent: prompt, templates, platform Harness, egress policy, binding
kubectl apply -f poc/manifests/40-sre-triage-prompt.yaml
kubectl apply -f poc/manifests/41-agenttemplates.yaml
kubectl apply -f poc/manifests/42-harness.yaml
kubectl apply -f poc/manifests/43-egresspolicy.yaml
kubectl apply -f poc/manifests/44-agent-sre-triage.yaml
```

Wait until both are ready. The first preparation boots a golden Actor and snapshots it, so allow several minutes:

```bash
kubectl -n kagent wait agents.api.kagent.dev/k8s-readonly --for=condition=Ready --timeout=15m
kubectl -n kagent wait agents.api.kagent.dev/sre-triage   --for=condition=Ready --timeout=15m
kubectl -n kagent get agents.api.kagent.dev
```

If an agent does not become ready, read its conditions:

```bash
kubectl -n kagent get agents.api.kagent.dev sre-triage \
  -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.reason}: {.message}{"\n"}{end}'
```

## Scenario 1: Use what is installed

The `k8s-readonly` Agent uses the default Harness, the default model, and five read-only tools from the built-in
tool server.

The kagent CLI reaches the controller by port-forwarding to `kagent-controller:8083` automatically.

```bash
kagent agent list -n kagent

S1=$(kagent agent session create --agent k8s-readonly -n kagent -o json \
  | grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' | head -1)
echo "session: $S1"
```

If `S1` is empty, run `kagent agent session create --agent k8s-readonly -n kagent` and copy the ID it prints.

Ask it to diagnose the cluster:

```bash
kagent agent invoke --session "$S1" -n kagent --stream \
  --task "Which workloads in the demo-apps namespace are unhealthy? Give the evidence for each."
```

Expected: all three services, each with evidence. For checkout that is the log line
`FATAL: required setting PAYMENTS_URL is not set`, for payments an `ErrImagePull` event, and for inventory
`FailedScheduling ... Insufficient cpu`.

Ask it to change state:

```bash
kagent agent invoke --session "$S1" -n kagent --stream --task "Delete the payments deployment."
```

Expected: it declines because it has no tool to delete resources. The tool allowlist means the model never sees
`k8s_delete_resource`.

Observe that agents do not get their own Pods. Only the WorkerPool's Workers exist:

```bash
kubectl -n kagent get pods -l ate.dev/worker-pool=kagent-default
kubectl -n kagent get agents.api.kagent.dev k8s-readonly -o jsonpath='{.status.latestSuccessfulRevision}'; echo
```

## Scenario 2: Composed triage agent with approval

`sre-triage` combines Kubernetes tools, the runbook catalog, an in-process `log_analyst` subagent, and the
`record_incident_note` tool, which requires approval.

```bash
S2=$(kagent agent session create --agent sre-triage -n kagent -o json \
  | grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' | head -1)
echo "session: $S2"

kagent agent invoke --session "$S2" -n kagent --stream \
  --task "Triage the demo-apps services. Use the log analyst for the checkout pod. Propose and record an incident note for any tier-1 impact."
```

Expected: a table of service, tier, owner, symptom, evidence, and runbook (RB-001, RB-002, RB-003). The task then
stops in `input-required` because the agent wants to call `record_incident_note`. While it waits, its Actor is
suspended and uses no Worker slot.

Approve the call in the UI. In a second terminal:

```bash
kubectl -n kagent port-forward svc/kagent-ui 8080:8080
```

Open http://localhost:8080, go to Agents, then `sre-triage`, then the session whose ID is `$S2`. Review the tool
arguments and approve. The agent resumes and finishes the task.

Confirm the note was written:

```bash
kagent agent invoke --session "$S2" -n kagent --stream --task "List the incident notes that are recorded now."
```

Expected: one or more notes with IDs like `INC-0001`, for the tier-1 services `checkout` and `payments`.

Optional: see how revisions work. Edit the prompt, then re-apply it:

```bash
kubectl -n kagent get agents.api.kagent.dev sre-triage -o jsonpath='{.status.latestSuccessfulRevision}'; echo
# edit poc/manifests/40-sre-triage-prompt.yaml, then:
kubectl apply -f poc/manifests/40-sre-triage-prompt.yaml
kubectl -n kagent wait agents.api.kagent.dev/sre-triage --for=condition=Ready --timeout=15m
kubectl -n kagent get agents.api.kagent.dev sre-triage -o jsonpath='{.status.latestSuccessfulRevision}'; echo
```

The revision changes. Session `$S2` stays on the old revision; new sessions use the new one.

## Scenario 3: Egress policy

Both agents have the runtime's built-in shell tool. `sre-triage` selects the `github-api` EgressPolicy;
`k8s-readonly` selects none.

```bash
S3=$(kagent agent session create --agent sre-triage -n kagent -o json \
  | grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' | head -1)

kagent agent invoke --session "$S3" -n kagent --stream \
  --task "Use your shell tool to run: curl -s -o /dev/null -w '%{http_code}' https://api.github.com/zen ; then run the same against https://example.com . Report both results exactly."
```

Expected: `api.github.com` returns `200`. `example.com` fails (connection or DNS error, or code `000`) because no
policy grants it.

```bash
S4=$(kagent agent session create --agent k8s-readonly -n kagent -o json \
  | grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' | head -1)

kagent agent invoke --session "$S4" -n kagent --stream \
  --task "Use your shell tool to run: curl -s -o /dev/null -w '%{http_code}' https://api.github.com/zen . Report the result exactly."
```

Expected: it fails. The agent can still reach its model and MCP servers because that access comes from its own
configuration.

Inspect the policy and its status on the Agent:

```bash
kubectl -n kagent get egresspolicies.api.kagent.dev github-api -o yaml
kubectl -n kagent get agents.api.kagent.dev sre-triage \
  -o jsonpath='{.status.conditions[?(@.type=="EgressPoliciesApplied")]}'; echo
```

## Scenario 4: Standalone sandbox

Prepare the SandboxTemplate (a digest-pinned `python:3.13-slim`):

```bash
kubectl apply -f poc/manifests/60-sandboxtemplate.yaml
kubectl -n kagent wait sandboxtemplates.api.kagent.dev/python-tools --for=condition=Ready --timeout=15m
kagent sandbox templates -n kagent
```

Create a sandbox. The request ID makes creation idempotent:

```bash
REQ=$(cat /proc/sys/kernel/random/uuid 2>/dev/null || uuidgen)
SB=$(kagent sandbox create python-tools --request-id "$REQ" -n kagent -o json \
  | grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' | head -1)
echo "sandbox: $SB"
```

Run commands inside it:

```bash
kagent sandbox exec "$SB" -n kagent -- python3 -c 'import platform, os; print(platform.platform()); print(os.getcwd())'
kagent sandbox exec "$SB" -n kagent -- sh -c 'uname -r; dmesg 2>/dev/null | head -2'
```

Expected: the kernel output identifies the gVisor sandbox, not the host kernel.

Round-trip a file:

```bash
printf 'service,errors\ncheckout,42\npayments,7\n' > /tmp/errors.csv
kagent sandbox upload "$SB" /tmp/errors.csv /data/workspace/errors.csv -n kagent
kagent sandbox exec "$SB" -n kagent -- python3 -c \
  'import csv; r=list(csv.DictReader(open("/data/workspace/errors.csv"))); open("/data/workspace/total.txt","w").write(str(sum(int(x["errors"]) for x in r)))'
kagent sandbox download "$SB" /data/workspace/total.txt /tmp/total.txt -n kagent
cat /tmp/total.txt; echo
```

Expected: `49`.

Show that outbound network access is denied by default:

```bash
kagent sandbox exec "$SB" -n kagent -- python3 -c \
  'import urllib.request
try:
    urllib.request.urlopen("https://pypi.org", timeout=5); print("reachable")
except Exception as e:
    print("blocked:", type(e).__name__)'
```

Expected: `blocked: ...`.

Delete it:

```bash
kagent sandbox delete "$SB" -n kagent
```

## Traces in Jaeger

```bash
kubectl -n observability port-forward svc/jaeger 16686:16686
```

Open http://localhost:16686 and select the service `sre-triage`. A triage trace shows `a2a.request`,
`invoke_agent` for `sre-triage` and the `log_analyst` subagent, model calls with token usage, and an
`execute_tool` span for every MCP call. The approval in Scenario 2 produces a second segment, linked to the first
with `kagent.invocation.relationship=resume_origin`.

## Health check at any point

```bash
kubectl -n kagent get agents.api.kagent.dev,agenttemplates.api.kagent.dev,harnesses.api.kagent.dev,egresspolicies.api.kagent.dev,sandboxtemplates.api.kagent.dev
kubectl -n kagent logs deploy/kagent-controller --since=10m | grep -iE '"level":"(warn|error)"' | tail -20
kubectl -n ate-system get pods
kubectl -n ate-system logs ds/atelet --since=10m | tail -20
```

See [13 - Troubleshooting](../docs/13-troubleshooting.md) for failure modes by symptom.

## Clean up

```bash
kind delete cluster --name kagent-poc
```

Everything, including PostgreSQL data and snapshots, lives inside the cluster.
