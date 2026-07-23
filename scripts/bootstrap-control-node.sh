#!/usr/bin/env bash
set -euo pipefail

# scripts/bootstrap-control-node.sh
#
# Provisions the optional always-on Concourse control node: an Ubuntu 24.04
# LXC on the Proxmox host, with git/terraform/ansible/uv installed inside,
# this repo rsynced to /opt/concourse-deploy (including gitignored secrets),
# and the autoscaler systemd unit + timer installed (timer left DISABLED).
#
# Idempotent: re-running skips `pct create` if the VMID already exists, and
# the rsync/systemd-install steps are safe to repeat.
#
# Requires .env at the repo root (see .env.example) with at least:
#   PROXMOX_SSH_HOST, PROXMOX_SSH_USER,
#   CONTROL_NODE_VMID, CONTROL_NODE_HOSTNAME,
#   CONTROL_NODE_IP_CIDR, CONTROL_NODE_GATEWAY
# filled in with real values (not the <PLACEHOLDER> text from .env.example --
# this script `source`s .env as shell, so literal "<...>" placeholders will
# break it with a redirection error).
#
# Optional overrides (not in .env.example, sane defaults used if unset):
#   CONTROL_NODE_BRIDGE            (default: vmbr0)
#   CONTROL_NODE_TEMPLATE_STORAGE  (default: local)      -- where pveam templates live
#   CONTROL_NODE_ROOTFS_STORAGE    (default: local-lvm)  -- where the LXC disk lives
#   CONTROL_NODE_DISK_GB           (default: 8)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ENV_FILE="${REPO_ROOT}/.env"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "ERROR: ${ENV_FILE} not found." >&2
  echo "       Run 'make init' (or copy .env.example to .env and fill it in) first." >&2
  exit 1
fi

set -a
# shellcheck disable=SC1090,SC1091
source "${ENV_FILE}"
set +a

required_vars=(PROXMOX_SSH_HOST PROXMOX_SSH_USER CONTROL_NODE_VMID CONTROL_NODE_HOSTNAME CONTROL_NODE_IP_CIDR CONTROL_NODE_GATEWAY)
missing_vars=()
for v in "${required_vars[@]}"; do
  if [[ -z "${!v:-}" ]]; then
    missing_vars+=("${v}")
  fi
done
if [[ ${#missing_vars[@]} -gt 0 ]]; then
  echo "ERROR: missing required .env vars: ${missing_vars[*]}" >&2
  echo "       See .env.example for the full list." >&2
  exit 1
fi

: "${CONTROL_NODE_BRIDGE:=vmbr0}"
: "${CONTROL_NODE_TEMPLATE_STORAGE:=local}"
: "${CONTROL_NODE_ROOTFS_STORAGE:=local-lvm}"
: "${CONTROL_NODE_DISK_GB:=8}"

SSH_OPTS=(-o StrictHostKeyChecking=accept-new)
PROXMOX_TARGET="${PROXMOX_SSH_USER}@${PROXMOX_SSH_HOST}"

echo "==> control node: VMID=${CONTROL_NODE_VMID} hostname=${CONTROL_NODE_HOSTNAME} on ${PROXMOX_SSH_HOST}"

# ---------------------------------------------------------------------------
# Step A: create (or skip) the LXC on Proxmox.
# ---------------------------------------------------------------------------

if ssh "${SSH_OPTS[@]}" "${PROXMOX_TARGET}" "pct status ${CONTROL_NODE_VMID}" >/dev/null 2>&1; then
  echo "==> LXC ${CONTROL_NODE_VMID} already exists on ${PROXMOX_SSH_HOST} — skipping pct create (idempotent)."
else
  echo "==> LXC ${CONTROL_NODE_VMID} not found — creating it..."

  if [[ "${CONTROL_NODE_IP_CIDR}" == "dhcp" ]]; then
    NET0="name=eth0,bridge=${CONTROL_NODE_BRIDGE},ip=dhcp"
  else
    NET0="name=eth0,bridge=${CONTROL_NODE_BRIDGE},ip=${CONTROL_NODE_IP_CIDR},gw=${CONTROL_NODE_GATEWAY}"
  fi

  # Look for a local SSH public key so root@control-node is reachable without
  # a password. Best effort -- if none is found we warn and proceed, but the
  # rsync/ssh steps below will then fail until root's authorized_keys is set
  # up manually (e.g. via `pct enter <vmid>`).
  SSH_PUBKEY_FILE=""
  for candidate in "${HOME}/.ssh/id_ed25519.pub" "${HOME}/.ssh/id_rsa.pub"; do
    if [[ -f "${candidate}" ]]; then
      SSH_PUBKEY_FILE="${candidate}"
      break
    fi
  done

  PUBKEY_TMP_REMOTE="/tmp/.concourse-control-node-pubkey"
  if [[ -n "${SSH_PUBKEY_FILE}" ]]; then
    echo "==> will authorize root@control-node with local key: ${SSH_PUBKEY_FILE}"
    ssh "${SSH_OPTS[@]}" "${PROXMOX_TARGET}" "cat > ${PUBKEY_TMP_REMOTE}" <"${SSH_PUBKEY_FILE}"
  else
    echo "WARNING: no ~/.ssh/id_ed25519.pub or id_rsa.pub found." >&2
    echo "         The LXC will be created without an authorized root SSH key --" >&2
    echo "         the rsync step below will fail until you add one (e.g. via 'pct enter ${CONTROL_NODE_VMID}')." >&2
    ssh "${SSH_OPTS[@]}" "${PROXMOX_TARGET}" ": > ${PUBKEY_TMP_REMOTE}"
  fi

  # Best-effort: make sure an ubuntu-24.04-standard template is present, then
  # pct create + start. All values this needs are passed in as env vars on
  # the remote command line so the heredoc body can stay single-quoted (no
  # local expansion / escaping gymnastics).
  ssh "${SSH_OPTS[@]}" "${PROXMOX_TARGET}" \
    "CTRL_VMID='${CONTROL_NODE_VMID}' CTRL_HOSTNAME='${CONTROL_NODE_HOSTNAME}' CTRL_NET0='${NET0}' CTRL_TPL_STORAGE='${CONTROL_NODE_TEMPLATE_STORAGE}' CTRL_ROOTFS_STORAGE='${CONTROL_NODE_ROOTFS_STORAGE}' CTRL_DISK_GB='${CONTROL_NODE_DISK_GB}' CTRL_PUBKEY_FILE='${PUBKEY_TMP_REMOTE}' bash -s" <<'REMOTE_CREATE'
set -euo pipefail

TPL="$(pveam list "${CTRL_TPL_STORAGE}" 2>/dev/null | awk 'NR>1 {print $1}' | grep 'ubuntu-24.04-standard' | head -n1 || true)"
if [ -z "${TPL}" ]; then
  echo "==> ubuntu-24.04 template not found on storage ${CTRL_TPL_STORAGE}, checking pveam available..."
  pveam update >/dev/null 2>&1 || true
  AVAIL="$(pveam available 2>/dev/null | awk '{print $2}' | grep 'ubuntu-24.04-standard' | sort -V | tail -n1 || true)"
  if [ -z "${AVAIL}" ]; then
    echo "ERROR: no ubuntu-24.04-standard LXC template found via 'pveam available'." >&2
    echo "       Download one manually, e.g.:" >&2
    echo "         pveam update && pveam available | grep ubuntu-24.04 && pveam download ${CTRL_TPL_STORAGE} <template-name>" >&2
    exit 1
  fi
  echo "==> downloading template: ${AVAIL}"
  pveam download "${CTRL_TPL_STORAGE}" "${AVAIL}"
  TPL="${CTRL_TPL_STORAGE}:vztmpl/${AVAIL}"
fi
echo "==> using template: ${TPL}"

PCT_ARGS=(--hostname "${CTRL_HOSTNAME}" --cores 2 --memory 2048 --unprivileged 1 --onboot 1 --features "nesting=1" --net0 "${CTRL_NET0}" --rootfs "${CTRL_ROOTFS_STORAGE}:${CTRL_DISK_GB}")
if [ -s "${CTRL_PUBKEY_FILE}" ]; then
  PCT_ARGS+=(--ssh-public-keys "${CTRL_PUBKEY_FILE}")
fi

pct create "${CTRL_VMID}" "${TPL}" "${PCT_ARGS[@]}"
rm -f "${CTRL_PUBKEY_FILE}"
pct start "${CTRL_VMID}"
echo "==> LXC ${CTRL_VMID} created and started"
REMOTE_CREATE
fi

# ---------------------------------------------------------------------------
# Step B: install git/terraform/ansible/uv inside the LXC (pct exec), each
# step skipped if the binary is already present.
# ---------------------------------------------------------------------------

echo "==> installing base packages + terraform + uv inside the control node LXC..."

ssh "${SSH_OPTS[@]}" "${PROXMOX_TARGET}" "pct exec ${CONTROL_NODE_VMID} -- bash -s" <<'LXC_PROVISION'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

echo "==> apt-get update"
apt-get update -y

for pkg in git curl rsync python3 ansible openssh-server ca-certificates gnupg; do
  if dpkg -s "${pkg}" >/dev/null 2>&1; then
    echo "==> ${pkg}: already installed"
  else
    echo "==> ${pkg}: installing..."
    apt-get install -y "${pkg}"
  fi
done

if ! systemctl is-active --quiet ssh; then
  systemctl enable --now ssh
fi

if command -v terraform >/dev/null 2>&1; then
  echo "==> terraform: already installed ($(terraform -version | head -n1))"
else
  echo "==> terraform: installing via HashiCorp apt repo..."
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://apt.releases.hashicorp.com/gpg | gpg --dearmor -o /etc/apt/keyrings/hashicorp-archive-keyring.gpg
  CODENAME="$(. /etc/os-release && echo "${VERSION_CODENAME}")"
  echo "deb [signed-by=/etc/apt/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com ${CODENAME} main" >/etc/apt/sources.list.d/hashicorp.list
  apt-get update -y
  apt-get install -y terraform
fi

if command -v uv >/dev/null 2>&1; then
  echo "==> uv: already installed ($(uv --version))"
else
  echo "==> uv: installing via official installer..."
  curl -LsSf https://astral.sh/uv/install.sh | sh
  ln -sf /root/.local/bin/uv /usr/local/bin/uv
  ln -sf /root/.local/bin/uvx /usr/local/bin/uvx
fi

echo "==> LXC package provisioning complete"
LXC_PROVISION

# ---------------------------------------------------------------------------
# Step C: rsync the local repo (minus .git/.terraform/.venv) to
# /opt/concourse-deploy on the control node, over its own IP directly
# (not proxied through the Proxmox host). This intentionally INCLUDES
# gitignored secrets (.env, terraform/terraform.tfvars,
# ansible/group_vars/all.yml) -- see the warning banner below.
# ---------------------------------------------------------------------------

if [[ "${CONTROL_NODE_IP_CIDR}" == "dhcp" ]]; then
  echo "ERROR: CONTROL_NODE_IP_CIDR=dhcp -- cannot rsync directly to a DHCP-assigned IP." >&2
  echo "       Set CONTROL_NODE_IP_CIDR to a static <IP>/<prefix> in .env and re-run," >&2
  echo "       or rsync manually once you know the address:" >&2
  echo "         rsync -az --exclude .git/ --exclude .terraform/ --exclude .venv/ ${REPO_ROOT}/ root@<control-node-ip>:/opt/concourse-deploy/" >&2
  exit 1
fi

CONTROL_NODE_IP="${CONTROL_NODE_IP_CIDR%%/*}"

echo "==> waiting for SSH on control node (${CONTROL_NODE_IP})..."
ssh_ready=0
for _ in $(seq 1 30); do
  if ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=3 -o BatchMode=yes "root@${CONTROL_NODE_IP}" true 2>/dev/null; then
    ssh_ready=1
    break
  fi
  sleep 2
done
if [[ "${ssh_ready}" -ne 1 ]]; then
  echo "ERROR: timed out waiting for SSH on root@${CONTROL_NODE_IP}." >&2
  echo "       Check that the LXC booted, has network, and root SSH key auth is set up." >&2
  exit 1
fi
echo "==> SSH is up."

echo "########################################################################"
echo "# WARNING: copying gitignored secrets to the control node over rsync:  #"
echo "#   .env, terraform/terraform.tfvars, ansible/group_vars/all.yml       #"
echo "# Destination: root@${CONTROL_NODE_IP}:/opt/concourse-deploy           #"
echo "########################################################################"

ssh "${SSH_OPTS[@]}" "root@${CONTROL_NODE_IP}" "mkdir -p /opt/concourse-deploy"

rsync -az \
  --exclude '.git/' \
  --exclude '.terraform/' \
  --exclude '.venv/' \
  --exclude '__pycache__/' \
  --exclude '*.pyc' \
  --exclude '.pytest_cache/' \
  -e 'ssh -o StrictHostKeyChecking=accept-new' \
  "${REPO_ROOT}/" "root@${CONTROL_NODE_IP}:/opt/concourse-deploy/"

echo "==> repo synced to root@${CONTROL_NODE_IP}:/opt/concourse-deploy"

# .terraform/ is excluded from the rsync, so the control node's copy needs its
# own provider install or the autoscaler's first `terraform apply` dies.
echo "==> running terraform init on control node..."
ssh "${SSH_OPTS[@]}" "root@${CONTROL_NODE_IP}" \
  "terraform -chdir=/opt/concourse-deploy/terraform init -input=false"

# ---------------------------------------------------------------------------
# Step D: generate /etc/concourse-autoscaler.env from the local .env, and
# install (but do not enable) the autoscaler systemd unit + timer.
# ---------------------------------------------------------------------------

echo "==> generating /etc/concourse-autoscaler.env on control node..."

AUTOSCALER_ENV_CONTENT="$(
  cat <<ENVEOF
CONCOURSE_URL=${CONCOURSE_URL:-}
CONCOURSE_USERNAME=${CONCOURSE_USERNAME:-}
CONCOURSE_PASSWORD=${CONCOURSE_PASSWORD:-}
PROXMOX_VE_ENDPOINT=${PROXMOX_VE_ENDPOINT:-}
PROXMOX_VE_API_TOKEN=${PROXMOX_VE_API_TOKEN:-}
$(env | grep '^AUTOSCALER_' || true)
AUTOSCALER_REPO_DIR=/opt/concourse-deploy
ENVEOF
)"

ssh "${SSH_OPTS[@]}" "root@${CONTROL_NODE_IP}" "cat > /etc/concourse-autoscaler.env && chmod 600 /etc/concourse-autoscaler.env" <<<"${AUTOSCALER_ENV_CONTENT}"

echo "==> installing autoscaler systemd units (timer left DISABLED)..."

ssh "${SSH_OPTS[@]}" "root@${CONTROL_NODE_IP}" bash -s <<'INSTALL_UNITS'
set -euo pipefail
SRC_DIR="/opt/concourse-deploy/autoscaler/systemd"
if [ ! -f "${SRC_DIR}/concourse-autoscaler.service" ] || [ ! -f "${SRC_DIR}/concourse-autoscaler.timer" ]; then
  echo "ERROR: ${SRC_DIR}/concourse-autoscaler.{service,timer} not found after rsync." >&2
  echo "       Check that autoscaler/systemd/ exists in the repo and was synced." >&2
  exit 1
fi
cp "${SRC_DIR}/concourse-autoscaler.service" /etc/systemd/system/concourse-autoscaler.service
cp "${SRC_DIR}/concourse-autoscaler.timer" /etc/systemd/system/concourse-autoscaler.timer
systemctl daemon-reload
echo "==> systemd units installed (daemon-reload done); timer NOT enabled."
INSTALL_UNITS

# ---------------------------------------------------------------------------
# Step E: next steps.
# ---------------------------------------------------------------------------

cat <<NEXT_STEPS

===============================================================================
Control node bootstrap complete: ${CONTROL_NODE_HOSTNAME} (VMID ${CONTROL_NODE_VMID})

Next steps:

1. Enable the autoscaler timer once you're ready for it to run unattended
   (it is installed but disabled). Dry-run it first:
     ssh root@${CONTROL_NODE_IP} 'cd /opt/concourse-deploy && uv --directory autoscaler run concourse-autoscaler --once --dry-run'
   Then enable the timer:
     ssh root@${CONTROL_NODE_IP} 'systemctl enable --now concourse-autoscaler.timer'

2. SINGLE STATE HOME WARNING: Terraform state (terraform/terraform.tfstate)
   now exists independently on both the Mac and the control node. Pick
   exactly one place to run 'terraform apply' / 'make deploy' / 'make scale'
   / the autoscaler timer from:
     - Move the state to the control node and always apply from there
       (scp terraform/terraform.tfstate* to
        root@${CONTROL_NODE_IP}:/opt/concourse-deploy/terraform/,
       then stop running 'make deploy'/'make scale' from the Mac), OR
     - Keep the Mac as the only applier and never enable the autoscaler
       timer on the control node.
   Applying from both places against the same Proxmox targets will cause
   state drift and possible resource conflicts.

3. Re-run this script any time to pick up repo changes -- it re-syncs via
   rsync and is safe to re-run (pct create / systemd install steps are
   skipped or idempotent).
===============================================================================
NEXT_STEPS
