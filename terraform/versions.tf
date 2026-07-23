terraform {
  # 1.9 floor: worker_count's validation cross-references var.elastic_worker_ips,
  # which older Terraform rejects.
  required_version = ">= 1.9"

  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "~> 0.111"
    }
    # Only used to render ../ansible/inventory/hosts.ini from the module outputs.
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }
}
