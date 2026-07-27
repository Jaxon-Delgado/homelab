# Ubuntu 24.04 (noble) cloud image, downloaded once onto the Proxmox node and
# reused by every VM as an import source for its disk. content_type = "iso" is
# the standard workaround for cloud images with this resource (Proxmox has no
# dedicated "cloud image" content type) — the .img file_name is what makes it
# usable as a disk import source rather than an actual bootable ISO.
resource "proxmox_virtual_environment_download_file" "ubuntu_cloud_image" {
  content_type = "iso"
  datastore_id = var.image_datastore_id
  node_name    = var.proxmox_node_name
  url          = var.cloud_image_url
  file_name    = basename(var.cloud_image_url)
  # The URL tracks noble/current, so upstream rebuilds change the file size.
  # overwrite=false stops the provider re-downloading (and thus replacing the
  # resource id, which would force-replace every VM disk imported from it).
  overwrite = false
}

# Ubuntu 24.04 standard LXC template for worker containers. Already present
# on the node's local datastore outside Terraform, so overwrite_unmanaged
# adopts it instead of erroring on a pre-existing file.
resource "proxmox_virtual_environment_download_file" "ubuntu_lxc_template" {
  content_type        = "vztmpl"
  datastore_id        = var.image_datastore_id
  node_name           = var.proxmox_node_name
  url                 = var.lxc_template_url
  overwrite_unmanaged = true
  # Same rationale as the cloud image above: never re-download out from under
  # existing containers, even if someone swaps the pinned URL for a rolling one.
  overwrite = false
}

# concourse-web: ATC + TSA + Postgres, all on one VM.
module "web" {
  source = "./modules/concourse-vm"

  name           = "concourse-web"
  vm_id          = var.vm_id_web
  node_name      = var.proxmox_node_name
  cores          = 2
  memory_mb      = 6144
  disk_gb        = 32
  datastore_id   = var.datastore_id
  image_file_id  = proxmox_virtual_environment_download_file.ubuntu_cloud_image.id
  bridge         = var.bridge
  ip_cidr        = var.web_ip_cidr
  gateway        = var.gateway
  dns_servers    = var.dns_servers
  username       = var.vm_username
  ssh_public_key = var.ssh_public_key
  tags           = ["concourse-deploy", "concourse-web"]
}

# Always-on static worker — baseline build capacity independent of the
# autoscaler.
module "static_worker" {
  source = "./modules/concourse-lxc"

  name             = "concourse-worker-static"
  vm_id            = var.vm_id_static_worker
  node_name        = var.proxmox_node_name
  cores            = 2
  memory_mb        = 4096
  disk_gb          = 48
  datastore_id     = var.datastore_id
  template_file_id = proxmox_virtual_environment_download_file.ubuntu_lxc_template.id
  bridge           = var.bridge
  ip_cidr          = var.static_worker_ip_cidr
  gateway          = var.gateway
  dns_servers      = var.dns_servers
  ssh_public_key   = var.ssh_public_key
  tags             = ["concourse-deploy", "concourse-worker", "static"]
  proxmox_ssh_host = var.proxmox_ssh_host
  proxmox_ssh_user = var.proxmox_ssh_username
}

# Elastic pool: count = worker_count (the autoscaler API). Always takes IPs
# from the front of elastic_worker_ips, so scale-down (worker_count going
# down) removes the highest index first — Terraform's own count-ordering
# semantics, which the autoscaler relies on.
module "elastic_workers" {
  source = "./modules/concourse-lxc"
  count  = var.worker_count

  name             = "concourse-worker-${count.index}"
  vm_id            = var.vm_id_elastic_base + count.index
  node_name        = var.proxmox_node_name
  cores            = 4
  memory_mb        = 7168
  disk_gb          = 48
  datastore_id     = var.datastore_id
  template_file_id = proxmox_virtual_environment_download_file.ubuntu_lxc_template.id
  bridge           = var.bridge
  ip_cidr          = "${var.elastic_worker_ips[count.index]}/${var.network_cidr_bits}"
  gateway          = var.gateway
  dns_servers      = var.dns_servers
  ssh_public_key   = var.ssh_public_key
  tags             = ["concourse-deploy", "concourse-worker", "elastic"]
  proxmox_ssh_host = var.proxmox_ssh_host
  proxmox_ssh_user = var.proxmox_ssh_username
}

# Pre-rendered so the template itself doesn't need a %{ for } control block
# (avoids fiddly whitespace-stripping rules for the empty-pool case). Each
# line already carries its own trailing newline; joins to "" when
# worker_count is 0.
locals {
  elastic_worker_lines = join("", [
    for idx, ip in module.elastic_workers[*].ipv4_address :
    "${ip} concourse_worker_name=worker-elastic-${idx}\n"
  ])
}

# Renders the real Ansible inventory in exactly the shape of the frozen
# ansible/inventory/hosts.ini.example contract (C2) — no ";" comment lines,
# no ".example" placeholders, real IPs.
resource "local_file" "ansible_inventory" {
  filename = "${path.module}/../ansible/inventory/hosts.ini"

  content = templatefile("${path.module}/templates/hosts.ini.tftpl", {
    web_ip               = module.web.ipv4_address
    static_worker_ip     = module.static_worker.ipv4_address
    elastic_worker_lines = local.elastic_worker_lines
    vm_username          = var.vm_username
  })
}
