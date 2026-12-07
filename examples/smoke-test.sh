#!/usr/bin/env bash
# End-to-end check of one Region: ALB -> AI Gateway -> Dynamo Frontend -> model workers.
# Requests are sent from a temporary curl pod in the cluster, so this works with an internal ALB.
# The API key is read from the Secret that External Secrets Operator syncs into the cluster.
# Usage: ./smoke-test.sh <kube-context> <model> [model ...]
#   ./smoke-test.sh ai-inference-apse3 mocker-demo qwen3-0-6b
# Every model is checked for a 200. The first model is also scaled to 0 workers (expect 503) and back (expect 200),
# so put a model there that comes back quickly, such as mocker-demo.
set -uo pipefail
CTX=$1; shift; MODELS=("$@"); FIRST=${MODELS[0]}
DY=dynamo
kk() { kubectl --context "$CTX" "$@"; }
EP=$(kk -n envoy-gateway-system get ingress ai-gateway-alb -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
KEY=$(kk -n ai-gateway get secret ai-gateway-api-keys -o go-template='{{range .data}}{{base64decode .}}{{"\n"}}{{end}}' | head -1)
URL=https://$EP   # -k below: allows the self-signed test certificate
echo "endpoint: $URL"

kk -n default run smoke-curl --image=curlimages/curl:8.11.1 --restart=Never --command -- sleep 3600 >/dev/null 2>&1 || true
kk -n default wait --for=condition=Ready pod/smoke-curl --timeout=120s >/dev/null
trap 'kk -n default delete pod smoke-curl --wait=false >/dev/null 2>&1' EXIT
c() { kk -n default exec smoke-curl -- curl "$@"; }

FAIL=0
check() {  # check <what> <expected code> <actual code>
  if [ "$2" = "$3" ]; then echo "  ok    $1: $3"; else echo "  FAIL  $1: got $3, expected $2"; FAIL=1; fi
}
ask() {  # ask <model> [api-key] -> http code
  c -sk -m 120 -o /dev/null -w '%{http_code}' "$URL/v1/chat/completions" \
    -H "Authorization: Bearer ${2-$KEY}" -H 'Content-Type: application/json' \
    -d "{\"model\":\"$1\",\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}],\"max_tokens\":8}"
}
scale() { kk -n $DY patch dgd "$1" --type=json -p="[{\"op\":\"replace\",\"path\":\"/spec/components/0/replicas\",\"value\":$2}]" >/dev/null; }

echo "== API key"
check "no key" 401 "$(ask "$FIRST" '')"
check "wrong key" 401 "$(ask "$FIRST" wrong)"
check "/v1/models without a key" 401 "$(c -sk -m 10 -o /dev/null -w '%{http_code}' "$URL/v1/models")"
echo "== models"
echo "  /v1/models: $(c -sk -m 10 -H "Authorization: Bearer $KEY" "$URL/v1/models" | grep -o '"id":"[a-z0-9-]*"' | tr '\n' ' ')"
for m in "${MODELS[@]}"; do check "$m" 200 "$(ask "$m")"; done

echo "== $FIRST loses its workers: expect 503 model_unavailable"
scale "$FIRST" 0
for i in $(seq 60); do kk -n $DY get pods --no-headers 2>/dev/null | grep -q "^$FIRST-worker" || break; sleep 2; done
sleep 6
check "$FIRST without workers" 503 "$(ask "$FIRST")"
echo "== $FIRST comes back: expect 200"
scale "$FIRST" 1; S=$(date +%s); code=000
while [ $(( $(date +%s) - S )) -lt 300 ]; do code=$(ask "$FIRST"); [ "$code" = 200 ] && break; sleep 3; done
check "$FIRST back after $(( $(date +%s) - S ))s" 200 "$code"

[ $FAIL = 0 ] && echo "PASS" || { echo "FAILED"; exit 1; }
