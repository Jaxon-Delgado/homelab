# Credential-free by design: bpg/proxmox reads PROXMOX_VE_ENDPOINT and
# PROXMOX_VE_API_TOKEN from the environment natively (see .env.example at repo
# root). Only the self-signed-cert toggle is passed explicitly.
provider "proxmox" {
  insecure = var.proxmox_insecure
}
