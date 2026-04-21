variable "config" {
  description = "Full configuration object"
  type        = any
}

variable "vnet_name" {
  description = "VNet name from network module"
  type        = string
}

variable "resource_group_name" {
  description = "Resource group name from network module"
  type        = string
}