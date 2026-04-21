resource "azurerm_resource_group" "rg" {
  name     = var.config.resource_group.name
  location = var.config.location
}

resource "azurerm_virtual_network" "vnet" {
  name                = var.config.network.vnet_name
  address_space       = var.config.network.address_space
  location            = var.config.location
  resource_group_name = azurerm_resource_group.rg.name
}

resource "azurerm_subnet" "control_plane" {
  name                 = "control-plane-subnet"
  resource_group_name  = azurerm_resource_group.rg.name
  virtual_network_name = azurerm_virtual_network.vnet.name
  address_prefixes     = [var.config.network.subnets.control_plane]
}

resource "azurerm_subnet" "workers" {
  name                 = "worker-subnet"
  resource_group_name  = azurerm_resource_group.rg.name
  virtual_network_name = azurerm_virtual_network.vnet.name
  address_prefixes     = [var.config.network.subnets.workers]
}

resource "azurerm_network_security_group" "control_plane" {
  name                = var.config.network.nsg.control_plane.name
  location            = var.config.location
  resource_group_name = azurerm_resource_group.rg.name
}

resource "azurerm_network_security_group" "workers" {
  name                = var.config.network.nsg.workers.name
  location            = var.config.location
  resource_group_name = azurerm_resource_group.rg.name
}

resource "azurerm_network_security_rule" "control_plane_rules" {
  for_each = {
    for rule in var.config.network.nsg.control_plane.rules :
    rule.name => rule
  }

  name                        = each.value.name
  priority                    = each.value.priority
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = try(each.value.protocol, "Tcp")

  source_port_range           = "*"
  destination_port_range      = tostring(each.value.port)
  source_address_prefix       = each.value.source
  destination_address_prefix  = "*"

  resource_group_name         = azurerm_resource_group.rg.name
  network_security_group_name = azurerm_network_security_group.control_plane.name
}

resource "azurerm_network_security_rule" "worker_rules" {
  for_each = {
    for rule in var.config.network.nsg.workers.rules :
    rule.name => rule
  }

  name                        = each.value.name
  priority                    = each.value.priority
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = try(each.value.protocol, "Tcp")

  source_port_range           = "*"
  destination_port_range      = tostring(each.value.port)
  source_address_prefix       = each.value.source
  destination_address_prefix  = "*"

  resource_group_name         = azurerm_resource_group.rg.name
  network_security_group_name = azurerm_network_security_group.workers.name
}

resource "azurerm_subnet_network_security_group_association" "control_plane" {
  subnet_id                 = azurerm_subnet.control_plane.id
  network_security_group_id = azurerm_network_security_group.control_plane.id
}

resource "azurerm_subnet_network_security_group_association" "workers" {
  subnet_id                 = azurerm_subnet.workers.id
  network_security_group_id = azurerm_network_security_group.workers.id
}

# NAT Gateway — provides outbound internet for package installs on private subnets
resource "azurerm_public_ip" "nat" {
  name                = var.config.nat_gateway.public_ip_name
  location            = var.config.location
  resource_group_name = azurerm_resource_group.rg.name
  allocation_method   = "Static"
  sku                 = "Standard"
}

resource "azurerm_nat_gateway" "nat" {
  name                    = var.config.nat_gateway.name
  location                = var.config.location
  resource_group_name     = azurerm_resource_group.rg.name
  sku_name                = "Standard"
  idle_timeout_in_minutes = 10
}

resource "azurerm_nat_gateway_public_ip_association" "nat" {
  nat_gateway_id       = azurerm_nat_gateway.nat.id
  public_ip_address_id = azurerm_public_ip.nat.id
}

resource "azurerm_subnet_nat_gateway_association" "control_plane" {
  subnet_id      = azurerm_subnet.control_plane.id
  nat_gateway_id = azurerm_nat_gateway.nat.id
}

resource "azurerm_subnet_nat_gateway_association" "workers" {
  subnet_id      = azurerm_subnet.workers.id
  nat_gateway_id = azurerm_nat_gateway.nat.id
}

