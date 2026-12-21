#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

echo "Configuring Traefik..."

sudo kubectl apply -f kubernetes.yaml
sudo kubectl apply -f tls.yaml