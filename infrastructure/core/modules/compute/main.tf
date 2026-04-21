resource "azurerm_linux_virtual_machine" "control_plane" {
  count               = 3
  name                = "${var.config.naming.prefix}-cp-${count.index}"
  resource_group_name = var.config.resource_group.name
  location            = var.config.location
  size                = var.config.vm.size
  admin_username      = var.config.vm.admin_username

  network_interface_ids = [
    azurerm_network_interface.cp_nic[count.index].id
  ]

  admin_ssh_key {
    username   = var.config.vm.admin_username
    public_key = var.ssh_public_key
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Premium_LRS"
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "0001-com-ubuntu-server-jammy"
    sku       = "22_04-lts"
    version   = "latest"
  }

  custom_data = base64encode(templatefile("${path.module}/cloud-init-cp.tpl", {
    lb_vip = var.config.lb.private_ip
  }))
}

resource "azurerm_network_interface" "cp_nic" {
  count               = 3
  name                = "${var.config.naming.prefix}-cp-nic-${count.index}"
  location            = var.config.location
  resource_group_name = var.config.resource_group.name

  ip_configuration {
    name                          = "internal"
    subnet_id                     = var.control_plane_subnet_id
    private_ip_address_allocation = "Static"
    private_ip_address            = cidrhost(var.config.network.subnets.control_plane, count.index + 10)
  }
}

locals {
  tenants = {
    for t in var.config.tenants :
    t.name => t
  }
}

resource "azurerm_linux_virtual_machine_scale_set" "workers" {
  for_each            = local.tenants
  name                = "${var.config.naming.prefix}-vmss-${each.key}"
  resource_group_name = var.config.resource_group.name
  location            = var.config.location
  sku                 = var.config.vm.size
  instances           = 1

  admin_username = var.config.vm.admin_username

  admin_ssh_key {
    username   = var.config.vm.admin_username
    public_key = var.ssh_public_key
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "0001-com-ubuntu-server-jammy"
    sku       = "22_04-lts"
    version   = "latest"
  }

  network_interface {
    name    = "nic-${each.key}"
    primary = true

    ip_configuration {
      name      = "internal"
      subnet_id = var.worker_subnet_id
      primary   = true
    }
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
  }

  custom_data = base64encode(templatefile("${path.module}/cloud-init.tpl", {
    tenant = each.key
  }))
}