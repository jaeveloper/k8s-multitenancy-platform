#!/usr/bin/env bash
# bootstrap.sh — portable entry point for macOS, Linux, and WSL
#
# Delegates all work to bootstrap.ps1 (PowerShell Core).
# The actual cluster operations run on the Azure VMs via az vm run-command,
# so the only local dependencies are: pwsh, az CLI, terraform.
#
# Usage (equivalent to running bootstrap.ps1 on Windows):
#   ./bootstrap/scripts/bootstrap.sh
#
# Install pwsh if not present:
#   macOS  : brew install --cask powershell
#   Ubuntu : https://aka.ms/install-powershell-ubuntu
#   Other  : https://learn.microsoft.com/powershell/scripting/install/installing-powershell

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if ! command -v pwsh &>/dev/null; then
    echo ""
    echo "ERROR: pwsh (PowerShell Core 7+) is not installed."
    echo ""
    echo "  macOS  : brew install --cask powershell"
    echo "  Ubuntu : sudo apt-get install -y powershell"
    echo "  Other  : https://learn.microsoft.com/powershell/scripting/install/installing-powershell"
    echo ""
    exit 1
fi

if ! command -v az &>/dev/null; then
    echo ""
    echo "ERROR: az (Azure CLI) is not installed."
    echo "  https://learn.microsoft.com/cli/azure/install-azure-cli"
    echo ""
    exit 1
fi

if ! command -v terraform &>/dev/null; then
    echo ""
    echo "ERROR: terraform is not installed."
    echo "  https://developer.hashicorp.com/terraform/install"
    echo ""
    exit 1
fi

exec pwsh -NonInteractive -ExecutionPolicy Bypass \
    -File "$SCRIPT_DIR/bootstrap.ps1" "$@"
