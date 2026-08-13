# --- Proxmox connection / target ---

variable "proxmox_node_name" {
  description = "Proxmox node to create all VMs on."
  type        = string
}

variable "proxmox_insecure" {
  description = "Skip TLS verification against the Proxmox API (true for self-signed certs)."
  type        = bool
  default     = true
}

variable "proxmox_ssh_username" {
  description = "SSH username on the Proxmox node itself, used by bpg/proxmox for operations with no HTTP API equivalent (e.g. disk import). Needs a key loaded in your local ssh-agent that's authorized for this user on the node."
  type        = string
  default     = "root"
}

variable "proxmox_ssh_host" {
  description = "Address of the Proxmox node for direct SSH. Worker LXC feature flags (keyctl/fuse) are root@pam-only via the API, so modules/concourse-lxc applies them with pct over this connection."
  type        = string
}

# --- Datastores / image ---

variable "datastore_id" {
  description = "Datastore used for VM disks."
  type        = string
  default     = "local-lvm"
}

variable "image_datastore_id" {
  description = "Datastore the Ubuntu cloud image is downloaded onto."
  type        = string
  default     = "local"
}

variable "cloud_image_url" {
  description = "URL of the Ubuntu 24.04 (noble) cloud image."
  type        = string
  default     = "https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img"
}

variable "lxc_template_url" {
  description = "URL of the Ubuntu 24.04 standard LXC template."
  type        = string
  default     = "http://download.proxmox.com/images/system/ubuntu-24.04-standard_24.04-2_amd64.tar.zst"
}

# --- Networking ---

variable "bridge" {
  description = "Proxmox network bridge all VMs attach to."
  type        = string
  default     = "vmbr0"
}

variable "gateway" {
  description = "IPv4 gateway for all VMs."
  type        = string
}

variable "dns_servers" {
  description = "DNS servers pushed to every VM via cloud-init."
  type        = list(string)
  default     = ["1.1.1.1"]
}

variable "network_cidr_bits" {
  description = "CIDR prefix length applied to elastic_worker_ips (bare IPs) when building ip_cidr values."
  type        = number
  default     = 24
}

variable "web_ip_cidr" {
  description = "Static IPv4/CIDR for the concourse-web VM, e.g. \"10.0.0.10/24\"."
  type        = string
}

variable "static_worker_ip_cidr" {
  description = "Static IPv4/CIDR for the concourse-worker-static VM, e.g. \"10.0.0.11/24\"."
  type        = string
}

variable "elastic_worker_ips" {
  description = "Pre-reserved bare IPs (no CIDR bits) for the elastic worker pool. List length is the pool max; worker_count selects a prefix of this list."
  type        = list(string)
}

# --- Guest / access ---

variable "vm_username" {
  description = "Cloud-init user account created on every VM."
  type        = string
  default     = "ubuntu"
}

variable "ssh_public_key" {
  description = "SSH public key authorized for vm_username on every VM."
  type        = string
}

# --- VMIDs ---

variable "vm_id_web" {
  description = "Proxmox VMID for concourse-web."
  type        = number
  default     = 210
}

variable "vm_id_static_worker" {
  description = "Proxmox VMID for concourse-worker-static."
  type        = number
  default     = 211
}

variable "vm_id_elastic_base" {
  description = "Base Proxmox VMID for the elastic worker pool; VM N gets vm_id_elastic_base + N."
  type        = number
  default     = 220
}

# --- Elastic pool (the autoscaler API) ---

variable "worker_count" {
  description = "Number of elastic workers to run. Written by the autoscaler to worker_count.auto.tfvars; scale-down always removes the highest index first."
  type        = number
  default     = 0

  validation {
    condition     = var.worker_count >= 0 && var.worker_count <= length(var.elastic_worker_ips)
    error_message = "worker_count must be between 0 and length(elastic_worker_ips) (the size of the pre-reserved IP pool)."
  }
}
