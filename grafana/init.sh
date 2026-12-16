#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

SECRET="$(sudo k3s kubectl get secret grafana \
    --ignore-not-found -o name)"

if [[ -z "$SECRET" ]]; then
    PASSWORD="${GRAFANA_PASSWORD:-}"

    if [[ -z "$PASSWORD" && -t 0 ]]; then
        read -rsp "Grafana admin password: " PASSWORD
        echo
    fi

    if [[ -z "$PASSWORD" ]]; then
        echo "GRAFANA_PASSWORD required." >&2
        exit 1
    fi

    sudo k3s kubectl create secret generic grafana \
        --from-literal=password="$PASSWORD"

    unset PASSWORD
fi

sudo k3s kubectl apply -k .

sudo k3s kubectl rollout status deployment/grafana \
    --timeout=300s

bash ../longhorn/set-replicas.sh grafana-data 2