#!/bin/bash
set -euo pipefail

for tool in istioctl jq; do
    command -v "$tool" >/dev/null || { echo "Required command: $tool" >&2; exit 1; }
done

manifests="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../manifests/egov-app" && pwd)"
kubectl -n egov-app rollout status deployment/egov-hello --timeout=300s
kubectl -n egov-app get service egov-hello -o name

# Deployment가 준비된 뒤에도 EndpointSlice 반영까지 시간이 필요할 수 있습니다.
deadline=$((SECONDS + 30))
while true; do
    # 오류 시험용 파드도 같은 Service에 속하므로 정상 파드의 UID와 대조합니다.
    normal=$(kubectl -n egov-app get pods -l app=egov-hello,variant=normal \
        -o jsonpath='{range .items[*]}{.metadata.uid}{"\n"}{end}')
    if [[ -z "$normal" ]]; then
        echo 'No normal egov-hello pods found' >&2
        exit 1
    fi
    ready=$(kubectl -n egov-app get endpointslices -l kubernetes.io/service-name=egov-hello \
        -o go-template='{{range .items}}{{range .endpoints}}{{if and .conditions.ready (not .conditions.terminating) .targetRef}}{{.targetRef.uid}}{{"\n"}}{{end}}{{end}}{{end}}')
    if grep -Fxq "$normal" <<< "$ready"; then
        break
    fi
    if (( SECONDS >= deadline )); then
        echo 'No ready normal endpoint for egov-app/egov-hello' >&2
        exit 1
    fi
    sleep 1
done

kubectl apply -f "$manifests/destination-rules.yaml"
kubectl apply -f "$manifests/virtual-services.yaml"

# API 서버에서 적용이 끝나도 인그레스가 아직 이전 경로를 사용할 수 있습니다.
deadline=$((SECONDS + 30))
while true; do
    routes=$(istioctl proxy-config routes deploy/istio-ingressgateway -n istio-system -o json)
    if jq -e 'any(.[].virtualHosts[]?.routes[]?;
        .match.prefix == "/a/b/c/hello" and
        ((.route.cluster // "") | startswith("outbound|80||egov-hello.egov-app.svc.")))' \
        <<< "$routes" >/dev/null; then
        break
    fi
    if (( SECONDS >= deadline )); then
        echo 'Ingress route for egov-app/egov-hello is not ready' >&2
        exit 1
    fi
    sleep 1
done
