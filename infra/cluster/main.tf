# AWS resources for one Region. Everything inside Kubernetes lives in ../platform.
# One Region per apply: terraform plan -var-file=envs/<region>.tfvars

variable "region" {
  type = string
}

variable "name" {
  description = "Cluster name, also the prefix of every resource in this Region, e.g. ai-inference-apse3 (keep it <= 20 characters: the ALB name is <name>-ai-gateway, at most 32)"
  type        = string
}

variable "vpc_cidr" {
  type = string
}

variable "cluster_endpoint_public_access_cidrs" {
  description = "Who may reach the EKS API endpoint over the internet (kubectl / Terraform). Access still needs IAM."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "alb_certificate_arn" {
  description = "ACM certificate (in this Region) for the Region endpoint's HTTPS listener, e.g. for api-apse3.example.com. Empty: a self-signed certificate is generated - for tests only."
  type        = string
  default     = ""
}

variable "api_key_client_id" {
  description = "Name of the first API key in the Region's key secret (the caller it belongs to)"
  type        = string
  default     = "ai-hub"
}

locals {
  region             = var.region
  name               = var.name
  kubernetes_version = "1.37"
  vpc_cidr           = var.vpc_cidr
  azs                = slice(data.aws_availability_zones.available.names, 0, 3)
}

data "aws_availability_zones" "available" {
  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

# ================= VPC =================
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 6.9"

  name = local.name
  cidr = local.vpc_cidr
  azs  = local.azs

  private_subnets = [for i, _ in local.azs : cidrsubnet(local.vpc_cidr, 4, i)]      # /20 each: nodes and pods
  public_subnets  = [for i, _ in local.azs : cidrsubnet(local.vpc_cidr, 8, i + 48)] # /24 each: NAT

  enable_nat_gateway = true
  single_nat_gateway = true

  # Auto Mode picks load balancer subnets by these tags: an internet-facing ALB uses the public subnets,
  # an internal one (tests) the private subnets.
  public_subnet_tags  = { "kubernetes.io/role/elb" = 1 }
  private_subnet_tags = { "kubernetes.io/role/internal-elb" = 1 }
}

# ================= EKS Auto Mode =================
module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.30"

  name               = local.name
  kubernetes_version = local.kubernetes_version

  # kubectl / Terraform from outside the VPC. Access still needs IAM; only the creator gets admin.
  endpoint_public_access                   = true
  endpoint_public_access_cidrs             = var.cluster_endpoint_public_access_cidrs
  enable_cluster_creator_admin_permissions = true

  # Built-in general-purpose pool for everything that is not GPU. The GPU NodePools are in ../platform,
  # and use the node IAM role this module creates.
  compute_config = {
    enabled    = true
    node_pools = ["general-purpose"]
  }

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets
}

# ================= API keys for this Region =================
# This Region's own keys (nothing is shared with other Regions). External Secrets Operator (../platform) syncs the
# secret into the Kubernetes Secret ai-gateway/ai-gateway-api-keys every minute.
# Format: {"<client id>": "<api key>"}, which is what Envoy Gateway's SecurityPolicy apiKeyAuth expects.
# More keys / rotation: write the secret value directly (aws secretsmanager put-secret-value); this resource only
# creates the first value and then leaves it alone.
resource "random_password" "ai_hub_key" {
  length  = 48
  special = false
}

resource "aws_secretsmanager_secret" "api_keys" {
  name                    = "${local.name}/ai-gateway-api-keys"
  recovery_window_in_days = 7
}

resource "aws_secretsmanager_secret_version" "api_keys" {
  secret_id     = aws_secretsmanager_secret.api_keys.id
  secret_string = jsonencode({ (var.api_key_client_id) = "sk-${random_password.ai_hub_key.result}" })
  lifecycle {
    ignore_changes = [secret_string]
  }
}

# Pod Identity for External Secrets Operator: read this one secret only.
resource "aws_iam_role" "eso" {
  name = "${local.name}-external-secrets"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "pods.eks.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession"]
    }]
  })
}

resource "aws_iam_role_policy" "eso" {
  role = aws_iam_role.eso.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
      Resource = aws_secretsmanager_secret.api_keys.arn
    }]
  })
}

resource "aws_eks_pod_identity_association" "eso" {
  cluster_name    = module.eks.cluster_name
  namespace       = "external-secrets"
  service_account = "external-secrets"
  role_arn        = aws_iam_role.eso.arn
}

# ================= TLS certificate for the ALB (tests only) =================
# Used only when alb_certificate_arn is empty: a self-signed certificate imported into ACM, so callers must skip
# certificate verification. For a real endpoint, pass an ACM certificate in alb_certificate_arn.
locals {
  self_signed = var.alb_certificate_arn == ""
}

resource "tls_private_key" "alb" {
  count     = local.self_signed ? 1 : 0
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "alb" {
  count                 = local.self_signed ? 1 : 0
  private_key_pem       = tls_private_key.alb[0].private_key_pem
  validity_period_hours = 24 * 365
  allowed_uses          = ["key_encipherment", "digital_signature", "server_auth"]
  dns_names             = ["ai-gateway.${local.name}.internal"]
  subject {
    common_name = "ai-gateway.${local.name}.internal"
  }
}

resource "aws_acm_certificate" "alb" {
  count            = local.self_signed ? 1 : 0
  private_key      = tls_private_key.alb[0].private_key_pem
  certificate_body = tls_self_signed_cert.alb[0].cert_pem
}
