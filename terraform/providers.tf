# PROXMOX_VE_ENDPOINT / PROXMOX_VE_API_TOKEN come from the environment (see
# .env.example at repo root) and cover the HTTP API. Some operations have no
# HTTP API equivalent and require a real SSH connection to the node instead
# -- notably importing a downloaded cloud image as a VM disk (import_from in
# modules/concourse-vm). API-token auth has no reusable "API username" for
# this, so bpg/proxmox requires the ssh username to be supplied explicitly;
# it authenticates via your local ssh-agent (same key you already use to SSH
# into the Proxmox host as proxmox_ssh_username -- load it with `ssh-add`
# before `terraform apply`/`make deploy`).
provider "proxmox" {
  insecure = var.proxmox_insecure

  ssh {
    agent    = true
    username = var.proxmox_ssh_username
  }
}
