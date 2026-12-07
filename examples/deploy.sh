#!/usr/bin/env bash
# Install the AI Gateway and the Dynamo Frontend (ai-gateway chart), then every model given on the command line.
# Run it once per Region, with that Region's kube context. Running it again upgrades in place.
# Usage: ./deploy.sh <kube-context> [model-values-file ...]
#   ./deploy.sh ai-inference-apse3 values/mocker.yaml
#   ./deploy.sh ai-inference-apse3 values/qwen3-0-6b-sglang.yaml   # add a model later: same command, its values file
set -euo pipefail
CTX=$1; shift
cd "$(dirname "$0")"
DY=dynamo
kubectl --context "$CTX" create namespace "$DY" --dry-run=client -o yaml | kubectl --context "$CTX" apply -f - >/dev/null
helm upgrade -i ai-gateway charts/ai-gateway -n "$DY" --kube-context "$CTX" >/dev/null
echo "installed ai-gateway"
for f in "$@"; do
  m=$(awk '/^model:/{print $2}' "$f")
  helm upgrade -i "$m" charts/model -n "$DY" --kube-context "$CTX" -f "$f" >/dev/null
  echo "installed $m"
done
