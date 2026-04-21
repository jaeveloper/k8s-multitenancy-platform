terraform {
  backend "azurerm" {
    resource_group_name  = "rg-tfstate-k8s-platform"
    storage_account_name = "tfstatek8splatform123"
    container_name       = "tfstate"
    key                  = "core.tfstate"
  }
}