# concourse-deploy

One-command Concourse CI deployment to a Proxmox homelab.

This repo provisions a production-ready Concourse cluster on Proxmox using Terraform (web VM + unprivileged worker LXCs) and Ansible (systemd services, no Docker), implementing [ADR-001](https://github.com/jaxondelgado/second-brain/blob/main/Projects/Homelab/Concourse/concourse-homelab-adr.md) from the owner's second-brain vault.

**Stack:** Concourse 8.2.4 on Ubuntu 24.04:
- **Web VM** (ATC + TSA + Postgres): 2 cores, 6 GB RAM, 32 GB disk
- **Static worker** (unprivileged LXC): 2 cores, 4 GB RAM, 48 GB disk (always on, baseline capacity) — features: nesting=1, keyctl=1, fuse=1
- **Elastic workers** (1–N, unprivileged LXCs): 4 cores, 7 GB RAM, 48 GB disk each (scaled by Terraform via autoscaler) — same features

LAN-only by default; external exposure (NPMPlus reverse proxy + Let's Encrypt + GitHub OAuth) is ready-to-enable via docs.

## Prerequisites

- **Proxmox VE** cluster (tested on recent PVE 8.x) with network access from your Mac
- **Proxmox API token** with `VM.*` and LXC container privileges (create at Proxmox UI → Datacenter → API tokens)
- **Root SSH to the Proxmox node** from wherever `terraform apply` runs (your Mac and/or the autoscaler host) — PVE only lets root@pam set the worker LXC feature flags (keyctl/fuse), so Terraform applies them via `pct set` over SSH (`proxmox_ssh_host` in tfvars)
- **ubuntu-24.04-standard** LXC template (Terraform downloads and adopts it automatically on `local` storage; no manual prep needed)
- **Reserved static IPs** on your LAN for web VM, static worker, and elastic pool (e.g., 10.0.0.5, 10.0.0.6, 10.0.0.20–10.0.0.30)
- **SSH public key** (or generate one: `ssh-keygen -t ed25519 -f ~/.ssh/id_concourse`)
- **macOS with Homebrew** (M-series or Intel; Homebrew must be installed)
- **~30 GB free space** on Proxmox storage for the cloud image + containers

## Quickstart

### 1. Clone and set up tools

```bash
git clone <repo> && cd concourse-deploy
make setup                # Installs terraform, ansible, uv, jq via Homebrew
```

### 2. Copy and edit configuration files

```bash
make init                 # Copies .env.example → .env, terraform.tfvars.example → terraform/terraform.tfvars, etc.
```

Then edit these three files:

**`.env`** — Proxmox API credentials and autoscaler settings:
```bash
PROXMOX_VE_ENDPOINT=https://<PROXMOX_HOST_IP>:8006/
PROXMOX_VE_API_TOKEN=<USER>@pam!<TOKEN_ID>=<TOKEN_SECRET_UUID>
CONCOURSE_PASSWORD=<YOUR_STRONG_PASSWORD>
AUTOSCALER_MAX_WORKERS=3
```

**`terraform/terraform.tfvars`** — IP addresses and sizing:
```hcl
proxmox_node_name           = "<YOUR_PROXMOX_NODE_NAME>"
web_ip_cidr                 = "10.0.0.5/24"
static_worker_ip_cidr       = "10.0.0.6/24"
elastic_worker_ips          = ["10.0.0.20", "10.0.0.21", "10.0.0.22"]
gateway                     = "10.0.0.1"
ssh_public_key              = file(pathexpand("~/.ssh/id_concourse.pub"))
```

**`ansible/group_vars/all.yml`** — database and admin user:
```yaml
concourse_db_password: <YOUR_STRONG_DB_PASSWORD>
concourse_admin_password: <YOUR_STRONG_ADMIN_PASSWORD>
concourse_db_allowed_cidr: "10.0.0.0/24"    # Your LAN subnet
```

### 3. Deploy infrastructure and Concourse

```bash
make deploy                # Terraform creates VMs, Ansible installs and starts Concourse
```

Monitor: the command takes ~8–12 minutes. Watch for Terraform provisioning, then Ansible configuration.

### 4. Install CLI and login

```bash
make fly-install           # Downloads fly CLI from the web node
fly login -t local -c http://<WEB_VM_IP>:8080 -u admin -p <PASSWORD>
```

### 5. Load an example pipeline

From the [Concourse documentation](https://concourse-ci.org/hello-world.html), create `hello.yml`:

```yaml
jobs:
  - name: hello
    plan:
      - run: echo "Hello, Concourse!"
```

Then:

```bash
fly -t local set-pipeline -p hello -c hello.yml
fly -t local unpause-pipeline -p hello
```

You now have a working Concourse cluster with a test pipeline running.

---

## Repository Structure

| Path | Owned by | Purpose |
|------|----------|---------|
| `terraform/` | Track A | Proxmox VM + LXC provisioning (web VM, worker LXCs, volumes, networking, state) |
| `ansible/` | Track B | Concourse installation, keys, systemd services, Postgres setup |
| `autoscaler/` | Track C | Python autoscaler; scales elastic worker pool based on pending builds |
| `scripts/` | Track D1 | Bootstrap scripts for Mac and control node |
| `docs/` | Track D2 | Operational guides (runbook, external exposure, autoscaler) |
| `Makefile` | Track D1 | Command targets for setup, deploy, provision, scale, etc. |
| `SPEC.md`, `PLAN.md` | Architect | Contracts and design |
| `.env.example` | Architect | Environment template (fill in and save as `.env`) |

---

## Make Targets

Run `make help` for full descriptions. Common day-to-day:

| Target | Does |
|--------|------|
| `setup` | Installs terraform, ansible, uv, jq via Homebrew; verifies versions |
| `init` | Copies `.example` files to real config (if missing); `terraform init` |
| `plan` | `terraform plan` (no changes yet) |
| `deploy` | `terraform apply` + `ansible-playbook` (full deploy) |
| `provision` | Ansible only (use after config changes) |
| `scale WORKERS=n` | Set elastic worker count to N (writes tfvars, applies, provisions) |
| `status` | Print current IPs and Concourse API health check |
| `fly-install` | Download and install fly CLI for this Mac |
| `test` | Autoscaler tests, terraform validate, ansible syntax-check, scripts linting |
| `autoscaler-once` | Run autoscaler once (scale to pending builds) |
| `autoscaler-dry` | Dry run: show what autoscaler would do without applying |
| `bootstrap-control-node` | SSH to Proxmox, create always-on LXC with autoscaler timer |
| `destroy` | Tears down all VMs (with confirmation) |

---

## Security & Operations

**Default posture is LAN-only.** The web UI listens on `:8080` with local admin auth only; Concourse assumes you're running on a trusted network (e.g., your homelab subnet).

- **Exposing externally?** See `docs/expose-externally.md` — requires GitHub OAuth setup and a reverse proxy.
- **Day-2 operations?** See `docs/runbook.md` — scaling, upgrades, backups, logs, troubleshooting.
- **Autoscaling?** See `docs/autoscaler.md` — how the elastic pool decides, dry-running, always-on setup.

---

## Next Steps

1. Edit `.env`, `terraform/terraform.tfvars`, `ansible/group_vars/all.yml`
2. Run `make deploy`
3. Run `make fly-install` and login
4. Load your first pipeline
5. (Optional) Read `docs/expose-externally.md` if you want external access
6. (Optional) Run `make bootstrap-control-node` for always-on autoscaler

---

## Support

- Concourse docs: https://concourse-ci.org/
- Terraform Proxmox provider: https://github.com/bpg/terraform-provider-proxmox
- Ansible docs: https://docs.ansible.com/
- Troubleshooting: see `docs/runbook.md` → Troubleshooting section
