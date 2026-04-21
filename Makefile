# ─────────────────────────────────────────────────────────────────────────────
# Makefile — k8s-multitenancy-platform
#
# Single source of truth for running the platform pipeline.
# Requires: terraform, pwsh (PowerShell 7+), az CLI
#
# Usage:
#   make infra       → terraform init + apply (Azure infrastructure)
#   make bootstrap   → cluster bring-up + Cilium + taints + ArgoCD
#   make all         → infra then bootstrap (full fresh deployment)
#   make infra-plan  → dry-run terraform plan (no changes)
#   make infra-destroy → destroy all Azure infrastructure (DESTRUCTIVE)
#   make help        → list all targets
# ─────────────────────────────────────────────────────────────────────────────

TERRAFORM_DIR := infrastructure/core/environments/prod
BOOTSTRAP     := bootstrap/scripts/bootstrap.ps1
PWSH          := pwsh -NonInteractive -ExecutionPolicy Bypass

.PHONY: all infra infra-plan infra-destroy bootstrap help

## all: full pipeline — terraform apply then cluster bootstrap
all: infra bootstrap

## infra: initialise and apply Terraform (Azure infrastructure)
infra:
	cd $(TERRAFORM_DIR) && terraform init -upgrade && terraform apply

## infra-plan: show terraform plan without applying
infra-plan:
	cd $(TERRAFORM_DIR) && terraform init -upgrade && terraform plan

## infra-destroy: destroy all Azure resources (DESTRUCTIVE — prompts for confirmation)
infra-destroy:
	cd $(TERRAFORM_DIR) && terraform destroy

## bootstrap: run bootstrap.ps1 — cluster bring-up, Cilium, taints, ArgoCD
bootstrap:
	$(PWSH) -File $(BOOTSTRAP)

## help: list available targets and their descriptions
help:
	@grep -E '^## ' $(MAKEFILE_LIST) | sed 's/^## //'
