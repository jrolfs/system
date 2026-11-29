# Attic binary cache

The `attic-cache` branch prepares Attic on Irulan at
`https://cache.rolfs.dev/`. The service binds to loopback port 8090.
The corresponding branch in rolfs.lan adds Traefik routes for `.dev` and
`.home`. Use `.dev` for Nix clients because its certificate is publicly trusted.

## Status

- Both host configurations evaluate.
- The macOS server and client are available from cache.nixos.org.
- A disposable local instance passed config checking, token-file
  authentication, signed upload, and a download into an empty isolated Nix
  store using the cache's public key. The script and output are under
  `audit/ala/attic/2026-11-29-local-cache-test.{ts,log}`.
- Production is not deployed. Secret creation was blocked by 1Password
  authorization. The idempotent provisioning script is in rolfs.lan at
  `audit/irulan/attic/2026-11-29-create-signing-secret.ts`.
  The signing secret, caches and client tokens still need provisioning.
  No production substituter or trusted key has been installed.

## Provisioning order

1. Store a base64-encoded RSA PKCS1 private key in 1Password as
   `op://Secrets/Attic/jwt secret`. Never put it in a Nix expression or command
   argument. The existing `onepassword.templates` service renders it to a
   root-only environment file on Irulan. Preserve this key: replacing it
   invalidates every token issued by this server.
2. Build and test the Irulan configuration, then deploy it without discarding
   any concurrent VNC changes. The service depends on secret rendering.
3. Deploy the rolfs.lan routes through Komodo's checkout. Confirm
   `cache.rolfs.dev` resolves to Irulan and TLS validates without disabling
   certificate checks.
4. On Irulan, use `sudo atticd-atticadm make-token` to issue a short-lived
   provisioning token with create/configure/push/pull permissions for `system`.
   Keep the token out of logs and argv. Attic supports `token-file` in its
   client configuration.
5. Create `system` with `attic cache create system --public`. Its default
   upstream filter skips paths signed by `cache.nixos.org-1`. Priority 41
   keeps the public cache (priority 40) preferred.
6. Issue upload tokens restricted to push/pull on `system`, with an explicit
   expiry. Store them in 1Password and declare the per-machine destination
   `.config/attic/token` in bootstrap's secret manifest. The shared secret
   activation module can then materialize them. Creating a cache does not
   require making the upload token administrative.
7. Read the public signing key with `attic cache info system`. Declare
   `https://cache.rolfs.dev/system` in the shared Nix substituters and that
   exact key in trusted-public-keys. Do not disable signature checks.
8. Push an existing system with `attic push system /run/current-system`, then
   test a real download using the same isolated-store approach as the local
   test. Check the other Mac can substitute shared package paths.

## System switches

The Mac module adds an `afterSwitch` hook to `nix-switch`. It runs only after
a successful full switch, as the calling user, and starts an asynchronous
upload of the resolved current-system path. Upload failures do not undo a
successful activation. Logs go to `~/Library/Logs/attic-push.log`.

Direct `darwin-rebuild`, `nix-rebuild`, and `nix-switch --home` do not trigger
this hook. Their packages can still be uploaded explicitly with `attic push`.
Nix substitution works independently of the wrapper once daemon settings are
installed. The switch that first installs the new wrapper will not upload
automatically if it was launched by the old wrapper. Push that system manually.

The service's 30-day retention removes unused paths. This is not a hard disk
quota. Monitor `/var/lib/atticd` and free disk space before increasing retention
or adding browser release caches. Configure bounded network timeouts and test
offline behavior before enabling the remote cache on laptops.

Public caches require no download token, but Traefik restricts these routes
to the LAN. They must not contain secrets. Do not expose the routes publicly
without reviewing what was uploaded and the licensing of cached packages.

## Local test

Build `attic-client` and `attic-server` from the system flake's macOS pkgs.
Set `ATTIC_CLIENT_BIN` and `ATTIC_SERVER_BIN` to their `bin` directories, then:

```sh
audit run audit/ala/attic/2026-11-29-local-cache-test.ts
audit run audit/ala/attic/2026-11-29-local-cache-test.ts --apply
```

The test retains its temporary state for inspection and stops its server.
It does not modify the real client config, daemon settings or existing store
paths. Credentials expire after one hour and are never printed.
