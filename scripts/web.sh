#!/bin/bash
# Servidor web Nginx (mismo script para los dos)
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
WP_DIR=/var/www/wordpress

apt-get update -qq
apt-get install -y -qq nginx nfs-common >/dev/null

# Carpeta de WordPress compartida por NFS, montada en cada arranque
mkdir -p $WP_DIR
grep -q " $WP_DIR nfs " /etc/fstab || echo "$IP_NFS:$WP_DIR $WP_DIR nfs defaults,_netdev 0 0" >> /etc/fstab
mountpoint -q $WP_DIR || mount $WP_DIR

cat > /etc/nginx/sites-available/wordpress <<CONF
server {
    listen 80 default_server;
    root $WP_DIR;
    index index.php;
    client_max_body_size 32M;

    # IP del visitante en los logs, no la del balanceador
    set_real_ip_from $IP_BALANCEADOR;
    real_ip_header X-Forwarded-For;

    # Indica qué servidor ha respondido
    add_header X-Servidor $(hostname) always;

    location / {
        try_files \$uri \$uri/ /index.php?\$args;
    }

    # El PHP lo ejecuta PHP-FPM en serverNFS
    location ~ \.php\$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass $IP_NFS:9000;
    }
}
CONF
ln -sf /etc/nginx/sites-available/wordpress /etc/nginx/sites-enabled/wordpress
rm -f /etc/nginx/sites-enabled/default

nginx -t
systemctl enable --quiet nginx
systemctl restart nginx
