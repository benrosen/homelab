#!/usr/bin/env bash

set -euo pipefail

cd "$(dirname "$0")"

K3S_VERSION="${K3S_VERSION:-v1.37.2+k3s1}"
NETWORK_PREFIX="${NETWORK_PREFIX:-192.168.1}"

K3S_CONFIG_CHANGED=false

fail() {
    echo "Error: $*" >&2
    exit 1
}

is_server() {
    systemctl cat k3s.service >/dev/null 2>&1
}

is_agent() {
    systemctl cat k3s-agent.service >/dev/null 2>&1
}

discover_cluster() {
    for i in {100..199}; do
        (
            url="https://${NETWORK_PREFIX}.${i}:6443"

            if response=$(curl -kfsS \
                --noproxy '*' \
                --connect-timeout 1 \
                --max-time 2 \
                "$url/cacerts" 2>/dev/null); then

                if [[ "$response" == *"BEGIN CERTIFICATE"* ]]; then
                    echo "$url"
                fi
            fi
        ) &
    done

    wait
}

initialize_node_exporter() {
    echo "Initializing native node-exporter..."

    sudo tee /etc/default/prometheus-node-exporter >/dev/null <<'EOF'
ARGS="--web.listen-address=:9100 --collector.filesystem.mount-points-exclude=^/(dev|proc|sys|run|var/lib/kubelet|var/lib/rancher/k3s)($|/)"
EOF

    sudo systemctl enable prometheus-node-exporter
    sudo systemctl restart prometheus-node-exporter
}

initialize_power_recovery() {
    local chipset

    chipset=$(sudo setpci -s 00:1f.0 0.w 2.w 2>/dev/null |
        paste -sd ':' -)

    case "$chipset" in
        8086:9c43|8086:1c49)
            echo "Configuring automatic power restoration..."
            ;;
        *)
            echo "Skipping unsupported power recovery chipset."
            return 0
            ;;
    esac

    sudo tee /etc/systemd/system/homelab-power-recovery.service \
        >/dev/null <<'EOF'
[Unit]
Description=Enable automatic power restoration

[Service]
Type=oneshot
ExecStart=/usr/bin/setpci -s 00:1f.0 0xa4.b=00:01
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

    sudo systemctl daemon-reload
    sudo systemctl enable homelab-power-recovery.service
    sudo systemctl restart homelab-power-recovery.service
}

initialize_node() {
    echo "Initializing node..."

    sudo apt update

    sudo apt install -y \
        git \
        curl \
        ca-certificates \
        openssh-server \
        openssh-client \
        open-iscsi \
        nfs-common \
        smartmontools \
        cryptsetup \
        procps \
        pciutils \
        python3 \
        prometheus-node-exporter

    sudo systemctl enable --now ssh

    echo "Configuring kernel limits..."

    sudo tee /etc/sysctl.d/99-homelab.conf >/dev/null <<'EOF'
fs.inotify.max_user_instances = 1024
fs.inotify.max_user_watches = 524288
EOF

    sudo /usr/sbin/sysctl -p /etc/sysctl.d/99-homelab.conf

    printf 'iscsi_tcp\ndm_crypt\n' | \
        sudo tee /etc/modules-load.d/longhorn.conf >/dev/null

    sudo rm -f /etc/modules-load.d/iscsi.conf

    sudo modprobe iscsi_tcp
    sudo modprobe dm_crypt

    sudo systemctl enable --now iscsid

    initialize_node_exporter
    initialize_power_recovery
}

require_restart_authorization() {
    if is_server || is_agent; then
        if [[ "${RESTART_K3S:-false}" != "true" ]]; then
            fail "Kubernetes configuration changed. Set RESTART_K3S=true to authorize deployment and restart."
        fi
    fi
}

install_kubernetes_config() {
    local source="$1"
    local destination="$2"
    local mode="$3"

    [[ -f "$source" ]] || \
        fail "Missing configuration: $source"

    if sudo cmp -s "$source" "$destination"; then
        echo "$source unchanged."
        return
    fi

    require_restart_authorization

    sudo install -D -m "$mode" "$source" "$destination"

    K3S_CONFIG_CHANGED=true

    echo "Installed $destination"
}

configure_kubelet() {
    echo "Configuring kubelet..."

    install_kubernetes_config \
        "k3s/kubelet.yaml" \
        "/var/lib/rancher/k3s/agent/etc/kubelet.conf.d/10-homelab.conf" \
        "0644"
}

configure_kubernetes_server() {
    echo "Configuring Kubernetes server..."

    install_kubernetes_config \
        "k3s/config.yaml" \
        "/etc/rancher/k3s/config.yaml" \
        "0600"
}

activate_kubernetes_service() {
    local service="$1"

    sudo systemctl enable "$service"

    if [[ "$K3S_CONFIG_CHANGED" == "true" ]]; then
        echo "Restarting $service to apply configuration..."
        sudo systemctl restart "$service"
    else
        sudo systemctl start "$service"
    fi

    sudo systemctl is-active --quiet "$service" || \
        fail "$service is not active."
}

initialize_kubernetes() {
    echo "Initializing Kubernetes..."

    if is_server && is_agent; then
        fail "Conflicting K3s installations detected."
    fi

    # Validate configuration before making changes.
    [[ -f k3s/kubelet.yaml ]] || \
        fail "Missing k3s/kubelet.yaml"

    if is_server; then
        [[ -f k3s/config.yaml ]] || \
            fail "Missing k3s/config.yaml"
    fi

    # Preserve existing cluster membership.
    if is_server; then
        echo "Existing control plane detected."

        configure_kubelet
        configure_kubernetes_server
        activate_kubernetes_service k3s

        return
    fi

    if is_agent; then
        echo "Existing worker detected."

        configure_kubelet
        activate_kubernetes_service k3s-agent

        return
    fi

    if command -v k3s >/dev/null 2>&1; then
        fail "Unrecognized K3s installation."
    fi

    # Discover an existing cluster.
    echo "Discovering Kubernetes servers..."

    local discovered
    local -a servers=()

    discovered=$(discover_cluster)

    if [[ -n "$discovered" ]]; then
        mapfile -t servers <<< "$discovered"
    fi

    if (( ${#servers[@]} > 1 )); then
        printf 'Discovered server: %s\n' "${servers[@]}"
        fail "Multiple servers discovered."
    fi

    # Join an existing cluster.
    if (( ${#servers[@]} == 1 )); then
        local server="${servers[0]}"
        local token="${K3S_TOKEN:-}"

        echo "Discovered cluster at $server"

        if [[ -z "$token" ]]; then
            [[ -t 0 ]] || fail "K3S_TOKEN is required."

            read -rsp "Cluster token: " token
            echo
        fi

        [[ "$token" == K10*::* ]] || \
            fail "Secure cluster token required."

        configure_kubelet

        curl -sfL https://get.k3s.io | \
            sudo env \
            INSTALL_K3S_VERSION="$K3S_VERSION" \
            K3S_URL="$server" \
            K3S_TOKEN="$token" \
            sh -s - agent

        unset token

        return
    fi

    # Create a new cluster only with explicit authorization.
    echo "No existing cluster discovered."

    if [[ -n "${K3S_TOKEN:-}" ]]; then
        fail "A join token was supplied, but no cluster was discovered."
    fi

    if [[ "${CREATE_CLUSTER:-false}" != "true" ]]; then
        [[ -t 0 ]] || \
            fail "Cluster creation requires authorization."

        local confirm
        read -rp "Create a new cluster? [y/N] " confirm

        case "$confirm" in
            y|Y|yes|YES) ;;
            *) fail "Cluster creation cancelled." ;;
        esac
    fi

    configure_kubelet
    configure_kubernetes_server

    curl -sfL https://get.k3s.io | \
        sudo env \
        -u K3S_URL \
        -u K3S_TOKEN \
        -u K3S_TOKEN_FILE \
        INSTALL_K3S_VERSION="$K3S_VERSION" \
        sh -s - server
}

initialize_cli() {
    echo "Initializing homelab CLI..."

    [[ -f cli.sh ]] || fail "Missing cli.sh"

    chmod +x cli.sh

    sudo ln -sfnT \
        "$(realpath cli.sh)" \
        /usr/local/bin/homelab
}

initialize_networking() {
    echo "Initializing networking..."

    bash metallb/init.sh
    bash cert-manager/init.sh
    bash traefik/init.sh
    bash tailscale/init.sh
}

initialize_storage() {
    echo "Initializing storage..."

    sudo k3s kubectl create namespace longhorn-system \
        --dry-run=client -o yaml | \
        sudo k3s kubectl apply -f -

    sudo k3s kubectl apply -f longhorn/kubernetes.yaml

    sudo k3s kubectl wait \
        --for=create daemonset/longhorn-manager \
        -n longhorn-system \
        --timeout=300s

    sudo k3s kubectl rollout status \
        daemonset/longhorn-manager \
        -n longhorn-system \
        --timeout=600s

    sudo k3s kubectl wait \
        --for=create storageclass/longhorn \
        --timeout=300s

    sudo k3s kubectl wait \
        --for=create csidriver/driver.longhorn.io \
        --timeout=300s

    bash audiobooks/init.sh
    bash books/init.sh
    bash downloads/init.sh
    bash movies/init.sh
    bash music/init.sh
    bash shows/init.sh
}

initialize_applications() {
    echo "Initializing applications..."

    bash adguard/init.sh
    bash assets/init.sh
    bash postgres/init.sh
    bash mealie/init.sh
    bash adminer/init.sh
    bash filegator/init.sh
    bash samba/init.sh
    bash jellyfin/init.sh
    bash downloader/init.sh
    bash qbittorrent/init.sh

    bash loki/init.sh
    bash alloy/init.sh
    bash prometheus/init.sh
    bash grafana/init.sh

    bash dashboard/init.sh
}

initialize_cluster() {
    echo "Initializing cluster..."

    sudo k3s kubectl wait \
        --for=condition=Ready node/"$(hostname -s)" \
        --timeout=180s

    initialize_networking
    initialize_storage
    initialize_applications
}

# Entry point

sudo -v

initialize_node
initialize_kubernetes

if is_server; then
    initialize_cli
    initialize_cluster
elif is_agent; then
    sudo rm -f /usr/local/bin/homelab
    echo "Worker node: skipping cluster initialization."
else
    fail "Unable to determine node role."
fi

echo "Initialization complete."
