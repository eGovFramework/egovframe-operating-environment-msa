#!/bin/bash
set -Eeuo pipefail

# 기존 Service와 파드는 건드리지 않고 기본 EgovHello 경로의 목적지만 바꿉니다.
case "${1:-}" in
    egov-hello|egov-hello-stage) target=$1 ;;
    *) echo "Usage: $0 egov-hello-stage|egov-hello" >&2; exit 2 ;;
esac
cluster="outbound|80||$target.egov-app.svc.cluster.local"
trap 'echo "전환 미확인: 두 Service와 파드를 유지하고 원인을 확인한 뒤 같은 명령을 다시 실행하세요." >&2' ERR

kubectl -n egov-app rollout status "deployment/$target" --timeout=300s
# 오류 시험용 파드나 일부 주소만 보이는 상태에서는 전환하지 않습니다.
addresses=$(kubectl -n egov-app get pods -l "app=$target" -o json | jq -ce '
    .items | select(length > 0 and all(.[];
        .metadata.labels.variant == "normal" and .metadata.deletionTimestamp == null and
        any(.status.conditions[]?; .type == "Ready" and .status == "True"))) |
    map(.status.podIP) | sort')

gateways() {
    kubectl -n istio-system get pods -l istio=ingressgateway -o json | jq -er '
        .items | select(length > 0 and all(.[]; .metadata.deletionTimestamp == null and
            any(.status.conditions[]?; .type == "Ready" and .status == "True"))) |
        map(.metadata.name) | sort[]'
}

check_ingress() {
    local phase=$1 status pod routes pending deadline=$((SECONDS + 30))
    while true; do
        status=$(istioctl proxy-status)
        pending=''
        for pod in $ingress; do
            # Istio 1.25의 CDS/LDS/EDS/RDS 상태에서 경과 시간 표기를 제외합니다.
            if ! awk -v name="$pod.istio-system" '
                $1 == name { gsub(/\([^)]*\)/, ""); ok = ($3 == "SYNCED" && $4 == "SYNCED" && $5 == "SYNCED" && $6 == "SYNCED") }
                END { exit !ok }' <<< "$status"; then
                pending=$pod
                break
            fi
            istioctl proxy-config endpoints "$pod" -n istio-system --cluster "$cluster" -o json |
                jq -e --argjson expected "$addresses" '
                    [.[] | .hostStatuses[]? | select(.healthStatus.edsHealthStatus == "HEALTHY") |
                        .address.socketAddress.address] | sort == $expected' >/dev/null
            if [[ $phase == after ]]; then
                routes=$(istioctl proxy-config routes "$pod" -n istio-system -o json)
                if ! jq -e --arg cluster "$cluster" '
                    [.[].virtualHosts[]?.routes[]? | select(.match.prefix == "/a/b/c/hello")] |
                    length > 0 and all(.[]; .route.cluster == $cluster)' <<< "$routes" >/dev/null; then
                    pending=$pod
                    break
                fi
            fi
        done
        if [[ -z $pending ]]; then return 0; fi
        # 변경 전에는 즉시 중단하고, 변경 후에만 인그레스 경로 전파를 기다립니다.
        if [[ $phase == before ]] || (( SECONDS >= deadline )); then
            echo "$pending: 인그레스 동기화 또는 $target 경로 미확인" >&2
            return 1
        fi
        sleep 1
    done
}

route=$(kubectl -n egov-app get virtualservice egov-hello -o json)
patch=$(jq -ce --arg host "$target" '
    select((.spec.http | length) == 1 and .spec.http[0].match == [{"uri":{"prefix":"/a/b/c/hello"}}] and
        (.spec.http[0].route | length) == 1 and
        (.spec.http[0].route[0].destination | .port.number == 80 and (.host == "egov-hello" or .host == "egov-hello-stage"))) |
    [{op:"test", path:"/metadata/resourceVersion", value:.metadata.resourceVersion},
     {op:"replace", path:"/spec/http/0/route/0/destination/host", value:$host}]' <<< "$route")
ingress=$(gateways)
check_ingress before
if [[ $(jq -r '.spec.http[0].route[0].destination.host' <<< "$route") != "$target" ]]; then
    kubectl -n egov-app patch virtualservice egov-hello --type=json -p "$patch"
fi
check_ingress after
current=$(gateways)
[[ $current == "$ingress" ]]
echo "경로 확인 완료: $target. 실제 응답과 이전 파드의 처리 중인 요청을 확인하세요."
