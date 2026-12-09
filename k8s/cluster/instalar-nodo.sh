#!/usr/bin/env bash
# Instala un nodo del cluster k3s del Prototipo 4 (T4-01).
#
# Uso:
#   Servidor:  ./instalar-nodo.sh servidor
#   Agente:    ./instalar-nodo.sh agente
#
# Variables de entorno:
#   TS_IP_SERVIDOR   IP Tailscale (100.x.x.x) del servidor.        (servidor y agente)
#   TS_IP_AGENTE     IP Tailscale (100.x.x.x) de este agente.      (solo agente)
#   NODE_TOKEN       Token del servidor:                           (solo agente)
#                    sudo cat /var/lib/rancher/k3s/server/node-token
#
# Requisitos previos: Ubuntu 22.04+, Tailscale instalado y `tailscale up` hecho.

set -euo pipefail

rol="${1:-}"

error() { echo "ERROR: $*" >&2; exit 1; }

comprobar_tailscale() {
  command -v tailscale >/dev/null 2>&1 || error \
    "Tailscale no está instalado. Instálalo: curl -fsSL https://tailscale.com/install.sh | sh"
  tailscale ip -4 >/dev/null 2>&1 || error \
    "Tailscale no tiene IP. Ejecuta: sudo tailscale up"
}

instalar_servidor() {
  [[ -n "${TS_IP_SERVIDOR:-}" ]] || error "Falta TS_IP_SERVIDOR (IP Tailscale del servidor)."
  echo ">> Instalando k3s servidor con IP Tailscale ${TS_IP_SERVIDOR}"

  curl -sfL https://get.k3s.io | sh -s - \
    --disable traefik \
    --node-ip "$TS_IP_SERVIDOR" \
    --node-external-ip "$TS_IP_SERVIDOR" \
    --flannel-iface tailscale0 \
    --tls-san "$TS_IP_SERVIDOR"

  echo
  echo ">> Servidor listo. Nodos:"
  sudo k3s kubectl get nodes -o wide
  echo
  echo ">> Token para unir agentes (NODE_TOKEN):"
  sudo cat /var/lib/rancher/k3s/server/node-token
  echo
  echo ">> kubeconfig remoto: copia /etc/rancher/k3s/k3s.yaml y cambia"
  echo "   https://127.0.0.1:6443 por https://${TS_IP_SERVIDOR}:6443"
}

instalar_agente() {
  [[ -n "${TS_IP_SERVIDOR:-}" ]] || error "Falta TS_IP_SERVIDOR (IP Tailscale del servidor)."
  [[ -n "${TS_IP_AGENTE:-}"   ]] || error "Falta TS_IP_AGENTE (IP Tailscale de este agente)."
  [[ -n "${NODE_TOKEN:-}"     ]] || error "Falta NODE_TOKEN (token del servidor)."
  echo ">> Uniendo agente ${TS_IP_AGENTE} al servidor ${TS_IP_SERVIDOR}"

  curl -sfL https://get.k3s.io | K3S_URL="https://${TS_IP_SERVIDOR}:6443" \
    K3S_TOKEN="$NODE_TOKEN" sh -s - \
    --node-ip "$TS_IP_AGENTE" \
    --node-external-ip "$TS_IP_AGENTE" \
    --flannel-iface tailscale0

  echo ">> Agente unido. Verifica desde el servidor: kubectl get nodes -o wide"
}

comprobar_tailscale

case "$rol" in
  servidor) instalar_servidor ;;
  agente)   instalar_agente ;;
  *) error "Uso: $0 {servidor|agente}" ;;
esac
