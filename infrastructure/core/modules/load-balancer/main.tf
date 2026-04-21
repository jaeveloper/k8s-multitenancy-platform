resource "azurerm_lb" "api" {
  name                = var.config.lb.name
  location            = var.config.location
  resource_group_name = var.resource_group_name
  sku                 = "Standard"

  frontend_ip_configuration {
    name                          = "api-frontend"
    subnet_id                     = var.control_plane_subnet_id
    private_ip_address_allocation = "Static"
    private_ip_address            = var.config.lb.private_ip
  }
}

resource "azurerm_lb_backend_address_pool" "cp" {
  name            = "cp-backend-pool"
  loadbalancer_id = azurerm_lb.api.id
}

resource "azurerm_lb_probe" "api" {
  name            = "api-probe"
  loadbalancer_id = azurerm_lb.api.id
  protocol        = "Tcp"
  port            = 6443
}

resource "azurerm_lb_rule" "api" {
  name                           = "api-rule"
  loadbalancer_id                = azurerm_lb.api.id
  protocol                       = "Tcp"
  frontend_port                  = 6443
  backend_port                   = 6443
  frontend_ip_configuration_name = "api-frontend"
  backend_address_pool_ids       = [azurerm_lb_backend_address_pool.cp.id]
  probe_id                       = azurerm_lb_probe.api.id
  idle_timeout_in_minutes        = 30
}

resource "azurerm_network_interface_backend_address_pool_association" "cp" {
  count                   = length(var.cp_nic_ids)
  network_interface_id    = var.cp_nic_ids[count.index]
  ip_configuration_name   = "internal"
  backend_address_pool_id = azurerm_lb_backend_address_pool.cp.id
}
