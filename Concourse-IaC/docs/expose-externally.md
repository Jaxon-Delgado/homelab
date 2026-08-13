# Exposing Concourse Externally

By default, Concourse is LAN-only: the web UI listens on `:8080` without HTTPS, and local user authentication is the only option. This guide flips that to external access with GitHub OAuth and Let's Encrypt HTTPS.

> ⚠️ **DO NOT EXPOSE CONCOURSE BEFORE COMPLETING THIS GUIDE.** An unprotected Concourse instance with local auth only is unsafe on the public internet. You must configure GitHub OAuth before opening port 443 to external traffic.

---

## Prerequisites

- A public domain you control (e.g., `ci.example.com`)
- NPMPlus (or similar reverse proxy) already deployed in your homelab
- A GitHub organization or personal account for OAuth
- ~15 minutes

---

## Step 1: Create a GitHub OAuth Application

1. Go to GitHub → Settings → Developer settings → OAuth Apps → **New OAuth App**
2. Fill in:
   - **Application name:** `concourse-ci` (or your name)
   - **Homepage URL:** `https://ci.example.com` (your domain)
   - **Authorization callback URL:** `https://ci.example.com/sky/issuer/callback` (exact)
3. Save and note the **Client ID** and **Client Secret** (keep the secret safe)

---

## Step 2: Enable GitHub OAuth in Concourse

Edit `ansible/group_vars/all.yml`:

```yaml
concourse_github_client_id: "YOUR_CLIENT_ID"
concourse_github_client_secret: "YOUR_CLIENT_SECRET"
concourse_main_team_github_user: "YOUR_GITHUB_USERNAME"
```

All three are required together — `concourse_main_team_github_user` is the GitHub account granted access to the `main` team; without it nobody can log in via OAuth.

Also, update `concourse_external_url` to your domain:

```yaml
concourse_external_url: "https://ci.example.com"
```

> **Note:** The `ansible/roles/concourse_web/templates/web.env.j2` template renders the `CONCOURSE_GITHUB_*` lines automatically once `concourse_github_client_id` is defined in your `all.yml` — no template editing needed. Verify after provisioning with: `ssh ubuntu@<WEB_VM_IP> sudo grep GITHUB /usr/local/concourse/web.env`

---

## Step 3: Re-provision Concourse

From your Mac:

```bash
make provision
```

This restarts the web ATC with GitHub OAuth enabled. The web UI will now redirect unauthenticated requests to GitHub's login.

---

## Step 4: Configure NPMPlus Reverse Proxy

In your NPMPlus dashboard, add a new proxy host:

- **Domain Names:** `ci.example.com`
- **Scheme:** `http` (NPMPlus → Concourse on LAN)
- **Forward Hostname / IP:** `<WEB_VM_IP>` (the internal LAN IP of the web VM)
- **Forward Port:** `8080`
- **Websockets Support:** ON (required for Concourse live builds)
- **Cache Assets:** OFF (let Concourse handle caching)
- **Block Common Exploits:** ON (optional but recommended)
- **SSL:** Let's Encrypt

Then click **Save**. NPMPlus will provision a Let's Encrypt certificate and immediately start proxying traffic. It may take a few seconds for the cert to be ready.

---

## Step 5: Verify External Access

From outside your LAN (or using a VPN exit node):

```bash
curl -s https://ci.example.com/api/v1/info | jq '.external_url'
```

Should return `https://ci.example.com`.

Then open https://ci.example.com in a browser. You'll be redirected to GitHub to login; after authenticating, you'll be redirected back to Concourse.

---

## Managing Access

### Add or remove users

GitHub OAuth grants access to any user in your organization (or personal account, if using personal GitHub). To restrict:

1. Manage organization membership on GitHub
2. Or, update `CONCOURSE_MAIN_TEAM_GITHUB_USER` in `ansible/group_vars/all.yml` to a specific user

Then `make provision`.

### Emergency access (local admin)

The local `admin` user is still configured and active. If GitHub is unavailable, you can still login locally:

```bash
fly -t local login -c https://ci.example.com -u admin -p <ADMIN_PASSWORD>
```

**Keep your local admin password safe.** This is your break-glass access if GitHub authentication fails.

---

## Troubleshooting External Exposure

### NPMPlus can't reach Concourse

**Symptom:** NPMPlus shows "502 Bad Gateway" or "connection refused".

**Check:**
1. From NPMPlus host, can it reach the web VM?
   ```bash
   curl -v http://<WEB_VM_IP>:8080/api/v1/info
   ```
2. Firewall: web VM port 8080 must accept traffic from NPMPlus.

**Fix:** Update the forward IP/port in NPMPlus or adjust Proxmox firewall rules.

### Let's Encrypt certificate fails

**Symptom:** NPMPlus shows "SSL cert provisioning failed"; browser warns about untrusted cert.

**Cause:** DNS not resolving or port 80/443 blocked from the internet.

**Check:**
1. Does your domain resolve externally?
   ```bash
   dig ci.example.com
   nslookup ci.example.com
   ```
2. Can LetsEncrypt reach port 80 on your public IP?
   ```bash
   curl -v http://ci.example.com/.well-known/acme-challenge/test
   ```

**Fix:**
- Ensure DNS points to your NPMPlus/router public IP
- Port forward 80 and 443 on your router to NPMPlus
- Wait a few minutes and retry cert provisioning in NPMPlus

### GitHub OAuth redirects to wrong URL

**Symptom:** After clicking "Authorize with GitHub", you're redirected to `http://localhost:8080` or a wrong domain.

**Cause:** `concourse_external_url` in `ansible/group_vars/all.yml` doesn't match the domain.

**Fix:**
1. Verify the external URL setting:
   ```bash
   curl -s https://ci.example.com/api/v1/info | jq '.external_url'
   ```
2. If wrong, update `ansible/group_vars/all.yml` and `make provision`

### GitHub OAuth login loops

**Symptom:** You click "Authorize" and are sent back to GitHub login; endless loop.

**Cause:** GitHub OAuth app callback URL mismatch or Client ID/Secret wrong.

**Check:**
1. Verify the OAuth app on GitHub has callback URL: `https://ci.example.com/sky/issuer/callback`
2. Verify Client ID/Secret in `ansible/group_vars/all.yml` match GitHub exactly

**Fix:**
- Update GitHub OAuth app settings or re-copy Client ID/Secret to group_vars
- `make provision`

---

## Rolling Back to LAN-Only

If you want to close external access again:

1. Edit `ansible/group_vars/all.yml`:
   ```yaml
   concourse_external_url: "http://{{ hostvars[groups['web'][0]].ansible_host | default(groups['web'][0]) }}:8080"
   # concourse_github_client_id: ...  (comment out)
   # concourse_github_client_secret: ...  (comment out)
   ```

2. `make provision` to restart with local auth only

3. In NPMPlus, disable or delete the proxy host

---

## Security Best Practices

- Keep your GitHub OAuth client secret safe; don't commit it to version control
- Use a strong, unique `concourse_admin_password` as your break-glass
- Regularly audit GitHub organization members if using GitHub OAuth
- Consider using GitHub personal access tokens (if Concourse supports them in future) for better audit trails
- Monitor Concourse logs for authentication failures: `journalctl -u concourse-web | grep -i auth`
