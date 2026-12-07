# Replace <ACCOUNT_ID>: the bucket comes from infra/bootstrap (terraform output bucket).
bucket       = "ai-inference-tfstate-<ACCOUNT_ID>-ap-southeast-3"
key          = "platform.tfstate"
region       = "ap-southeast-3"
use_lockfile = true
