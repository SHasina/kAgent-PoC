SHELL := bash
SCRIPTS := poc/scripts

.DEFAULT_GOAL := help

.PHONY: help
help: ## Show targets
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  %-20s %s\n", $$1, $$2}'

.PHONY: prereqs
prereqs: ## Check local tools, Docker resources, and model API key
	$(SCRIPTS)/00-prereqs.sh

.PHONY: cluster
cluster: ## Create the kind cluster
	$(SCRIPTS)/01-create-cluster.sh

.PHONY: observability
observability: ## Deploy Jaeger and the OpenTelemetry Collector
	$(SCRIPTS)/02-observability.sh

.PHONY: install
install: ## Install the kagent CLI and run kagent install
	$(SCRIPTS)/03-install-kagent.sh

.PHONY: deploy
deploy: ## Build runbook-mcp and apply PoC resources
	$(SCRIPTS)/04-deploy-poc.sh

.PHONY: up
up: prereqs cluster observability install deploy verify ## Run the full lab setup

.PHONY: verify
verify: ## Print the state of every layer
	$(SCRIPTS)/verify.sh

.PHONY: scenario-readonly
scenario-readonly: ## Scenario 1: read-only agent from installed building blocks
	$(SCRIPTS)/05-run-scenarios.sh readonly

.PHONY: scenario-triage
scenario-triage: ## Scenario 2: composed triage agent with approval
	$(SCRIPTS)/05-run-scenarios.sh triage

.PHONY: scenario-egress
scenario-egress: ## Scenario 3: egress policy granted versus denied
	$(SCRIPTS)/05-run-scenarios.sh egress

.PHONY: sandbox
sandbox: ## Scenario 4: standalone sandbox
	$(SCRIPTS)/06-sandbox.sh

.PHONY: ui
ui: ## Port-forward the kagent UI to localhost:8080
	kubectl --context kind-kagent-poc -n kagent port-forward svc/kagent-ui 8080:8080

.PHONY: jaeger
jaeger: ## Port-forward Jaeger to localhost:16686
	kubectl --context kind-kagent-poc -n observability port-forward svc/jaeger 16686:16686

.PHONY: test
test: ## Run runbook-mcp unit tests
	cd poc/mcp-server && python -m pip install -q -e '.[test]' && python -m pytest -q

.PHONY: lint
lint: ## Lint shell scripts and YAML
	shellcheck -x $(SCRIPTS)/*.sh
	yamllint -c .yamllint.yaml poc

.PHONY: down
down: ## Delete the kind cluster
	$(SCRIPTS)/99-teardown.sh
