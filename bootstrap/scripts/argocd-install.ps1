<#
.SYNOPSIS
    Standalone ArgoCD installer — superseded by bootstrap.ps1 step 9.

.DESCRIPTION
    As of the portability refactor, bootstrap.ps1 runs this automatically
    as its final step. Run this script only to RE-INSTALL or REPAIR ArgoCD
    on an already-bootstrapped cluster (e.g. after accidental deletion,
    without re-running the full bootstrap).

    All kubectl steps execute on cp-0 via az vm run-command (no direct
    network access to the private VNet needed from your local machine).

    Steps:
      0. Reads cluster config from terraform outputs
      1. Reads repoURL from config/prod.yaml (single source of truth)
      2. Creates argocd namespace on cp-0
      3. Applies ArgoCD stable install manifest on cp-0
      4. Waits for ArgoCD server to be Ready (up to 5 min) on cp-0
      5. Substitutes repoURL into App of Apps manifests and applies them on cp-0
      6. Prints the initial admin password

    Prerequisites:
      - az CLI installed and authenticated (az login)
      - terraform apply completed in infrastructure/core/environments/prod
      - bootstrap.ps1 completed (cluster is healthy)

.EXAMPLE
    cd <repo-root>
    .\bootstrap\scripts\argocd-install.ps1

.NOTES
    To change which repo ArgoCD watches, edit gitops.repo_url in config/prod.yaml.
    Do NOT edit platform/argocd/apps/*.yaml directly.
#>

param(
    # ArgoCD version to install. 'stable' resolves to the latest stable tag.
    # To pin: e.g. "v2.12.0"
    [string]$ArgoCDVersion = "stable"
)

$ErrorActionPreference = "Stop"

# Force UTF-8 I/O for az CLI (Python) to prevent encoding errors.
$env:PYTHONIOENCODING = 'utf-8'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8
chcp 65001 | Out-Null

# -- Resolve paths ---------------------------------------------------------------
$RepoRoot        = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\.."))
$ConfigFile      = Join-Path $RepoRoot "config\prod.yaml"
$TfDir           = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\..\infrastructure\core\environments\prod"))
$PlatformRootSrc = Join-Path $RepoRoot "platform\argocd\apps\platform-root.yaml"
$TenantsRootSrc  = Join-Path $RepoRoot "platform\argocd\apps\tenants-root.yaml"

# -- [0/6] Read TF outputs -------------------------------------------------------
Write-Host "`n[0/6] Reading cluster config from terraform outputs..."
Push-Location $TfDir
try {
    $tf = (terraform output -json | ConvertFrom-Json)
} finally {
    Pop-Location
}

$rg      = $tf.resource_group_name.value
$cp0Name = @($tf.control_plane_vm_names.value)[0]

Write-Host "  Resource group : $rg"
Write-Host "  cp-0 VM        : $cp0Name"

# -- [1/6] Read repoURL from config/prod.yaml ------------------------------------
Write-Host "`n[1/6] Reading repo URL from config/prod.yaml..."

if (-not (Test-Path $ConfigFile)) {
    Write-Error "config/prod.yaml not found at: $ConfigFile"
    exit 1
}

$repoUrlLine = Get-Content $ConfigFile |
    Where-Object { $_ -match '^\s*repo_url:' } |
    Select-Object -First 1
if (-not $repoUrlLine) {
    Write-Error "gitops.repo_url not found in config/prod.yaml"
    exit 1
}
$RepoURL = ($repoUrlLine -replace '^\s*repo_url:\s*["'']?([^"'']+)["'']?.*$', '$1').Trim()
Write-Host "  Repo : $RepoURL"

$ArgoManifestUrl = "https://raw.githubusercontent.com/argoproj/argo-cd/$ArgoCDVersion/manifests/install.yaml"

# -- Invoke-CP0: run a shell script on cp-0 via az vm run-command ----------------
function Invoke-CP0 {
    param([string]$Script)
    Write-Host "  >> [$cp0Name]"
    $oneLiner = ($Script -split '\r?\n' |
        Where-Object { $_ -match '\S' -and $_ -notmatch '^\s*#' }) -join '; '
    $oneLiner = $oneLiner -replace '"', '""'

    for ($attempt = 1; $attempt -le 10; $attempt++) {
        $raw = az vm run-command invoke `
            --resource-group $rg `
            --name $cp0Name `
            --command-id RunShellScript `
            --scripts $oneLiner `
            --output json `
            --only-show-errors 2>&1
        if ($raw -match 'Run command extension execution is in progress') {
            Write-Host "    [retry $attempt/10] VM busy, waiting 30s..."
            Start-Sleep -Seconds 30
        } else {
            break
        }
    }

    $parsed = ($raw | Out-String) | ConvertFrom-Json
    Write-Host $parsed.value[0].message
}

# -- [2/6] Create argocd namespace -----------------------------------------------
Write-Host "`n[2/6] Creating argocd namespace on cp-0..."
Invoke-CP0 -Script @'
KUBECONFIG=/etc/kubernetes/admin.conf kubectl create namespace argocd --dry-run=client -o yaml | KUBECONFIG=/etc/kubernetes/admin.conf kubectl apply -f -
'@

# -- [3/6] Apply ArgoCD install manifest -----------------------------------------
Write-Host "`n[3/6] Applying ArgoCD install manifest ($ArgoCDVersion) on cp-0..."
Invoke-CP0 -Script "KUBECONFIG=/etc/kubernetes/admin.conf kubectl apply -n argocd -f $ArgoManifestUrl"

# -- [4/6] Wait for ArgoCD server ------------------------------------------------
Write-Host "`n[4/6] Waiting for ArgoCD server deployment to be Ready (up to 5 min)..."
Invoke-CP0 -Script @'
KUBECONFIG=/etc/kubernetes/admin.conf kubectl rollout status deployment/argocd-server -n argocd --timeout=300s
'@

# -- [5/6] Apply App of Apps with repoURL substitution ---------------------------
Write-Host "`n[5/6] Applying App of Apps (platform-root + tenants-root)..."

function Apply-WithRepoUrl {
    param([string]$ManifestPath)
    if (-not (Test-Path $ManifestPath)) {
        Write-Error "Manifest not found: $ManifestPath"
        exit 1
    }
    # Substitute locally, normalize to LF, then base64-encode
    $content = (Get-Content $ManifestPath -Raw) -replace 'REPO_URL_PLACEHOLDER', $RepoURL
    $content = $content -replace "`r`n", "`n" -replace "`r", "`n"
    $b64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($content))

    $leafBase = (Get-Item $ManifestPath).BaseName
    $tmpYaml  = "/tmp/argoapp_${leafBase}.yaml"

    # Write the shell script to a LOCAL temp file — no quoting/escaping needed.
    # az vm run-command invoke --scripts @localfile reads the file directly.
    # The b64 string (base64 alphabet only) is safe to embed as a bare word in bash.
    $localScript = [IO.Path]::GetTempFileName() + ".sh"
    $bashScript = @"
python3 -c "import base64; data = base64.b64decode('$b64'); open('$tmpYaml', 'wb').write(data)"
KUBECONFIG=/etc/kubernetes/admin.conf kubectl apply -f $tmpYaml
rm -f $tmpYaml
"@
    # Write with LF line endings (bash requires LF)
    [IO.File]::WriteAllText($localScript, ($bashScript -replace "`r`n", "`n"), [Text.Encoding]::UTF8)

    Write-Host "  >> [$cp0Name]"
    $raw = az vm run-command invoke `
        --resource-group $rg --name $cp0Name `
        --command-id RunShellScript `
        --scripts "@$localScript" `
        --output json --only-show-errors 2>&1
    Remove-Item $localScript -Force -ErrorAction SilentlyContinue
    $parsed = ($raw | Out-String) | ConvertFrom-Json
    Write-Host $parsed.value[0].message
}

Apply-WithRepoUrl -ManifestPath $PlatformRootSrc
Apply-WithRepoUrl -ManifestPath $TenantsRootSrc

# -- [6/6] Print initial admin password ------------------------------------------
Write-Host "`n[6/6] Retrieving initial ArgoCD admin password..."
$pwScript = [IO.Path]::GetTempFileName() + ".sh"
[IO.File]::WriteAllText($pwScript, @"
#!/bin/bash
secret=`$(KUBECONFIG=/etc/kubernetes/admin.conf kubectl get secret argocd-initial-admin-secret -n argocd -o jsonpath='{.data.password}' 2>/dev/null)
if [ -n "`$secret" ]; then
    echo "  ArgoCD admin password: `$(echo `$secret | base64 -d)"
    echo "  (Delete after first login: kubectl -n argocd delete secret argocd-initial-admin-secret)"
else
    echo "  Secret not found - ArgoCD may have already been configured."
fi
"@.Replace("`r`n", "`n"), [Text.Encoding]::UTF8)
$raw = az vm run-command invoke `
    --resource-group $rg --name $cp0Name `
    --command-id RunShellScript `
    --scripts "@$pwScript" `
    --output json --only-show-errors 2>&1
Remove-Item $pwScript -Force -ErrorAction SilentlyContinue
$parsed = ($raw | Out-String) | ConvertFrom-Json
Write-Host $parsed.value[0].message

Write-Host ""
Write-Host "==========================================================="
Write-Host "  ARGOCD INSTALL COMPLETE"
Write-Host ""
Write-Host "  Repo ArgoCD is watching:"
Write-Host "    $RepoURL"
Write-Host ""
Write-Host "  To change the watched repo:"
Write-Host "    Edit gitops.repo_url in config/prod.yaml and re-run this script"
Write-Host ""
Write-Host "  Access the UI (run from Bastion or cp-0):"
Write-Host "    kubectl port-forward svc/argocd-server -n argocd 8080:443"
Write-Host "    https://localhost:8080  (admin / password printed above)"
Write-Host ""
Write-Host "  What happens next (fully automatic):"
Write-Host "    git push -- ArgoCD syncs platform/ and tenants/ to the cluster"
Write-Host "==========================================================="
