output "storage_account_name" {
  value = azurerm_storage_account.tf_state_storage.name
}

output "container_name" {
  value = azurerm_storage_container.tf_state_container.name
}