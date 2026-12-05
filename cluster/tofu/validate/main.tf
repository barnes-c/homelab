# Renders every node's machine config from the real patches with throwaway secrets, so CI can run
# `talosctl validate` on it (.github/workflows/opentofu.yaml). The other .tf files are symlinks to
# the root module; state is local and disposable.
locals {
  install_images = { for k, v in var.nodes : k => "ghcr.io/siderolabs/installer:${var.talos_image_version}" }
}

resource "talos_machine_secrets" "throwaway" {
  talos_version = var.talos_version
}

data "talos_machine_configuration" "node" {
  for_each = var.nodes

  cluster_name     = var.cluster_name
  cluster_endpoint = "https://${var.cluster_vip}:6443"
  machine_type     = each.value.role
  machine_secrets  = talos_machine_secrets.throwaway.machine_secrets
  config_patches   = local.patches[each.key]

  talos_version      = var.talos_version
  kubernetes_version = var.kubernetes_version
}

output "machine_configurations" {
  value     = { for k, v in data.talos_machine_configuration.node : k => v.machine_configuration }
  sensitive = true
}

output "talos_image_version" {
  value = var.talos_image_version
}
