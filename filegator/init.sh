#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

if ! sudo kubectl get secret filegator >/dev/null 2>&1; then
    read -rsp "FileGator admin password: " PASSWORD
    echo

    if [[ -z "$PASSWORD" || "$PASSWORD" == "admin123" ]]; then
        echo "Invalid admin password." >&2
        exit 1
    fi

    sudo kubectl create secret generic filegator \
        --from-literal=password="$PASSWORD"

    unset PASSWORD
fi

sudo kubectl create configmap filegator-php \
    --from-file=php.ini \
    --dry-run=client \
    -o yaml | sudo kubectl apply -f -

sudo kubectl apply -f kubernetes.yaml
sudo kubectl rollout restart deployment/filegator
sudo kubectl rollout status deployment/filegator