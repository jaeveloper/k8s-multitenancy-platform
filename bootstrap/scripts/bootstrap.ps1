<#
.SYNOPSIS
    Bootstraps the Kubernetes cluster after terraform apply.

.DESCRIPTION
    Runs fully automated kubeadm init, control plane joins, worker joins, and
    Cilium CNI install using az vm run-command (no direct SSH needed).
    Run once after every terraform apply.

    Prerequisites:
      - az CLI installed and authenticated (az login)
      - terraform apply completed successfully in infrastructure/core/environments/prod

.EXAMPLE
    cd <repo-root>
    .\bootstrap\scripts\bootstrap.ps1

.NOTES
    All defaults are sourced from terraform outputs (which are in turn driven by
    config/prod.yaml — the single source of truth). Override via parameters only
    when running against an environment without live TF state.
#>

param(
    # Optional overrides — by default ALL values come from 'terraform output'.
    # The single source of truth is config/prod.yaml; change values there, not here.
    [string]$ResourceGroup = "",
    [string]$LbVip         = "",
    [string]$PodCidr       = "",
    [string]$ServiceCidr   = ""
)

$ErrorActionPreference = "Stop"

# Force UTF-8 I/O for az CLI (Python) to prevent cp1252 encoding errors when
# VM command output contains Unicode characters (e.g. Helm/Cilium install).
$env:PYTHONIOENCODING = 'utf-8'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8
chcp 65001 | Out-Null   # Switch Windows console to UTF-8 codepage

# ── Resolve Terraform state directory ─────────────────────────────────────────
# bootstrap/scripts/ → up two levels = repo root → then into TF env
$TfDir = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\..\infrastructure\core\environments\prod"))

# ── Read all config from terraform outputs (single source of truth: config/prod.yaml) ──
Write-Host "`nReading cluster config from terraform outputs..."
Push-Location $TfDir
try {
    $tf = (terraform output -json | ConvertFrom-Json)
} finally {
    Pop-Location
}

$ResourceGroup = if ($ResourceGroup) { $ResourceGroup } else { $tf.resource_group_name.value }
$LbVip        = if ($LbVip)         { $LbVip }         else { $tf.lb_private_ip.value }
$PodCidr      = if ($PodCidr)       { $PodCidr }       else { $tf.pod_cidr.value }
$ServiceCidr  = if ($ServiceCidr)   { $ServiceCidr }   else { $tf.service_cidr.value }
$AdminUser    = $tf.admin_username.value
$CpNames      = @($tf.control_plane_vm_names.value)
$CpIps        = @($tf.control_plane_ips.value)
$VmssNames    = @($tf.worker_vmss_names.value)

Write-Host "  Resource group : $ResourceGroup"
Write-Host "  ILB VIP        : $LbVip"
Write-Host "  Pod CIDR       : $PodCidr"
Write-Host "  Service CIDR   : $ServiceCidr"
Write-Host "  Admin user     : $AdminUser"
Write-Host "  CP nodes       : $($CpNames -join ', ')"
Write-Host "  CP IPs         : $($CpIps -join ', ')"
Write-Host "  Worker VMSSs   : $($VmssNames -join ', ')"

# ── Node config ───────────────────────────────────────────────────────────────
$nodes   = 0..($CpNames.Count - 1) | ForEach-Object { @{ Name = $CpNames[$_]; IP = $CpIps[$_] } }
$cp0     = $nodes[0]
$cpNodes = $nodes[1..($nodes.Count - 1)]

# ── Helpers ───────────────────────────────────────────────────────────────────
function Invoke-VM {
    param(
        [string]$Name,
        [string]$Script,
        [switch]$IgnoreError
    )
    Write-Host "  >> [$Name]"
    $oneLiner = ($Script -split '\r?\n' |
        Where-Object { $_ -match '\S' -and $_ -notmatch '^\s*#' }) -join '; '
    $oneLiner = $oneLiner -replace '"', '""'

    $raw = $null
    for ($attempt = 1; $attempt -le 10; $attempt++) {
        $raw = az vm run-command invoke `
            --resource-group $ResourceGroup `
            --name $Name `
            --command-id RunShellScript `
            --scripts $oneLiner `
            --output json `
            --only-show-errors 2>&1
        if ($raw -match 'Run command extension execution is in progress') {
            Write-Host "    [retry $attempt/10] VM run-command busy, waiting 30s ..."
            Start-Sleep -Seconds 30
        } elseif ($raw -match 'ConnectionResetError|ConnectionError|Connection aborted|10054|10060') {
            Write-Host "    [retry $attempt/10] Azure API connection error, waiting 15s ..."
            Start-Sleep -Seconds 15
        } else { break }
    }

    $rawStr = ($raw -join "`n").TrimStart()
    $jsonStart = $rawStr.IndexOf('{')
    if ($jsonStart -gt 0) { $rawStr = $rawStr.Substring($jsonStart) }
    $msg = ($rawStr | ConvertFrom-Json).value[0].message

    $blocks = [regex]::Matches($msg, '(?s)\[stdout\]\r?\n(.*?)(?:\r?\n\[stderr\]|$)')
    $stdout = if ($blocks.Count -gt 0) {
        ($blocks | ForEach-Object { $_.Groups[1].Value.Trim() } | Where-Object { $_ }) -join "`n"
    } else { $msg.Trim() }

    Write-Host $stdout
    return $stdout
}

function Invoke-VMSS {
    param(
        [string]$Name,
        [string]$InstanceId = "",
        [string]$Script
    )
    if (-not $InstanceId) {
        $InstanceId = (az vmss list-instances --resource-group $ResourceGroup --name $Name --query "[0].instanceId" -o tsv --only-show-errors 2>$null).Trim()
        if (-not $InstanceId) { $InstanceId = "0" }
    }
    Write-Host "  >> [$Name / instance $InstanceId]"
    $oneLiner = ($Script -split '\r?\n' |
        Where-Object { $_ -match '\S' -and $_ -notmatch '^\s*#' }) -join '; '
    $oneLiner = $oneLiner -replace '"', '""'

    $raw = $null
    for ($attempt = 1; $attempt -le 10; $attempt++) {
        $raw = az vmss run-command invoke `
            --resource-group $ResourceGroup `
            --name $Name `
            --instance-id $InstanceId `
            --command-id RunShellScript `
            --scripts $oneLiner `
            --output json `
            --only-show-errors 2>&1
        if ($raw -match 'Run command extension execution is in progress') {
            Write-Host "    [retry $attempt/10] VMSS run-command busy, waiting 30s ..."
            Start-Sleep -Seconds 30
        } elseif ($raw -match 'ConnectionResetError|ConnectionError|Connection aborted|10054|10060') {
            Write-Host "    [retry $attempt/10] Azure API connection error, waiting 15s ..."
            Start-Sleep -Seconds 15
        } else { break }
    }

    $rawStr = ($raw -join "`n").TrimStart()
    $jsonStart = $rawStr.IndexOf('{')
    if ($jsonStart -gt 0) { $rawStr = $rawStr.Substring($jsonStart) }
    $msg = ($rawStr | ConvertFrom-Json).value[0].message
    $blocks = [regex]::Matches($msg, '(?s)\[stdout\]\r?\n(.*?)(?:\r?\n\[stderr\]|$)')
    $stdout = if ($blocks.Count -gt 0) {
        ($blocks | ForEach-Object { $_.Groups[1].Value.Trim() } | Where-Object { $_ }) -join "`n"
    } else { $msg.Trim() }

    Write-Host $stdout
    return $stdout
}

function Wait-CloudInit {
    param([string]$Name)
    Write-Host "`n  Waiting for cloud-init on $Name ..."
    Invoke-VM -Name $Name -Script "cloud-init status --wait && echo 'CLOUD_INIT_OK'"
}

# Invoke-VM-File: writes bash script to a local temp file and passes via
# --scripts "@file" — avoids ALL quoting/escaping issues for multi-line scripts
# (if/else/fi, python -c, heredocs, etc.). Use this for any non-trivial bash.
function Invoke-VM-File {
    param([string]$Name, [string]$Script, [switch]$IgnoreError)
    Write-Host "  >> [$Name]"
    $localScript = [IO.Path]::GetTempFileName() + ".sh"
    [IO.File]::WriteAllText($localScript, ($Script -replace "`r`n", "`n"), [Text.Encoding]::UTF8)

    $raw = $null
    for ($attempt = 1; $attempt -le 10; $attempt++) {
        $raw = az vm run-command invoke `
            --resource-group $ResourceGroup `
            --name $Name `
            --command-id RunShellScript `
            --scripts "@$localScript" `
            --output json `
            --only-show-errors 2>&1
        if ($raw -match 'Run command extension execution is in progress') {
            Write-Host "    [retry $attempt/10] VM run-command busy, waiting 30s ..."
            Start-Sleep -Seconds 30
        } elseif ($raw -match 'ConnectionResetError|ConnectionError|Connection aborted|10054|10060') {
            Write-Host "    [retry $attempt/10] Azure API connection error, waiting 15s ..."
            Start-Sleep -Seconds 15
        } else { break }
    }
    Remove-Item $localScript -Force -ErrorAction SilentlyContinue

    $rawStr    = ($raw -join "`n").TrimStart()
    $jsonStart = $rawStr.IndexOf('{')
    if ($jsonStart -gt 0) { $rawStr = $rawStr.Substring($jsonStart) }
    $msg    = ($rawStr | ConvertFrom-Json).value[0].message
    $blocks = [regex]::Matches($msg, '(?s)\[stdout\]\r?\n(.*?)(?:\r?\n\[stderr\]|$)')
    $stdout = if ($blocks.Count -gt 0) {
        ($blocks | ForEach-Object { $_.Groups[1].Value.Trim() } | Where-Object { $_ }) -join "`n"
    } else { $msg.Trim() }
    Write-Host $stdout
    return $stdout
}

# ── Step 1: Wait for cloud-init on cp-0 ──────────────────────────────────────
Write-Host "`n[1/9] Waiting for cloud-init on $($cp0.Name) ..."
Wait-CloudInit -Name $cp0.Name

# ── Step 2: kubeadm init ─────────────────────────────────────────────────────
Write-Host "`n[2/9] Running kubeadm init on $($cp0.Name) ..."

$alreadyInit = Invoke-VM -Name $cp0.Name -Script @"
sudo KUBECONFIG=/etc/kubernetes/admin.conf kubectl get node k8s-cp-0 --no-headers 2>/dev/null | grep -q Ready && echo ALREADY_READY || echo NEEDS_INIT
"@
if ($alreadyInit -match 'ALREADY_READY') {
    Write-Host "  cp-0 is already initialized and Ready -- skipping init."
} else {

$kubeadmYaml = @"
apiVersion: kubeadm.k8s.io/v1beta3
kind: InitConfiguration
localAPIEndpoint:
  advertiseAddress: $($cp0.IP)
  bindPort: 6443
---
apiVersion: kubeadm.k8s.io/v1beta3
kind: ClusterConfiguration
controlPlaneEndpoint: "$($cp0.IP):6443"
apiServer:
  certSANs:
  - $LbVip
  - $($nodes[0].IP)
  - $($nodes[1].IP)
  - $($nodes[2].IP)
networking:
  podSubnet: $PodCidr
  serviceSubnet: $ServiceCidr
"@
$kubeadmYamlB64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($kubeadmYaml))

Write-Host "  [2a] Writing kubeadm config and resetting previous state ..."
Invoke-VM -Name $cp0.Name -Script @"
echo '$kubeadmYamlB64' | base64 -d | tee /tmp/kubeadm-config.yaml
"@

Write-Host "  [2a-1] Stopping kubelet and removing containers ..."
Invoke-VM -Name $cp0.Name -Script @"
systemctl stop kubelet 2>/dev/null || true
systemctl disable kubelet 2>/dev/null || true
crictl ps -q 2>/dev/null | xargs -r crictl rm --force 2>/dev/null || true
crictl pods -q 2>/dev/null | xargs -r crictl rmp --force 2>/dev/null || true
sleep 3
pkill -9 kube-apiserver 2>/dev/null || true
pkill -9 kube-controller-manager 2>/dev/null || true
pkill -9 kube-scheduler 2>/dev/null || true
pkill -9 etcd 2>/dev/null || true
sleep 2
echo KILL_DONE
"@

Write-Host "  [2a-2] Deleting k8s filesystem state ..."
$rmResult = Invoke-VM -Name $cp0.Name -Script @"
echo 'before:' ; ls /etc/kubernetes/manifests/ 2>/dev/null || echo 'manifests-already-gone'
rm -rf /etc/kubernetes 2>&1 || true
rm -rf /var/lib/etcd 2>&1 || true
rm -rf /var/lib/kubelet 2>/dev/null || true
rm -rf /etc/cni/net.d 2>/dev/null || true
echo 'after:' ; ls /etc/kubernetes/ 2>/dev/null && echo 'STILL_EXISTS' || echo 'DELETED_OK'
ls /var/lib/etcd/ 2>/dev/null && echo 'ETCD_STILL_EXISTS' || echo 'ETCD_DELETED_OK'
"@

if ($rmResult -match 'STILL_EXISTS') {
    Write-Warning "rm -rf /etc/kubernetes failed - trying lsattr check ..."
    Invoke-VM -Name $cp0.Name -Script @"
lsattr -d /etc/kubernetes/ 2>/dev/null || echo 'lsattr not available'
lsattr /etc/kubernetes/manifests/ 2>/dev/null | head -5 || true
chattr -R -i /etc/kubernetes 2>/dev/null || true
rm -rf /etc/kubernetes 2>&1 || true
ls /etc/kubernetes/ 2>/dev/null && echo 'STILL_BLOCKED' || echo 'REMOVED_AFTER_CHATTR'
"@
}

Write-Host "  [2a-3] Restarting containerd ..."
Invoke-VM -Name $cp0.Name -Script @"
systemctl restart containerd 2>/dev/null || true
systemctl enable kubelet 2>/dev/null || true
for i in `$(seq 1 10); do systemctl is-active containerd --quiet && echo 'containerd ready' && break; sleep 1; done
echo RESET_DONE
"@

Write-Host "  [2b] Running kubeadm init ..."
$initResult = Invoke-VM -Name $cp0.Name -Script @"
sudo kubeadm init --config /tmp/kubeadm-config.yaml --upload-certs --skip-phases=addon/kube-proxy 2>&1
"@

if (-not ($initResult -match 'control-plane has initialized successfully')) {
    Write-Host "`n  kubeadm init did not succeed. Collecting diagnostics ..."
    Invoke-VM -Name $cp0.Name -Script @"
echo '--- kubeadm config on VM ---'
cat /tmp/kubeadm-config.yaml 2>/dev/null || echo 'file missing'
echo '--- kubelet status ---'
sudo systemctl status kubelet --no-pager 2>&1 | tail -20
echo '--- containerd sandbox image ---'
sudo grep sandbox_image /etc/containerd/config.toml || echo 'not set'
echo '--- kubelet journal (last 40 lines) ---'
sudo journalctl -xeu kubelet --no-pager 2>&1 | tail -40
"@
    Write-Error "kubeadm init failed on $($cp0.Name). See diagnostics above."
    exit 1
}
} # end skip-if-already-init block

# ── Step 3: Wait for API server to be ready ───────────────────────────────────
Write-Host "`n[3/9] Waiting for API server to become healthy (up to 3 min) ..."
Invoke-VM -Name $cp0.Name -Script @"
for i in `$(seq 1 36); do
  sudo KUBECONFIG=/etc/kubernetes/admin.conf kubectl get nodes 2>/dev/null | grep -q k8s-cp-0 && echo API_READY_after_`$((i*5))s && break
  echo attempt `$i/36
  sleep 5
done
"@

$checkResult = Invoke-VM -Name $cp0.Name -Script @"
if [ -f /etc/kubernetes/kubelet.conf ]; then
  echo "=== kubelet.conf server ==="
  sudo grep 'server:' /etc/kubernetes/kubelet.conf
  echo "=== admin.conf server ==="
  sudo grep 'server:' /etc/kubernetes/admin.conf
  echo "=== kubelet status ==="
  sudo systemctl is-active kubelet
else
  echo 'CONF_MISSING'
fi
"@

if ($checkResult -match 'CONF_MISSING') {
    Write-Error "kubeadm conf files not found on $($cp0.Name) - init may have failed silently."
    exit 1
}
if ($checkResult -match $LbVip) {
    Write-Error "ILB VIP found in conf files - unexpected. Check the VM."
    exit 1
}
Write-Host "  Conf files verified - node IP in use, no VIP leakage."

# ── Step 4: Complete kubeadm phases ──────────────────────────────────────────
Write-Host "`n[4/9] Completing remaining kubeadm phases on $($cp0.Name) ..."
Invoke-VM -Name $cp0.Name -Script @"
sudo kubeadm init phase mark-control-plane 2>&1 || true
sudo kubeadm init phase bootstrap-token 2>&1 || true
sudo kubeadm init phase kubelet-finalize all 2>&1 || true
sudo kubeadm init phase addon coredns 2>&1 || true
mkdir -p /home/$AdminUser/.kube
sudo cp /etc/kubernetes/admin.conf /home/$AdminUser/.kube/config
sudo chown ${AdminUser}:${AdminUser} /home/${AdminUser}/.kube/config
echo "=== Node status ==="
kubectl --kubeconfig /home/$AdminUser/.kube/config get nodes 2>&1 || echo "API not fully ready yet - continuing"
"@

# ── Step 5: Install Helm + Cilium ────────────────────────────────────────────
Write-Host "`n[5/9] Installing Cilium on $($cp0.Name) ..."
$cp0Ip = $cp0.IP

Invoke-VM -Name $cp0.Name -Script @"
if ! command -v helm &>/dev/null; then curl -s https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash >/dev/null 2>&1; fi
helm repo add cilium https://helm.cilium.io/ >/dev/null 2>&1 || true
helm repo update >/dev/null 2>&1
helm upgrade --install cilium cilium/cilium --namespace kube-system --kubeconfig /home/$AdminUser/.kube/config --set kubeProxyReplacement=true --set k8sServiceHost=$cp0Ip --set k8sServicePort=6443 --set ipam.mode=cluster-pool --set 'ipam.operator.clusterPoolIPv4PodCIDRList=$PodCidr' >/dev/null 2>&1 && echo 'CILIUM_INSTALLED' || echo 'CILIUM_FAILED'
"@

Write-Host "  Waiting for cp-0 Node to be Ready before installing Cilium (up to 2 min) ..."
Invoke-VM -Name $cp0.Name -Script @"
for i in `$(seq 1 24); do
  sudo KUBECONFIG=/etc/kubernetes/admin.conf kubectl get node k8s-cp-0 --no-headers 2>/dev/null | grep -q Ready && echo CP0_READY_after_`$((i*5))s && break
  echo cp0_not_ready_attempt_`$i/24
  sleep 5
done
"@

Invoke-VM -Name $cp0.Name -Script @"
echo Waiting_for_Cilium_pods...
for i in `$(seq 1 36); do
  ready=`$(kubectl --kubeconfig /home/$AdminUser/.kube/config get pods -n kube-system -l k8s-app=cilium --no-headers 2>/dev/null | grep -c Running)
  [ `$ready -ge 1 ] && echo CILIUM_READY_`${ready}_pods_after_`$((i*5))s && break
  echo cilium_pods_ready:`$ready_attempt_`$i/36
  sleep 5
done
kubectl --kubeconfig /home/$AdminUser/.kube/config get pods -n kube-system 2>&1
"@

# ── Step 6: Get join commands ─────────────────────────────────────────────────
Write-Host "`n[6/9] Retrieving join commands ..."

$rawJoinRaw = Invoke-VM -Name $cp0.Name -Script `
    "sudo KUBECONFIG=/etc/kubernetes/admin.conf kubeadm token create --print-join-command"
$rawJoin = ($rawJoinRaw -split "`n" | Where-Object { $_ -match "^kubeadm join" }) |
    Select-Object -First 1
$rawJoin = $rawJoin.Trim()

$certKeyRaw = Invoke-VM -Name $cp0.Name -Script `
    "sudo kubeadm init phase upload-certs --upload-certs 2>/dev/null | tail -1"
$certKey = ($certKeyRaw -split "`n" | Where-Object { $_ -match "^[a-f0-9]{64}$" }) |
    Select-Object -First 1
$certKey = $certKey.Trim()

if (-not $rawJoin) { Write-Error "Failed to get join command"; exit 1 }
if (-not $certKey) { Write-Error "Failed to get certificate key"; exit 1 }

$cpJoin     = "$rawJoin --control-plane --certificate-key $certKey"
$workerJoin = $rawJoin

Write-Host "  Join address : $($cp0.IP):6443 (direct to cp-0)"
Write-Host "  Worker join  : $workerJoin"
Write-Host "  CP join      : $cpJoin"

# ── Step 7: Join cp-1 and cp-2 ───────────────────────────────────────────────
foreach ($cpNode in $cpNodes) {
    $nodeName = $cpNode.Name

    Write-Host "`n[7/9] Joining $nodeName ..."
    Wait-CloudInit -Name $nodeName

    $alreadyJoined = Invoke-VM -Name $cp0.Name -Script @"
sudo KUBECONFIG=/etc/kubernetes/admin.conf kubectl get node $nodeName --no-headers 2>/dev/null | grep -q Ready && echo ALREADY_READY || echo NEEDS_JOIN
"@
    if ($alreadyJoined -match 'ALREADY_READY') {
        Write-Host "  $nodeName already Ready -- skipping join."
    } else {
    Invoke-VM -Name $nodeName -Script @"
systemctl stop kubelet 2>/dev/null || true
crictl rm --force `$(crictl ps -q 2>/dev/null) 2>/dev/null || true
crictl rmp --force `$(crictl pods -q 2>/dev/null) 2>/dev/null || true
systemctl stop containerd 2>/dev/null || true
kubeadm reset -f 2>/dev/null || true
rm -rf /etc/kubernetes /var/lib/etcd /var/lib/kubelet /etc/cni/net.d
systemctl restart containerd
systemctl enable kubelet
echo 'CP_RESET_DONE'
"@

    Invoke-VM -Name $nodeName -Script @"
sudo $cpJoin 2>&1 || true
echo 'CP_JOIN_DONE'
"@

    Write-Host "  Copying kubeconfig to $nodeName ..."
    Invoke-VM -Name $nodeName -Script @"
mkdir -p /home/$AdminUser/.kube
sudo cp /etc/kubernetes/admin.conf /home/$AdminUser/.kube/config
sudo chown ${AdminUser}:${AdminUser} /home/${AdminUser}/.kube/config
echo 'KUBECONFIG_COPIED'
"@

    Write-Host "  Waiting for $nodeName to appear and be Ready (up to 4 min) ..."
    Invoke-VM -Name $cp0.Name -Script @"
for i in `$(seq 1 48); do
  sudo KUBECONFIG=/etc/kubernetes/admin.conf kubectl get node $nodeName --no-headers 2>/dev/null | grep -q Ready && echo ${nodeName}_READY_after_`$((i*5))s && break
  sudo KUBECONFIG=/etc/kubernetes/admin.conf kubectl get node $nodeName --no-headers 2>/dev/null | grep -q NotReady && echo ${nodeName}_NotReady_joined_waiting_CNI || echo ${nodeName}_not_yet_visible_attempt_`$i/48
  sleep 5
done
sudo KUBECONFIG=/etc/kubernetes/admin.conf kubectl get nodes 2>&1
"@

    Invoke-VM -Name $nodeName -Script @"
echo kubelet_status:`$(sudo systemctl is-active kubelet)
sudo grep server: /etc/kubernetes/kubelet.conf 2>/dev/null || echo kubelet.conf_not_found
"@
    } # end skip-if-already-joined
}

# ── Step 7b: Ensure kubeconfig on all control-plane nodes (idempotent) ────────
# Runs unconditionally — covers nodes that were already joined and skipped step 7,
# as well as fresh joins. Safe to re-run: only writes if admin.conf exists.
# Uses Invoke-VM-File because if/else/fi requires real newlines (Invoke-VM collapses to one-liner).
Write-Host "`n[7b/9] Ensuring kubeconfig on all control-plane nodes ..."
foreach ($node in $nodes) {
    Invoke-VM-File -Name $node.Name -Script @"
#!/bin/bash
if [ -f /etc/kubernetes/admin.conf ]; then
  mkdir -p /home/$AdminUser/.kube
  cp /etc/kubernetes/admin.conf /home/$AdminUser/.kube/config
  chown ${AdminUser}:${AdminUser} /home/$AdminUser/.kube/config
  chmod 600 /home/$AdminUser/.kube/config
  echo "KUBECONFIG_OK on $($node.Name)"
else
  echo "admin.conf not found on $($node.Name) -- skipping"
fi
"@
}

# ── Step 8: Join worker VMSSs ─────────────────────────────────────────────────
Write-Host "`n[8/9] Joining worker nodes ..."
foreach ($vmss in $VmssNames) {

    # ── Idempotency guard: check ON THE WORKER if it's already joined ─────────
    # kubelet.conf is written by kubeadm join and is the definitive "already a node" marker.
    # Only reset if that file is absent (never joined) or kubelet is dead (broken node).
    # ❌ Never wipe a healthy, running worker — that causes unnecessary disruption.
    $workerState = Invoke-VMSS -Name $vmss -Script @"
if [ -f /etc/kubernetes/kubelet.conf ] && systemctl is-active kubelet --quiet; then
  echo "ALREADY_JOINED"
else
  echo "NEEDS_JOIN"
fi
"@
    if ($workerState -match 'ALREADY_JOINED') {
        Write-Host "  $vmss -- kubelet.conf present, kubelet active -- skipping reset+join."
        continue
    }

    # Secondary check from the control plane (covers NotReady edge case)
    $cpView = Invoke-VM -Name $cp0.Name -Script @"
sudo KUBECONFIG=/etc/kubernetes/admin.conf kubectl get nodes --no-headers 2>/dev/null | grep -i $vmss | grep -q Ready && echo ALREADY_READY || echo NOT_READY
"@
    if ($cpView -match 'ALREADY_READY') {
        Write-Host "  $vmss -- already Ready in cluster -- skipping reset+join."
        continue
    }

    Write-Host "`n  Resetting $vmss (not yet joined or kubelet broken) ..."
    Invoke-VMSS -Name $vmss -Script @"
systemctl stop kubelet 2>/dev/null || true
crictl rm --force `$(crictl ps -q 2>/dev/null) 2>/dev/null || true
crictl rmp --force `$(crictl pods -q 2>/dev/null) 2>/dev/null || true
systemctl stop containerd 2>/dev/null || true
kubeadm reset -f 2>/dev/null || true
rm -rf /etc/kubernetes /var/lib/etcd /var/lib/kubelet /etc/cni/net.d
systemctl restart containerd
systemctl enable kubelet
echo 'WORKER_RESET_DONE'
"@

    Write-Host "`n  Joining $vmss ..."
    Invoke-VMSS -Name $vmss -Script @"
cloud-init status --wait
sudo $workerJoin 2>&1
echo 'WORKER_JOIN_DONE'
"@
}

# ── Step 8b: Apply tenant node labels and taints ─────────────────────────────
# Idempotent: --overwrite is safe to re-run.
# Covers both already-running nodes (this path) and future scale-out
# instances (which register with the label via KUBELET_EXTRA_ARGS in cloud-init).
#
# Azure Uniform VMSS hostnames: dashes stripped, lowercased
#   e.g. "k8s-vmss-payments" → node name contains "k8svmsspayments"
# Tenant name is extracted by splitting on "-vmss-".
Write-Host "`n[8b] Applying tenant node labels and taints ..."
foreach ($vmss in $VmssNames) {
    $tenant      = ($vmss -split '-vmss-')[1]
    $nodePattern = $vmss.ToLower() -replace '-', ''
    Write-Host "  Labelling + tainting nodes matching '$nodePattern' → tenant=$tenant"
    Invoke-VM -Name $cp0.Name -Script @"
KUBECONFIG=/etc/kubernetes/admin.conf
kubectl get nodes -o name 2>/dev/null | grep $nodePattern | sed 's|node/||' | while read n; do
  kubectl --kubeconfig=/etc/kubernetes/admin.conf label node \$n tenant=$tenant --overwrite
  kubectl --kubeconfig=/etc/kubernetes/admin.conf taint  node \$n tenant=$tenant:NoSchedule --overwrite
  echo "  labelled+tainted \$n (tenant=$tenant)"
done
echo 'TENANT_TAINT_DONE_$tenant'
"@ -IgnoreError
}

# ── Step 9: Install ArgoCD + apply App of Apps ────────────────────────────────
# After this point ArgoCD is the sole operator for all platform changes.
# Engineers push to Git — ArgoCD handles the rest. No more kubectl/helm locally.
Write-Host "`n[9/9] Installing ArgoCD and applying App of Apps ..."

$RepoRoot       = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\..\"))
$ConfigFile     = Join-Path $RepoRoot "config\prod.yaml"
$ArgoCDManifest = "https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml"

$repoUrlLine = Get-Content $ConfigFile | Where-Object { $_ -match '^\s*repo_url:' } | Select-Object -First 1
if (-not $repoUrlLine) { Write-Error "gitops.repo_url not found in config/prod.yaml"; exit 1 }
$RepoURL = ($repoUrlLine -replace '^\s*repo_url:\s*["'']?([^"'']+)["'']?.*$', '$1').Trim()
Write-Host "  Repo URL : $RepoURL"

# [9a] argocd namespace — idempotent
Write-Host "`n  [9a] Creating argocd namespace ..."
Invoke-VM -Name $cp0.Name -Script @'
KUBECONFIG=/etc/kubernetes/admin.conf kubectl create namespace argocd --dry-run=client -o yaml | KUBECONFIG=/etc/kubernetes/admin.conf kubectl apply -f -
'@

# [9b] ArgoCD install manifest
Write-Host "`n  [9b] Applying ArgoCD install manifest (stable) ..."
Invoke-VM -Name $cp0.Name -Script "KUBECONFIG=/etc/kubernetes/admin.conf kubectl apply -n argocd -f $ArgoCDManifest"

# [9c] Wait for argocd-server rollout
Write-Host "`n  [9c] Waiting for argocd-server rollout (up to 5 min) ..."
Invoke-VM -Name $cp0.Name -Script @'
KUBECONFIG=/etc/kubernetes/admin.conf kubectl rollout status deployment/argocd-server -n argocd --timeout=300s
'@

# [9d] Apply App of Apps — substitute repoURL from config/prod.yaml into manifests
Write-Host "`n  [9d] Applying App of Apps ..."
function Apply-AppOfApps {
    param([string]$ManifestPath)
    if (-not (Test-Path $ManifestPath)) { Write-Error "Manifest not found: $ManifestPath"; exit 1 }
    $content = (Get-Content $ManifestPath -Raw) -replace 'REPO_URL_PLACEHOLDER', $RepoURL
    $content = $content -replace "`r`n", "`n" -replace "`r", "`n"
    $b64     = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($content))
    $leaf    = (Get-Item $ManifestPath).BaseName
    $tmp     = "/tmp/argoapp_${leaf}.yaml"
    Invoke-VM-File -Name $cp0.Name -Script @"
python3 -c "import base64; data = base64.b64decode('$b64'); open('$tmp', 'wb').write(data)"
KUBECONFIG=/etc/kubernetes/admin.conf kubectl apply -f $tmp
rm -f $tmp
"@
}
Apply-AppOfApps -ManifestPath (Join-Path $RepoRoot "platform\argocd\apps\platform-root.yaml")
Apply-AppOfApps -ManifestPath (Join-Path $RepoRoot "platform\argocd\apps\tenants-root.yaml")

# [9e] Print initial admin password
Write-Host "`n  [9e] Initial ArgoCD admin password ..."
Invoke-VM-File -Name $cp0.Name -Script @'
#!/bin/bash
secret=$(KUBECONFIG=/etc/kubernetes/admin.conf kubectl get secret argocd-initial-admin-secret -n argocd -o jsonpath='{.data.password}' 2>/dev/null)
if [ -n "$secret" ]; then
    echo "  ArgoCD admin password: $(echo $secret | base64 -d)"
    echo "  (delete after first login: kubectl -n argocd delete secret argocd-initial-admin-secret)"
else
    echo "  Secret not found -- ArgoCD may already be configured."
fi
'@

# ── Final check ───────────────────────────────────────────────────────────────
Write-Host "`n[OK] Bootstrap complete! Checking node status ..."
Invoke-VM -Name $cp0.Name -Script @"
echo '=== All nodes ==='
sudo KUBECONFIG=/etc/kubernetes/admin.conf kubectl get nodes -o wide 2>&1
echo '=== kube-system pods ==='
sudo KUBECONFIG=/etc/kubernetes/admin.conf kubectl get pods -n kube-system 2>&1
"@

Write-Host @"

===========================================================
  BOOTSTRAP COMPLETE

  Cluster  : $($CpNames -join ', ') + $($VmssNames.Count) worker VMSS(s)
  ArgoCD   : watching $RepoURL

  GitOps workflow (no more kubectl locally):
    git add -A
    git commit -m "..."
    git push origin main
    ArgoCD syncs platform/ and tenants/ automatically

  ArgoCD UI (run from Bastion or cp-0):
    kubectl port-forward svc/argocd-server -n argocd 8080:443
    https://localhost:8080  (admin / password printed above)

  To re-run ONLY ArgoCD install (skip full bootstrap):
    .\bootstrap\scripts\argocd-install.ps1
===========================================================
"@
