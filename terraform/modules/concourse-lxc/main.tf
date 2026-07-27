# Generic Proxmox LXC shape for a Concourse worker: unprivileged container
# booted from the Ubuntu 24.04 standard template, with nesting/keyctl/fuse
# all enabled (fuse is required for `privileged: true` pipeline steps).
# No cloud-init "ubuntu" user in LXCs — SSH keys go on the root account via
# initialization.user_account instead.

resource "proxmox_virtual_environment_container" "this" {
  node_name     = var.node_name
  vm_id         = var.vm_id
  tags          = var.tags
  unprivileged  = true
  start_on_boot = true

  features {
    nesting = true
    keyctl  = true
    fuse    = true
  }

  cpu {
    cores = var.cores
  }

  memory {
    dedicated = var.memory_mb
    swap      = 512
  }

  disk {
    datastore_id = var.datastore_id
    size         = var.disk_gb
  }

  network_interface {
    name   = "eth0"
    bridge = var.bridge
  }

  operating_system {
    template_file_id = var.template_file_id
    type             = "ubuntu"
  }

  initialization {
    hostname = var.name

    ip_config {
      ipv4 {
        address = var.ip_cidr
        gateway = var.gateway
      }
    }

    dns {
      servers = var.dns_servers
    }

    user_account {
      keys = [var.ssh_public_key]
    }
  }
}
