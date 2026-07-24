#!/usr/bin/env bash
set -euo pipefail

# scripts/spike-lxc-worker-test.sh
#
# SPIKE, NOT PRODUCTION TOOLING. Reproduces the 2026-07-24 experiment that
# confirmed an unprivileged LXC worker sidesteps the runc/user-namespace
# "remount-private ... permission denied" bug that blocks container creation
# on a plain Terraform-provisioned VM worker (see the concourse-homelab-notes
# vault entry for the full diagnosis). This script is a manual, ad hoc spike:
# it does not go through Terraform or the concourse_worker Ansible role, and
# is not wired into the Makefile. Formalizing this (a real Terraform LXC
# resource + an Ansible role/target that works for both VM and LXC workers)
# is a deliberate follow-up, not this script's job.
#
# What it does:
#   1. pct create an unprivileged Ubuntu 24.04 LXC on the Proxmox host, with
#      --features keyctl=1,nesting=1,fuse=1 (fuse=1 is required for
#      `privileged: true` pipeline steps -- nesting=1,keyctl=1 alone is
#      enough for unprivileged steps but fails privileged ones on a missing
#      /dev/fuse device).
#   2. Installs the Concourse worker binary by hand (same tarball URL the
#      Ansible role uses) and reuses the *existing* worker_key/tsa_host_key.pub
#      already on the web node -- this repo's design has every worker share
#      one keypair (see concourse_keys/concourse_worker roles), so no changes
#      to the web node's authorized_worker_keys are needed.
#   3. Prints next steps for testing (stop the VM worker, trigger a pipeline,
#      restart the VM worker) rather than doing that automatically, since
#      that step is genuinely a "watch it happen" moment, not one to hide
#      behind a script.
#
# Requires .env at the repo root with PROXMOX_SSH_HOST/PROXMOX_SSH_USER, plus
# a reachable web node to slurp keys from (CONCOURSE_URL's host).
#
# Idempotent-ish: re-running skips pct create if the VMID already exists, but
# does not re-check LXC feature flags on an existing container.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ENV_FILE="${REPO_ROOT}/.env"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "ERROR: ${ENV_FILE} not found. Run 'make init' first." >&2
  exit 1
fi
set -a
# shellcheck disable=SC1090,SC1091
source "${ENV_FILE}"
set +a

: "${SPIKE_LXC_VMID:=220}"
: "${SPIKE_LXC_HOSTNAME:=worker-lxc-test}"
: "${SPIKE_LXC_BRIDGE:=vmbr0}"
: "${SPIKE_LXC_ROOTFS_STORAGE:=local-lvm}"
: "${SPIKE_LXC_TEMPLATE_STORAGE:=local}"
: "${SPIKE_LXC_DISK_GB:=8}"
: "${CONCOURSE_VERSION:=8.2.4}"

for v in PROXMOX_SSH_HOST PROXMOX_SSH_USER; do
  if [[ -z "${!v:-}" ]]; then
    echo "ERROR: missing required .env var: ${v}" >&2
    exit 1
  fi
done

WEB_NODE_HOST="$(printf '%s' "${CONCOURSE_URL:-}" | sed -E 's#^[a-z]+://##; s#:.*##')"
if [[ -z "${WEB_NODE_HOST}" ]]; then
  echo "ERROR: could not derive the web node host from CONCOURSE_URL='${CONCOURSE_URL:-}' in .env." >&2
  exit 1
fi

SSH_OPTS=(-o StrictHostKeyChecking=accept-new)
PROXMOX_TARGET="${PROXMOX_SSH_USER}@${PROXMOX_SSH_HOST}"

echo "==> spike LXC: VMID=${SPIKE_LXC_VMID} hostname=${SPIKE_LXC_HOSTNAME} on ${PROXMOX_SSH_HOST}"
echo "==> will slurp worker_key/tsa_host_key.pub from web node: ${WEB_NODE_HOST}"

# ---------------------------------------------------------------------------
# Step A: create (or skip) the LXC.
# ---------------------------------------------------------------------------

if ssh "${SSH_OPTS[@]}" "${PROXMOX_TARGET}" "pct status ${SPIKE_LXC_VMID}" >/dev/null 2>&1; then
  echo "==> LXC ${SPIKE_LXC_VMID} already exists -- skipping pct create."
else
  echo "==> LXC ${SPIKE_LXC_VMID} not found -- creating it..."
  ssh "${SSH_OPTS[@]}" "${PROXMOX_TARGET}" bash -s <<REMOTE_CREATE
set -euo pipefail
TPL="\$(pveam list ${SPIKE_LXC_TEMPLATE_STORAGE} 2>/dev/null | awk 'NR>1 {print \$1}' | grep 'ubuntu-24.04-standard' | head -n1 || true)"
if [ -z "\${TPL}" ]; then
  echo "==> downloading ubuntu-24.04-standard template..."
  pveam update >/dev/null 2>&1 || true
  AVAIL="\$(pveam available 2>/dev/null | awk '{print \$2}' | grep 'ubuntu-24.04-standard' | sort -V | tail -n1)"
  pveam download ${SPIKE_LXC_TEMPLATE_STORAGE} "\${AVAIL}"
  TPL="${SPIKE_LXC_TEMPLATE_STORAGE}:vztmpl/\${AVAIL}"
fi
pct create ${SPIKE_LXC_VMID} "\${TPL}" \
  --hostname ${SPIKE_LXC_HOSTNAME} \
  --cores 2 --memory 4096 --swap 512 \
  --password "$(openssl rand -base64 18)" \
  --rootfs ${SPIKE_LXC_ROOTFS_STORAGE}:${SPIKE_LXC_DISK_GB} \
  --net0 name=eth0,bridge=${SPIKE_LXC_BRIDGE},ip=dhcp \
  --unprivileged 1 \
  --features keyctl=1,nesting=1,fuse=1 \
  --onboot 0
pct start ${SPIKE_LXC_VMID}
REMOTE_CREATE
  echo "==> waiting for the LXC to come up..."
  sleep 8
fi

# ---------------------------------------------------------------------------
# Step B: install the Concourse worker binary + config inside the LXC.
# ---------------------------------------------------------------------------

echo "==> installing Concourse ${CONCOURSE_VERSION} worker inside the LXC..."

ssh "${SSH_OPTS[@]}" "${PROXMOX_TARGET}" \
  "pct exec ${SPIKE_LXC_VMID} -- bash -s" <<REMOTE_INSTALL
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
if [ ! -x /usr/local/concourse/bin/concourse ]; then
  apt-get update -y >/dev/null
  apt-get install -y ca-certificates curl >/dev/null
  useradd -r -s /usr/sbin/nologin concourse 2>/dev/null || true
  mkdir -p /usr/local/concourse/keys /opt/concourse/worker
  curl -fsSL -o /tmp/concourse.tgz "https://github.com/concourse/concourse/releases/download/v${CONCOURSE_VERSION}/concourse-${CONCOURSE_VERSION}-linux-amd64.tgz"
  tar -xzf /tmp/concourse.tgz -C /usr/local
fi
/usr/local/concourse/bin/concourse --version
REMOTE_INSTALL

echo "==> copying worker_key + tsa_host_key.pub from web node (${WEB_NODE_HOST})..."
ssh "${SSH_OPTS[@]}" "ubuntu@${WEB_NODE_HOST}" 'sudo cat /usr/local/concourse/keys/worker_key' \
  | ssh "${SSH_OPTS[@]}" "${PROXMOX_TARGET}" \
    "pct exec ${SPIKE_LXC_VMID} -- bash -c 'cat > /usr/local/concourse/keys/worker_key && chmod 600 /usr/local/concourse/keys/worker_key'"
ssh "${SSH_OPTS[@]}" "ubuntu@${WEB_NODE_HOST}" 'sudo cat /usr/local/concourse/keys/tsa_host_key.pub' \
  | ssh "${SSH_OPTS[@]}" "${PROXMOX_TARGET}" \
    "pct exec ${SPIKE_LXC_VMID} -- bash -c 'cat > /usr/local/concourse/keys/tsa_host_key.pub'"

echo "==> writing worker.env + systemd unit..."
ssh "${SSH_OPTS[@]}" "${PROXMOX_TARGET}" \
  "pct exec ${SPIKE_LXC_VMID} -- bash -s" <<REMOTE_CONFIG
set -euo pipefail
cat > /usr/local/concourse/worker.env <<ENVEOF
PATH=/usr/local/concourse/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
CONCOURSE_NAME=${SPIKE_LXC_HOSTNAME}
CONCOURSE_WORK_DIR=/opt/concourse/worker
CONCOURSE_TSA_HOST=${WEB_NODE_HOST}:2222
CONCOURSE_TSA_PUBLIC_KEY=/usr/local/concourse/keys/tsa_host_key.pub
CONCOURSE_TSA_WORKER_PRIVATE_KEY=/usr/local/concourse/keys/worker_key
CONCOURSE_RUNTIME=containerd
CONCOURSE_BAGGAGECLAIM_DRIVER=naive
ENVEOF
chmod 600 /usr/local/concourse/worker.env

cat > /etc/systemd/system/concourse-worker.service <<'UNITEOF'
[Unit]
Description=Concourse CI worker (LXC nesting spike)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
EnvironmentFile=/usr/local/concourse/worker.env
ExecStart=/usr/local/concourse/bin/concourse worker
Restart=on-failure
RestartSec=5
KillSignal=SIGUSR2
SendSIGKILL=yes
TimeoutStopSec=300

[Install]
WantedBy=multi-user.target
UNITEOF

systemctl daemon-reload
systemctl enable --now concourse-worker
REMOTE_CONFIG

cat <<NEXT_STEPS

===============================================================================
LXC worker spike ready: ${SPIKE_LXC_HOSTNAME} (VMID ${SPIKE_LXC_VMID})

To actually test it against a real pipeline (do this by hand, not scripted --
worth watching):
  1. fly -t local workers                      # confirm it registered
  2. ssh ubuntu@<vm-worker-ip> 'sudo systemctl stop concourse-worker'
       # so the LXC worker is the only one available
  3. fly -t local trigger-job -j hello/hello-world -w
  4. ssh ubuntu@<vm-worker-ip> 'sudo systemctl start concourse-worker'
       # restore the VM worker regardless of outcome

Teardown when done experimenting:
  ssh ${PROXMOX_TARGET} "pct stop ${SPIKE_LXC_VMID} && pct destroy ${SPIKE_LXC_VMID}"
===============================================================================
NEXT_STEPS
