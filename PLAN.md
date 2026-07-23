# PLAN — orchestration, model map, cost logic

## Parallelize-or-wait analysis

**Sequential spine** (each step gates the next):
1. SPEC + contracts frozen (architect) — everything depends on the interfaces.
2. Repo scaffold + git baseline + per-track worktrees.
3. → parallel build fan-out (below).
4. Merge + integration tests — needs all tracks.
5. Adversarial review + fix loop — needs merged tree.
6. Vault logging + report — needs final state.

**Parallel fan-out** — safe because the five tracks are file-disjoint by ownership rule and all
cross-track interfaces are frozen in SPEC.md before any agent starts:

| Track | Owns | Depends on (contract only) |
|---|---|---|
| A Terraform | `terraform/` | C2 inventory shape |
| B Ansible | `ansible/` (minus baseline example) | C2, C3 |
| C Autoscaler | `autoscaler/` | C1 worker_count/tfvars, C4 |
| D1 Make+scripts | `Makefile`, `scripts/` | C5 (target names ↔ A/B/C paths) |
| D2 Docs | `README.md`, `docs/` | C6 (documents C1–C5) |

Isolation: each track gets its own git worktree + branch (`track/<name>`); architect merges into
`main`. Conflicts are structurally impossible except where an agent violates ownership — which the
merge step treats as a defect, not something to quietly resolve.

## Model map (cheapest model that can do the job well)

| Work item | Model | Why this tier |
|---|---|---|
| Spec, contracts, scaffold, merges, verification, fixes, final review | **Fable** (architect, this session) | Ambiguous design + cross-track integration — exactly the two things the top tier is for |
| Track A Terraform | **Sonnet** | Standard IaC against a written contract; validate-checkable |
| Track B Ansible | **Sonnet** | Largest track but mechanical: templating already-validated v1 configs |
| Track C Autoscaler + pytest | **Sonnet** | Feature code with a tight spec (pure policy fn + one subprocess seam) |
| Track D1 Makefile + scripts | **Sonnet** | Shell correctness matters (bootstrap SSHes into Proxmox); above haiku's pay grade |
| Track D2 README + docs | **Haiku** | Prose from a fixed outline against written contracts — mechanical |
| Vault progress logging | **Haiku** | Mechanical note edits following existing vault conventions |
| Adversarial review | **Opus** | Fresh-context bug-hunting benefits from a strong model that didn't write the code; findings verified by Fable before any fix |

## Rough cost logic

Relative per-token pricing tiers (approx.): haiku ≈ ⅓ of sonnet; opus-class ≈ 5× sonnet;
Fable is the premium tier and is deliberately kept off bulk code generation.

- ~70% of generated volume (4 build tracks) lands on **sonnet** — the cost sweet spot for
  spec-driven code.
- ~15% (docs + vault) lands on **haiku** — cheapest tier, low-risk output, easily reviewed.
- Fable spends tokens only on the spec, merge/QA, and fix loop; Opus gets a single bounded
  review pass instead of participating in the build.

Versus running the whole build at Fable/Opus tier this cuts spend roughly 3–4×; versus
all-haiku it costs ~2× more but avoids the classic failure mode (broken IaC that costs a full
premium-tier rework loop to un-break — more expensive than doing it right once).

## Acceptance gate (from SPEC.md test plan)

terraform validate + fmt ✓ · ansible syntax-check ✓ · pytest green ✓ · bash -n + make -n ✓ ·
cross-contract var grep ✓ · secret-hygiene grep ✓ · adversarial findings verified & resolved ✓
