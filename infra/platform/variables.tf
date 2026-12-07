variable "region" {
  type = string
}

variable "state_bucket" {
  description = "This Region's state bucket (infra/bootstrap), where infra/cluster keeps its state"
  type        = string
}

variable "alb_scheme" {
  description = "internal (default): the Region endpoint is only reachable from inside the VPC (tests, or private connectivity such as Direct Connect / VPN). internet-facing: callers reach it over the internet."
  type        = string
  default     = "internal"
}

variable "alb_source_cidrs" {
  description = "Who may call this Region's endpoint (ALB security group). Default: anyone who can reach the ALB, so the API key is the only gate. Narrow it to the callers' ranges, especially once the ALB is internet-facing."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "capacity_block_reservation_id" {
  description = "Capacity Block reservation ID (cr-...). Empty: the gpu-cb NodeClass / NodePool are not created."
  type        = string
  default     = ""
}
