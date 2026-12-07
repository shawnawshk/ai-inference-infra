region       = "ap-southeast-3"
state_bucket = "ai-inference-tfstate-<ACCOUNT_ID>-ap-southeast-3" # same bucket as envs/ap-southeast-3.backend.hcl

# Region endpoint. "internal": only reachable from inside the VPC (tests, Direct Connect / VPN).
# "internet-facing": callers reach it over the internet - then narrow alb_source_cidrs to their egress ranges.
alb_scheme = "internal"

# Who may call the endpoint. ["0.0.0.0/0"]: no restriction, the API key is the only gate.
alb_source_cidrs = ["0.0.0.0/0"]

# Capacity Block reservation (cr-...) for reserved GPUs; empty = no Capacity Block pool.
capacity_block_reservation_id = ""
