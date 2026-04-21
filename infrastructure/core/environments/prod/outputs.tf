output "resource_group_name" {
  value = module.network.resource_group_name
}

output "lb_private_ip" {
  description = "ILB VIP — use as --control-plane-endpoint in kubeadm init"
  value       = local.config.lb.private_ip
}

output "control_plane_vm_names" {
  value = module.compute.control_plane_vm_names
}

output "worker_vmss_names" {
  description = "Actual VMSS resource names — sourced from compute module"
  value       = values(module.compute.worker_vmss_names)
}

output "admin_username" {
  description = "VM admin username — used for kubeconfig paths in bootstrap script"
  value       = local.config.vm.admin_username
}

output "control_plane_ips" {
  description = "Static IPs for CP nodes — cidrhost(cp_subnet, index+10), matches compute module assignment"
  value       = [for i in range(3) : cidrhost(local.config.network.subnets.control_plane, i + 10)]
}

output "pod_cidr" {
  value = local.config.cluster.pod_cidr
}

output "service_cidr" {
  value = local.config.cluster.service_cidr
}

output "kubeadm_init_command" {
  description = "Run this on cp-0 after bootstrap-cluster.ps1 is not used"
  value       = <<-EOT
    sudo kubeadm init \
      --control-plane-endpoint "${local.config.lb.private_ip}:6443" \
      --upload-certs \
      --pod-network-cidr ${local.config.cluster.pod_cidr} \
      --service-cidr ${local.config.cluster.service_cidr} \
      --skip-phases=addon/kube-proxy
  EOT
}
