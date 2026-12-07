# ap-southeast-3 (Jakarta)
region   = "ap-southeast-3"
name     = "ai-inference-apse3"
vpc_cidr = "10.20.0.0/16"

# Region endpoint certificate (ACM, same Region). Leave empty only for tests: a self-signed one is generated.
alb_certificate_arn = ""

# Restrict who can reach the EKS API (kubectl / Terraform), e.g. your office or CI egress ranges.
# cluster_endpoint_public_access_cidrs = ["203.0.113.0/24"]
