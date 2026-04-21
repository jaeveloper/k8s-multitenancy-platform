<#
.SYNOPSIS
    PowerShell equivalent of the Makefile — identical targets.

.DESCRIPTION
    Mirrors every target in the Makefile so the platform pipeline works
    natively on Windows without installing GNU make.

.EXAMPLE
    .\make.ps1 all           # terraform apply + cluster bootstrap
    .\make.ps1 infra         # terraform init + apply only
    .\make.ps1 bootstrap     # cluster bring-up only
    .\make.ps1 infra-plan    # dry-run plan (no changes)
    .\make.ps1 infra-destroy # destroy all Azure resources (prompts)
    .\make.ps1 help          # list targets
#>

param(
    [Parameter(Position = 0)]
    [ValidateSet('all', 'infra', 'infra-plan', 'infra-destroy', 'bootstrap', 'help')]
    [string]$Target = 'help'
)

$ErrorActionPreference = 'Stop'

$TfDir     = Join-Path $PSScriptRoot 'infrastructure\core\environments\prod'
$Bootstrap = Join-Path $PSScriptRoot 'bootstrap\scripts\bootstrap.ps1'

function Invoke-Target-Infra {
    Write-Host "`n==> make infra`n" -ForegroundColor Cyan
    Push-Location $TfDir
    try {
        terraform init -upgrade
        terraform apply
    } finally {
        Pop-Location
    }
}

function Invoke-Target-InfraPlan {
    Write-Host "`n==> make infra-plan`n" -ForegroundColor Cyan
    Push-Location $TfDir
    try {
        terraform init -upgrade
        terraform plan
    } finally {
        Pop-Location
    }
}

function Invoke-Target-InfraDestroy {
    Write-Host "`n==> make infra-destroy`n" -ForegroundColor Yellow
    Write-Warning "This will DESTROY all Azure infrastructure. Continue? (Ctrl+C to abort)"
    Push-Location $TfDir
    try {
        terraform destroy
    } finally {
        Pop-Location
    }
}

function Invoke-Target-Bootstrap {
    Write-Host "`n==> make bootstrap`n" -ForegroundColor Cyan
    & $Bootstrap
}

function Invoke-Target-Help {
    Write-Host @"

  Targets:
    all            Full pipeline: terraform apply + cluster bootstrap
    infra          Terraform init + apply  (Azure infrastructure)
    infra-plan     Terraform plan (no changes applied)
    infra-destroy  Destroy all Azure resources  [DESTRUCTIVE]
    bootstrap      Cluster bring-up, Cilium, taints, ArgoCD
    help           Show this message

  Usage:
    .\make.ps1 <target>

  Tip: install GNU make to use the Makefile directly:
    winget install GnuWin32.Make
"@
}

switch ($Target) {
    'all'           { Invoke-Target-Infra; Invoke-Target-Bootstrap }
    'infra'         { Invoke-Target-Infra }
    'infra-plan'    { Invoke-Target-InfraPlan }
    'infra-destroy' { Invoke-Target-InfraDestroy }
    'bootstrap'     { Invoke-Target-Bootstrap }
    'help'          { Invoke-Target-Help }
}
