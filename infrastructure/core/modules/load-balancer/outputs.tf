output "lb_private_ip" {
  description = "Private IP of the API server LB — use as --control-plane-endpoint in kubeadm init"
  value       = var.config.lb.private_ip
}

output "lb_id" {
  value = azurerm_lb.api.id
}

output "backend_pool_id" {
  value = azurerm_lb_backend_address_pool.cp.id
}
