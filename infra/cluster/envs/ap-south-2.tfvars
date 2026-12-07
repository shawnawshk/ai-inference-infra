# ap-south-2 (Hyderabad)
region   = "ap-south-2"
name     = "ai-inference-aps2"
vpc_cidr = "10.30.0.0/16"

# Region endpoint certificate (ACM, same Region). Leave empty only for tests: a self-signed one is generated.
alb_certificate_arn = ""

# Restrict who can reach the EKS API (kubectl / Terraform), e.g. your office or CI egress ranges.
# cluster_endpoint_public_access_cidrs = ["203.0.113.0/24"]
