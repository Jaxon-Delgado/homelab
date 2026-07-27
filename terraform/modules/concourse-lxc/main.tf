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

  # No features block here: PVE only lets root@pam set keyctl/fuse, and the
  # API token isn't root@pam — terraform_data.features below applies them
  # via pct over root SSH instead. ignore_changes stops the provider trying
  # to strip those out-of-band flags on every subsequent plan.
  lifecycle {
    ignore_changes = [features]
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

# nesting/keyctl/fuse (fuse is required for `privileged: true` pipeline
# steps) are root@pam-only via the API, so they're applied out-of-band over
# the same root SSH channel bpg already needs for disk imports. Re-runs
# whenever the container is replaced; the sleep gives sshd time to come up.
resource "terraform_data" "features" {
  triggers_replace = proxmox_virtual_environment_container.this.id

  # set-then-restart, not stop-set-start: pct set works on a running CT, so a
  # failed restart can't strand the config half-applied; `stop || true` keeps
  # a retry from wedging on an already-stopped CT. BatchMode fails fast when
  # the autoscaler host has no usable key instead of hanging on a prompt.
  provisioner "local-exec" {
    command = "ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new ${var.proxmox_ssh_user}@${var.proxmox_ssh_host} 'set -e; pct set ${var.vm_id} --features keyctl=1,nesting=1,fuse=1; pct stop ${var.vm_id} || true; pct start ${var.vm_id}' && sleep 5"
  }
}
