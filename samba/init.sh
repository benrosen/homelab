#!/usr/bin/env bash

set -euo pipefail

cd "$(dirname "$0")"

SECRET="$(sudo k3s kubectl get secret samba \
    --ignore-not-found -o name)"

if [[ -z "$SECRET" ]]; then
    PASSWORD="${SAMBA_PASSWORD:-}"

    if [[ -z "$PASSWORD" && -t 0 ]]; then
        read -rsp "Samba password: " PASSWORD
        echo
    fi

    if [[ -z "$PASSWORD" ]]; then
        echo "SAMBA_PASSWORD required." >&2
        exit 1
    fi

    sudo k3s kubectl create secret generic samba \
        --from-literal=password="$PASSWORD"

    unset PASSWORD
fi

sudo k3s kubectl apply -f kubernetes.yaml

sudo k3s kubectl rollout status deployment/samba \
    --timeout=300s