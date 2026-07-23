variable "name" {
  description = "VM name as it appears in Proxmox."
  type        = string
}

variable "vm_id" {
  description = "Proxmox VMID."
  type        = number
}

variable "node_name" {
  description = "Proxmox node to create the VM on."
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
  description = "Datastore for the VM's disk."
  type        = string
}

variable "image_file_id" {
  description = "File id of the downloaded cloud image to import the disk from (proxmox_virtual_environment_download_file id)."
  type        = string
}

variable "bridge" {
  description = "Proxmox network bridge to attach the VM's NIC to."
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
  description = "DNS servers pushed via cloud-init."
  type        = list(string)
}

variable "username" {
  description = "Cloud-init user account username."
  type        = string
}

variable "ssh_public_key" {
  description = "SSH public key authorized for the cloud-init user account."
  type        = string
}

variable "tags" {
  description = "Tags applied to the VM."
  type        = list(string)
  default     = []
}
