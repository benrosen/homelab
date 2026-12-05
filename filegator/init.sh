#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

if ! sudo kubectl get secret filegator >/dev/null 2>&1; then
    read -rsp "FileGator admin password: " PASSWORD
    echo

    sudo kubectl create secret generic filegator \
        --from-literal=password="$PASSWORD"

    unset PASSWORD
fi

sudo kubectl apply -f kubernetes.yaml

sudo kubectl rollout status deployment/filegator