locals {
  config = yamldecode(file("${path.module}/config.yaml"))
}

provider "azurerm" {
  features {}
}

module "network" {
  source = "../../modules/network"

  config = local.config
}

module "compute" {
  source = "../../modules/compute"

  config                  = local.config
  worker_subnet_id        = module.network.worker_subnet_id
  control_plane_subnet_id = module.network.control_plane_subnet_id

  ssh_public_key = file(pathexpand(local.config.vm.ssh_public_key_path))
}

module "load-balancer" {
  source = "../../modules/load-balancer"

  config                  = local.config
  resource_group_name     = module.network.resource_group_name
  control_plane_subnet_id = module.network.control_plane_subnet_id
  cp_nic_ids              = module.compute.cp_nic_ids
}

module "bastion" {
  source = "../../modules/bastion"

  config              = local.config
  vnet_name           = module.network.vnet_name
  resource_group_name = module.network.resource_group_name
}