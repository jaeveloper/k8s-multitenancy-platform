variable "config" {
  type = any
}

variable "worker_subnet_id" {
  description = "Worker subnet ID from network module"
  type        = string
}

variable "control_plane_subnet_id" {
  description = "Control plane subnet ID"
  type        = string
}

variable "ssh_public_key" {
  description = "SSH public key for VM access"
  type        = string
}