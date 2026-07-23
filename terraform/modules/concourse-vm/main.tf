# Generic Proxmox VM shape for a Concourse node: Ubuntu cloud image imported
# onto a virtio-scsi disk, cloud-init driven entirely via the VM
# `initialization` block (no snippet/user_data file uploads, so there's no
# Proxmox snippets-datastore prerequisite). Static IP means we never need to
# wait on qemu-guest-agent, so the guest agent stays disabled here.

resource "proxmox_virtual_environment_vm" "this" {
  name      = var.name
  node_name = var.node_name
  vm_id     = var.vm_id
  tags      = var.tags

  agent {
    enabled = false
  }

  cpu {
    cores = var.cores
    type  = "host"
  }

  memory {
    dedicated = var.memory_mb
  }

  # Cloud images ship without a video console driver that Proxmox's default
  # display can talk to until cloud-init runs — the serial console is what
  # actually shows early boot / troubleshooting output.
  serial_device {}

  scsi_hardware = "virtio-scsi-single"

  disk {
    datastore_id = var.datastore_id
    file_id      = var.image_file_id
    interface    = "scsi0"
    size         = var.disk_gb
    iothread     = true
    discard      = "on"
  }

  network_device {
    bridge = var.bridge
  }

  initialization {
    datastore_id = var.datastore_id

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
      username = var.username
      keys     = [var.ssh_public_key]
    }
  }

  operating_system {
    type = "l26"
  }
}
