#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

SECRET="$(sudo k3s kubectl get secret proton-vpn \
    --ignore-not-found -o name)"

if [[ -z "$SECRET" ]]; then
    CONFIG="${PROTON_CONFIG:-$HOME/homelab-US-GA-461.conf}"

    if [[ ! -f "$CONFIG" ]]; then
        echo "WireGuard configuration not found: $CONFIG" >&2
        exit 1
    fi

    sudo k3s kubectl create secret generic proton-vpn \
        --from-file=wg0.conf="$CONFIG"
fi

SECRET="$(sudo k3s kubectl get secret gluetun-auth \
    --ignore-not-found -o name)"

if [[ -z "$SECRET" ]]; then
    API_KEY="$(openssl rand -hex 32)"

    sudo k3s kubectl create secret generic gluetun-auth \
        --from-literal=api-key="$API_KEY"

    unset API_KEY
fi

sudo k3s kubectl apply -f kubernetes.yaml

sudo k3s kubectl rollout status deployment/qbittorrent \
    --timeout=300s

bash ../longhorn/set-replicas.sh qbittorrent-config 2
bash ../longhorn/set-replicas.sh prowlarr-config 2