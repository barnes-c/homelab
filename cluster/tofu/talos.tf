resource "talos_machine_secrets" "cluster" {
  talos_version = var.talos_version

  # Changing talos_version regenerates every CA and cluster ID = locked out.
  lifecycle {
    ignore_changes = [talos_version]
  }
}

data "talos_client_configuration" "cluster" {
  cluster_name         = var.cluster_name
  client_configuration = talos_machine_secrets.cluster.client_configuration
  endpoints            = local.control_plane_ips
}

ephemeral "talos_machine_configuration" "node" {
  for_each = var.nodes

  cluster_name     = var.cluster_name
  cluster_endpoint = "https://${var.cluster_vip}:6443"
  machine_type     = each.value.role
  machine_secrets  = talos_machine_secrets.cluster.machine_secrets
  config_patches   = local.patches[each.key]

  talos_version      = var.talos_version
  kubernetes_version = var.kubernetes_version
}

# OS upgrades stay on talosctl (ignore_changes = [image]). Two things block managing them here:
# - The Pi 5 installer tag (-pwmfan) never equals the version the node reports, so every apply
#   would reinstall and reboot it. Gone once the fan kernel is upstream (barnes-c/homelab-issues#8).
# - for_each upgrades all nodes in parallel; three control planes rebooting at once lose etcd
#   quorum. Needs -parallelism=1 or per-node resources chained with depends_on.
# `image` is set only so Create doesn't attempt an upgrade when it's omitted; it must match the
# running version, hence the trimsuffix. See barnes-c/homelab-issues#81.
resource "talos_machine" "node" {
  for_each = var.nodes

  client_configuration     = talos_machine_secrets.cluster.client_configuration
  machine_configuration_wo = ephemeral.talos_machine_configuration.node[each.key].machine_configuration
  node                     = each.value.ip
  image                    = trimsuffix(local.install_images[each.key], "-pwmfan")
  drain_on_upgrade         = false

  ignore_kubernetes_upgrade_drift = true

  on_destroy = {
    graceful = false
    reboot   = true
    reset    = true
  }

  lifecycle {
    ignore_changes = [image]
  }
}

resource "talos_cluster" "cluster" {
  client_configuration_wo = talos_machine_secrets.cluster.client_configuration
  node                    = local.bootstrap_ip
  control_plane_nodes     = local.control_plane_ips
  kubernetes_version      = var.kubernetes_version

  timeouts = {
    update = "60m"
  }

  depends_on = [talos_machine.node]
}

resource "talos_cluster_kubeconfig" "cluster" {
  client_configuration = talos_machine_secrets.cluster.client_configuration
  node                 = local.bootstrap_ip
  endpoint             = local.bootstrap_ip

  depends_on = [talos_cluster.cluster]
}

ephemeral "talos_cluster_kubeconfig" "cluster" {
  cluster_name    = var.cluster_name
  endpoint        = "https://${var.cluster_vip}:6443"
  machine_secrets = talos_machine_secrets.cluster.machine_secrets
}

# A fresh cluster takes two applies: -target=talos_cluster.cluster first, since the providers'
# kubeconfig is built from machine secrets that don't exist until then; restore the sealed-secrets
# keys before the second. talos_cluster waits for etcd/apid/kubelet, not the API server.
# See barnes-c/homelab-issues#80.
