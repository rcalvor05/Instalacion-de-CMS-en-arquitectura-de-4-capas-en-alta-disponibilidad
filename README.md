# WordPress en alta disponibilidad en 4 capas con pila LEMP

Rafael Calvo Romero - 2.º ASIR

## Índice

1. [Introducción](#1-introducción)
2. [Instalación y configuración paso a paso](#2-instalación-y-configuración-paso-a-paso)
3. [Comprobación del funcionamiento](#3-comprobación-del-funcionamiento)
4. [Cómo volver a arrancar el clúster Galera](#4-cómo-volver-a-arrancar-el-clúster-galera)
5. [Problemas encontrados](#5-problemas-encontrados)
6. [Bibliografía](#6-bibliografía)

## 1. Introducción

Se despliega el gestor de contenidos WordPress en una infraestructura en alta disponibilidad de cuatro capas basada en una pila LEMP (Linux, Nginx, MariaDB y PHP). La infraestructura se crea en local con Vagrant (box `debian/bookworm64`) y VirtualBox, y todas las máquinas se aprovisionan con scripts de Bash.

### Esquema

```
                  Anfitrión: http://localhost:8080
                                 |
                                 | puerto mapeado 8080 -> 80
Capa 1                  balanceadorRafael (Nginx)
                                 |
                  +--------------+--------------+
Capa 2     serverweb1Rafael              serverweb2Rafael     (Nginx)
                  +--------------+--------------+
                                 | NFS y FastCGI (TCP 9000)
                          serverNFSRafael (NFS + PHP-FPM)
                                 |
Capa 3                    proxyBBDDRafael (HAProxy)
                                 |
                 +---------------+---------------+
Capa 4   serverdatosRafael  serverdatos2Rafael  serverdatos3Rafael
                        (clúster MariaDB Galera)
```

### Direccionamiento IP

Todas las máquinas están en la red interna de VirtualBox `red_interna_rafael` (192.168.50.0/24), a la que el anfitrión no llega. Vagrant añade además a cada una su interfaz NAT de gestión, que solo se usa para `vagrant ssh` y para descargar paquetes. El único puerto de servicio mapeado es el del balanceador.

| Capa | Máquina | IP interna | RAM | Script |
|------|---------|------------|-----|--------|
| 1 | balanceadorRafael | 192.168.50.10 | 512 MB | `balanceador.sh` |
| 2 | serverweb1Rafael | 192.168.50.21 | 512 MB | `web.sh` |
| 2 | serverweb2Rafael | 192.168.50.22 | 512 MB | `web.sh` |
| 2 | serverNFSRafael | 192.168.50.30 | 512 MB | `nfs.sh` |
| 3 | proxyBBDDRafael | 192.168.50.40 | 512 MB | `haproxy.sh` |
| 4 | serverdatosRafael | 192.168.50.51 | 1024 MB | `db.sh` |
| 4 | serverdatos2Rafael | 192.168.50.52 | 1024 MB | `db.sh` |
| 4 | serverdatos3Rafael | 192.168.50.53 | 1024 MB | `db.sh` |

## 2. Instalación y configuración paso a paso

### 2.1. Despliegue

```bash
git clone https://github.com/rcalvor05/Instalacion-de-CMS-en-arquitectura-de-4-capas-en-alta-disponibilidad.git CMS-4-capas
cd CMS-4-capas
vagrant up
```

Si el fichero `.env` no existe, el `Vagrantfile` lo crea copiando `.env.example`, de modo que basta con ejecutar `vagrant up`. Para usar otras contraseñas, hay que crear `.env` antes del primer despliegue.

### 2.2. Variables y Vagrantfile

Las direcciones IP, el puerto y las credenciales están en el fichero `.env`. El `Vagrantfile` lo lee y pasa las variables a cada script:

```ruby
m.vm.provision "shell", path: "scripts/#{script}", env: VARIABLES
```

Las máquinas se definen en el orden en que deben crearse, para que cada una encuentre lo que necesita:

1. Los tres nodos del clúster.
2. HAProxy.
3. El servidor NFS, que instala WordPress y necesita la base de datos.
4. Los servidores web, que necesitan montar la carpeta por NFS.
5. El balanceador.

Los scripts se pueden volver a ejecutar con `vagrant provision`: los ficheros de configuración se reescriben enteros y, antes de instalar WordPress, crear usuarios o añadir líneas, se comprueba si ya existen.

### 2.3. Clúster MariaDB Galera (`scripts/db.sh`)

Se instalan los paquetes `mariadb-server`, `galera-4` y `rsync`, y se crea el fichero `/etc/mysql/mariadb.conf.d/60-galera.cnf` (ejemplo del primer nodo):

```ini
[mysqld]
bind-address             = 192.168.50.51
binlog_format            = ROW
default_storage_engine   = InnoDB
innodb_autoinc_lock_mode = 2

wsrep_on                 = ON
wsrep_provider           = /usr/lib/galera/libgalera_smm.so
wsrep_provider_options   = "gmcast.listen_addr=tcp://192.168.50.51:4567"
wsrep_cluster_name       = cluster_wordpress
wsrep_cluster_address    = gcomm://192.168.50.51,192.168.50.52,192.168.50.53
wsrep_node_address       = 192.168.50.51
wsrep_sst_method         = rsync
```

Con `bind-address` y `gmcast.listen_addr`, cada nodo escucha solo en la red interna. El primer nodo crea el clúster con `galera_new_cluster` y los otros dos se unen con `systemctl start mariadb`.

En el primer nodo se crean la base de datos y los usuarios, que Galera replica a los demás. El usuario de WordPress solo puede conectarse desde la IP de HAProxy:

```sql
CREATE DATABASE IF NOT EXISTS `wordpress` CHARACTER SET utf8mb4;
CREATE USER IF NOT EXISTS 'wp_user'@'192.168.50.40' IDENTIFIED BY '...';
GRANT ALL PRIVILEGES ON `wordpress`.* TO 'wp_user'@'192.168.50.40';
CREATE USER IF NOT EXISTS 'haproxy'@'192.168.50.40';
```

### 2.4. HAProxy (`scripts/haproxy.sh`)

Se instala `haproxy` y se configura en modo TCP para repartir las conexiones por turnos entre los tres nodos:

```
listen galera
    bind 192.168.50.40:3306
    balance roundrobin
    option mysql-check user haproxy
    server serverdatosRafael  192.168.50.51:3306 check
    server serverdatos2Rafael 192.168.50.52:3306 check
    server serverdatos3Rafael 192.168.50.53:3306 check
```

La opción `mysql-check` inicia sesión en cada nodo con el usuario `haproxy`, que no tiene privilegios. Si un nodo falla, HAProxy deja de enviarle conexiones. Además, con `timeout connect 2s`, `retries 3` y `option redispatch 1`, una conexión dirigida a un nodo que acaba de caer se reintenta en otro.

### 2.5. NFS, PHP-FPM y WordPress (`scripts/nfs.sh`)

Se instalan `nfs-kernel-server`, `php-fpm`, las extensiones de PHP que usa WordPress y `mariadb-client`.

**PHP-FPM** escucha en un socket TCP y solo admite a los dos servidores web (`/etc/php/8.2/fpm/pool.d/www.conf`):

```ini
listen = 192.168.50.30:9000
listen.allowed_clients = 192.168.50.21,192.168.50.22
```

También se amplía a 32 MB el tamaño máximo de las subidas.

**WordPress** se descarga en `/var/www/wordpress` con WP-CLI. El fichero `wp-config.php` usa HAProxy como servidor de base de datos (`DB_HOST`) y queda preparado para trabajar detrás del balanceador:

```php
define( 'WP_HOME', 'http://localhost:8080' );
define( 'WP_SITEURL', 'http://localhost:8080' );
if ( ( $_SERVER['HTTP_X_FORWARDED_PROTO'] ?? '' ) === 'https' ) {
    $_SERVER['HTTPS'] = 'on';
}
```

Después se instala WordPress con el título «El blog de Rafael», se activa el tema **Astra** y se publica la entrada «Mi infraestructura en 4 capas».

**NFS** exporta la carpeta únicamente a los dos servidores web, con `root_squash` (`/etc/exports.d/wordpress.exports`):

```
/var/www/wordpress 192.168.50.21(rw,sync,no_subtree_check,root_squash) 192.168.50.22(rw,sync,no_subtree_check,root_squash)
```

### 2.6. Servidores web (`scripts/web.sh`)

Se instalan `nginx` y `nfs-common`. La carpeta de WordPress se monta en cada arranque gracias a esta línea de `/etc/fstab`:

```
192.168.50.30:/var/www/wordpress /var/www/wordpress nfs defaults,_netdev 0 0
```

El sitio de Nginx añade la cabecera `X-Servidor` con el nombre de la máquina, registra la IP del visitante en lugar de la del balanceador y envía el código PHP a PHP-FPM:

```nginx
server {
    listen 80 default_server;
    root /var/www/wordpress;
    index index.php;
    client_max_body_size 32M;

    set_real_ip_from 192.168.50.10;
    real_ip_header X-Forwarded-For;
    add_header X-Servidor serverweb1Rafael always;

    location / {
        try_files $uri $uri/ /index.php?$args;
    }
    location ~ \.php$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass 192.168.50.30:9000;
    }
}
```

### 2.7. Balanceador (`scripts/balanceador.sh`)

Se instala `nginx` y se configura como proxy inverso. Si un servidor web no responde, la petición pasa al otro, y el log indica a qué servidor se ha enviado cada una:

```nginx
upstream servidores_web {
    server 192.168.50.21:80;
    server 192.168.50.22:80;
}

log_format balanceo '$remote_addr - [$time_local] "$request" $status servidor=$upstream_addr';

server {
    listen 80 default_server;
    access_log /var/log/nginx/access.log balanceo;
    client_max_body_size 32M;

    location / {
        proxy_pass http://servidores_web;
        proxy_connect_timeout 2s;
        proxy_set_header Host $http_host;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
```

La IP del visitante que aparece en los logs es `10.0.2.2`, que es la dirección con la que la NAT de VirtualBox presenta al equipo anfitrión.

## 3. Comprobación del funcionamiento

Las siguientes imágenes se han generado a partir de la salida real de las órdenes ejecutadas desde el anfitrión sobre un mismo despliegue. Cada una incluye la orden utilizada; la contraseña de la base de datos se ha sustituido por `<DB_PASS>`.

**Estado de las máquinas y puertos mapeados.** Solo el balanceador tiene mapeado un puerto de servicio; el puerto 22 es el que usa `vagrant ssh`.

![Estado de las máquinas y puertos](img/01-estado.png)

**Conectividad entre todas las máquinas:**

![Ping entre máquinas](img/02-ping.png)

**Carpeta montada por NFS en los servidores web:**

![Salida de df -h](img/03-df.png)

**PHP-FPM escuchando por TCP en serverNFSRafael:**

![Salida de ss -tlnp](img/04-ss.png)

**Estado del clúster en los tres nodos:**

![Estado del clúster](img/05-cluster.png)

**Reparto de conexiones con HAProxy y acceso directo denegado:**

![Pruebas de HAProxy](img/06-haproxy.png)

**WordPress desde el anfitrión:**

![Página principal de WordPress](img/07-wordpress.png)

**Reparto entre los servidores web y logs:**

![Cabeceras y logs](img/08-reparto.png)

**Imagen subida a WordPress y visible en los dos servidores web:**

![Imagen en los dos servidores](img/09-imagen.png)

**Caída y recuperación de un servidor web:**

![Caída de serverweb1](img/10-caida-web.png)

**Entrada publicada y replicada en los tres nodos:**

![Replicación de una entrada](img/11-replica.png)

**Caída y recuperación de un nodo del clúster:**

![Caída de un nodo](img/12-caida-nodo.png)

## 4. Cómo volver a arrancar el clúster Galera

Si se apagan todas las máquinas (`vagrant halt`), al volver a encenderlas con `vagrant up` el servicio `mariadb` falla en los tres nodos, porque ninguno puede unirse a un clúster que todavía no existe. Hay que crearlo de nuevo a partir del último nodo que se apagó, que es el que tiene los datos más recientes.

1. Buscar el nodo que tiene `safe_to_bootstrap: 1` (con `vagrant halt` suele ser `serverdatosRafael`):

   ```bash
   vagrant ssh serverdatosRafael -c "sudo cat /var/lib/mysql/grastate.dat"
   ```

2. Crear el clúster en ese nodo:

   ```bash
   vagrant ssh serverdatosRafael -c "sudo galera_new_cluster"
   ```

3. Arrancar MariaDB en los otros dos:

   ```bash
   vagrant ssh serverdatos2Rafael -c "sudo systemctl start mariadb"
   vagrant ssh serverdatos3Rafael -c "sudo systemctl start mariadb"
   ```

4. Comprobar que el tamaño del clúster es 3:

   ```bash
   vagrant ssh serverdatos3Rafael -c "sudo mariadb -e \"show status like 'wsrep_cluster_size'\""
   ```

![Recuperación del clúster](img/13-arranque.png)

Si ningún nodo tiene `safe_to_bootstrap: 1` (por ejemplo, tras un corte de luz), se ejecuta `sudo galera_recovery` en los tres, se elige el que muestre el número de secuencia más alto, se cambia en él `safe_to_bootstrap` a `1` y se continúa desde el paso 2.

## 5. Problemas encontrados

| Problema | Solución |
|----------|----------|
| La entrada creada con WP-CLI aparecía sin autor, porque `wp post create` no asigna ninguno por defecto. | Indicar el identificador del administrador con `--post_author`. |
| Al apagar un nodo del clúster, alguna petición tardaba 20 segundos y devolvía un error 500, porque HAProxy seguía intentando conectar con el nodo caído antes de marcarlo como tal. | Reducir `timeout connect` a 2 segundos y añadir `retries 3` y `option redispatch 1` para reintentar en otro nodo. |
| El fichero `.env` no se sube al repositorio, por lo que un clon recién hecho no tendría las variables. | El `Vagrantfile` crea `.env` a partir de `.env.example` si no existe. |

## 6. Bibliografía

- Vagrant, documentación oficial: <https://developer.hashicorp.com/vagrant/docs>
- Nginx, balanceo de carga HTTP: <https://nginx.org/en/docs/http/load_balancing.html>
- Nginx, módulo *realip*: <https://nginx.org/en/docs/http/ngx_http_realip_module.html>
- MariaDB, Galera Cluster: <https://mariadb.com/kb/en/galera-cluster/>
- HAProxy, manual de configuración: <https://docs.haproxy.org/2.6/configuration.html>
- WP-CLI, referencia de órdenes: <https://developer.wordpress.org/cli/commands/>
- WordPress detrás de un proxy inverso: <https://developer.wordpress.org/advanced-administration/security/https/>
- Manual de `exports` (NFS): <https://manpages.debian.org/bookworm/nfs-kernel-server/exports.5.en.html>

### Uso de herramientas de inteligencia artificial

| Herramienta | Para qué | Fecha |
|-------------|----------|-------|
| Claude Code (modelo Claude Sonnet 5.5) | Redacción de los scripts, el `Vagrantfile` y este documento, pruebas de la infraestructura y generación de las imágenes a partir de la salida de las órdenes. | 13/12/2026 |
| Claude Code (modelo Claude Opus 5.5) | Revisión de la práctica frente a los requisitos del enunciado. | 13/12/2026 |
