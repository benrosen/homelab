#!/usr/bin/env bash

set -euo pipefail

cd "$(dirname "$0")"

# Initialize credentials
SECRET="$(sudo k3s kubectl get secret samba \
    --ignore-not-found -o name)"

if [[ -z "$SECRET" ]]; then
    read -rs -p "Samba password: " PASSWORD
    echo

    if [[ -z "$PASSWORD" ]]; then
        echo "Password cannot be empty." >&2
        exit 1
    fi

    sudo k3s kubectl create secret generic samba \
        --from-literal=password="$PASSWORD"

    unset PASSWORD
fi

# Apply configuration
sudo k3s kubectl apply -f kubernetes.yaml

# Wait for readiness
sudo k3s kubectl rollout status deployment/samba \
    --timeout=300s