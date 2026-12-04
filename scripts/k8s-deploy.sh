#!/usr/bin/env bash
# shortgate'in bir sürümünü o anki kubectl context'ine deploy eder.
#
# Kullanım:
#   scripts/k8s-deploy.sh <imaj> [--broken-config]
#
#   <imaj>            CI: ghcr.io/<sahip>/<repo>@sha256:...  (her zaman digest)
#                     Lokal kind: ALLOW_MUTABLE_TAG=1 scripts/k8s-deploy.sh shortgate:local
#   --broken-config   Bilerek bozuk sürüm (rollback demosu için).
#
# Sıra önemli:
#   1) veritabanı, 2) migration Job'ı, 3) migration başarılıysa web Deployment'ı.
# Web Deployment'ı migration'dan önce güncellenirse yeni kod, henüz olmayan
# tablolara/kolonlara sorgu atabilir.
set -euo pipefail

usage="usage: k8s-deploy.sh <image-ref> [--broken-config]"
IMAGE_REF="${1:?$usage}"
MODE="${2:-}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RENDER_DIR="$ROOT/k8s/.render"

case "$MODE" in
  "" | --broken-config) ;;
  *)
    echo "$usage" >&2
    exit 2
    ;;
esac

# Digest değişmez: aynı referans her zaman aynı byte'ları getirir.
# Etiket (tag) ise sonradan başka bir imaja taşınabilir.
case "$IMAGE_REF" in
  *@sha256:*)
    NAME="${IMAGE_REF%@*}"
    PIN="    digest: ${IMAGE_REF#*@}"
    ;;
  *:*)
    if [ "${ALLOW_MUTABLE_TAG:-}" != "1" ]; then
      echo "refusing mutable tag '$IMAGE_REF': deploy by digest" >&2
      echo "(local kind only: ALLOW_MUTABLE_TAG=1)" >&2
      exit 2
    fi
    NAME="${IMAGE_REF%:*}"
    PIN="    newTag: ${IMAGE_REF##*:}"
    ;;
  *)
    echo "image reference needs a digest or a tag: $IMAGE_REF" >&2
    exit 2
    ;;
esac

# Overlay her çalıştırmada yeniden üretilir; k8s/.render/ git'e girmez.
mkdir -p "$RENDER_DIR"
{
  cat <<YAML
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../base
images:
  - name: shortgate
    newName: ${NAME}
${PIN}
YAML
  if [ "$MODE" = "--broken-config" ]; then
    cat <<'YAML'
patches:
  # Simüle edilen bozuk sürüm: imaj sağlam ama bir konfigürasyon hatası var.
  # Django her isteği reddeder (DisallowedHost -> 400), readiness hiç geçmez.
  - target:
      kind: Deployment
      name: shortgate
    patch: |-
      - op: add
        path: /spec/template/spec/containers/0/env
        value:
          - name: DJANGO_ALLOWED_HOSTS
            value: broken.invalid
YAML
  fi
} > "$RENDER_DIR/kustomization.yaml"

echo "Rendered images:"
kubectl kustomize "$RENDER_DIR" | grep -E '^[[:space:]]+image:'

echo "== 1/3 database"
kubectl apply -k "$RENDER_DIR" -l app.kubernetes.io/component=database
kubectl rollout status deployment/postgres --timeout=120s

echo "== 2/3 migrations"
# Job'ın pod şablonu değiştirilemez (immutable): eskisi silinir, yenisi
# yeni imajla oluşturulur.
kubectl delete job shortgate-migrate --ignore-not-found --wait=true
kubectl apply -k "$RENDER_DIR" -l app.kubernetes.io/component=migration
if ! kubectl wait --for=condition=complete job/shortgate-migrate --timeout=180s; then
  echo "migration job did not complete" >&2
  kubectl logs job/shortgate-migrate --tail=50 >&2 || true
  exit 1
fi

echo "== 3/3 web (rolling update)"
# maxUnavailable=0: yeni pod'lar readiness'tan geçmeden eskiler kapanmaz.
# progressDeadlineSeconds: takılan rollout "başarısız" sayılır, status hata verir.
kubectl apply -k "$RENDER_DIR" -l app.kubernetes.io/component=web
kubectl rollout status deployment/shortgate --timeout=150s
