# Makefile — concourse-deploy (Track D1 / Contract C5)
#
# Orchestrates Terraform (terraform/), Ansible (ansible/), and the autoscaler
# (autoscaler/) end-to-end from the Mac. Run `make help` for the target list.
#
# -include .env + export: pulls PROXMOX_VE_*/CONCOURSE_*/AUTOSCALER_* etc. from
# .env (copied from .env.example by `make init`) into the environment so
# terraform, ansible, and curl all see them without re-exporting by hand.
-include .env
export

SHELL := /bin/bash

# ansible only auto-loads ansible.cfg from the *current* directory, and every
# target here runs from the repo root — point it at the real one explicitly.
export ANSIBLE_CONFIG := $(CURDIR)/ansible/ansible.cfg

.DEFAULT_GOAL := help

.PHONY: help setup init plan deploy provision scale status fly-install test \
        autoscaler-once autoscaler-dry bootstrap-control-node destroy

## --- Bootstrap -------------------------------------------------------------

help: ## Show this help (default target)
	@echo "concourse-deploy — available targets:"
	@echo ""
	@grep -E '^[a-zA-Z0-9_-]+:.*?## ' $(MAKEFILE_LIST) | sort | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-22s\033[0m %s\n", $$1, $$2}'

setup: ## Install/verify local tooling via Homebrew (terraform, ansible, uv, jq)
	@scripts/bootstrap-mac.sh

init: ## Copy .env/tfvars/all.yml from their .example twins (never overwrites) + terraform init
	@for f in .env.example terraform/terraform.tfvars.example ansible/group_vars/all.yml.example; do \
		dest="$${f%.example}"; \
		if [ -f "$$dest" ]; then \
			echo "== $$dest already exists, leaving it alone"; \
		elif [ -f "$$f" ]; then \
			cp "$$f" "$$dest"; \
			echo "== created $$dest from $$f"; \
		else \
			echo "== WARNING: $$f not found, cannot seed $$dest" >&2; \
		fi; \
	done
	terraform -chdir=terraform init

## --- Deploy lifecycle --------------------------------------------------------

plan: ## Show the Terraform plan
	terraform -chdir=terraform plan

deploy: ## terraform apply then run the full Ansible playbook (idempotent)
	terraform -chdir=terraform apply -auto-approve -input=false
	ansible-playbook -i ansible/inventory/hosts.ini ansible/site.yml

provision: ## Run the Ansible playbook only (no Terraform apply)
	ansible-playbook -i ansible/inventory/hosts.ini ansible/site.yml

scale: ## Scale the elastic worker pool: make scale WORKERS=<n>
	$(if $(WORKERS),,$(error Usage: make scale WORKERS=<n>  (e.g. make scale WORKERS=2)))
	printf 'worker_count = %s\n' "$(WORKERS)" > terraform/worker_count.auto.tfvars
	terraform -chdir=terraform apply -auto-approve -input=false
	ansible-playbook -i ansible/inventory/hosts.ini ansible/site.yml --limit workers

status: ## Show Terraform outputs + Concourse /api/v1/info (needs CONCOURSE_URL)
	terraform -chdir=terraform output
	@if [ -z "$$CONCOURSE_URL" ]; then \
		echo "== CONCOURSE_URL not set (see .env) — skipping API status check"; \
	else \
		curl -fsS "$$CONCOURSE_URL/api/v1/info" | jq . ; \
	fi

## --- fly CLI ------------------------------------------------------------

FLY_INSTALL_DIR ?= $(HOME)/.local/bin

fly-install: ## Download fly (darwin/arm64) from CONCOURSE_URL into ~/.local/bin (no sudo)
	@if [ -z "$$CONCOURSE_URL" ]; then \
		echo "CONCOURSE_URL not set (see .env) — cannot download fly" >&2; \
		exit 1; \
	fi
	@mkdir -p "$(FLY_INSTALL_DIR)"
	curl -fsSL "$$CONCOURSE_URL/api/v1/cli?arch=arm64&platform=darwin" -o "$(FLY_INSTALL_DIR)/fly"
	chmod +x "$(FLY_INSTALL_DIR)/fly"
	@echo "== installed fly -> $(FLY_INSTALL_DIR)/fly"
	@echo "== NOTE: deviates from the SPEC C5 default of /usr/local/bin/fly to avoid sudo."
	@echo "         Make sure $(FLY_INSTALL_DIR) is on your PATH, e.g.:"
	@echo "           export PATH=\"$(FLY_INSTALL_DIR):\$$PATH\""
	@echo "         For a system-wide install instead: sudo make fly-install FLY_INSTALL_DIR=/usr/local/bin"

## --- Testing & validation ----------------------------------------------------

test: ## Run all checks: autoscaler pytest, terraform fmt/validate, ansible syntax-check, bash -n
	(cd autoscaler && uv sync && uv run pytest -q)
	terraform fmt -check -recursive terraform
	@if [ -d terraform/.terraform ]; then \
		terraform -chdir=terraform validate; \
	else \
		echo "== terraform/.terraform not found — run 'make init' first; skipping terraform validate" >&2; \
	fi
	ansible-playbook -i ansible/inventory/hosts.ini.example -e @ansible/group_vars/all.yml.example --syntax-check ansible/site.yml
	bash -n scripts/*.sh

## --- Autoscaler -----------------------------------------------------------

autoscaler-once: ## Run the autoscaler once, for real (writes tfvars, may apply/provision)
	uv --directory autoscaler run concourse-autoscaler --once

autoscaler-dry: ## Run the autoscaler once in --dry-run mode (logs only, no changes)
	uv --directory autoscaler run concourse-autoscaler --once --dry-run

## --- Control node -----------------------------------------------------------

bootstrap-control-node: ## Provision the always-on control node LXC on Proxmox (idempotent)
	scripts/bootstrap-control-node.sh

## --- Teardown -----------------------------------------------------------

destroy: ## Interactively destroy ALL Concourse nodes (web VM + worker LXCs) via terraform destroy
	@printf 'Type yes to destroy ALL Concourse nodes (web VM + worker LXCs): '; \
	read confirm; \
	if [ "$$confirm" != "yes" ]; then \
		echo "Aborted (typed: '$$confirm')."; \
		exit 1; \
	fi
	terraform -chdir=terraform destroy
