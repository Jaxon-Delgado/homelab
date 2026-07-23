"""Elastic worker autoscaler for the concourse-deploy homelab CI stack.

Polls Concourse for queued/running builds and current worker state, decides
whether the elastic worker pool should grow or shrink (policy.py), and
applies that decision through Terraform + Ansible (runner.py).
"""

__version__ = "0.1.0"
