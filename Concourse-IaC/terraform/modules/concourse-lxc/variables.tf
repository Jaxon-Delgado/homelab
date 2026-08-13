variable "name" {
  description = "Container hostname as it appears in Proxmox."
  type        = string
}

variable "vm_id" {
  description = "Proxmox VMID."
  type        = number
}

variable "node_name" {
  description = "Proxmox node to create the container on."
  type        = string
}

variable "cores" {
  description = "Number of vCPU cores."
  type        = number
}

variable "memory_mb" {
  description = "Memory in MB."
  type        = number
}

variable "disk_gb" {
  description = "Disk size in GB."
  type        = number
}

variable "datastore_id" {
  description = "Datastore for the container's rootfs."
  type        = string
}

variable "template_file_id" {
  description = "File id of the downloaded LXC template to create the container from (proxmox_virtual_environment_download_file id)."
  type        = string
}

variable "bridge" {
  description = "Proxmox network bridge to attach the container's NIC to."
  type        = string
}

variable "ip_cidr" {
  description = "Static IPv4 address with CIDR bits, e.g. \"10.0.0.5/24\"."
  type        = string
}

variable "gateway" {
  description = "IPv4 gateway address."
  type        = string
}

variable "dns_servers" {
  description = "DNS servers pushed via the container's initialization."
  type        = list(string)
}

variable "ssh_public_key" {
  description = "SSH public key authorized for root on the container."
  type        = string
}

variable "tags" {
  description = "Tags applied to the container."
  type        = list(string)
  default     = []
}

variable "proxmox_ssh_host" {
  description = "Proxmox node address for root SSH (pct-applied feature flags)."
  type        = string
}

variable "proxmox_ssh_user" {
  description = "SSH user on the Proxmox node; must be able to run pct."
  type        = string
  default     = "root"
}
