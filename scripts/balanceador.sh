#!/bin/bash
# Balanceador de carga Nginx
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

apt-get update -qq
apt-get install -y -qq nginx >/dev/null

cat > /etc/nginx/sites-available/balanceador <<CONF
upstream servidores_web {
    server $IP_WEB1:80;
    server $IP_WEB2:80;
}

# El log muestra a qué servidor web se envía cada petición
log_format balanceo '\$remote_addr - [\$time_local] "\$request" \$status servidor=\$upstream_addr';

server {
    listen 80 default_server;
    access_log /var/log/nginx/access.log balanceo;
    client_max_body_size 32M;

    location / {
        proxy_pass http://servidores_web;
        # Si un servidor no contesta en 2 s se pasa al otro
        proxy_connect_timeout 2s;
        proxy_set_header Host \$http_host;
        proxy_set_header X-Forwarded-For \$remote_addr;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
}
CONF
ln -sf /etc/nginx/sites-available/balanceador /etc/nginx/sites-enabled/balanceador
rm -f /etc/nginx/sites-enabled/default

nginx -t
systemctl enable --quiet nginx
systemctl restart nginx
