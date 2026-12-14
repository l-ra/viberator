# Admin guide

How to administer the viberator pilot: first admin login, roles,
creating users, virtual keys and applications. Operator tasks
(health, backups, restarts) are in [operator-guide.md](operator-guide.md);
end-user instructions in Czech are in [user-guide.md](user-guide.md).
Published at https://docs.vib.xmob.cz/admin/ (ai-platform-admin only),
generated automatically from `docs/` in l-ra/viberator.

## Platform addresses

| Service | URL | Who |
|---|---|---|
| Keycloak (identity) | https://auth.vib.xmob.cz | everyone (login), admins (console) |
| Chat (Open WebUI) | https://chat.vib.xmob.cz | ai-user and up |
| Forgejo (git, issues, CI, registry) | https://git.vib.xmob.cz | ai-user (read), ai-builder (write) |
| Builder agent (OpenCode) | https://builder.vib.xmob.cz | ai-builder, ai-platform-admin |
| Access approval (user requests) | https://access-approval.vib.xmob.cz | public request form, app admins decide |
| Grafana | https://grafana.vib.xmob.cz | ai-platform-admin |
| Rancher (clusters, Fleet) | https://rancher.vib.xmob.cz | platform operators (local admin) |

All user-facing services log in through Keycloak realm `viberator`
with mandatory TOTP MFA. There is no self-registration and no local
password login in the components; local accounts exist only as
break-glass (see below).

## First admin login (bootstrap)

Verified 2026-12-14: realm `viberator` has the groups but **no users
yet**. The first real admin is created manually once; every later
user goes through the access-approval process.

1. Get the Keycloak master-admin password from the host (it is never
   in git or chat):

   ```bash
   ssh lu@viberator-pilot.xmob.cz
   sudo cat /root/keycloak-admin-password
   ```

2. Open https://auth.vib.xmob.cz/admin/ and log in to the **master**
   realm as user `admin` with that password.
3. Switch the realm selector (top left) to **viberator**.
4. Users → Add user: set username and e-mail, Enabled on, **Email
   verified on** (oauth2-proxy rejects unverified e-mail), and add
   required actions **Update Password** and **Configure OTP**.
5. Credentials tab → Set password: a temporary password, Temporary
   **on**. This is handed to the person out of band; there is no SMTP
   in the pilot.
6. Groups tab → join **ai-platform-admin** and
   **app-access-approval-admin**. Add ai-builder/ai-user too if the
   admin will also build/use (admin alone does not imply them in every
   component; Grafana and builder accept ai-platform-admin directly).
7. Log out of the console. The new admin opens e.g.
   https://chat.vib.xmob.cz, logs in with username + temporary
   password, sets a permanent password (policy: 12+ chars with digit,
   upper and lower case) and enrols TOTP by scanning the QR code with
   an authenticator app. MFA is mandatory for everyone, no exceptions.

From then on this admin approves further users in access-approval
(next section) and should not use the master-admin console for daily
work. Keep the master password as break-glass only.

Equivalent scripted path (same result), run on the host as root:

```bash
P=$(cat /root/keycloak-admin-password)
kcadm() { k3s kubectl -n identity exec deploy/keycloak -- /opt/keycloak/bin/kcadm.sh "$@"; }
kcadm config credentials --server http://localhost:8080 --realm master --user admin --password "$P"
kcadm create users -r viberator -s username=<name> -s email=<email> -s enabled=true \
  -s 'requiredActions=["UPDATE_PASSWORD","CONFIGURE_TOTP"]'
kcadm set-password -r viberator --username <name> --new-password '<temporary>' --temporary
# join groups: get user id and group ids, then
kcadm update users/<user-id>/groups/<group-id> -r viberator -s realm=viberator -s userId=<user-id> -s groupId=<group-id> -n
```

## Roles and groups

Groups live in Keycloak and travel in the OIDC `groups` claim;
components enforce them server-side.

| Group | Can do |
|---|---|
| `ai-platform-admin` | Platform admin: Grafana, builder, chat admin role, approves via app group below. Does not by itself grant Keycloak/Rancher console admin. |
| `ai-builder` | Use the builder agent, write access to Forgejo org `ai-platform` (app repos), per-user gateway key 2M tokens/day. |
| `ai-user` | Chat, read access to Forgejo org, published apps they are granted, per-user gateway key 500k tokens/day. |
| `app-<name>-user` | Use the published application `<name>`. |
| `app-<name>-admin` | Administer application `<name>` (for access-approval: decide requests). |

A user with no group gets nothing: chat role `pending` with no
models, builder and Grafana deny, app admin APIs return 403
(verified in the #15 acceptance tests).

## Creating users (access approval)

Normal path, no console work:

1. The person opens https://access-approval.vib.xmob.cz and submits
   a request: name, e-mail, requested role (`ai-user` or
   `ai-builder` only — admin roles are never granted by the app),
   reason. The form is public; a request alone creates no account.
2. An admin in group `app-access-approval-admin` opens the app,
   reviews pending requests and approves or rejects. On approve the
   admin can set validity (`validDays`/expiry).
3. Approval provisions automatically and idempotently:
   - Keycloak account (existing account by e-mail is reused and
     re-enabled) with temporary password and required actions
     UPDATE_PASSWORD + CONFIGURE_TOTP, groups ai-user, or
     ai-builder + ai-user;
   - per-user agentgateway virtual key `user-<username>` with a
     daily token budget (ai-user 500k, ai-builder 2M, blocked when
     exceeded);
   - Forgejo account pre-created and linked to the Keycloak identity,
     org `ai-platform` team membership (users read, builders write).
4. **The temporary password and the gateway key are shown to the
   approving admin exactly once and never stored.** There is no SMTP
   in the pilot: deliver them to the user out of band (in person,
   password manager share). The user logs in, changes the password
   and enrols TOTP as in the bootstrap steps.
5. Reject creates nothing. Revoke (admin action on the request) and
   expiry (swept every minute) deprovision: gateway key deleted,
   Forgejo team membership removed, Keycloak groups removed and the
   account disabled (not deleted, for audit). Every step is in the
   app audit log (admin UI / `GET /api/audit`).

Granting `ai-platform-admin` or an `app-<name>-admin` group is a
manual Keycloak console action by an existing admin (Users → Groups),
deliberately outside the app.

## Virtual keys and LLM limits

- Users normally never see keys: chat uses the shared `chat` key
  (2M tokens/day), the builder the `builder` key (5M/day); per-user
  keys from provisioning are for API/agent use by that user.
- Keys live in agentgateway (strict mode, unknown or missing key =
  401). File keys `chat`/`builder` are in `/root/gateway-*-key` on
  the host; per-user keys are issued through the key-admin sidecar
  (only reachable from the access-approval pod, budget capped at
  5M tokens/day). Do not expose the gateway admin API (loopback
  15000, unauthenticated by design) anywhere.
- Model names come from the upstream account catalog (verified:
  `gpt-6-sol`, `gpt-5.6-sol`); an unknown name returns
  `model_not_found`. LLM logging is metadata-level by default;
  detailed prompt logging only when consciously enabled per key.
- The upstream is a shared ChatGPT subscription behind CLIProxyAPI:
  a terms/rate-limit risk accepted for the pilot. Fallback is a
  standard OpenAI API key by configuration change only.

## Applications

- New app: `platform/bootstrap/14-provision-app.sh <name>` creates
  the per-app database role/db, S3 bucket with per-app identity,
  Keycloak client + `app-<name>-user/admin` groups, Forgejo repo in
  org `ai-platform`, OpenBao secret bundle + ExternalSecret.
  `18-registry-pull.sh` maintains the read-only registry pull token.
- Publishing: PR in Forgejo → CI in the sandbox (template-rule
  checks, build, Trivy) → merge → release signing (cosign) → image in
  the Forgejo registry → Fleet deploys by digest. Kyverno admission
  in apps/preview accepts only signed images by digest from the
  platform registry. Deploy/refresh with
  `platform/bootstrap/15-deploy-app.sh`.
- Grant app access by adding users to `app-<name>-user` (or `-admin`)
  in Keycloak. Apps check groups from the token, not just login.
- Rollback is a git revert of the Fleet bundle values (image digest).

## Manual Keycloak interventions

- Disable a user immediately: Users → user → Enabled off. Sessions
  end at token expiry; also revoke in access-approval to delete the
  gateway key and Forgejo membership.
- Reset password / TOTP: Credentials tab → reset; add required
  actions UPDATE_PASSWORD / CONFIGURE_TOTP. Deliver the temporary
  password out of band.
- Do not enable self-registration, do not add local accounts in
  components, do not widen the `access-provisioner` service account
  (realm-management manage-users/view-users/query-users/query-groups
  only). Note its residual risk: manage-users could assign any group;
  the app only assigns the validated request roles.

## Break-glass accounts (host only)

Passwords live only on the host in `/root/*-password` (0600), never
in git: Keycloak master admin, Forgejo `platform-admin`, Grafana
local admin, Open WebUI admin, Rancher admin
(`/root/.rancher-bootstrap-password`). Use them only when OIDC login
is broken, then fix the cause. Component secrets for apps live in
OpenBao (`kv/apps/<name>`, `kv/platform/...`) and sync via External
Secrets.

## When something is wrong

- User cannot log in: check the account is enabled, has a group, and
  completed password+TOTP enrollment; check Keycloak pod health
  (operator guide).
- Chat shows no models: user has no group (pending role) or the
  shared chat budget is exhausted for the day.
- Builder returns 403: user is not in ai-builder/ai-platform-admin.
- Approvals do not provision: check access-approval pod logs and the
  audit log; provisioning APIs are reachable only from that pod by
  NetworkPolicy.
