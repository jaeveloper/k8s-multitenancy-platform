provider "azurerm" {
  features {}
}

resource "azurerm_resource_group" "tf_state_rg" {
  name     = "rg-tfstate-k8s-platform"
  location = "eastus"
}

resource "azurerm_storage_account" "tf_state_storage" {
  name                     = "tfstatek8splatform123" # must be globally unique
  resource_group_name      = azurerm_resource_group.tf_state_rg.name
  location                 = azurerm_resource_group.tf_state_rg.location
  account_tier             = "Standard"
  account_replication_type = "LRS"
}

resource "azurerm_storage_container" "tf_state_container" {
  name                  = "tfstate"
  storage_account_id    = azurerm_storage_account.tf_state_storage.id
  container_access_type = "private"
}