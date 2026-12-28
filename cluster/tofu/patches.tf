locals {
  bootstrap_ip      = var.nodes["pi5-cp-01"].ip
  control_plane_ips = [for node in local.control_planes : node.ip]
  control_planes    = { for k, v in var.nodes : k => v if v.role == "controlplane" }
  # Paired with createDefaultDiskLabeledNodes in manifests/infrastructure/longhorn/values.yaml: only
  # labelled nodes get a Longhorn disk, taken with its tags from the annotation. Longhorn reads it
  # only while the node has no disk yet.
  longhorn_node_config = {
    for k, v in var.nodes : k => {
      labels = { for t in [v.longhorn_tags] : "node.longhorn.io/create-default-disk" => "config" if length(t) > 0 }
      annotations = {
        for t in [v.longhorn_tags] : "node.longhorn.io/default-disks-config" =>
        jsonencode([{ path = "/var/mnt/longhorn", allowScheduling = true, tags = t }]) if length(t) > 0
      }
    }
  }
  patches = {
    for k, v in var.nodes : k => concat(
      [
        templatefile("${local.patches_dir}/time-sync.yaml.tftpl", { ntp_servers = var.ntp_servers }),
        templatefile("${local.patches_dir}/install.yaml.tftpl", { image = local.install_images[k], disk = v.install_disk }),
        templatefile("${local.patches_dir}/hostname.yaml.tftpl", { hostname = k }),
        file("${local.patches_dir}/kubelet.yaml"),
        file("${local.patches_dir}/resolver.yaml"),
        templatefile("${local.patches_dir}/firewall.yaml.tftpl", { node_ips = sort([for n in var.nodes : n.ip]) }),
        file("${local.patches_dir}/watchdog.yaml"),
        file("${local.patches_dir}/kmsg-log.yaml"),
        file("${local.patches_dir}/image-verification.yaml"),
        templatefile("${local.patches_dir}/static-endpoints.yaml.tftpl", { addresses = local.control_plane_ips }),
        file("${local.patches_dir}/${v.trim ? "trim" : "disable-trim"}.yaml"),
      ],
      v.role == "controlplane" ? [
        file("${local.patches_dir}/controlplane/disable-flannel.yaml"),
        file("${local.patches_dir}/controlplane/disable-kubeproxy.yaml"),
        file("${local.patches_dir}/controlplane/pod-security.yaml"),
        file("${local.patches_dir}/controlplane/apiserver.yaml"),
        file("${local.patches_dir}/controlplane/controller-manager.yaml"),
        file("${local.patches_dir}/controlplane/scheduler.yaml"),
        templatefile("${local.patches_dir}/controlplane/vip.yaml.tftpl", { vip = var.cluster_vip }),
        file("${local.patches_dir}/controlplane/etcd.yaml"),
        file("${local.patches_dir}/controlplane/node-delete.yaml"),
        templatefile("${local.patches_dir}/controlplane/node.yaml.tftpl", local.longhorn_node_config[k]),
        file("${local.patches_dir}/controlplane/talos-api-access.yaml"),
      ] : [],
      v.role == "worker" && length(v.longhorn_tags) > 0 ? [
        templatefile("${local.patches_dir}/worker/node-labels.yaml.tftpl", local.longhorn_node_config[k]),
      ] : [],
      v.data_disk != null ? [
        templatefile("${local.patches_dir}/ephemeral.yaml.tftpl", {
          selector = v.data_disk
          max_size = v.ephemeral_max_size
        }),
        templatefile("${local.patches_dir}/longhorn.yaml.tftpl", {
          selector = v.data_disk
          min_size = v.longhorn_min_size
        }),
      ] : [],
      length(local.sysfs[k]) > 0 ? [templatefile("${local.patches_dir}/sysfs.yaml.tftpl", { params = local.sysfs[k] })] : [],
      v.rp1_ethernet ? [file("${local.patches_dir}/rp1-ethernet.yaml")] : [],
    )
  }
  patches_dir = "${path.module}/patches"
  # BQL shrinks end0's TX limit to ~3 frames, so a missed TSTART blocks the queue until the 1 s
  # stall watchdog fires; a 64 KiB floor lets the next send release it. See barnes-c/homelab-issues#91.
  sysfs = {
    for k, v in var.nodes : k => merge(
      v.rp1_ethernet ? { "class.net.end0.queues.tx-0.byte_queue_limits.limit_min" = "65536" } : {},
      v.sysfs,
    )
  }
}
