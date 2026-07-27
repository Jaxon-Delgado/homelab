# Runbook — Day-2 Operations

Once your Concourse cluster is deployed and running, this guide covers common operational tasks.

## Scaling Workers

The elastic worker pool is scaled via Terraform and can be grown or shrunk at any time. The static worker is always on.

### Scale up

To run more concurrent builds, add elastic workers:

```bash
make scale WORKERS=5
```

This writes `terraform/worker_count.auto.tfvars` (with `worker_count = 5`), applies Terraform, and provisions the new worker LXCs. Monitor the web UI → Workers to watch them register.

### Scale down

To reduce costs, remove elastic workers:

```bash
make scale WORKERS=2
```

This lands the workers gracefully (sends `SIGUSR2` via systemd), tears down the VMs, and prunes them from the database.

**Note:** Workers drain builds already in progress; the scale-down waits for them to finish before powering off.

### Check current state

```bash
make status
```

Shows current web/worker IPs and a health check from the Concourse API.

---

## Upgrading Concourse

When a new Concourse release arrives, upgrading is straightforward.

1. **Edit** `ansible/group_vars/all.yml`:
   ```yaml
   concourse_version: "8.3.0"  # Bump the version
   ```

2. **Provision** (Ansible only):
   ```bash
   make provision
   ```

   This role skips the download if the version is already on disk, so re-running is safe. Concourse systemd services restart automatically.

**Drain during upgrade:** Workers receive `SIGUSR2` on systemd stop, flushing in-flight work. The ATC waits for workers to land before fully restarting.

---

## Postgres Backups

Postgres runs on the web VM. The simplest backup is a `pg_dump` to disk:

```bash
ssh ubuntu@<WEB_VM_IP>
pg_dump -U concourse concourse_db > /tmp/concourse_db_$(date +%s).sql
exit
scp ubuntu@<WEB_VM_IP>:/tmp/concourse_db_*.sql ./backups/
```

**Suggested improvement (future):** set up a systemd timer on the web VM to run `pg_dump` to an NFS mount or external store daily.

**Restore from backup:**

```bash
scp ./backups/concourse_db_*.sql ubuntu@<WEB_VM_IP>:/tmp/
ssh ubuntu@<WEB_VM_IP>
dropdb -U postgres concourse_db
createdb -U postgres concourse_db
psql -U postgres concourse_db < /tmp/concourse_db_*.sql
exit
```

Then `make provision` to restart the web ATC.

---

## Key Rotation

Concourse uses three asymmetric keypairs:
- `session_signing_key` — ATC signs web session tokens
- `tsa_host_key` — ATC's TSA (registration service) identity
- `worker_key` — Workers prove identity to TSA

To rotate keys:

1. SSH to the web VM:
   ```bash
   ssh ubuntu@<WEB_VM_IP>
   sudo su -
   ```

2. Delete the existing keys:
   ```bash
   rm /usr/local/concourse/keys/session_signing_key
   rm /usr/local/concourse/keys/tsa_host_key
   rm /usr/local/concourse/keys/worker_key*
   ```

3. Re-run Ansible provisioning (the key role regenerates them idempotently):
   ```bash
   # From your Mac
   make provision
   ```

   This will:
   - Regenerate all three keys on the web VM
   - Push new `worker_key` and `tsa_host_key.pub` to all workers
   - Restart services

4. Workers re-authenticate on restart; no manual intervention needed.

**Caution:** Any API clients (fly, autoscaler, CI tools) that cached the old TSA host key will see a mismatch. If using the autoscaler, it pulls the key from the Concourse API each run, so no issue there. For manual `fly` clients, clear the cached target:

```bash
fly -t local logout
fly -t local login -c http://<WEB_VM_IP>:8080 -u admin -p <PASSWORD>
```

---

## Viewing Logs

Each Concourse component runs as a systemd service on its host.

### Web ATC + TSA

On the web VM:

```bash
ssh ubuntu@<WEB_VM_IP>
journalctl -u concourse-web -f     # Follow live
journalctl -u concourse-web -n 50  # Last 50 lines
journalctl -u concourse-web --since "1 hour ago"
```

### Worker

On a worker LXC (workers are reached as root; web is reached as ubuntu):

```bash
ssh root@<WORKER_IP>
journalctl -u concourse-worker -f
journalctl -u concourse-worker -n 50
```

### Combining output

To see both at once from your Mac:

```bash
# Terminal 1
ssh ubuntu@<WEB_VM_IP> journalctl -u concourse-web -f

# Terminal 2
ssh root@<WORKER_IP> journalctl -u concourse-worker -f
```

---

## Troubleshooting

### Worker can't reach TSA (registration fails)

**Symptom:** Worker logs show connection refused; worker never transitions from "stalled" to "active".

**Cause:** Network path broken or incorrect TSA address.

**Check:**
1. Verify the worker's TSA address in its environment:
   ```bash
   ssh root@<WORKER_IP>
   cat /usr/local/concourse/worker.env
   ```
   Should show `CONCOURSE_TSA_HOST=<WEB_VM_IP>:2222` (or hostname resolving to web IP).

2. Firewall: worker LXC must reach port 2222 on the web VM.
   ```bash
   ssh root@<WORKER_IP>
   curl -v telnet://<WEB_VM_IP>:2222
   ```

3. On the web VM, confirm TSA is listening:
   ```bash
   ssh ubuntu@<WEB_VM_IP>
   sudo netstat -tlnp | grep 2222
   ```

**Fix:** Re-run `make provision` to update the TSA host address and restart workers.

### Web ATC can't connect to Postgres

**Symptom:** Web logs show "psql: FATAL" or "password authentication failed"; ATC will not start.

**Cause:** Postgres credentials wrong, `pg_hba.conf` rule missing, or network route blocked.

**Check:**
1. Verify credentials in the ATC environment:
   ```bash
   ssh ubuntu@<WEB_VM_IP>
   sudo grep POSTGRES /usr/local/concourse/web.env
   ```

2. Check Postgres auth config:
   ```bash
   ssh ubuntu@<WEB_VM_IP>
   sudo -u postgres psql -c "SELECT * FROM pg_user WHERE usename='concourse';"
   ```

3. Test connection manually:
   ```bash
   ssh ubuntu@<WEB_VM_IP>
   psql -h 127.0.0.1 -U concourse -d concourse_db -c "SELECT 1;"
   ```

**Fix:** 
- If password is wrong, update `ansible/group_vars/all.yml` and run `make provision`.
- If `pg_hba.conf` is wrong, check that `concourse_db_allowed_cidr` in group_vars matches your subnet (e.g., `10.0.0.0/24`).

### Web UI shows wrong external URLs

**Symptom:** Web UI links point to `http://localhost:8080` or wrong IP/domain; flyctl can't reach the UI.

**Cause:** `CONCOURSE_EXTERNAL_URL` mismatch.

**Check:**

From your Mac:

```bash
curl -s http://<WEB_VM_IP>:8080/api/v1/info | jq '.external_url'
```

Should be `http://<WEB_VM_IP>:8080` (LAN-only) or your domain (if exposed externally).

**Fix:**
- For LAN-only: set `concourse_external_url` in `ansible/group_vars/all.yml` to the web VM's actual LAN IP.
- For external: see `docs/expose-externally.md`.

Then `make provision` to restart.

### Worker rebuild and SSH host key changes

**When:** After any `make scale` or rebuild operation on a worker LXC.

**Note:** Worker LXCs present new SSH host keys on each rebuild. Ansible and the autoscaler are immune — the generated inventory's `[workers:vars]` disables known-hosts persistence for workers (they're cattle). Your own manual `ssh root@<worker-ip>` sessions still cache keys, so clear stale ones with:

```bash
ssh-keygen -R <worker-ip>
```

Also remember: **workers are reached as `root`** (no ubuntu user on LXCs), while **web is reached as `ubuntu`** (cloud-init user on the VM).

### Worker container/runtime failures

**Symptom:** Builds fail with "container not found" or "rootfs not mounted"; logs show containerd or overlay driver errors.

**Cause:** containerd runtime misconfiguration (rare in this setup).

**Check:**

On the affected worker LXC:

```bash
ssh root@<WORKER_IP>
ctr version
ctr image list | head
journalctl -u concourse-worker -n 100 | grep -i "container\|overlay\|runtime"
```

**Fix:**
- If containerd is not running: `systemctl restart containerd`
- If overlay driver is not loaded: `modprobe overlay`
- Re-run `make provision` to reinstall the worker role from scratch.

### Autoscaler in dry-run shows wrong actions

**Symptom:** `make autoscaler-dry` shows scaling up/down unexpectedly, or no action despite pending builds.

**Cause:** Autoscaler policy may be clipping to `AUTOSCALER_MAX_WORKERS` or `AUTOSCALER_MIN_WORKERS`.

**Check:**

```bash
make autoscaler-dry
```

Look for the reason in the output: `pending_builds=5, target=3, reason="clamped to max"` means the pool is full.

**Fix:**
- Increase `AUTOSCALER_MAX_WORKERS` in `.env`
- Or check if builds are actually pending: `fly -t local builds | grep pending`

See `docs/autoscaler.md` for full policy details.

---

## Regular Maintenance

### Weekly
- Check cluster health: `make status`
- Scan worker logs for errors: `journalctl -u concourse-worker --since "1 week ago" | grep -i error`

### Monthly
- Backup Postgres: `ssh ubuntu@<WEB_VM_IP> pg_dump ...` (see Backups above)
- Review disk usage: `df -h` on each VM
- Check Concourse logs for deprecation warnings: `journalctl -u concourse-web --since "1 month ago" | grep -i deprecat`

### Before major version upgrades
- Test in dev/staging first
- Backup Postgres
- Read release notes at https://concourse-ci.org/release-notes.html
