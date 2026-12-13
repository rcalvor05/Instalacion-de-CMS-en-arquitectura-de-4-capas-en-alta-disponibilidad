#!/bin/bash
# Servidor NFS + PHP-FPM + instalación de WordPress
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
WP_DIR=/var/www/wordpress

apt-get update -qq
apt-get install -y -qq nfs-kernel-server php-fpm php-mysql php-curl php-gd \
  php-mbstring php-xml php-zip php-intl mariadb-client curl >/dev/null
PHP_V=$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')

# --- PHP-FPM: socket TCP y solo los dos servidores web ---
POOL=/etc/php/$PHP_V/fpm/pool.d/www.conf
sed -i "s|^listen = .*|listen = $IP_NFS:9000|" $POOL
sed -i "s|^;\?listen.allowed_clients = .*|listen.allowed_clients = $IP_WEB1,$IP_WEB2|" $POOL
# Tamaño máximo de las subidas
printf 'upload_max_filesize = 32M\npost_max_size = 32M\n' > /etc/php/$PHP_V/fpm/conf.d/99-subidas.ini
systemctl enable --quiet php$PHP_V-fpm
systemctl restart php$PHP_V-fpm

# --- WordPress con WP-CLI ---
if [ ! -x /usr/local/bin/wp ]; then
  curl -fsSL -o /usr/local/bin/wp https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar
  chmod +x /usr/local/bin/wp
fi
mkdir -p $WP_DIR
chown www-data:www-data $WP_DIR
wpcli() { runuser -u www-data -- env WP_CLI_CACHE_DIR=/tmp/wp-cli wp --path=$WP_DIR "$@"; }

[ -f $WP_DIR/wp-load.php ] || wpcli core download

# Espera a que HAProxy vea algún nodo disponible
for _ in $(seq 30); do
  mariadb -h "$IP_PROXY" -u "$DB_USER" -p"$DB_PASS" -e 'SELECT 1' >/dev/null 2>&1 && break
  sleep 2
done

# wp-config.php: base de datos a través de HAProxy y ajustes para el balanceador
if [ ! -f $WP_DIR/wp-config.php ]; then
  wpcli config create --dbname="$DB_NAME" --dbuser="$DB_USER" --dbpass="$DB_PASS" \
    --dbhost="$IP_PROXY" --extra-php <<PHP
// URL pública: la del puerto mapeado del balanceador
define( 'WP_HOME', '$WP_URL' );
define( 'WP_SITEURL', '$WP_URL' );
// Protocolo original de la petición que envía el balanceador
if ( ( \$_SERVER['HTTP_X_FORWARDED_PROTO'] ?? '' ) === 'https' ) {
    \$_SERVER['HTTPS'] = 'on';
}
PHP
fi

wpcli core is-installed || wpcli core install --url="$WP_URL" --title="$WP_TITULO" \
  --admin_user="$WP_ADMIN" --admin_password="$WP_ADMIN_PASS" \
  --admin_email="$WP_ADMIN_EMAIL" --skip-email

# Personalización: tema distinto del que trae por defecto y una entrada propia
wpcli theme is-active astra || wpcli theme install astra --activate
TITULO_ENTRADA="Mi infraestructura en 4 capas"
if [ -z "$(wpcli post list --post_type=post --title="$TITULO_ENTRADA" --format=ids)" ]; then
  wpcli post create --post_author="$(wpcli user get "$WP_ADMIN" --field=ID)" --post_status=publish --post_title="$TITULO_ENTRADA" \
    --post_content="Este WordPress funciona en alta disponibilidad con Nginx, NFS, PHP-FPM, HAProxy y un clúster MariaDB Galera."
fi

# --- NFS: exportación solo para los dos servidores web ---
mkdir -p /etc/exports.d
cat > /etc/exports.d/wordpress.exports <<EXP
$WP_DIR $IP_WEB1(rw,sync,no_subtree_check,root_squash) $IP_WEB2(rw,sync,no_subtree_check,root_squash)
EXP
systemctl enable --quiet nfs-kernel-server
exportfs -ra
