# Autoscaler Guide

The autoscaler automatically grows and shrinks the elastic worker pool based on pending builds, keeping costs low while ensuring build capacity when needed.

---

## How the Policy Works

The autoscaler queries Concourse every 60 seconds (on the control node) or on-demand (from your Mac) and decides whether to scale up, scale down, or hold steady.

### Scale-Up Rule

When there are pending builds (waiting for a worker), the autoscaler scales up:

```
target_workers = min(current_workers + pending_builds, max_workers)
```

**Example:** 0 elastic workers running, 3 builds pending → scale to 3 workers (clamped at `AUTOSCALER_MAX_WORKERS`).

The idea: each elastic worker absorbs one pending build. The static worker provides baseline capacity and is always on.

### Scale-Down Rule

When there are no pending builds and no builds currently running, the autoscaler enters an "idle" state. After 5 consecutive idle polls (default `AUTOSCALER_SCALE_DOWN_IDLE_POLLS`), it removes one elastic worker:

```
if pending == 0 and started == 0 and idle_polls >= 5:
    scale down by 1 (but never below min_workers)
```

**Rationale:** One worker at a time, with a grace period, so we don't thrash if builds start and stop quickly.

### Constraints

- **Max:** Never scale above `AUTOSCALER_MAX_WORKERS` (default 3)
- **Min:** Never scale below `AUTOSCALER_MIN_WORKERS` (default 0)
- **Static worker:** Always on; doesn't count toward max

> **Memory headroom:** Worker LXCs have a hard cgroup memory cap (no ballooning). Observed idle usage is ~85 MB per worker under a 4 GB limit, leaving real headroom on the Proxmox host. You can raise `AUTOSCALER_MAX_WORKERS` beyond the default if needed — just add matching entries to `elastic_worker_ips` in `terraform.tfvars` (worker pool size is validated against this list length).

### Example Scenario

```
Time   Pending  Started  Current  Idle Polls  Action
T=0    3        0        0        0           Scale up to 3 workers (3 pending)
T=60   2        1        3        0           Hold (1 started still active)
T=120  0        0        3        1           Idle poll 1; hold
T=180  0        0        3        2           Idle poll 2; hold
...
T=360  0        0        3        5           Idle poll 5 reached; scale down to 2
T=420  0        0        2        1           New build queued; reset idle counter to 1
T=480  1        0        2        1           Hold (1 pending can run on 1 worker + static)
T=540  0        1        2        0           1 build running; reset idle counter
```

---

## Running the Autoscaler

### Option 1: Ad-hoc from Your Mac

Useful for testing or one-off scaling decisions.

#### Dry run (see what would happen)

```bash
make autoscaler-dry
```

Output shows pending/started counts and the scaling decision without changing anything:

```
Pending builds: 2
Started builds: 0
Current workers: 1
Target: 3
Reason: scale_up (pending > 0)
[DRY RUN] Would write worker_count.auto.tfvars
[DRY RUN] Would run terraform apply
[DRY RUN] Would run ansible-playbook
```

#### Apply once

After confirming the dry run, actually scale:

```bash
make autoscaler-once
```

This:
1. Queries Concourse for pending/started builds
2. Applies the policy
3. Writes `terraform/worker_count.auto.tfvars` (if scaling)
4. Runs `terraform apply` (if scaling)
5. Runs Ansible provisioning (if scaling up) or lands/prunes workers (if scaling down)

**Time to complete:** ~2–3 minutes for a scale-up (VMs + provisioning), ~1 minute for scale-down (graceful drain + destroy).

### Option 2: Always-On on Control Node

For production, run the autoscaler periodically on a dedicated control node. It will automatically scale based on demand 24/7.

#### 1. Bootstrap the control node

```bash
make bootstrap-control-node
```

This SSH's to Proxmox, creates a small Ubuntu LXC (2 cores, 2 GB RAM) with Git, Terraform, Ansible, and the autoscaler already installed. It also:

- Rsyncs your local repo (including secrets like `.env` and `group_vars/all.yml`) to `/opt/concourse-deploy`
- Installs the autoscaler systemd service and timer
- Prints next steps

**Output:** something like:

```
✓ Control node LXC created (VMID 250, IP 10.0.0.10)
✓ Repo synced to /opt/concourse-deploy
✓ Autoscaler systemd unit installed to /etc/systemd/system/concourse-autoscaler.service
✓ Timer installed to /etc/systemd/system/concourse-autoscaler.timer

Next steps:
  - SSH to control node: ssh ubuntu@10.0.0.10
  - Enable timer (start autoscaling): systemctl enable --now concourse-autoscaler.timer
  - Monitor autoscaler: journalctl -u concourse-autoscaler -f
  - Verify state home: ensure terraform/terraform.tfstate lives ONLY on control node
```

#### 2. Enable the timer

SSH to the control node:

```bash
ssh ubuntu@<CONTROL_NODE_IP>
sudo systemctl enable --now concourse-autoscaler.timer
sudo systemctl start concourse-autoscaler.timer
```

The timer will now:
- Run the autoscaler immediately on boot (after a 2-minute delay)
- Run it every 60 seconds thereafter (`OnUnitActiveSec=60s`)

#### 3. Monitor autoscaler activity

On the control node:

```bash
sudo journalctl -u concourse-autoscaler -f
```

You'll see scaling decisions every 60 seconds:

```
concourse-autoscaler[12345]: Pending: 2, Started: 0, Current: 1
concourse-autoscaler[12345]: Decision: scale_up to 3 workers
concourse-autoscaler[12345]: Terraform apply completed
concourse-autoscaler[12345]: Ansible provisioning started
concourse-autoscaler[12345]: New workers registered after 45s
```

---

## Terraform State Home Rule

> ⚠️ **CRITICAL:** Exactly one place may hold `terraform/terraform.tfstate` and run `terraform apply`. Never run Terraform from two machines against the same Proxmox environment.

### Initial: Mac is the state home

When you run `make deploy` from your Mac, Terraform state lives locally in `terraform/terraform.tfstate`. This is fine for initial setup and manual scaling.

### Moving to control node

If you enable the always-on autoscaler on the control node:

1. **Stop applying from your Mac:**
   ```bash
   # On Mac: do NOT run make deploy or make scale anymore
   ```

2. **Move state to control node:**
   ```bash
   # From Mac:
   scp terraform/terraform.tfstate ubuntu@<CONTROL_NODE_IP>:/opt/concourse-deploy/terraform/
   
   # Or manually SSH and sync:
   ssh ubuntu@<CONTROL_NODE_IP>
   cd /opt/concourse-deploy
   # State should already be there if you rsynced during bootstrap
   ```

3. **Verify state is on control node:**
   ```bash
   ssh ubuntu@<CONTROL_NODE_IP> ls -l /opt/concourse-deploy/terraform/terraform.tfstate
   ```

4. **Enable the timer:**
   ```bash
   ssh ubuntu@<CONTROL_NODE_IP>
   sudo systemctl enable --now concourse-autoscaler.timer
   ```

5. **Delete local state on Mac (optional, for cleanliness):**
   ```bash
   # On Mac:
   rm terraform/terraform.tfstate terraform/terraform.tfstate.backup
   ```

**From now on:** the control node is the single source of truth for worker count. If you need to scale manually, SSH to the control node and run:

```bash
cd /opt/concourse-deploy
make autoscaler-once
```

### Moving back to Mac

If you need to stop the control node and resume manual control:

1. **Disable the timer:**
   ```bash
   ssh ubuntu@<CONTROL_NODE_IP>
   sudo systemctl disable concourse-autoscaler.timer
   ```

2. **Copy state back to Mac:**
   ```bash
   # From Mac:
   scp ubuntu@<CONTROL_NODE_IP>:/opt/concourse-deploy/terraform/terraform.tfstate ./terraform/
   scp ubuntu@<CONTROL_NODE_IP>:/opt/concourse-deploy/terraform/terraform.tfstate.backup ./terraform/
   ```

3. **Resume from Mac:**
   ```bash
   make deploy
   ```

---

## Configuration

The autoscaler reads from environment variables (same as `.env`):

| Var | Default | Purpose |
|-----|---------|---------|
| `CONCOURSE_URL` | (required) | Concourse API endpoint, e.g., `http://10.0.0.5:8080` |
| `CONCOURSE_USERNAME` | (required) | Local user, e.g., `admin` |
| `CONCOURSE_PASSWORD` | (required) | User password |
| `AUTOSCALER_MAX_WORKERS` | `3` | Never scale above this |
| `AUTOSCALER_MIN_WORKERS` | `0` | Never scale below this |
| `AUTOSCALER_SCALE_DOWN_IDLE_POLLS` | `5` | Consecutive idle polls before scaling down |
| `AUTOSCALER_REPO_DIR` | (required) | Path to this repo, e.g., `/opt/concourse-deploy` |
| `AUTOSCALER_STATE_FILE` | `.autoscaler-state.json` | Persists idle poll counter between runs |
| `AUTOSCALER_DRY_RUN` | `false` | Set to true to preview without applying |

**On the control node**, these are templated into `/etc/concourse-autoscaler.env` during bootstrap.

**From your Mac**, they're read from `.env`.

---

## Troubleshooting Autoscaler

### "Concourse API unreachable"

**Symptom:** `make autoscaler-once` fails with "connection refused" or "timeout".

**Check:**
1. Is Concourse running? `make status`
2. Does your Mac/control node have network access to the web VM? `ping <WEB_VM_IP>`
3. Is the URL correct in `.env`? `cat .env | grep CONCOURSE_URL`

**Fix:** Restart the web VM or update `CONCOURSE_URL` in `.env`.

### "Wrong autoscaler credentials"

**Symptom:** `make autoscaler-once` fails with "Unauthorized" or "401".

**Check:**
```bash
curl -u admin:<PASSWORD> http://<WEB_VM_IP>:8080/api/v1/info
```

**Fix:** Update `CONCOURSE_PASSWORD` in `.env` to match the actual admin password.

### Autoscaler dry-run shows no scaling but builds are pending

**Symptom:** `make autoscaler-dry` shows "Current: 3, Pending: 2, Target: 3, Reason: hold" even though workers are needed.

**Cause:** Already at `AUTOSCALER_MAX_WORKERS`. Worker pool is saturated.

**Fix:** Increase `AUTOSCALER_MAX_WORKERS` in `.env` and re-run.

### Control node autoscaler never fires

**Symptom:** Timer is enabled but `journalctl -u concourse-autoscaler` shows nothing.

**Check:**
1. Is the timer active? `systemctl status concourse-autoscaler.timer`
2. Does the service file exist? `systemctl status concourse-autoscaler.service`
3. Are env vars set? `cat /etc/concourse-autoscaler.env | head`

**Fix:**
```bash
# Manually run once to debug (same invocation the systemd unit uses):
sudo uv --directory /opt/concourse-deploy/autoscaler run concourse-autoscaler --once --verbose

# Then re-enable timer:
sudo systemctl enable --now concourse-autoscaler.timer
sudo journalctl -u concourse-autoscaler -f  # Watch next run
```

### State file lock contention

**Symptom:** Autoscaler logs show "Could not acquire lock; another run in progress".

**Cause:** Two autoscalers running simultaneously (shouldn't happen, but can if you run `make autoscaler-once` on Mac while the control node timer is active).

**Fix:** Don't run `make autoscaler-once` from Mac if the control node autoscaler is active. Pick one runner. If you see this in production, you've violated the state-home rule; restore single control point immediately.

---

## Best Practices

1. **Test first:** Always run `make autoscaler-dry` before `make autoscaler-once` to preview.
2. **Start small:** Set `AUTOSCALER_MAX_WORKERS=3` initially; grow if needed.
3. **Monitor logs:** Keep an eye on `journalctl -u concourse-autoscaler` on the control node or `make autoscaler-once` output on Mac.
4. **One state home:** If running the control node, NEVER apply Terraform from your Mac. If you need to, disable the control node timer, move state back, and resume.
5. **Idle grace period:** The default 5-poll grace period (~5 minutes) prevents thrashing; raise it if your builds are bursty.
6. **Min workers:** Set `AUTOSCALER_MIN_WORKERS=1` if you want at least one elastic worker always active, even when idle.
