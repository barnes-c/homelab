# homelab

Talos Linux cluster on Raspberry Pi hardware. Provisioning steps: `README.md`.

## Ownership

OpenTofu (`cluster/tofu/`) owns the cluster, Cilium and `apps-root`. It installs ArgoCD once;
after that `apps/infrastructure/argocd.yaml` manages it (`helm_release.argocd` ignores value and
version changes). ArgoCD owns everything else. Nothing is owned by both.

- `apps/{infrastructure,workloads}/` — ArgoCD `Application`s; `apps/projects/` — `AppProject`s.
  `apps-root` watches `apps/` recursively.
- `manifests/{infrastructure,workloads}/<app>/` — what those Applications point at.

## Talos images

Both build paths must carry the same extensions (`iscsi-tools` for Longhorn, `util-linux-tools`);
Talos cannot add extensions after provisioning.

- **All nodes** — Image Factory. `cluster/tofu/schematics/*.yaml`, picked per node by name in
  `var.nodes`. `tf output disk_images` gives SD image URLs. A schematic change only changes
  `machine.install.image`; the node picks it up at its next `talosctl upgrade`.
- **Pi 5 fallback** — local imager build (`cluster/Makefile`: `gmake pi5-image pi5-installer`) with a
  custom kernel for the RP1 PWM fan driver, kept until the software-PWM fan in `schematics/pi5.yaml`
  has proven itself (barnes-c/homelab-issues#8). Built from
  `~/Code/siderolabs/talos` and the kernel from `~/Code/siderolabs/pkgs` (branch
  `feat/pwm-rp1-fan-*`). Profiles pin extension images by tag.

`images/talos-pi5.raw.xz` is for the initial SD flash only; `ghcr.io/barnes-c/talos/installer:<tag>`
is for `machine.install.image` and every upgrade.

Gotchas:

- Pi 5 images (installer, installer-base, imager, kernel) live on `ghcr.io/barnes-c/talos/`.
  Nodes pull anonymously, so flip each new package to public in package settings.
- `profiles/*.yaml` are generated from `.tmpl` via `envsubst`. Edit the template.
- Build the SD image *before* resetting a node: `--wipe-mode system-disk` erases the bootloader.
- `check-clean` refuses a dirty `TALOS_SRC` (untracked files are fine).
- Imager build needs real docker + buildx (`/opt/homebrew/bin/docker`); run/push use podman and
  crane. ghcr login needs a classic PAT with `write:packages`, always passed via
  `--password-stdin` — otherwise crane writes an empty password and pushes fail with `DENIED`.
- `INSTALLER_ARCH=targetarch` is required (`all` pulls the amd64 kernel).
- Kernel build needs ≥ 45 GB free in the podman VM (`podman machine ssh -- df -h /`); it fails
  only at the final copy after ~40 min. Prune BuildKit cache via `buildx_buildkit_local0 buildctl`.
- Upgrade the Pi 5 with `talosctl upgrade --reboot-mode powercycle`; kexec hangs it
  (barnes-c/homelab-issues#47).

## OpenTofu state

State lives in the private gitlab.com project,
GitLab-managed state named `homelab`, encrypted client-side with OpenTofu state encryption
(`aes_gcm`, pbkdf2 key) before upload. GitLab only stores ciphertext. Plan files are encrypted
the same way.

`backend "http"` holds only the GitLab lock settings: the address and credentials come from
the environment, so the public repo carries neither. A `tofu()` wrapper in the dotfiles
(`~/Code/dotfiles/aliases`) sets them from the macOS Keychain, only when run inside
`cluster/tofu`; `tf` stays an alias for `tofu`. The password manager is the source of truth for
both secrets (Keychain items `homelab-tofu-gitlab-token`, `homelab-tofu-state-passphrase`).

- **Lose the passphrase and the state is unreadable**, and with it the cluster CAs.
- The GitLab token is a fine-grained personal access token limited to the state project:
  Terraform State **Read**, **Create** and **Lock**, no Delete. It expires yearly; rotate it in
  the password manager and the Keychain (`security add-generic-password -U …`).
- Pass the token only through the environment. `-backend-config` caches it in
  `.terraform/terraform.tfstate`.
- CI runs `tofu init -backend=false`, so it needs neither secret.
- A stuck lock: `tf force-unlock <id>`, or delete it under Operate → Terraform states.

## Conventions

- **Sync waves**: -3 AppProjects; -2 storage/CSR (longhorn, snapshot-controller,
  kubelet-csr-approver); -1 platform (cert-manager, external-secrets, sealed-secrets, gateway,
  policies); 0 other infrastructure; 1 workloads and anything needing storage.
- **Finalizers**: every app gets `resources-finalizer.argocd.argoproj.io`, except `argocd`,
  `longhorn`, `cert-manager`, `external-secrets`, `sealed-secrets`, `gateway`.
- **StorageClasses** (all `Retain`): `longhorn` (default), 2 replicas on pi5-cp-01 and the CM5s, for
  app state; `longhorn-large`, 2 replicas on pi5-cp-01 and pi4-wk-01, for data too big for the
  CM5s; `longhorn-bulk`, 1 replica on pi5-cp-01, for data that can be downloaded again. Caches use
  an `emptyDir`.
- **Helm values** live in `manifests/<group>/<app>/values.yaml` via a `$values` source (multi-chart
  apps: `<app>/<chart>/values.yaml`). If the app also syncs that directory, add
  `directory.exclude: values.yaml`.
- **HTTPRoutes** live beside their app (`<app>-route.yaml`), not in `gateway/`.
- **Gateways**: `public` (`192.168.1.201`, internet-facing) and `private` (`192.168.1.202`,
  LAN-only), both in namespace `gateway`. Admin surfaces attach to `private`.
- **ServiceAccount tokens**: only ServiceAccounts in `service-account-token-allowlist`
  (`policies/no-service-account-token.yaml`) may give their pods a token. A new app that calls the
  Kubernetes API needs an entry there, `<namespace>.<serviceaccount>: <why>`.
- **Secrets** are sealed by `scripts/create-secrets.sh`; SealedSecrets are namespace-scoped, so a
  value used in two namespaces is sealed twice.
- **DNS is Porkbun** (ACME DNS-01 webhook + ddns CronJob), not Cloudflare.
- **`gmake`, not `make`** — the Makefile needs GNU Make 4+.

## Agent access (read-only, LAN-only)

- **Kubernetes** — ServiceAccount `agent-access/agent` (`view` + `agent-readonly`; no Secrets,
  exec or writes — keep it that way). The environment already points kubectl at it: run plain
  `kubectl`, unsandboxed. To rotate the kubeconfig (admin needed), rebuild
  `~/.config/homelab/agent.kubeconfig` from Secret `agent-access/agent-token` (`ca.crt`, `token`),
  server `https://192.168.1.10:6443`; deleting the Secret revokes the old token.
- **Talos** — `os:reader` client cert pinned by `TALOSCONFIG` in user settings. Never override it
  or read `~/.talos`. Certs can't be revoked, so keep the TTL short:
  `talosctl config new --roles os:reader --crt-ttl 720h ~/.config/homelab/agent.talosconfig`.
- **Grafana** — `grafana` MCP server (`.mcp.json`), service account `agent` (Editor), token from
  `GRAFANA_SERVICE_ACCOUNT_TOKEN` in the environment, never in this repo. Dashboards in git are
  the source of truth: hand-built ones in `barnes-c/dashboard-as-code`, gnetId ones in
  `values.yaml`. UI edits to provisioned dashboards are lost on restart. Only read alert rules and
  silences through it, never change them: the rules live in
  `manifests/infrastructure/monitoring/grafana/alerting/`.

## Skills

Repeatable agent tasks live in `.agents/skills/<name>/SKILL.md`. Claude Code only reads `.claude/skills`,
which is a symlink to it. Cloud runs have no LAN access and only reach the GitHub API of attached repos,
over REST.

- `renovate-review`: what the upgrades of the last week mean for this repo. Prints a report; with
  `publish` it opens an issue in `barnes-c/homelab-issues`. Works in cloud runs.
- `cluster-review`: problems in the cluster in the last 24 hours. Files or updates one issue per
  problem; `dry-run` only prints them. Needs the LAN.

With `fix`, both also open PRs for findings they are sure about, on the workstation only.

## Agent pull requests

- **Never merge a PR or turn on auto-merge**: a merge to `master` deploys through Argo CD.
- One app per PR, on its own branch and worktree from the current `master`. Check the open PRs first,
  so the same fix isn't proposed twice.
- This repo is public. Leave security impact, log lines and cluster state out of the PR and commit
  message; put them in the issue and link it.
- Run `yamllint -c .github/.yamllint.yaml` on changed YAML before committing. Afterwards, wait for the
  PR checks and read the Argo CD diff preview.
- Commits are signed, so run `git commit` outside the sandbox. Pushing works inside it.

## Decision context

Conclusion in the code, reasoning in the issue. Issues live in the **private**
`barnes-c/homelab-issues` (this repo is public); check `gh issue list -R barnes-c/homelab-issues`
at the start of a task.

- Invariant ("can't work because…") → one-line comment stating the fact, plus `See #N`.
- Temporal ("disabled until…") or anything closable → issue, with a one-line pointer comment.
- Dead or commented-out config → issue only; delete it from the file.

Comment on the issue as work proceeds. Comments are append-only: when something turns out wrong,
add a comment saying what changed and why — don't edit earlier comments. The body may hold
current state.

PR and issue numbers overlap across the two repos, so never write a bare `#N` in chat replies:
link it, `[#386](https://github.com/barnes-c/homelab/pull/386)` or
`[#92](https://github.com/barnes-c/homelab-issues/issues/92)`. On GitHub (comments, commit
messages) use `barnes-c/homelab-issues#N`, which GitHub links itself.
