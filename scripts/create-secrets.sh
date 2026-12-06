#!/usr/bin/env bash
set -euo pipefail

# Generates and seals all cluster secrets.
# Prerequisites: kubectl, kubeseal (connected to cluster)

MANIFESTS="$(cd "$(dirname "$0")/../manifests" && pwd)"

rand32() {
  openssl rand -base64 48 | tr -dc 'a-zA-Z0-9' | head -c 32
}

seal() {
  local namespace="$1"
  local name="$2"
  local outfile="$3"
  shift 3
  kubectl create secret generic "$name" \
    --namespace "$namespace" \
    --dry-run=client -o yaml \
    "$@" \
    | kubeseal --format yaml \
    --controller-namespace sealed-secrets \
    > "$outfile"
  echo "  -> $outfile"
}

prompt() {
  local var="$1"
  local prompt_text="$2"
  local silent="${3:-true}"
  if [[ "$silent" == "true" ]]; then
    read -r -s -p "$prompt_text: " "${var?}"; echo
  else
    read -r -p "$prompt_text: " "${var?}"
  fi
}

echo "=== Generating random secrets ==="

GOATCOUNTER_ADMIN_PASSWORD=$(rand32)
HOLMES_API_KEY=$(rand32)

echo "=== Prompting for external credentials ==="

prompt PORKBUN_API_KEY         "Porkbun API key (pk1_...)"
prompt PORKBUN_SECRET_API_KEY  "Porkbun secret API key (sk1_...)"
prompt SMTP_USER             "SMTP username (barnes-biz)" false
prompt SMTP_PASS             "SMTP password (barnes-biz)"
prompt ASURA_EMAIL           "Asura Scans email" false
prompt ASURA_PASSWORD        "Asura Scans password"
prompt GARMIN_USERNAME       "Garmin Connect email" false
prompt GARMIN_PASSWORD       "Garmin Connect password"
prompt UNBOUND_A_WG_KEY      "Mullvad WireGuard private key (unbound-a)"
prompt UNBOUND_A_WG_ADDRESS  "Mullvad WireGuard address, e.g. 10.x.x.x/32 (unbound-a)" false
prompt UNBOUND_B_WG_KEY      "Mullvad WireGuard private key (unbound-b)"
prompt UNBOUND_B_WG_ADDRESS  "Mullvad WireGuard address, e.g. 10.x.x.x/32 (unbound-b)" false
prompt QBT_WG_KEY            "Mullvad WireGuard private key (qbittorrent)"
prompt QBT_WG_ADDRESS        "Mullvad WireGuard address, e.g. 10.x.x.x/32 (qbittorrent)" false
prompt MONITORING_WG_KEY     "Mullvad WireGuard private key (blackbox-exporter-external)"
prompt MONITORING_WG_ADDRESS "Mullvad WireGuard address, e.g. 10.x.x.x/32 (blackbox-exporter-external)" false
prompt MEDIA_OUTPOST_TOKEN   "Authentik outpost token (Outposts → media → View Deployment Info)"
prompt HOLMES_TS_AUTHKEY     "Headscale pre-auth key (preauthkeys create -u barnes-c --tags tag:holmes-egress -e 24h)"
prompt HOLMES_LLM_BASE       "AI API base URL, e.g. https://<gateway>/v1 (holmes)" false
prompt HOLMES_LLM_KEY        "AI API key (holmes)"
prompt HOLMES_GITHUB_PAT     "GitHub fine-grained PAT (homelab-issues: Issues read/write)"
echo ""
echo "=== Sealing secrets ==="

seal cert-manager porkbun-api-key \
  "$MANIFESTS/infrastructure/cert-manager/porkbun-api-key.yaml" \
  --from-literal=api-key="$PORKBUN_API_KEY" \
  --from-literal=secret-api-key="$PORKBUN_SECRET_API_KEY"

seal ddns porkbun-api-key \
  "$MANIFESTS/infrastructure/ddns/porkbun-api-key.yaml" \
  --from-literal=api-key="$PORKBUN_API_KEY" \
  --from-literal=secret-api-key="$PORKBUN_SECRET_API_KEY"

seal headscale porkbun-api-key \
  "$MANIFESTS/infrastructure/headscale/porkbun-api-key.yaml" \
  --from-literal=api-key="$PORKBUN_API_KEY" \
  --from-literal=secret-api-key="$PORKBUN_SECRET_API_KEY"

seal barnes-biz smtp-credentials \
  "$MANIFESTS/workloads/barnes-biz/smtp-credentials.yaml" \
  --from-literal=SMTP_USER="$SMTP_USER" \
  --from-literal=SMTP_PASS="$SMTP_PASS"

seal authentik smtp-credentials \
  "$MANIFESTS/infrastructure/authentik/smtp-credentials.yaml" \
  --from-literal=AUTHENTIK_EMAIL__USERNAME="$SMTP_USER" \
  --from-literal=AUTHENTIK_EMAIL__PASSWORD="$SMTP_PASS"

seal blog-barnes-biz goatcounter-admin \
  "$MANIFESTS/workloads/blog-barnes-biz/goatcounter-admin.yaml" \
  --from-literal=password="$GOATCOUNTER_ADMIN_PASSWORD"

seal asurascans asurascans-credentials \
  "$MANIFESTS/workloads/asurascans/asurascans-credentials.yaml" \
  --from-literal=email="$ASURA_EMAIL" \
  --from-literal=password="$ASURA_PASSWORD"

seal garmin-exporter garmin-credentials \
  "$MANIFESTS/workloads/garmin-exporter/garmin-credentials.yaml" \
  --from-literal=username="$GARMIN_USERNAME" \
  --from-literal=password="$GARMIN_PASSWORD"

# Key names are the files Gluetun reads from /run/secrets.
seal dns vpn-wireguard-a \
  "$MANIFESTS/infrastructure/dns/vpn-wireguard-a.yaml" \
  --from-literal=wireguard_private_key="$UNBOUND_A_WG_KEY" \
  --from-literal=wireguard_addresses="$UNBOUND_A_WG_ADDRESS"

seal dns vpn-wireguard-b \
  "$MANIFESTS/infrastructure/dns/vpn-wireguard-b.yaml" \
  --from-literal=wireguard_private_key="$UNBOUND_B_WG_KEY" \
  --from-literal=wireguard_addresses="$UNBOUND_B_WG_ADDRESS"

seal media vpn-wireguard \
  "$MANIFESTS/workloads/media/vpn-wireguard.yaml" \
  --from-literal=wireguard_private_key="$QBT_WG_KEY" \
  --from-literal=wireguard_addresses="$QBT_WG_ADDRESS"

seal monitoring vpn-wireguard \
  "$MANIFESTS/infrastructure/monitoring/vpn-wireguard.yaml" \
  --from-literal=wireguard_private_key="$MONITORING_WG_KEY" \
  --from-literal=wireguard_addresses="$MONITORING_WG_ADDRESS"

seal media authentik-outpost-token \
  "$MANIFESTS/workloads/media/authentik-outpost-token.yaml" \
  --from-literal=token="$MEDIA_OUTPOST_TOKEN"

seal holmes holmes-egress-authkey \
  "$MANIFESTS/infrastructure/holmes/holmes-egress-authkey.yaml" \
  --from-literal=authkey="$HOLMES_TS_AUTHKEY"

seal holmes holmes-api-auth \
  "$MANIFESTS/infrastructure/holmes/holmes-api-auth.yaml" \
  --from-literal=apiKey="$HOLMES_API_KEY"

seal holmes holmes-llm \
  "$MANIFESTS/infrastructure/holmes/holmes-llm.yaml" \
  --from-literal=OPENAI_API_BASE="$HOLMES_LLM_BASE" \
  --from-literal=OPENAI_API_KEY="$HOLMES_LLM_KEY"

seal holmes holmes-github \
  "$MANIFESTS/infrastructure/holmes/holmes-github.yaml" \
  --from-literal=GITHUB_PERSONAL_ACCESS_TOKEN="$HOLMES_GITHUB_PAT"

echo ""
echo "Done. Review the files, then commit and push."
