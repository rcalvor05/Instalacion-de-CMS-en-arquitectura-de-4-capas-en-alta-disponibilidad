#!/bin/bash
# Nodo del clúster MariaDB Galera (mismo script para los tres nodos)
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

apt-get update -qq
apt-get install -y -qq mariadb-server galera-4 rsync >/dev/null

# IP de este nodo según su nombre
case "$(hostname)" in
  serverdatosRafael)  MI_IP=$IP_DB1 ;;
  serverdatos2Rafael) MI_IP=$IP_DB2 ;;
  serverdatos3Rafael) MI_IP=$IP_DB3 ;;
esac

# Configuración de Galera. MariaDB y Galera escuchan solo en la red interna
CONF=/etc/mysql/mariadb.conf.d/60-galera.cnf
NUEVA="[mysqld]
bind-address             = $MI_IP
binlog_format            = ROW
default_storage_engine   = InnoDB
innodb_autoinc_lock_mode = 2

wsrep_on                 = ON
wsrep_provider           = /usr/lib/galera/libgalera_smm.so
wsrep_provider_options   = \"gmcast.listen_addr=tcp://$MI_IP:4567\"
wsrep_cluster_name       = $CLUSTER_NAME
wsrep_cluster_address    = gcomm://$IP_DB1,$IP_DB2,$IP_DB3
wsrep_node_address       = $MI_IP
wsrep_sst_method         = rsync"

# Solo se para el servicio si la configuración ha cambiado
if [ "$(cat $CONF 2>/dev/null)" != "$NUEVA" ]; then
  echo "$NUEVA" > $CONF
  systemctl stop mariadb
fi

if ! systemctl is-active --quiet mariadb; then
  # El primer nodo crea el clúster solo si no hay ningún otro nodo en marcha
  if [ "$MI_IP" = "$IP_DB1" ] \
     && ! timeout 2 bash -c "</dev/tcp/$IP_DB2/4567" 2>/dev/null \
     && ! timeout 2 bash -c "</dev/tcp/$IP_DB3/4567" 2>/dev/null; then
    galera_new_cluster
  else
    systemctl start mariadb
  fi
fi
systemctl enable --quiet mariadb

# Base de datos y usuarios: se crean en el primer nodo y Galera los replica.
# Los usuarios solo pueden entrar desde la IP de HAProxy
if [ "$MI_IP" = "$IP_DB1" ]; then
  mariadb <<SQL
CREATE DATABASE IF NOT EXISTS \`$DB_NAME\` CHARACTER SET utf8mb4;
CREATE USER IF NOT EXISTS '$DB_USER'@'$IP_PROXY' IDENTIFIED BY '$DB_PASS';
GRANT ALL PRIVILEGES ON \`$DB_NAME\`.* TO '$DB_USER'@'$IP_PROXY';
-- Usuario sin privilegios para las comprobaciones de estado de HAProxy
CREATE USER IF NOT EXISTS 'haproxy'@'$IP_PROXY';
SQL
fi
