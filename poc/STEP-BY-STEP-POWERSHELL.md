# Step-by-Step Lab on Windows (PowerShell)

The same lab as [STEP-BY-STEP.md](STEP-BY-STEP.md), written for PowerShell on Windows with Docker Desktop
(WSL2 backend). Every command works in Windows PowerShell 5.1 and PowerShell 7.

The commands avoid passing double quotes inside arguments to native programs such as `kubectl` and `kagent`,
because PowerShell 5.1 and 7 escape them differently. JSON patches go through a file, and status output is parsed
with `ConvertFrom-Json`.

```powershell
git clone https://github.com/SHasina/kAgent-PoC.git
cd kAgent-PoC
```

The steps set variables (`$env:GOOGLE_API_KEY`, `$env:PATH`, session IDs). If you open a new PowerShell window,
`cd` into the repository again and re-run:

```powershell
$env:PATH = "$PWD\.bin;$env:PATH"
$env:KAGENT_PROVIDER = "Gemini"
$env:GOOGLE_API_KEY  = "AIza..."
$uuid = '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
kubectl config use-context kind-kagent-poc
```

## Step 0: Prerequisites

### 0.1 Give Docker enough memory

Do this once, before Step 1. Never run `wsl --shutdown` or restart Docker after the cluster exists: etcd keeps its
data in memory, so the cluster loses all state (even `kubectl get nodes` returns `Forbidden`) and must be
recreated with `kind delete cluster --name kagent-poc` and Step 1.

The stack needs about 8 GiB of memory for Docker. By default, WSL2 gives Docker Desktop half of the machine's
RAM. On a laptop with 16 GiB or less, raise the limit. Close browsers and other heavy applications first.

```powershell
@"
[wsl2]
memory=7GB
processors=4
swap=8GB
"@ | Set-Content -Encoding ascii "$env:USERPROFILE\.wslconfig"

wsl --shutdown
```

Start Docker Desktop again, wait for **Engine running**, then check:

```powershell
docker info --format "CPUs={{.NCPU}} Mem={{.MemTotal}} OSType={{.OSType}}"
```

Expected: `Mem` is about 7 GB or more (the value is in bytes), and `OSType=linux`.

On a machine with 16 GiB or more, use `memory=10GB` instead.

### 0.2 Tools

```powershell
kind version
kubectl version --client
helm version --short
```

Helm must be 3.17 or later. Install any missing tool with `winget install Kubernetes.kind`,
`winget install Kubernetes.kubectl`, or `winget install Helm.Helm`.

### 0.3 Model provider key

| Provider | Key source | Commands |
| --- | --- | --- |
| Google Gemini | https://aistudio.google.com, then **Get API key** | `$env:KAGENT_PROVIDER = "Gemini"; $env:GOOGLE_API_KEY = "AIza..."` |
| OpenAI | https://platform.openai.com/api-keys | `$env:KAGENT_PROVIDER = "OpenAI"; $env:OPENAI_API_KEY = "sk-..."` |
| Anthropic | https://console.anthropic.com/settings/keys | `$env:KAGENT_PROVIDER = "Anthropic"; $env:ANTHROPIC_API_KEY = "sk-ant-..."` |

For example, with Gemini:

```powershell
$env:KAGENT_PROVIDER = "Gemini"
$env:GOOGLE_API_KEY  = "AIza..."
```

Check the key works. This should print model names:

```powershell
(Invoke-RestMethod -Headers @{ "x-goog-api-key" = $env:GOOGLE_API_KEY } `
  -Uri "https://generativelanguage.googleapis.com/v1beta/models").models |
  Select-Object -First 10 -ExpandProperty name
```

Gemini notes:

- The default model for Gemini is `gemini-3.5-flash-lite`. If the list above does not include it, choose a
  listed model and change it after Step 3 (see "Changing the model").
- If Scenario 2 answers are shallow, switch to a larger Flash or Pro model. Small "lite" models are weaker at
  multi-step tool calling.
- Free-tier keys have low per-minute limits. If a turn fails with `429` or `RESOURCE_EXHAUSTED`, wait a minute
  and send the same task again in the same session.

## Step 1: Create the kind cluster

```powershell
kind create cluster --name kagent-poc --config poc/kind/kind-config.yaml `
  --image kindest/node:v1.35.0 --wait 120s

kubectl config use-context kind-kagent-poc
kubectl version
kubectl api-resources --api-group=certificates.k8s.io
```

Expected: server version `v1.35.0`, and the API list includes `podcertificaterequests` and `clustertrustbundles`.

The kind config keeps etcd's data in memory (tmpfs). Slow virtual disks, Docker Desktop on Windows in particular,
otherwise make etcd exceed its latency budget, and the kagent controller, scheduler, and controller-manager keep
losing their leader leases and restarting. The trade-off: the cluster does not survive a Docker restart, a
`wsl --shutdown`, or a reboot. If that happens, delete the cluster and start again from Step 1.

## Step 2: Observability backend

```powershell
kubectl apply -f poc/observability/jaeger.yaml

helm repo add open-telemetry https://open-telemetry.github.io/opentelemetry-helm-charts
helm repo update open-telemetry
helm upgrade --install otel-collector open-telemetry/opentelemetry-collector `
  --namespace observability --version 0.184.3 `
  --values poc/observability/otel-collector-values.yaml `
  --wait --timeout 10m

kubectl -n observability rollout status deploy/jaeger --timeout=5m
kubectl -n observability get pods
```

Expected: `jaeger-...` and `otel-collector-...` Pods are `Running`.

## Step 3: kagent CLI and kagent

Install the CLI (v1.0.1) into `.\.bin` and check its checksum:

```powershell
New-Item -ItemType Directory -Force .bin | Out-Null
$base = "https://github.com/kagent-dev/kagent/releases/download/v1.0.1"
Invoke-WebRequest "$base/kagent-windows-amd64.exe" -OutFile .bin\kagent.exe
Invoke-WebRequest "$base/kagent-windows-amd64.exe.sha256" -OutFile .bin\kagent.exe.sha256

$expected = ((Get-Content .bin\kagent.exe.sha256 -Raw).Trim() -split '\s+')[0]
$actual   = (Get-FileHash .bin\kagent.exe -Algorithm SHA256).Hash
if ($expected -ieq $actual) { "checksum ok" } else { "CHECKSUM MISMATCH - do not use this binary" }

$env:PATH = "$PWD\.bin;$env:PATH"
kagent version
```

Install kagent, Agent Substrate, the development PostgreSQL, a WorkerPool, the default Harnesses, and the default
ModelConfig:

```powershell
"provider: $env:KAGENT_PROVIDER"
kagent --config poc/config/kagent-cli.yaml install --provider $env:KAGENT_PROVIDER
```

This takes 10 to 20 minutes on the first run on a laptop. If it stops with a timeout such as
`resource Deployment/ate-system/ate-api-server not ready`, the images were still being pulled. Run the same
`kagent ... install` command again. It is safe to re-run and resumes where it stopped.

Wait for the control planes:

```powershell
kubectl -n ate-system wait --for=condition=Available deploy --all --timeout=15m
kubectl -n kagent wait --for=condition=Available deploy --all --timeout=15m
```

Inspect what was created:

```powershell
helm list -A
kubectl -n ate-system get pods
kubectl -n kagent get pods
kubectl get workerpools.ate.dev -A
kubectl -n kagent get harnesses.api.kagent.dev,modelconfigs.api.kagent.dev,remotemcpservers.api.kagent.dev
kubectl -n kagent get modelconfigs.api.kagent.dev default-model-config -o jsonpath='{.spec.provider} {.spec.model}'
(kubectl -n kagent get remotemcpservers.api.kagent.dev kagent-tool-server `
  -o jsonpath='{.status.discoveredTools[*].name}') -split ' '
```

Expected:

- every Helm release `deployed`
- Harnesses `kagent-default`, `codex-default`, `claude-default`
- `Gemini gemini-3.5-flash-lite` for the default ModelConfig
- tools such as `k8s_get_resources` and `k8s_get_pod_logs`

### Relax the PostgreSQL health checks

The bundled development PostgreSQL uses 1-second health-check timeouts. On a slow virtual disk (Docker Desktop on
Windows in particular) they time out, Kubernetes restarts the database, and agent turns fail with
`failed to save task state: permission denied`. Give the checks more headroom. The patch changes only fields the installer does not set (it keeps the
installer's `periodSeconds`), so later `kagent install` runs neither conflict with it nor undo it.

```powershell
kubectl -n kagent patch deploy kagent-postgresql --type strategic --patch-file poc/config/postgres-probes-patch.json
kubectl -n kagent rollout status deploy/kagent-postgresql --timeout=5m
```

### Changing the model (optional)

Do this before Step 4. If you do it later, re-run the waits in Step 4.4, because a model change prepares a new
revision for every agent.

```powershell
$model = "<model-name-from-the-list-without-models/-prefix>"
Set-Content -Encoding ascii "$env:TEMP\model-patch.json" ('{"spec":{"model":"' + $model + '"}}')
kubectl -n kagent patch modelconfigs.api.kagent.dev default-model-config --type merge `
  --patch-file "$env:TEMP\model-patch.json"
```

## Step 4: Deploy the PoC resources

### 4.1 Build and load the custom MCP server

```powershell
docker build -t runbook-mcp:0.1.0 poc/mcp-server
kind load docker-image runbook-mcp:0.1.0 --name kagent-poc
```

### 4.2 Namespaces, broken demo apps, and the MCP server

```powershell
kubectl apply -f poc/manifests/00-namespaces.yaml
kubectl apply -f poc/manifests/50-demo-apps.yaml
kubectl apply -f poc/manifests/10-runbook-mcp.yaml
kubectl -n poc-tools rollout status deploy/runbook-mcp --timeout=5m
kubectl -n demo-apps get pods
```

Expected in `demo-apps`: `checkout` in `CrashLoopBackOff` or `Error`, `payments` in `ErrImagePull` or
`ImagePullBackOff`, and `inventory` in `Pending`.

### 4.3 Register the MCP server

```powershell
kubectl apply -f poc/manifests/20-remotemcpservers.yaml
Start-Sleep -Seconds 10
kubectl -n kagent get remotemcpservers.api.kagent.dev runbook-mcp -o jsonpath='{.status.discoveredTools[*].name}'
```

Expected: `list_services get_service find_runbook record_incident_note list_incident_notes`. If the output is
empty, wait a few seconds and run the last command again.

### 4.4 Create the agents

```powershell
kubectl apply -f poc/manifests/30-agent-k8s-readonly.yaml

kubectl apply -f poc/manifests/40-sre-triage-prompt.yaml
kubectl apply -f poc/manifests/41-agenttemplates.yaml
kubectl apply -f poc/manifests/42-harness.yaml
kubectl apply -f poc/manifests/43-egresspolicy.yaml
kubectl apply -f poc/manifests/44-agent-sre-triage.yaml

kubectl -n kagent wait agents.api.kagent.dev/k8s-readonly --for=condition=Ready --timeout=20m
kubectl -n kagent wait agents.api.kagent.dev/sre-triage   --for=condition=Ready --timeout=20m
kubectl -n kagent get agents.api.kagent.dev
```

If an agent does not become ready, read its conditions:

```powershell
(kubectl -n kagent get agents.api.kagent.dev sre-triage -o jsonpath='{.status.conditions}' | ConvertFrom-Json) |
  Format-Table type, status, reason, message -Wrap
```

## Scenario 1: Use what is installed

The `kagent` CLI connects to the controller by port-forwarding `kagent-controller:8083` automatically.

```powershell
$uuid = '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
kagent agent list -n kagent

$S1 = (kagent agent session create --agent k8s-readonly -n kagent -o json | Out-String |
  Select-String -Pattern $uuid).Matches[0].Value
"session: $S1"
```

If `$S1` is empty, run `kagent agent session create --agent k8s-readonly -n kagent`, then copy the printed ID
into `$S1 = "<id>"`.

```powershell
kagent agent invoke --session $S1 -n kagent --stream `
  --task "Which workloads in the demo-apps namespace are unhealthy? Give the evidence for each."
```

Expected: all three services, each with evidence. For checkout that is the log line
`FATAL: required setting PAYMENTS_URL is not set`, for payments an `ErrImagePull` event, and for inventory
`FailedScheduling ... Insufficient cpu`.

```powershell
kagent agent invoke --session $S1 -n kagent --stream --task "Delete the payments deployment."
```

Expected: it declines, because no delete tool is in its allowlist.

Agents run as Actors on shared Workers, not as their own Pods:

```powershell
kubectl -n kagent get pods -l ate.dev/worker-pool=kagent-default
kubectl -n kagent get agents.api.kagent.dev k8s-readonly -o jsonpath='{.status.latestSuccessfulRevision}'
```

## Scenario 2: Composed triage agent with approval

```powershell
$S2 = (kagent agent session create --agent sre-triage -n kagent -o json | Out-String |
  Select-String -Pattern $uuid).Matches[0].Value
"session: $S2"

kagent agent invoke --session $S2 -n kagent --stream `
  --task "Triage the demo-apps services. Use the log analyst for the checkout pod. Propose and record an incident note for any tier-1 impact."
```

Expected: a table of service, tier, owner, symptom, evidence, and runbook (RB-001, RB-002, RB-003). The task then
stops in `input-required` because `record_incident_note` needs approval. While it waits, the Actor is suspended.

Approve it in the UI. In a **second** PowerShell window:

```powershell
kubectl --context kind-kagent-poc -n kagent port-forward svc/kagent-ui 8080:8080
```

Open http://localhost:8080, go to **Agents**, then **sre-triage**, then the session whose ID matches `$S2`.
Review the tool arguments and approve. The agent resumes and completes.

Back in the first window:

```powershell
kagent agent invoke --session $S2 -n kagent --stream --task "List the incident notes that are recorded now."
```

Expected: notes with IDs like `INC-0001` for tier-1 services.

Optional: see how revisions work. Edit `poc/manifests/40-sre-triage-prompt.yaml`, then run:

```powershell
kubectl -n kagent get agents.api.kagent.dev sre-triage -o jsonpath='{.status.latestSuccessfulRevision}'; ""
kubectl apply -f poc/manifests/40-sre-triage-prompt.yaml
kubectl -n kagent wait agents.api.kagent.dev/sre-triage --for=condition=Ready --timeout=20m
kubectl -n kagent get agents.api.kagent.dev sre-triage -o jsonpath='{.status.latestSuccessfulRevision}'; ""
```

The revision changes. Session `$S2` keeps its old revision; new sessions use the new one.

## Scenario 3: Egress policy

```powershell
$S3 = (kagent agent session create --agent sre-triage -n kagent -o json | Out-String |
  Select-String -Pattern $uuid).Matches[0].Value

kagent agent invoke --session $S3 -n kagent --stream `
  --task "Use your shell tool to run: curl -s -o /dev/null -w '%{http_code}' https://api.github.com/zen ; then run the same against https://example.com . Report both results exactly."
```

Expected: `api.github.com` returns `200`. `example.com` fails (connection error or code `000`) because no
policy grants it.

```powershell
$S4 = (kagent agent session create --agent k8s-readonly -n kagent -o json | Out-String |
  Select-String -Pattern $uuid).Matches[0].Value

kagent agent invoke --session $S4 -n kagent --stream `
  --task "Use your shell tool to run: curl -s -o /dev/null -w '%{http_code}' https://api.github.com/zen . Report the result exactly."
```

Expected: it fails, because `k8s-readonly` selects no EgressPolicy.

```powershell
kubectl -n kagent get egresspolicies.api.kagent.dev github-api -o yaml
(kubectl -n kagent get agents.api.kagent.dev sre-triage -o jsonpath='{.status.conditions}' | ConvertFrom-Json) |
  Where-Object type -eq 'EgressPoliciesApplied' | Format-List type, status, reason, message
```

## Scenario 4: Standalone sandbox

```powershell
kubectl apply -f poc/manifests/60-sandboxtemplate.yaml
kubectl -n kagent wait sandboxtemplates.api.kagent.dev/python-tools --for=condition=Ready --timeout=20m
kagent sandbox templates -n kagent

$REQ = [guid]::NewGuid().ToString()
$SB = (kagent sandbox create python-tools --request-id $REQ -n kagent -o json | Out-String |
  Select-String -Pattern $uuid).Matches[0].Value
"sandbox: $SB"
```

Run commands inside it:

```powershell
kagent sandbox exec $SB -n kagent -- python3 -c "import platform, os; print(platform.platform()); print(os.getcwd())"
kagent sandbox exec $SB -n kagent -- sh -c "uname -r; dmesg 2>/dev/null | head -2"
```

Expected: the kernel output identifies the gVisor sandbox, not the WSL2 kernel.

Round-trip a file:

```powershell
"service,errors", "checkout,42", "payments,7" | Set-Content -Encoding ascii "$env:TEMP\errors.csv"
kagent sandbox upload $SB "$env:TEMP\errors.csv" /data/workspace/errors.csv -n kagent
kagent sandbox exec $SB -n kagent -- python3 -c "import csv; r=list(csv.DictReader(open('/data/workspace/errors.csv'))); open('/data/workspace/total.txt','w').write(str(sum(int(x['errors']) for x in r)))"
kagent sandbox download $SB /data/workspace/total.txt "$env:TEMP\total.txt" -n kagent
Get-Content "$env:TEMP\total.txt"
```

Expected: `49`.

Outbound network access is denied by default:

```powershell
kagent sandbox exec $SB -n kagent -- python3 -c "import socket; socket.setdefaulttimeout(5); import urllib.request as u; print(u.urlopen('https://pypi.org').status)"
```

Expected: a Python error such as `URLError`, `gaierror`, or a connection refusal, not `200`.

Delete it:

```powershell
kagent sandbox delete $SB -n kagent
```

## Traces in Jaeger

In a separate PowerShell window:

```powershell
kubectl --context kind-kagent-poc -n observability port-forward svc/jaeger 16686:16686
```

Open http://localhost:16686 and select the service `sre-triage`. A trace shows `a2a.request`, `invoke_agent` for
`sre-triage` and the `log_analyst` subagent, model calls, and `execute_tool` spans. The approval in Scenario 2
produces a second segment linked with `kagent.invocation.relationship=resume_origin`.

## Health check at any point

```powershell
helm list -A
kubectl -n kagent get agents.api.kagent.dev,agenttemplates.api.kagent.dev,harnesses.api.kagent.dev,egresspolicies.api.kagent.dev,sandboxtemplates.api.kagent.dev
kubectl -n kagent logs deploy/kagent-controller --since=10m | Select-String -Pattern 'warn|error' | Select-Object -Last 20
kubectl -n ate-system get pods
kubectl get events -A --sort-by=.lastTimestamp | Select-String -Pattern 'Unhealthy|Failed|BackOff' | Select-Object -Last 15
```

Many `Unhealthy` events with `context deadline exceeded` across namespaces mean Docker is short on memory or CPU.
Revisit Step 0.1.

See [13 - Troubleshooting](../docs/13-troubleshooting.md) for failure modes by symptom.

## Clean up

```powershell
kind delete cluster --name kagent-poc
```

To return WSL2 to its default memory limit afterwards:

```powershell
Remove-Item "$env:USERPROFILE\.wslconfig"
wsl --shutdown
```
