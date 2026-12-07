# Cluster-level Kubernetes objects: GPU NodePools, the ALB in front of the AI Gateway, API key sync.
# Each object is a YAML template in ./manifests (one file per object), filled in with templatefile().
# kubectl_manifest needs no CRD schema at plan time, so objects whose CRDs come from Helm releases in this root
# (ExternalSecret, ClusterSecretStore) still plan in one go; depends_on orders them after those releases.

locals {
  tpl = "${path.module}/manifests"

  alb_name = "${local.cluster.cluster_name}-ai-gateway" # fixed name, so the endpoint is easy to find
}

# ================= namespace for the AI Gateway objects =================
resource "kubectl_manifest" "gateway_namespace" {
  yaml_body         = templatefile("${local.tpl}/namespace.yaml.tftpl", { name = local.gateway_namespace })
  server_side_apply = true
  force_conflicts   = true
}

# ================= GPU capacity =================
resource "kubectl_manifest" "gpu_node_class" {
  yaml_body = templatefile("${local.tpl}/nodeclass.yaml.tftpl", {
    name                    = "gpu"
    node_role               = local.cluster.node_iam_role_name
    cluster_name            = local.cluster.cluster_name
    capacity_reservation_id = ""
  })
  server_side_apply = true
  force_conflicts   = true
}

# GPU Spot pools: one template per pool, instance families are written in the template.
# Capacity Block is separate below: only created once a reservation ID is given.
resource "kubectl_manifest" "gpu_spot_pool" {
  for_each          = toset(["gpu-small-spot", "gpu-large-spot"])
  yaml_body         = templatefile("${local.tpl}/nodepool-${each.key}.yaml.tftpl", {})
  server_side_apply = true
  force_conflicts   = true
  depends_on        = [kubectl_manifest.gpu_node_class]
}

resource "kubectl_manifest" "gpu_cb_node_class" {
  count = var.capacity_block_reservation_id == "" ? 0 : 1
  yaml_body = templatefile("${local.tpl}/nodeclass.yaml.tftpl", {
    name                    = "gpu-cb"
    node_role               = local.cluster.node_iam_role_name
    cluster_name            = local.cluster.cluster_name
    capacity_reservation_id = var.capacity_block_reservation_id
  })
  server_side_apply = true
}

resource "kubectl_manifest" "gpu_cb_pool" {
  count             = var.capacity_block_reservation_id == "" ? 0 : 1
  yaml_body         = templatefile("${local.tpl}/nodepool-gpu-cb.yaml.tftpl", {})
  server_side_apply = true
  depends_on        = [kubectl_manifest.gpu_cb_node_class]
}

# ================= the Region endpoint: ALB in front of the AI Gateway =================
# Created by EKS Auto Mode from the Ingress. Caller -> ALB (HTTPS 443) -> the AI Gateway's Envoy Service (HTTP 80).
# Every Region is independent: each has its own endpoint, nothing crosses between Regions.
resource "kubectl_manifest" "alb_params" {
  yaml_body = templatefile("${local.tpl}/alb-ingressclassparams.yaml.tftpl", {
    scheme          = var.alb_scheme # internet-facing for external callers; internal for tests / private connectivity
    alb_name        = local.alb_name
    certificate_arn = local.cluster.alb_certificate_arn
    source_cidrs    = var.alb_source_cidrs
  })
  server_side_apply = true
  force_conflicts   = true
}

resource "kubectl_manifest" "alb_class" {
  yaml_body         = templatefile("${local.tpl}/alb-ingressclass.yaml.tftpl", {})
  server_side_apply = true
  force_conflicts   = true
  depends_on        = [kubectl_manifest.alb_params]
}

resource "kubectl_manifest" "alb_ingress" {
  yaml_body = templatefile("${local.tpl}/alb-ingress.yaml.tftpl", {
    namespace    = "envoy-gateway-system"
    service_name = local.envoy_service_name
  })
  server_side_apply = true
  force_conflicts   = true
  depends_on        = [kubectl_manifest.alb_class, helm_release.envoy_gateway]
}

# ================= API keys =================
# Secrets Manager -> External Secrets Operator -> the Secret the AI Gateway's SecurityPolicy reads.
resource "kubectl_manifest" "secret_store" {
  yaml_body         = templatefile("${local.tpl}/clustersecretstore.yaml.tftpl", { region = local.cluster.region })
  server_side_apply = true
  force_conflicts   = true
  depends_on        = [helm_release.external_secrets]
}

resource "kubectl_manifest" "api_keys" {
  yaml_body = templatefile("${local.tpl}/externalsecret-api-keys.yaml.tftpl", {
    namespace   = local.gateway_namespace
    secret_name = local.cluster.api_keys_secret_name
  })
  server_side_apply = true
  force_conflicts   = true
  depends_on        = [kubectl_manifest.secret_store, kubectl_manifest.gateway_namespace]
}
