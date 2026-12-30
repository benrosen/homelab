#!/usr/bin/env bash

set -euo pipefail

NETWORK_PREFIX="${NETWORK_PREFIX:-192.168.1}"

k() {
    sudo k3s kubectl "$@"
}

nodes() {
    k get nodes -o wide "$@"
}

pods() {
    k get pods -A -o wide "$@"
}

volumes() {
    k -n longhorn-system get volumes \
        -o custom-columns='PVC:.status.kubernetesStatus.pvcName,STATE:.status.state,HEALTH:.status.robustness,REPLICAS:.spec.numberOfReplicas' \
        "$@"
}

replicas() {
    k -n longhorn-system get replicas \
        -o custom-columns='VOLUME:.spec.volumeName,NODE:.spec.nodeID,STATE:.status.currentState' \
        "$@"
}

disks() {
    k -n longhorn-system get nodes.longhorn.io -o yaml "$@"
}

settings() {
    k -n longhorn-system get settings "$@"
}

events() {
    k get events -A --sort-by=.lastTimestamp "$@"
}

fetch_metrics() {
    curl -fsS \
        --noproxy '*' \
        --connect-timeout 1 \
        --max-time 3 \
        "http://${1}:9100/metrics"
}

scan_nodes() {
    local i ip metrics node

    for i in {100..199}; do
        (
            ip="${NETWORK_PREFIX}.${i}"

            if metrics=$(fetch_metrics "$ip" 2>/dev/null); then
                node=$(awk -F'nodename="' \
                    '/^node_uname_info\{/ && NF > 1 {
                        split($2, a, "\"")
                        print a[1]
                        exit
                    }' <<< "$metrics")

                if [[ -n "$node" ]]; then
                    printf '%s\t%s\tOnline\n' "$ip" "$node"
                else
                    printf '%s\t-\tUnknown\n' "$ip"
                fi
            else
                printf '%s\t-\tNo response\n' "$ip"
            fi
        ) &
    done

    wait
}

discover() {
    printf '%-16s %-20s %s\n' "IP" "NODE" "STATUS"

    scan_nodes | sort -V | \
        awk -F '\t' '{
            printf "%-16s %-20s %s\n", $1, $2, $3
        }'
}

pressure() {
    local ip node status

    while IFS=$'\t' read -r ip node status; do
        [[ "$status" == "Online" ]] || continue

        echo "=== $node ($ip) ==="

        fetch_metrics "$ip" |
            grep -E '^(node_pressure_io_|node_memory_MemAvailable_bytes|node_memory_MemTotal_bytes|node_filesystem_avail_bytes\{.*mountpoint="/"|node_filesystem_size_bytes\{.*mountpoint="/")' \
            || echo "Unable to retrieve metrics"

        echo
    done < <(scan_nodes | sort -V)
}

health() {
    echo "=== NODES ==="
    nodes

    echo
    echo "=== VOLUMES ==="
    volumes

    echo
    echo "=== PODS ==="
    pods
}

usage() {
    cat <<'EOF'
Usage: homelab <command> [args]

Commands:
    discover    Discover physical nodes
    pressure    Physical node resource metrics
    nodes       Kubernetes nodes
    pods        Kubernetes pods
    volumes     Longhorn volume health
    replicas    Longhorn replica placement
    disks       Longhorn disk information
    settings    Longhorn settings
    events      Kubernetes events
    health      Combined cluster health
    kubectl     Raw kubectl passthrough
    help        Show this message
EOF
}

command="${1:-help}"

if (( $# > 0 )); then
    shift
fi

case "$command" in
    discover) discover ;;
    pressure) pressure ;;
    nodes)    nodes "$@" ;;
    pods)     pods "$@" ;;
    volumes)  volumes "$@" ;;
    replicas) replicas "$@" ;;
    disks)    disks "$@" ;;
    settings) settings "$@" ;;
    events)   events "$@" ;;
    health)   health ;;
    kubectl)  k "$@" ;;
    help|-h|--help) usage ;;
    *)
        echo "Unknown command: $command" >&2
        usage
        exit 1
        ;;
esac