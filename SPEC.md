# SPEC — Concourse one-stop-shop deploy (`concourse-deploy`)

Implements [ADR-001](../second-brain/Projects/Homelab/Concourse/concourse-homelab-adr.md) from the second-brain vault:
Terraform-provisioned Proxmox **VMs** (not LXCs), Concourse as **systemd** services (no Docker),
web+db on one VM, one always-on static worker, elastic worker pool scaled by Terraform,
driven end-to-end from the Mac (`make deploy`) with an optional always-on control node.

**LAN-only first boot.** External exposure (NPMPlus + Let's Encrypt + GitHub OAuth) ships as
documentation + ready-to-uncomment config, not wired in by default.

## Pinned versions (single source of truth)

| Component | Version | Where pinned |
|---|---|---|
| Concourse | **8.2.4** | `ansible/group_vars/all.yml.example` → `concourse_version` |
| Terraform provider `bpg/proxmox` | **~> 0.111** | `terraform/versions.tf` |
| Terraform | >= 1.6 (dev machine has 1.14.1) | `terraform/versions.tf` |
| Ansible | core 2.19 (installed) | n/a |
| Python (autoscaler) | >= 3.12 | `autoscaler/pyproject.toml` |
| Ubuntu guest | 24.04 (noble) cloud image | `terraform/variables.tf` → `cloud_image_url` |

> Concourse jumped a major version (v1 vault writeup was 7.x-era). The `CONCOURSE_*` env
> interface used below is the stable documented one; the runbook tells the user to sanity-check
> `concourse web --help` on first deploy if a flag is rejected.

## Repository layout & track ownership

Each track owns ONLY its paths. Baseline files (SPEC.md, PLAN.md, .gitignore, .env.example,
`ansible/inventory/hosts.ini.example`) are frozen contracts — no track edits them.

```
concourse-deploy/
├── Makefile                          # Track D1
├── README.md                         # Track D2
├── SPEC.md  PLAN.md                  # baseline (architect)
├── .gitignore  .env.example          # baseline (architect)
├── terraform/                        # Track A
├── ansible/                          # Track B  (inventory/hosts.ini.example is baseline)
├── autoscaler/                       # Track C
├── scripts/                          # Track D1
└── docs/                             # Track D2
```

## Conventions (all tracks)

- Placeholders use `<ANGLE_BRACKETS>` or `REPLACE_ME_*` — never realistic-looking fake secrets/IPs.
- Real secret files are gitignored; every one has a committed `.example` twin.
- No Docker anywhere in the Concourse stack.
- Idempotency: `make deploy` / `make provision` must be safe to re-run at any time.

---

## Contract C1 — Terraform (Track A, `terraform/`)

*Amended by Amendment A1 — workers are now unprivileged LXCs via `modules/concourse-lxc`.*

Files: `versions.tf`, `providers.tf`, `main.tf`, `variables.tf`, `outputs.tf`,
`terraform.tfvars.example`, `templates/hosts.ini.tftpl`, `modules/concourse-vm/`, `modules/concourse-lxc/`.

**Provider auth:** bpg/proxmox reads `PROXMOX_VE_ENDPOINT` / `PROXMOX_VE_API_TOKEN` from the
environment natively for the HTTP API (`insecure = var.proxmox_insecure` for self-signed certs,
default true). The disk-import path below (`import_from`) has no HTTP API equivalent — bpg/proxmox
runs it over a real SSH connection to the node instead, and API-token auth has no reusable
username for that, so the provider block also declares `ssh { agent = true, username =
var.proxmox_ssh_username }` (default `"root"`). This authenticates via the operator's local
ssh-agent — a key authorized on the Proxmox node must be loaded (`ssh-add`) before `terraform
apply`.

**Base image:** `proxmox_virtual_environment_download_file` pulls the Ubuntu 24.04 cloud image
(`var.cloud_image_url`, default noble-server-cloudimg-amd64.img) onto `var.image_datastore_id`
(default `"local"`). VMs attach it via disk import. Use `agent { enabled = false }` — static IPs
mean we never wait on qemu-guest-agent — and Ansible must not try to install/start it either:
without the virtio-serial channel Proxmox never attaches, the systemd unit's device dependency
never resolves and the service fails to start.

**Module `concourse-vm`** (one generic VM shape) inputs: `name`, `vm_id`, `node_name`, `cores`,
`memory_mb`, `disk_gb`, `datastore_id`, `image_file_id`, `bridge`, `ip_cidr` (e.g. `"10.0.0.5/24"`),
`gateway`, `dns_servers`, `username`, `ssh_public_key`, `tags`. Cloud-init via the VM
`initialization` block only (`user_account` + `ip_config` + `dns`) — **no snippet uploads**, so no
Proxmox snippets-datastore prerequisite. Serial device + `cpu { type = "host" }` + virtio-scsi
(cloud images need the serial console). Output: `ipv4_address` (the configured static IP).

**Root module instantiates:**

| VM | var defaults (ADR sizing) | VMID default |
|---|---|---|
| `concourse-web` (ATC+TSA+Postgres) | 2 cores / 6144 MB / 32 GB | `vm_id_web = 210` |
| `concourse-worker-static` | 2 cores / 4096 MB / 48 GB | `vm_id_static_worker = 211` |
| `concourse-worker-N` ×`worker_count` | 4 cores / 7168 MB / 48 GB | `vm_id_elastic_base = 220` + index |

**Elastic pool contract (the autoscaler API):**
- `variable "worker_count"` — number, **default 0**, validated `0 <= worker_count <= length(var.elastic_worker_ips)`.
- `variable "elastic_worker_ips"` — list(string), the pre-reserved IPs; pool max = list length.
- Elastic VMs use `count = var.worker_count`, taking `elastic_worker_ips[count.index]` — so
  scale-down always removes the highest index first (autoscaler relies on this ordering).
- The autoscaler persists desired count by writing `terraform/worker_count.auto.tfvars`
  (gitignored) — auto-loaded, so a later manual `make deploy` **cannot** silently reset the pool.

**Other variables** (all in `terraform.tfvars.example` with placeholders): `proxmox_node_name`,
`datastore_id` (default `local-lvm`), `image_datastore_id`, `bridge` (default `vmbr0`),
`gateway`, `dns_servers` (list, default `["1.1.1.1"]`), `web_ip_cidr`, `static_worker_ip_cidr`,
`elastic_worker_ips` (bare IPs; CIDR bits from `var.network_cidr_bits`, default 24),
`vm_username` (default `ubuntu`), `ssh_public_key`, `proxmox_insecure`, `proxmox_ssh_username`
(default `root`).

**Outputs:** `web_ip`, `static_worker_ip`, `elastic_worker_ips` (active list), plus a
`local_file` resource rendering `../ansible/inventory/hosts.ini` from `templates/hosts.ini.tftpl`
in exactly the shape of `ansible/inventory/hosts.ini.example` (baseline contract — match it).

**Acceptance:** `terraform -chdir=terraform init -backend=false` + `terraform validate` pass;
`terraform fmt -check` clean; tfvars.example covers every var without a sane default.

---

## Contract C2 — Inventory (baseline, frozen)

*Amended by Amendment A1 — `ansible_user` is now per-group (web=ubuntu, workers=root).*

`ansible/inventory/hosts.ini.example` (Terraform renders the real one; Ansible syntax-checks
against the example in CI/`make test`):

```ini
[web]
<WEB_VM_IP> concourse_node_name=web

[workers]
<STATIC_WORKER_IP> concourse_worker_name=worker-static
# elastic workers appended by Terraform as: <IP> concourse_worker_name=worker-elastic-<N>

[all:vars]
ansible_user=ubuntu
ansible_ssh_common_args=-o StrictHostKeyChecking=accept-new
```

Group names `web` and `workers` are load-bearing (site.yml targets them; autoscaler re-runs
`--limit workers`).

---

## Contract C3 — Ansible (Track B, `ansible/`)

Files: `ansible.cfg`, `site.yml`, `group_vars/all.yml.example`, roles
`common`, `postgres`, `concourse_keys`, `concourse_web`, `concourse_worker`.

**`group_vars/all.yml.example`** (real `all.yml` gitignored) — canonical var names:

```yaml
concourse_version: "8.2.4"
concourse_install_dir: /usr/local/concourse          # tarball unpacks bin/ etc. here
concourse_keys_dir: /usr/local/concourse/keys
concourse_web_bind_port: 8080
concourse_external_url: "http://{{ hostvars[groups['web'][0]].ansible_host | default(groups['web'][0]) }}:8080"
concourse_db_name: concourse_db
concourse_db_user: concourse
concourse_db_password: REPLACE_ME_STRONG_DB_PASSWORD
concourse_db_allowed_cidr: "<LAN_SUBNET_CIDR>"        # e.g. 10.0.0.0/24
concourse_admin_user: admin
concourse_admin_password: REPLACE_ME_STRONG_ADMIN_PASSWORD
concourse_cluster_name: Concourse
```

**Roles:**
- `common` — apt update, install `curl tar ca-certificates postgresql-client`. Explicitly does
  NOT install qemu-guest-agent — see C1's `agent { enabled = false }` note for why.
- `postgres` (host group `web`) — install postgresql + contrib, create db/user from vars, set
  `listen_addresses` and a `pg_hba.conf` rule for `concourse_db_allowed_cidr` (scram-sha-256),
  restart+enable. Postgres and ATC share the VM, so ATC connects via `127.0.0.1` — the CIDR rule
  exists only for debugging from the LAN and can be tightened.
- `concourse_keys` (runs on `web`) — generate once, idempotently (creates skipped if present):
  `ssh-keygen -t rsa -b 4096 -m PEM` for `session_signing_key`, `tsa_host_key`, `worker_key`
  in `{{ concourse_keys_dir }}`; build `authorized_worker_keys` from `worker_key.pub`;
  `slurp` `worker_key` + `tsa_host_key.pub` into facts for the worker role (workers get keys
  pushed from the controller — no direct web→worker scp).
- `concourse_web` — download+unpack the official
  `concourse-{{ concourse_version }}-linux-amd64.tgz` from GitHub releases into
  `{{ concourse_install_dir }}` (idempotent via `creates:`), symlink
  `/usr/local/bin/concourse`, system user+group `concourse`, template `web.env` + unit below,
  `daemon-reload`, `enable --now`, then wait_for port 8080.
- `concourse_worker` — same binary install; **runs as root** (workers require it); writes keys
  from the slurped facts (mode 0600), `/opt/concourse/worker` workdir, template `worker.env`
  + unit below, enable --now. Worker name comes from inventory hostvar `concourse_worker_name`.

**Templates — these reproduce the v1-validated files; keep the shape** (`web.env.j2`):

```ini
CONCOURSE_POSTGRES_HOST=127.0.0.1
CONCOURSE_POSTGRES_USER={{ concourse_db_user }}
CONCOURSE_POSTGRES_PASSWORD={{ concourse_db_password }}
CONCOURSE_POSTGRES_DATABASE={{ concourse_db_name }}
CONCOURSE_BIND_IP=0.0.0.0
CONCOURSE_BIND_PORT={{ concourse_web_bind_port }}
CONCOURSE_EXTERNAL_URL={{ concourse_external_url }}
CONCOURSE_ADD_LOCAL_USER={{ concourse_admin_user }}:{{ concourse_admin_password }}
CONCOURSE_MAIN_TEAM_LOCAL_USER={{ concourse_admin_user }}
CONCOURSE_SESSION_SIGNING_KEY={{ concourse_keys_dir }}/session_signing_key
CONCOURSE_TSA_HOST_KEY={{ concourse_keys_dir }}/tsa_host_key
CONCOURSE_TSA_AUTHORIZED_KEYS={{ concourse_keys_dir }}/authorized_worker_keys
CONCOURSE_CLUSTER_NAME={{ concourse_cluster_name }}
CONCOURSE_ENABLE_ACROSS_STEP=true
CONCOURSE_ENABLE_REDACT_SECRETS=true
CONCOURSE_ENABLE_PIPELINE_INSTANCES=true
CONCOURSE_ENABLE_CACHE_STREAMED_VOLUMES=true
# --- external exposure (docs/expose-externally.md) ---
# CONCOURSE_EXTERNAL_URL=https://<YOUR_DOMAIN>
# CONCOURSE_GITHUB_CLIENT_ID=<OAUTH_APP_ID>
# CONCOURSE_GITHUB_CLIENT_SECRET=<OAUTH_APP_SECRET>
# CONCOURSE_MAIN_TEAM_GITHUB_USER=<YOUR_GITHUB_USERNAME>
```

`worker.env.j2`:

```ini
PATH=/usr/local/concourse/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
CONCOURSE_NAME={{ concourse_worker_name }}
CONCOURSE_WORK_DIR=/opt/concourse/worker
CONCOURSE_TSA_HOST={{ hostvars[groups['web'][0]].ansible_host | default(groups['web'][0]) }}:2222
CONCOURSE_TSA_PUBLIC_KEY={{ concourse_keys_dir }}/tsa_host_key.pub
CONCOURSE_TSA_WORKER_PRIVATE_KEY={{ concourse_keys_dir }}/worker_key
CONCOURSE_RUNTIME=containerd
CONCOURSE_BAGGAGECLAIM_DRIVER=naive
```

> Originally `overlay` per the ADR's default assumption for a full-VM worker (vs. the LXC
> overlayfs problems v1 hit). In practice, on the first real deploy, `overlay` failed 100% of
> container creations with `error preparing rootfs: remount-private ... flags=MS_PRIVATE:
> permission denied` from runc — confirmed not a capability/AppArmor/kernel-overlayfs-support
> issue (all reproduced fine manually, including inside a fresh unshared mount namespace); the
> actual failing call happens inside a containerd-shim/runc process that daemonizes away before
> it can be traced. Switched to `naive` (plain directory-copy volumes) as the documented
> fallback — real perf cost, acceptable for a homelab.

Systemd units exactly as validated in v1 (web: `User=concourse`, `Restart=on-failure`,
`KillSignal=SIGTERM`, `TimeoutStopSec=60`, hardening block; worker: `User=root`,
`KillSignal=SIGUSR2`, `SendSIGKILL=yes`, `TimeoutStopSec=300`, hardening block) with
`ExecStart={{ concourse_install_dir }}/bin/concourse web|worker` and matching `EnvironmentFile`.

**`site.yml`:** play 1 `web` → common, postgres, concourse_keys, concourse_web;
play 2 `workers` → common, concourse_worker. Must work with `--limit workers` for scale-ups
(keys facts: play 2 gathers the two key files via `slurp` from `groups['web'][0]` using
`delegate_to`, so `--limit workers` still works — do NOT depend on play-1 facts).

**Acceptance:** `ansible-playbook -i inventory/hosts.ini.example --syntax-check site.yml` passes
(with `all.yml.example` copied to `all.yml` in a temp env or via `-e @group_vars/all.yml.example`);
roles are idempotent by construction (`creates:`, `state:` modules, no bare shell where a module
exists).

---

## Contract C4 — Autoscaler (Track C, `autoscaler/`)

Self-contained uv project. Runtime dep: `httpx` only. Dev deps: `pytest` (use
`httpx.MockTransport` for API tests — no extra mock libs). Entry point:
`[project.scripts] concourse-autoscaler = "concourse_autoscaler.__main__:main"`.

```
autoscaler/
├── pyproject.toml  uv.lock
├── src/concourse_autoscaler/
│   ├── __init__.py  __main__.py      # CLI: --once | --dry-run | --verbose
│   ├── config.py                     # all config from env vars, validated dataclass
│   ├── concourse_api.py              # token + builds + workers + land/prune
│   ├── policy.py                     # PURE decision function (the tested core)
│   └── runner.py                     # tfvars write, terraform/ansible subprocess, flock
├── systemd/concourse-autoscaler.service   # Type=oneshot, EnvironmentFile=/etc/concourse-autoscaler.env
├── systemd/concourse-autoscaler.timer     # OnBootSec=2min, OnUnitActiveSec=60s
└── tests/
```

**Config (env vars, with defaults):** `CONCOURSE_URL`, `CONCOURSE_USERNAME`,
`CONCOURSE_PASSWORD`, `AUTOSCALER_REPO_DIR` (path to this repo checkout),
`AUTOSCALER_MAX_WORKERS` (default 3), `AUTOSCALER_MIN_WORKERS` (default 0),
`AUTOSCALER_SCALE_DOWN_IDLE_POLLS` (default 5), `AUTOSCALER_STATE_FILE`
(default `<repo>/.autoscaler-state.json` — persists consecutive-idle counter between oneshot runs),
`AUTOSCALER_DRY_RUN` (default false).

**API (`concourse_api.py`):** token via password grant `POST {url}/sky/issuer/token`
(client `fly:Zmx5`, scopes `openid profile email federated:id groups`) — the stable local-auth
flow; builds via `GET /api/v1/builds?limit=100` (statuses `pending`/`started`);
workers via `GET /api/v1/workers`; best-effort `PUT /api/v1/workers/{name}/land` before
scale-down and `PUT /api/v1/workers/{name}/prune` after. Clear error text on 4xx/5xx.

**Policy (`policy.py`) — pure function, exhaustively unit-tested:**

```python
def desired_elastic_workers(pending: int, started: int, current: int,
                            idle_polls: int, cfg: Config) -> Decision
```

- Scale **up** to `min(current + pending, max_workers)` whenever `pending > 0` (static worker
  already provides baseline capacity; each elastic worker assumed to absorb one queued build).
- Scale **down** by one only after `idle_polls >= scale_down_idle_polls` consecutive polls with
  `pending == 0 and started == 0`; never below `min_workers`.
- Otherwise hold. Decision carries `(target, reason)` for logging.

**Runner (`runner.py`):** acquires an exclusive `flock` on `<repo>/.autoscaler.lock` (exits 0
with a "another run in progress" log if held); writes
`terraform/worker_count.auto.tfvars` (`worker_count = N`); runs
`terraform -chdir=<repo>/terraform apply -auto-approve -input=false`; on scale-**up** then runs
`ansible-playbook -i <repo>/ansible/inventory/hosts.ini <repo>/ansible/site.yml --limit workers`;
on scale-**down** lands the highest-index elastic worker(s) first (Terraform `count` ordering
guarantees which VMs die), applies, then prunes stalled workers. `--dry-run` logs every action
and writes/executes nothing. All subprocess calls go through one injectable function so tests
mock a single seam.

**Where it runs:** the control node (or the Mac ad hoc via `make autoscaler-once`). It shares the
repo checkout and the local Terraform state — that's why state lives with the deploy runner, and
why `scripts/bootstrap-control-node.sh` makes the control node the state home if always-on
scaling is wanted. Never run the autoscaler from two checkouts against one Proxmox.

**Acceptance:** `uv sync && uv run pytest` green; tests cover policy edges (0→N, N→max clamp,
idle-counter reset, min clamp, dry-run no-ops, lock contention, tfvars rendering, API pagination
absent/token failure paths). No network or real terraform in tests.

---

## Contract C5 — Makefile + scripts (Track D1)

`Makefile` at repo root; `-include .env` + `export`. Targets (all `.PHONY`, `help` default with
`##` self-doc comments):

| Target | Does |
|---|---|
| `setup` | brew install terraform ansible uv jq (checks first); verifies versions |
| `init` | copy every `.example` → real file **iff missing**; `terraform -chdir=terraform init` |
| `plan` / `deploy` | `terraform apply` then `ansible-playbook -i ansible/inventory/hosts.ini ansible/site.yml` |
| `provision` | ansible only |
| `scale WORKERS=n` | write `worker_count.auto.tfvars`, apply, `provision` limited to workers |
| `status` | `terraform -chdir=terraform output` + `curl -fsS $$CONCOURSE_URL/api/v1/info` |
| `fly-install` | download fly for this Mac (`darwin/arm64`) from the web node, install to `/usr/local/bin/fly` |
| `test` | autoscaler pytest + `terraform fmt -check` + validate + ansible syntax-check + `bash -n scripts/*.sh` |
| `autoscaler-once` / `autoscaler-dry` | `uv --directory autoscaler run concourse-autoscaler --once [--dry-run]` |
| `bootstrap-control-node` | `scripts/bootstrap-control-node.sh` |
| `destroy` | interactive "type yes" confirm, then `terraform destroy` |

`scripts/bootstrap-mac.sh` — idempotent Homebrew tooling install (what `make setup` calls).

`scripts/bootstrap-control-node.sh` — SSHes to the Proxmox host (`PROXMOX_SSH_USER@PROXMOX_SSH_HOST`
from `.env`), `pct create` an Ubuntu 24.04 LXC (`CONTROL_NODE_VMID`, default 250, 2c/2GB,
`CONTROL_NODE_IP_CIDR` + gateway or dhcp), installs git/terraform/ansible/uv inside, **rsyncs the
local repo** to `/opt/concourse-deploy` (no GitHub remote assumed) including gitignored secrets
(`.env`, tfvars, `group_vars/all.yml` — with a loud echo that secrets are being copied), installs
the autoscaler systemd unit+timer from `autoscaler/systemd/` with `/etc/concourse-autoscaler.env`
templated from `.env`, but leaves the timer **disabled**. Prints next steps (including: state now
lives on the control node — move `terraform.tfstate` there and stop applying from the Mac, or
keep Mac as the only applier). Idempotent: skips `pct create` if VMID exists; rsync is repeatable.

**Acceptance:** `bash -n` clean on both scripts; `make -n init plan deploy test` expands without
error; no target hides a destructive action without confirm.

---

## Contract C6 — Docs (Track D2)

- `README.md` — what this is (link ADR context), prerequisites (Proxmox API token with VM
  privileges, reserved static IPs, SSH key), the 5-command quickstart
  (`make setup` → edit `.env`/tfvars/all.yml → `make init` → `make deploy` → `make fly-install`
  + first pipeline), repo map, `make help` table.
- `docs/runbook.md` — day-2: scale up/down, upgrade Concourse (bump one var, `make provision`),
  Postgres backup (`pg_dump` via ssh), key rotation, logs (`journalctl -u concourse-web|worker`),
  troubleshooting table lifted from the v1 writeup (TSA unreachable, pg_hba, external-URL
  mismatch, worker container failures — now VM context, not LXC).
- `docs/expose-externally.md` — the LAN→external flip: NPMPlus proxy host (scheme http →
  `<WEB_VM_IP>:8080`, websockets ON), Let's Encrypt, then uncomment the GitHub OAuth block in
  `web.env.j2`/group_vars, set `concourse_external_url` to the domain, `make provision`, keep
  local admin as break-glass. Explicit "do not expose before OAuth is on" warning.
- `docs/autoscaler.md` — how the policy works (mirror C4 exactly), enabling the timer on the
  control node, the single-state-home rule, dry-run first.

**Acceptance:** every command in docs exists in the Makefile/scripts as written; every var name
matches C1/C3/C4; no invented Concourse flags (only those in C3 templates).

---

## Test plan (integration gate, run by architect)

1. `terraform -chdir=terraform init -backend=false && terraform validate && terraform fmt -check -recursive`
2. `ansible-playbook -i ansible/inventory/hosts.ini.example -e @ansible/group_vars/all.yml.example --syntax-check ansible/site.yml`
3. `cd autoscaler && uv sync && uv run pytest`
4. `bash -n scripts/*.sh`; `make -n init plan deploy provision test status` 
5. Cross-contract grep: every var referenced across track boundaries resolves (worker_count,
   elastic_worker_ips, group names web/workers, concourse_worker_name, .env keys).
6. Secret hygiene: `git grep` for anything matching a real-looking credential — placeholders only.
7. Adversarial review (fresh-context Opus agent) → findings verified by architect before fixes.

Deploy-to-real-Proxmox is explicitly **out of scope** for this build session (requires Jax's
Proxmox API token and reserved IPs); the acceptance bar is "everything validates locally and the
runbook gets Jax from clone to green pipeline without editing code."

---

## Amendment A1 — Workers move from VMs to unprivileged LXCs (2026-07-26)

**Status:** accepted — validated by a live spike (2026-07-24) and a fully automated rebuild through Terraform + Ansible (2026-07-26).

**Context.** Container creation on VM workers hit runc's "remount-private … permission denied" failure 100% reproducibly (see the comment block in `ansible/roles/concourse_worker/templates/worker.env.j2`); the naive baggageclaim driver was the stopgap. A live spike showed an unprivileged LXC with `nesting=1,keyctl=1,fuse=1` runs both unprivileged and `privileged: true` tasks — `fuse=1` is required for privileged steps; nesting+keyctl alone is not enough.

**Root cause, found during the 2026-07-26 cutover.** The remount-private failure was never VM-vs-LXC: the `concourse_worker` role created `/opt/concourse{,/worker}` with mode `0750`, and unprivileged task containers run in a nested user namespace whose root cannot traverse a root-owned `0750` path (no DAC override across the userns boundary) — runc surfaces that as EPERM on its mount call. Manual root-shell repros always passed because real container/VM root does have DAC override, which is exactly why the bug looked haunted. The spike LXC worked because its hand-rolled install used default `0755` dirs. The role now enforces `0755`; the LXC migration is kept on its own merits (hard memory caps, tiny idle footprint, faster provisioning). The overlay baggageclaim driver was likely blocked by the same mode bit — retesting it is a tracked follow-up.

**Decision.** `concourse-web` stays a VM (no nested containers; Postgres keeps full virtualization). The static worker and the elastic pool become unprivileged LXCs via `terraform/modules/concourse-lxc` (`proxmox_virtual_environment_container`), keeping the same VMIDs, static IPs, sizings, and the count-driven elastic pool. Contract C4 (autoscaler) is untouched: worker_count.auto.tfvars → terraform apply → ansible --limit workers.

**Contract changes.**
- C2 (inventory) is amended: `ansible_user` moves from `[all:vars]` to per-group vars — web=`ubuntu` (cloud-init user), workers=`root` (LXC key injection targets root; no ubuntu user exists).
- C1 gains `modules/concourse-lxc` and a vztmpl `proxmox_virtual_environment_download_file` (adopts the pre-existing template via `overwrite_unmanaged`).

**Consequences.**
- The `common` role's qemu-guest-agent removal task is a harmless no-op on LXC (package absent).
- LXC memory is a hard cgroup cap with tiny observed idle usage — real headroom to raise `AUTOSCALER_MAX_WORKERS`, provided `elastic_worker_ips` grows with it.
- Proxmox restricts LXC feature flags (`keyctl`, `fuse`) to root@pam, and the API token isn't — `modules/concourse-lxc` applies them out-of-band (`pct set` over root SSH via a `terraform_data` local-exec, with `ignore_changes` so the provider doesn't strip them). Whatever runs `terraform apply` (including the autoscaler host) therefore needs root SSH to the Proxmox node.
- Rebuilt workers present new SSH host keys; `ssh-keygen -R` is part of the rebuild runbook.
