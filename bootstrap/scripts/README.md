# bootstrap/scripts — Bootstrap Scripts Reference

Scripts that bring a bare Azure environment from zero to a fully-running,
ArgoCD-managed Kubernetes cluster. Run **once** after every `terraform apply`.

---

## Files

| File | Purpose |
|---|---|
| `bootstrap.ps1` | The canonical bootstrap engine — runs every step end-to-end |
| `bootstrap.sh` | Cross-platform wrapper for Mac / Linux / WSL / CI |
| `argocd-install.ps1` | **Repair-only** — reinstall/repair ArgoCD without re-running full bootstrap |

---

## Quick Start

```bash
# Windows (PowerShell)
.\bootstrap\scripts\bootstrap.ps1

# Mac / Linux / WSL / CI
./bootstrap/scripts/bootstrap.sh

# Or via Make (from repo root)
make bootstrap
```

All parameters default to values from `terraform output`, which are driven by
`config/prod.yaml` — the single source of truth. No manual edits needed.

---

## Bootstrap Flow

`bootstrap.ps1` runs the following steps in order. Each step prints its number
so you can track progress in real time.

```
[1/9] Wait for cloud-init on cp-0
      az vm run-command → "cloud-init status --wait"
      Ensures the VM has fully configured itself before kubeadm runs.

[2/9] kubeadm init on cp-0
      Writes a kubeadm v1beta3 config to /tmp/kubeadm-config.yaml, then:
        - Resets any prior state (stops kubelet, removes containers, wipes /etc/kubernetes)
        - Runs kubeadm init --upload-certs --skip-phases=addon/kube-proxy
        - Verifies "control-plane has initialized successfully" in output

[3/9] Wait for API server
      Polls kubectl get nodes on cp-0 (max 36 × 5 s = 3 min) until k8s-cp-0 appears.
      Verifies node IP (not ILB VIP) is in kubelet.conf and admin.conf.

[4/9] Complete kubeadm phases
      Runs mark-control-plane, bootstrap-token, kubelet-finalize, and CoreDNS addon.
      Copies admin.conf to ~/.kube/config for the admin user.

[5/9] Install Cilium
      Installs Helm (if absent), adds cilium/cilium repo, runs:
        helm upgrade --install cilium cilium/cilium ...
          --set kubeProxyReplacement=true
          --set k8sServiceHost=<cp-0 IP>
          --set ipam.mode=cluster-pool
      Waits up to 3 min for at least one cilium pod to be Running.

[6/9] Get join commands
      Creates a fresh bootstrap token, retrieves the upload-certs key.
      Builds cpJoin (--control-plane --certificate-key) and workerJoin strings.

[7/9] Join cp-1 and cp-2
      For each secondary control-plane node:
        - Waits for cloud-init to complete
        - Resets any prior state
        - Runs the cpJoin command
        - Waits up to 4 min for the node to appear Ready

[8/9] Join worker VMSSs
      For each VMSS (payments, analytics, dev):
        - Checks if already joined (see idempotency below)
        - Resets and runs workerJoin if not joined

[8b]  Apply tenant labels and taints
      For each VMSS derives the tenant name (k8s-vmss-payments → payments)
      and applies to every matching node:
        kubectl label node <n> tenant=<name> --overwrite
        kubectl taint  node <n> tenant=<name>:NoSchedule --overwrite

[9/9] Install ArgoCD + App of Apps
      [9a] kubectl create namespace argocd (dry-run + apply = idempotent)
      [9b] kubectl apply -f argocd stable manifest
      [9c] kubectl rollout status deployment/argocd-server --timeout=300s
      [9d] Apply platform-root.yaml + tenants-root.yaml with REPO_URL_PLACEHOLDER
           substituted from config/prod.yaml → gitops.repo_url
      [9e] Print initial admin password

After step 9 ArgoCD takes over. All changes go through Git → ArgoCD sync.
```

---

## Idempotency Model

`bootstrap.ps1` is safe to re-run against a partially-bootstrapped or fully-running
cluster. Each step uses a different guard:

| Step | Guard mechanism | Behaviour when already done |
|---|---|---|
| 2 (kubeadm init) | `kubectl get node k8s-cp-0 \| grep Ready` on cp-0 | Skip init entirely |
| 7 (CP joins) | `kubectl get node <name> \| grep Ready` from cp-0 | Skip reset + join |
| 8 (worker joins) | `kubelet.conf present && systemctl is-active kubelet` on the VMSS | Skip reset + join |
| 8 (fallback) | `kubectl get nodes \| grep <vmss-name> \| grep Ready` from cp-0 | Skip reset + join |
| 8b (taints) | `kubectl label/taint --overwrite` | No-op if label/taint already set |
| 9 (ArgoCD) | `kubectl apply` (server-side diff) | No-op if manifest unchanged |

**What "idempotent" means in practice:**

- A healthy node that is already in the cluster is never reset or rejoined.
- Only nodes that are either absent from the cluster **or** have a dead kubelet
  are reset and re-joined — this prevents disrupting running workloads.
- Taint and label operations use `--overwrite`, so running step 8b twice
  produces the same state as running it once.
- ArgoCD and App of Apps manifests are applied with `kubectl apply`, which
  is a no-op if nothing has changed.

---

## Remote Execution Pattern

All bash runs **on Azure VMs** via `az vm run-command invoke`, not from the
local machine. This means:

- No SSH keys needed locally
- Works from any machine with `az CLI` authenticated
- Scripts are written to a local temp file and passed via `--scripts "@file"`
  (the `Invoke-VM-File` helper) to avoid PowerShell quoting/escaping issues
  with multi-line bash (if/else, python -c, heredocs)

---

## Configuration

All values come from `config/prod.yaml` → `terraform output`. Do not hard-code
resource group names, IP ranges, or VM names in these scripts.

Override individual values when running against an environment without live TF state:

```powershell
.\bootstrap.ps1 `
  -ResourceGroup "rg-k8s-platform" `
  -LbVip         "10.0.1.100"      `
  -PodCidr       "10.244.0.0/16"   `
  -ServiceCidr   "10.96.0.0/16"
```

---

## After Bootstrap: GitOps Workflow

```bash
# All cluster changes go through Git
git add -A
git commit -m "feat: ..."
git push origin main
# ArgoCD syncs platform/ and tenants/ automatically

# ArgoCD UI (run on cp-0 or bastion)
kubectl port-forward svc/argocd-server -n argocd 8080:443
# https://localhost:8080  (admin / password from step 9e)
```

To reinstall ArgoCD **without** re-running the full bootstrap:

```powershell
.\bootstrap\scripts\argocd-install.ps1
```
