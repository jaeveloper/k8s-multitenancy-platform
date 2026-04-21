# k8s-multitenancy-platform

A fully self-managed, production-grade multi-tenant Kubernetes platform built from scratch on Azure — no AKS, no managed control plane, no shortcuts.

The goal is to run multiple isolated teams (`payments`, `analytics`, `dev`) on a single shared cluster without them being able to interfere with each other — in terms of scheduling, networking, API access, or resource consumption. Each tenant gets dedicated compute (its own VMSS node pool), its own namespace, and its own network boundary. The entire platform is GitOps-driven: once the cluster is up, all changes are made through Git and synced automatically by ArgoCD.

This project covers the full stack — Azure infrastructure provisioned with Terraform, cluster bootstrapped with kubeadm, CNI installed with Cilium, governance enforced with Kyverno, and platform configuration managed declaratively in Git. There are no manual `kubectl apply` steps after the initial bootstrap.

## Architecture

```
┌─ Azure ──────────────────────────────────────────────────────┐
│  3 × Control Plane VMs   (Standard_D2s_v3)                   │
│  3 × Worker VMSS          (1 per tenant)                     │
│  Internal Load Balancer   (API server VIP)                   │
│  VNet 10.0.0.0/16         (CP: /24, Workers: /24)            │
└──────────────────────────────────────────────────────────────┘

Isolation layers (defence in depth):
  RBAC             — API-server access per namespace
  Kyverno          — admission control + governance policies
  Cilium           — zero-trust network policies (L3/L4/L7)
  Node taints      — hard scheduling isolation per VMSS pool
```

## Repository Layout

```
config/prod.yaml              ← single source of truth (all values)

infrastructure/               ← Azure resources (Terraform)
  backend/                    ← remote state storage bootstrap
  core/
    modules/{network,compute,bastion,load-balancer}/
    environments/prod/        ← tf apply entry point

bootstrap/                    ← cluster bring-up (run once)
  scripts/
    bootstrap.ps1             ← canonical engine (idempotent)
    bootstrap.sh              ← cross-platform wrapper
    argocd-install.ps1        ← ArgoCD repair tool
    README.md                 ← bootstrap flow + idempotency docs
  cni/cilium-values.yaml

platform/                     ← GitOps-managed platform layer
  argocd/apps/                ← App of Apps (platform-root, tenants-root)
  namespaces/                 ← tenant namespace definitions
  rbac/                       ← per-tenant ClusterRoles
  network-policies/           ← Cilium zero-trust policies
  kyverno/                    ← admission policies + tenant scheduling
  observability/              ← (Prometheus, Grafana, Loki — future)

tenants/                      ← workload layer (ArgoCD-managed)
  payments/ | analytics/ | dev/
```

## Getting Started

### Prerequisites

- `terraform` ≥ 1.5
- `az CLI` authenticated (`az login`)
- `pwsh` (PowerShell 7+) — cross-platform, install once
- `make` (optional) — if not installed on Windows, use `make.ps1` instead (identical targets)

### Full deployment (fresh environment)

```bash
# 1 — provision Azure infrastructure
make infra          # or: cd infrastructure/core/environments/prod && terraform apply

# 2 — bootstrap Kubernetes cluster
make bootstrap      # or: .\bootstrap\scripts\bootstrap.ps1
                    #     ./bootstrap/scripts/bootstrap.sh  (Mac/Linux/WSL)

# 3 — push to activate ArgoCD sync
git push origin main
```

`make all` runs steps 1 and 2 sequentially.

> **Windows — `make` not installed?** Use `make.ps1` instead — identical targets:
> ```powershell
> .\make.ps1 all
> .\make.ps1 infra
> .\make.ps1 bootstrap
> ```
> To install real `make`: `winget install GnuWin32.Make`

### GitOps workflow

After bootstrap, ArgoCD owns the cluster. All changes go through Git:

```bash
# Edit platform/ or tenants/ manifests, then:
git add -A && git commit -m "feat: ..." && git push origin main
# ArgoCD syncs automatically
```

ArgoCD UI:
```bash
kubectl port-forward svc/argocd-server -n argocd 8080:443
# https://localhost:8080   (admin / see step 9e output from bootstrap)
```

## Tenants

| Tenant | Namespace | VMSS Pool | Node Taint |
|---|---|---|---|
| payments | payments | k8s-vmss-payments | `tenant=payments:NoSchedule` |
| analytics | analytics | k8s-vmss-analytics | `tenant=analytics:NoSchedule` |
| dev | dev | k8s-vmss-dev | `tenant=dev:NoSchedule` |

Pod scheduling is handled automatically — the `inject-tenant-scheduling` Kyverno
policy injects the matching `toleration` and `nodeAffinity` into every pod at
admission. Individual Deployments need no scheduling configuration.

## Make Targets

| Target | Description |
|---|---|
| `make all` | Full pipeline: infra + bootstrap |
| `make infra` | Terraform init + apply |
| `make infra-plan` | Terraform plan (no changes) |
| `make infra-destroy` | Destroy all Azure resources (**destructive**) |
| `make bootstrap` | Cluster bring-up, Cilium, taints, ArgoCD |
| `make help` | List all targets |

## Documentation

See [`bootstrap/scripts/README.md`](bootstrap/scripts/README.md) for a detailed
explanation of the bootstrap flow and idempotency model.
