#!/usr/bin/env bash
# Kümede çalışan shortgate sürümünü uçtan uca doğrular.
#
# Kullanım:
#   scripts/k8s-smoke.sh [beklenen-imaj]
#
# Beklenen imaj verilirse önce tüm pod'ların o imajı çalıştırdığı kontrol
# edilir. Rollback'ten sonra "eski sürüm gerçekten geri geldi mi?" sorusunun
# cevabı bu kontrol.
set -euo pipefail

EXPECTED_IMAGE="${1:-}"
PORT="${SMOKE_PORT:-8080}"
BASE="http://localhost:${PORT}"

# Rollout bittiğinde eski pod'lar hâlâ "Terminating" olabilir; gitmelerini bekle.
replicas="$(kubectl get deployment shortgate -o jsonpath='{.spec.replicas}')"
for _ in $(seq 1 60); do
  count="$(kubectl get pods -l app=shortgate --no-headers 2>/dev/null | wc -l | tr -d ' ')"
  [ "$count" = "$replicas" ] && break
  sleep 1
done

if [ -n "$EXPECTED_IMAGE" ]; then
  images="$(kubectl get pods -l app=shortgate \
    -o jsonpath='{range .items[*]}{.spec.containers[0].image}{"\n"}{end}' | sort -u)"
  if [ "$images" != "$EXPECTED_IMAGE" ]; then
    echo "expected every pod to run $EXPECTED_IMAGE, found:" >&2
    echo "$images" >&2
    exit 1
  fi
  echo "All pods run $EXPECTED_IMAGE"
fi

kubectl port-forward service/shortgate "${PORT}:80" >/tmp/shortgate-port-forward.log 2>&1 &
pf_pid=$!
trap 'kill "$pf_pid" 2>/dev/null || true' EXIT

# Sabit sleep yerine hazır olana kadar dene (port-forward birkaç saniye sürebilir).
for _ in $(seq 1 20); do
  curl -fsS "$BASE/health" >/dev/null 2>&1 && break
  sleep 1
done
curl -fsS "$BASE/health"
echo

target="https://example.com/smoke"
response="$(curl -fsS -X POST "$BASE/api/shorten" \
  -H 'Content-Type: application/json' \
  -d "{\"url\": \"$target\"}")"
echo "POST /api/shorten -> $response"
code="$(printf '%s' "$response" | python3 -c 'import json, sys; print(json.load(sys.stdin)["code"])')"

result="$(curl -sS -o /dev/null -w '%{http_code} %{redirect_url}' "$BASE/$code")"
echo "GET /$code -> $result"
if [ "$result" != "302 $target" ]; then
  echo "redirect check failed" >&2
  exit 1
fi
echo "Smoke test passed"
