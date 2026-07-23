#!/usr/bin/env bash
set -euo pipefail

# scripts/bootstrap-mac.sh
#
# Idempotent Homebrew-based install of the local tooling concourse-deploy
# needs: terraform, ansible, uv, jq. Each tool is only installed if its
# binary isn't already on PATH. Safe to re-run. Called by `make setup`.

if ! command -v brew >/dev/null 2>&1; then
  echo "ERROR: Homebrew not found on PATH." >&2
  echo "Install Homebrew first, then re-run 'make setup':" >&2
  echo '  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"' >&2
  echo "See https://brew.sh for details." >&2
  exit 1
fi

echo "==> $(brew --version | head -n1)"

report_version() {
  local bin="$1" label="$2" v
  v="$("$bin" --version 2>&1 | head -n1)"
  echo "    $label: $v"
}

# --- terraform ---------------------------------------------------------
# HashiCorp dropped the plain "terraform" formula from homebrew-core after
# the BUSL relicense; it now lives in HashiCorp's own tap.
if command -v terraform >/dev/null 2>&1; then
  echo "==> terraform: found"
else
  echo "==> terraform: not found, installing via hashicorp/tap..."
  brew tap hashicorp/tap
  brew install hashicorp/tap/terraform
fi
report_version terraform terraform

# --- ansible -------------------------------------------------------------
if command -v ansible >/dev/null 2>&1; then
  echo "==> ansible: found"
else
  echo "==> ansible: not found, installing..."
  brew install ansible
fi
report_version ansible ansible

# --- uv --------------------------------------------------------------------
if command -v uv >/dev/null 2>&1; then
  echo "==> uv: found"
else
  echo "==> uv: not found, installing..."
  brew install uv
fi
report_version uv uv

# --- jq --------------------------------------------------------------------
if command -v jq >/dev/null 2>&1; then
  echo "==> jq: found"
else
  echo "==> jq: not found, installing..."
  brew install jq
fi
report_version jq jq

echo "==> bootstrap-mac.sh done: terraform, ansible, uv, jq present."
