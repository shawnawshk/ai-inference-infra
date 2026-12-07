# Replace <ACCOUNT_ID>: the bucket comes from infra/bootstrap (terraform output bucket).
bucket       = "ai-inference-tfstate-<ACCOUNT_ID>-ap-south-2"
key          = "platform.tfstate"
region       = "ap-south-2"
use_lockfile = true
