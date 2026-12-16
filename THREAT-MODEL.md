# Threat model: homelab
<!-- threat-model-format: 1 -->

## System
GitOps repository for a single-owner Talos Linux Kubernetes cluster on Raspberry Pi hardware.
OpenTofu (`cluster/tofu/`) bootstraps Talos, Cilium and ArgoCD; ArgoCD then syncs everything under
`apps/` and `manifests/` from `master` with automated prune and self-heal. A home router forwards
80/443 to the `public` Gateway and one port to Headscale; the `private` Gateway is LAN-only.
Single tenant: the owner plus invited Authentik users (assumed). Nothing here ships as a product;
`.github/` (CI, Renovate, Trivy) and `scripts/` are owner tooling, `cluster/Makefile` builds images.

## Principals
- P1 Internet client: anonymous remote party. Controls: HTTP(S) requests to the `public` Gateway
  listeners and the Headscale control port. Trusted for: nothing.
- P2 Pull-request author: anyone who opens a PR on the public repo. Controls: PR contents, which CI
  renders and validates. Trusted for: nothing until the owner merges.
- P3 Upstream supply chain: Helm chart repos, image registries, GitHub Actions, the external Renovate
  preset. Controls: content at the versions and digests pinned in the repo. Trusted for: that pinned
  content only (assumed).
- P4 Renovate bot: opens dependency PRs and may automerge them (automerge comes from the external
  preset, not this repo (assumed)). Controls: version and digest bumps. Trusted for: bumps only.
- P5 SSO user: an invited Authentik account. Controls: logins, and requests to the apps that its
  groups are bound to. Trusted for: those apps only.
- P6 Workload pod: code in any container, assumed compromisable. Controls: its network traffic and
  any ServiceAccount token it has. Trusted for: its own namespace.
- P7 LAN or VPN host: device on the home network or the router's WireGuard VPN. Controls: traffic
  to the `private` Gateway, LAN DNS, and node ports. Trusted for: reaching LAN-only UIs, which still
  authenticate; not trusted with admin rights by default (assumed).
- P8 Read-only agent: ServiceAccount `agent-access/agent` and an `os:reader` Talos cert. Controls:
  read API calls. Trusted for: reads that exclude Secrets, exec and writes.
- P9 Owner: merges to `master` (only merger (assumed)), runs `tofu apply` and `kubeseal`, Authentik
  superuser. Trusted for: everything.

## Assets
- A1 Cluster control: ArgoCD admin, Kubernetes admin, Talos admin; any one gives full control.
- A2 Authentik superuser and IdP signing keys: grants ArgoCD, and so the cluster.
- A3 Personal data: Immich photo library, blog comments and analytics, Garmin data, media library.
- A4 Secrets: Sealed Secrets controller key, Porkbun API key (DNS, and so TLS issuance), WireGuard
  keys, OIDC client secrets, SMTP credentials, OpenTofu state passphrase (holds the cluster CAs).
- A5 Tailnet membership via Headscale: network reach to users' devices.
- A6 Privacy of media traffic: torrent and indexer traffic must leave only through the VPN tunnel.
- A7 Availability of the public sites and the IdP.

## Wanted
- W1 An internet client reaches a backend on the `public` Gateway without passing the CrowdSec
  filter, or reaches any admin or LAN-only UI from the internet. Where: S1, S3. Why: P1 is the
  least-trusted principal (assumed).
- W2 A bypass of Authentik: the LAN-only rule for superusers, WebAuthn MFA, group bindings, or a
  blocked API path, including through spoofed client IP or path encoding. Where: S2, S3, S4.
  Why: Authentik admin equals cluster admin (assumed).
- W3 A path by which anyone other than the owner gets config synced into the cluster, or an
  Application escapes its AppProject (other namespaces, cluster-scoped kinds, other repos).
  Where: S5, S9. Why: merging to `master` is cluster control (assumed).
- W4 Secret exposure: plaintext in git, CI logs or access logs, or a cross-namespace Secret read.
  Where: S6, S2, S1. Why: A4 (assumed).
- W5 A compromised pod leaves its namespace: network-policy gaps, unexpected SA tokens, privileged
  pods outside the namespaces that need them, RBAC that grants writes. Where: S8, S1, S3.
  Why: P6 (assumed).
- W6 Talos or Kubernetes APIs reachable from outside LAN and VPN, or OpenTofu state readable.
  Where: S7. Why: A1 (assumed).
- W7 Headscale registration by a user outside its group, or access to another user's devices.
  Where: S4. Why: A5 (assumed).
- W8 Media or DNS-resolver traffic leaving outside the WireGuard tunnel. Where: S3, S10.
  Why: A6 (assumed).

## Not wanted

## Validation
- V1 A finding names the principal, the request or commit it sends, and the full chain in the
  manifests: Gateway listener, HTTPRoute rule and filters, Service, pod; or Application, AppProject,
  resource. A finding that depends on a deployment fact marked `(assumed)` says so.
- V2 A network finding names source identity, destination, port, and the policy rule that allows it
  (or the missing default-deny) in `manifests/**/network-policy.yaml` or
  `manifests/infrastructure/policies/workloads-network-baseline.yaml`.
- V3 Static checks the repo runs in CI: `.github/workflows/kubernetes.yaml` (kubeconform),
  `authentik.yaml` (blueprints applied to the pinned Authentik), `opentofu.yaml` (Talos machine
  configs validated with talosctl), `security.yaml` (Trivy secrets and misconfiguration).

## Surfaces
### S1 Public Gateway and public routes
- paths: `manifests/infrastructure/gateway/**`, `apps/infrastructure/gateway.yaml`, `manifests/infrastructure/policies/public-routes-crowdsec.yaml`, `manifests/infrastructure/crowdsec/**`, `apps/infrastructure/crowdsec.yaml`, `manifests/workloads/barnes-biz/**`, `manifests/workloads/blog-barnes-biz/**`, `manifests/workloads/immich/**`, `apps/workloads/barnes-biz.yaml`, `apps/workloads/blog-barnes-biz.yaml`, `apps/workloads/immich.yaml`
- reached by: P1, P5
- input: Host, path, headers and bodies of internet HTTP(S) requests; blog comments and analytics
  pings; Immich uploads and share links.
- invariants:
  - I1 The `public` HTTPS listener admits HTTPRoutes only from the namespaces it lists, and its HTTP
    listener only from `gateway`. Enforced: `manifests/infrastructure/gateway/public-gateway.yaml`
    Gateway `public` `allowedRoutes`.
  - I2 Every rule on the `public` Gateway that has `backendRefs` carries the ExternalAuth filter to
    `crowdsec/envoy-proxy-bouncer`; others are denied at admission. Enforced:
    `manifests/infrastructure/policies/public-routes-crowdsec.yaml` ValidatingAdmissionPolicy
    `public-routes-crowdsec`.
  - I3 Only the namespaces listed may reference the bouncer Service. Enforced:
    `manifests/infrastructure/crowdsec/reference-grant.yaml` ReferenceGrant `envoy-proxy-bouncer`.
  - I4 Port 80 on both Gateways only redirects to HTTPS. Enforced:
    `manifests/infrastructure/gateway/http-redirect.yaml` HTTPRoute `http-redirect`.
  - I5 Access logs record the path without its query string (share keys). Enforced:
    `manifests/infrastructure/gateway/access-logs-class.yaml` CiliumGatewayClassConfig `access-logs`.
  - I6 Immich accepts only Authentik OAuth login; password login is off. Enforced:
    `manifests/workloads/immich/immich-config.yaml` `passwordLogin`.
  - I7 The analytics host exposes only the counting endpoints publicly. Enforced:
    `manifests/workloads/blog-barnes-biz/goatcounter-route.yaml` HTTPRoute `goatcounter` matches.
- sinks: Immich, remark42 and goatcounter storage; Envoy access logs shipped to Loki.

### S2 Authentik identity provider
- paths: `manifests/infrastructure/authentik/**`, `apps/infrastructure/authentik.yaml`
- reached by: P1, P5, P6
- input: Login, recovery and invitation flows; OIDC authorization and token requests; Authentik API
  calls; client IP as seen through the Gateway.
- invariants:
  - I8 The public route never forwards the API paths that create code-running or flow-shaping
    objects, nor any path containing `%2F`. Enforced:
    `manifests/infrastructure/authentik/authentik-route.yaml` HTTPRoute `authentik` first rule.
  - I9 The public route overwrites `X-Forwarded-For`, and Authentik trusts it only from loopback
    and the pod CIDR. Enforced: `authentik-route.yaml` `RequestHeaderModifier`;
    `manifests/infrastructure/authentik/values.yaml` `authentik.listen.trusted_proxy_cidrs`.
  - I10 Superusers can sign in or recover only from the LAN or the VPN subnet, checked after MFA.
    Enforced: `manifests/infrastructure/authentik/blueprints/admin-lan.yaml` expression policy
    `superuser-outside-lan`, bindings `authentication-deny` and `recovery-deny`.
  - I11 Login requires WebAuthn with user verification; TOTP and recovery codes do not count.
    Enforced: `blueprints/mfa.yaml` stage `default-authentication-mfa-validation`.
  - I12 Each application admits only members of its bound group. Enforced: `blueprints/sso.yaml`
    `authentik_policies.policybinding` entries.
  - I13 Authentik pods accept ingress only from their own namespace and from the Gateway on 9000.
    Enforced: `manifests/infrastructure/authentik/network-policy.yaml` CiliumNetworkPolicy `authentik`.
  - I14 A consumer namespace can `get` only its own OIDC client Secret, by name, without list.
    Enforced: `manifests/infrastructure/authentik/oidc-client-readers.yaml` Roles `oidc-*-reader`.
- sinks: session and token issuance, user and group database, blueprint application.

### S3 Private Gateway and LAN-only admin UIs
- paths: `manifests/infrastructure/argocd/**`, `apps/infrastructure/argocd.yaml`, `manifests/infrastructure/monitoring/grafana-*.yaml`, `manifests/infrastructure/monitoring/grafana/**`, `manifests/workloads/media/**`, `apps/workloads/media.yaml`
- reached by: P5, P7
- input: Requests to ArgoCD, Grafana and the media UIs; OIDC callbacks.
- invariants:
  - I15 ArgoCD, Grafana and media routes attach only to the `private` Gateway, and the `public`
    Gateway does not admit their namespaces. Enforced: `argocd-route.yaml`, `grafana-route.yaml`,
    `manifests/workloads/media/*-route.yaml` `parentRefs`; I1.
  - I16 ArgoCD has no local admin and no default role; only group `ArgoCD Admins` gets `role:admin`.
    Enforced: `manifests/infrastructure/argocd/values.yaml` `configs.cm.admin.enabled`,
    `configs.rbac`.
  - I17 Grafana has no login form and maps roles strictly from OIDC. Enforced:
    `manifests/infrastructure/monitoring/grafana/values.yaml` `disable_login_form`,
    `role_attribute_strict`.
  - I18 The arr UIs are routed to the Authentik proxy outpost, whose providers admit only
    `Media Admins`. Enforced: `manifests/workloads/media/*-route.yaml` backend `authentik-proxy`;
    `blueprints/sso.yaml` proxy providers.
  - I19 qBittorrent egresses only to its WireGuard endpoint; Prowlarr only via qBittorrent's proxy.
    Enforced: `manifests/workloads/media/network-policy.yaml` CiliumNetworkPolicies `qbittorrent`,
    `prowlarr`.
- sinks: ArgoCD sync (cluster-wide writes), Grafana data sources, media downloads.

### S4 Headscale control server
- paths: `manifests/infrastructure/headscale/**`, `apps/infrastructure/headscale.yaml`
- reached by: P1, P5
- input: Tailscale control-protocol traffic and OIDC logins on a LoadBalancer port that bypasses
  the Gateway and CrowdSec.
- invariants:
  - I20 Only Authentik group `Headscale Users` can register nodes. Enforced:
    `manifests/infrastructure/headscale/config.yaml` `oidc.allowed_groups`; `blueprints/sso.yaml`.
  - I21 Each user reaches only their own devices. Enforced: `headscale/policy.hujson` `acls`.
  - I22 The metrics port is not on the LoadBalancer and is reachable only from Prometheus. Enforced:
    `headscale/service.yaml` Service `headscale-metrics`; `headscale/network-policy.yaml`.
- sinks: node registration, tailnet ACLs, DNS-01 challenges via the Porkbun key.

### S5 GitOps control plane
- paths: `apps/**`
- reached by: P9, P4, P2
- input: Application and AppProject manifests merged to `master`.
- invariants:
  - I23 `apps-root` (project `default`) can create only Applications, ApplicationSets and
    AppProjects in `argocd`, and nothing cluster-scoped. Enforced: `apps/projects/default.yaml`
    AppProject `default`; `cluster/tofu/argocd.tf` `local.apps_root`.
  - I24 Project `workloads` deploys only to its listed namespaces, from this repo and two chart
    registries, and creates no cluster-scoped kind except those Namespaces. Enforced:
    `apps/projects/workloads.yaml` AppProject `workloads`.
  - I25 Every project restricts `sourceRepos` to a fixed list. Enforced: `apps/projects/*.yaml`.
- sinks: ArgoCD applies everything with automated prune and self-heal.

### S6 Secrets handling
- paths: `scripts/create-secrets.sh`, `manifests/**/*-credentials.yaml`, `manifests/**/*-secrets.yaml`, `manifests/**/porkbun-api-key.yaml`, `manifests/**/vpn-wireguard*.yaml`, `manifests/infrastructure/sealed-secrets/**`, `manifests/infrastructure/external-secrets/**`, `apps/infrastructure/sealed-secrets.yaml`, `apps/infrastructure/external-secrets.yaml`
- reached by: P9, P2
- input: Values typed into the sealing script; SealedSecret ciphertext in git.
- invariants:
  - I26 Secrets enter git only as SealedSecrets sealed by the cluster controller for one name and
    namespace. Enforced: `scripts/create-secrets.sh` `seal`.
  - I27 CI scans every push and PR for committed secrets. Enforced: `.github/workflows/security.yaml`
    step `Trivy - Secrets`.
- sinks: Sealed Secrets controller decryption; ESO cross-namespace copy (I14).

### S7 Talos and OpenTofu cluster config
- paths: `cluster/**`
- reached by: P9, P7, P1
- input: Machine-config patches, Tofu variables, image schematics and profiles.
- invariants:
  - I28 Every node blocks inbound traffic by default; only pod, service and LAN IPv4 ranges get all
    ports, the VPN gets only the Talos and Kubernetes APIs, and the internet only 80/443.
    Enforced: `cluster/tofu/patches/firewall.yaml` `NetworkDefaultActionConfig`; `patches.tf`.
  - I29 Pod Security `restricted` is the cluster-wide default. Enforced:
    `cluster/tofu/patches/controlplane/pod-security.yaml` `PodSecurity`.
  - I30 Tofu state and plan files are always encrypted client-side, and the passphrase is a
    sensitive variable. Enforced: `cluster/tofu/versions.tf` `encryption` (`enforced = true`);
    `variables.tf` `state_passphrase`.
- sinks: Talos API, etcd, cluster CAs.

### S8 Cluster admission and RBAC
- paths: `manifests/infrastructure/policies/**`, `apps/infrastructure/policies.yaml`, `manifests/infrastructure/agent-access/**`, `apps/infrastructure/agent-access.yaml`, `manifests/infrastructure/kubelet-csr-approver/**`
- reached by: P6, P8, P9
- input: Pod and ServiceAccount specs; API calls from in-cluster identities; kubelet CSRs.
- invariants:
  - I31 Workload namespaces are default-deny: ingress only from the Gateway, egress only DNS.
    Enforced: `policies/workloads-network-baseline.yaml` CiliumClusterwideNetworkPolicy
    `workloads-baseline`.
  - I32 ServiceAccounts in the listed namespaces do not automount a token. Enforced:
    `policies/no-service-account-token.yaml` MutatingAdmissionPolicy `no-service-account-token`.
  - I33 The agent identity has no Secret read, exec or write. Enforced:
    `agent-access/agent-readonly.yaml` ClusterRole `agent-readonly`; `agent.yaml` bindings.
  - I34 Kubelet serving CSRs are approved only for the node addresses listed. Enforced:
    `manifests/infrastructure/kubelet-csr-approver/values.yaml` `providerIpRanges`.
- sinks: Kubernetes API.

### S9 CI and dependency updates
- paths: `.github/**`, `scripts/gateway-api-crds.sh`, `scripts/hubble-flows.sh`
- reached by: P2, P3, P4
- input: PR contents; upstream action, chart and image versions.
- invariants:
  - I35 Workflows run on `pull_request` (never `pull_request_target`) with `contents: read`; only the
    diff preview adds `pull-requests: write`. Enforced: `.github/workflows/*.yaml` `permissions`.
  - I36 Third-party actions are pinned by commit SHA. Enforced: `.github/workflows/*.yaml` `uses:`.
  - I37 Renovate never automerges OpenTofu, Authentik or the pinned Immich server. Enforced:
    `.github/renovate.json` `packageRules`.
  - I38 CI uses no state backend credentials. Enforced: `.github/workflows/opentofu.yaml`
    `tofu init -backend=false`.
- sinks: PR comments; merged bumps synced by ArgoCD.

### S10 LAN DNS and VPN egress
- paths: `manifests/infrastructure/dns/**`, `apps/infrastructure/dns.yaml`, `manifests/infrastructure/ddns/**`, `apps/infrastructure/ddns.yaml`
- reached by: P7, P6
- input: DNS queries on the LAN LoadBalancer; public IP updates to the DNS provider.
- invariants:
  - I39 Unbound accepts queries only from Blocky and Headscale and egresses only to its WireGuard
    endpoints. Enforced: `manifests/infrastructure/dns/network-policy.yaml` CiliumNetworkPolicy
    `unbound`.
- sinks: LAN name resolution, public DNS records.

## Global invariants
- G1 Pod Security `restricted` applies everywhere except namespaces whose Application sets another
  level. Enforced: `cluster/tofu/patches/controlplane/pod-security.yaml`; `managedNamespaceMetadata`
  in `apps/**`.
- G2 Every container sets a memory limit and a CPU request. Enforced:
  `manifests/infrastructure/policies/require-resources.yaml` `require-resources`.
