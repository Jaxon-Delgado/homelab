output "web_ip" {
  description = "Static IPv4 address of concourse-web."
  value       = module.web.ipv4_address
}

output "static_worker_ip" {
  description = "Static IPv4 address of concourse-worker-static."
  value       = module.static_worker.ipv4_address
}

output "elastic_worker_ips" {
  description = "Static IPv4 addresses of the currently active elastic workers (length == worker_count)."
  value       = module.elastic_workers[*].ipv4_address
}
