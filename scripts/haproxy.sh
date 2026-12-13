#!/bin/bash
# Balanceador de base de datos HAProxy
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

apt-get update -qq
apt-get install -y -qq haproxy >/dev/null

# El fichero se reescribe entero, así no se duplica nada al repetir
cat > /etc/haproxy/haproxy.cfg <<CFG
global
    log /dev/log local0
    user haproxy
    group haproxy
    daemon

defaults
    log     global
    mode    tcp
    option  tcplog
    timeout connect 2s
    # Si un nodo no contesta, se reintenta la conexión en otro
    retries 3
    option  redispatch 1
    timeout client  1h
    timeout server  1h

listen galera
    bind $IP_PROXY:3306
    balance roundrobin
    # Comprueba cada nodo iniciando sesión; si falla, deja de enviarle conexiones
    option mysql-check user haproxy
    server serverdatosRafael  $IP_DB1:3306 check
    server serverdatos2Rafael $IP_DB2:3306 check
    server serverdatos3Rafael $IP_DB3:3306 check
CFG

systemctl enable --quiet haproxy
systemctl restart haproxy
