#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

SECRET="$(sudo k3s kubectl get secret postgres \
    --ignore-not-found -o name)"

if [[ -z "$SECRET" ]]; then
    PASSWORD="${POSTGRES_PASSWORD:-}"

    if [[ -z "$PASSWORD" && -t 0 ]]; then
        read -rsp "PostgreSQL password: " PASSWORD
        echo
    fi

    if [[ -z "$PASSWORD" ]]; then
        echo "POSTGRES_PASSWORD required." >&2
        exit 1
    fi

    sudo k3s kubectl create secret generic postgres \
        --from-literal=password="$PASSWORD"

    unset PASSWORD
fi

sudo k3s kubectl apply -f kubernetes.yaml

sudo k3s kubectl rollout status statefulset/postgres \
    --timeout=300s

bash ../longhorn/set-replicas.sh postgres-data 2