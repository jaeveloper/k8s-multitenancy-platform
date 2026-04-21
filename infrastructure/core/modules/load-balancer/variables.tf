variable "config" {
  description = "Full configuration object"
  type        = any
}

variable "resource_group_name" {
  description = "Resource group name to deploy into"
  type        = string
}

variable "control_plane_subnet_id" {
  description = "Subnet ID for the LB frontend — must be the control plane subnet"
  type        = string
}

variable "cp_nic_ids" {
  description = "List of control plane NIC IDs to associate with the backend pool"
  type        = list(string)
}
