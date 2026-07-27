output "ipv4_address" {
  description = "The container's configured static IPv4 address (CIDR bits stripped)."
  value       = split("/", var.ip_cidr)[0]
}
