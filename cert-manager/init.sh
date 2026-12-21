#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

sudo kubectl apply -f kubernetes.yaml

for deployment in cert-manager cert-manager-cainjector cert-manager-webhook; do
    sudo kubectl -n cert-manager rollout status \
        deployment/"$deployment" --timeout=300s
done

sudo kubectl apply -f issuer.yaml
sudo kubectl apply -f certificate.yaml