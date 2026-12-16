#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

SECRET="$(sudo k3s kubectl get secret filegator \
    --ignore-not-found -o name)"

if [[ -z "$SECRET" ]]; then
    PASSWORD="${FILEGATOR_PASSWORD:-}"

    if [[ -z "$PASSWORD" && -t 0 ]]; then
        read -rsp "FileGator admin password: " PASSWORD
        echo
    fi

    if [[ -z "$PASSWORD" || "$PASSWORD" == "admin123" ]]; then
        echo "Valid FILEGATOR_PASSWORD required." >&2
        exit 1
    fi

    sudo k3s kubectl create secret generic filegator \
        --from-literal=password="$PASSWORD"

    unset PASSWORD
fi

sudo k3s kubectl apply -k .

sudo k3s kubectl rollout status deployment/filegator \
    --timeout=300s

bash ../longhorn/set-replicas.sh filegator-v7-config 2