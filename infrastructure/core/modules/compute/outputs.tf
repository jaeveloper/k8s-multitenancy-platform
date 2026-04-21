output "control_plane_vm_ids" {
  value = azurerm_linux_virtual_machine.control_plane[*].id
}

output "control_plane_vm_names" {
  value = azurerm_linux_virtual_machine.control_plane[*].name
}

output "cp_nic_ids" {
  description = "NIC IDs for all control plane VMs — used by the load-balancer module backend pool"
  value       = azurerm_network_interface.cp_nic[*].id
}

output "worker_vmss_ids" {
  value = { for k, v in azurerm_linux_virtual_machine_scale_set.workers : k => v.id }
}

output "worker_vmss_names" {
  value = { for k, v in azurerm_linux_virtual_machine_scale_set.workers : k => v.name }
}
