# Everything inside Kubernetes for one Region: cluster components (Helm, this file) and cluster-level objects
# (manifests.tf). The AI Gateway configuration (Gateway, routes, SecurityPolicy) and the models run on top of this;
# SETUP.md section 6 lists the names and behavior they must match.

locals {
  gateway_namespace = "ai-gateway"
  # The ALB sends traffic to this Service in envoy-gateway-system. The AI Gateway's EnvoyProxy must give its
  # Envoy Service this fixed name (spec.provider.kubernetes.envoyService.name).
  envoy_service_name = "ai-gateway-envoy"
}

# ================= components (versions pinned) =================
# Also installs the Gateway API CRDs (v1.6.1 experimental) the AI Gateway runs on.
resource "helm_release" "envoy_gateway" {
  name             = "eg"
  repository       = "oci://docker.io/envoyproxy"
  chart            = "gateway-helm"
  version          = "v1.10.0"
  namespace        = "envoy-gateway-system"
  create_namespace = true
  values           = [file("${path.module}/values/envoy-gateway-values.yaml")] # from agent-router v1.3.0 manifests/
}

resource "helm_release" "agent_router_crds" {
  name             = "aieg-crd"
  repository       = "oci://docker.io/envoyproxy"
  chart            = "ai-gateway-crds-helm"
  version          = "v1.3.0"
  namespace        = "envoy-ai-gateway-system"
  create_namespace = true
}

resource "helm_release" "agent_router" {
  name       = "aieg"
  repository = "oci://docker.io/envoyproxy"
  chart      = "ai-gateway-helm"
  version    = "v1.3.0"
  namespace  = "envoy-ai-gateway-system"
  depends_on = [helm_release.agent_router_crds, helm_release.envoy_gateway]
}

resource "helm_release" "dynamo_platform" {
  name             = "dynamo-platform"
  repository       = "https://helm.ngc.nvidia.com/nvidia/ai-dynamo"
  chart            = "dynamo-platform"
  version          = "1.7.0"
  namespace        = "dynamo-system"
  create_namespace = true
}

# Service account external-secrets/external-secrets gets its AWS role from the Pod Identity association in infra/cluster.
resource "helm_release" "external_secrets" {
  name             = "external-secrets"
  repository       = "https://charts.external-secrets.io"
  chart            = "external-secrets"
  version          = "2.15.0"
  namespace        = "external-secrets"
  create_namespace = true
}
