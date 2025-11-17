#!/usr/bin/env bash
#===============================================================================
# Script: identitygate-install.sh
# Description: Installation et configuration de la plateforme IdentityGate
#              (Keycloak IdP) sur Debian 13 pour le domaine idp.secure.logabax.fr
# Auteur: IdentityGate Setup Script
# Date: 2025
#===============================================================================

set -e  # Arrêt immédiat en cas d'erreur

#===============================================================================
# VARIABLES GLOBALES
#===============================================================================

DOMAIN="idp.secure.logabax.fr"
KEYCLOAK_INSTALL_DIR="/opt/keycloak"
KEYCLOAK_VERSION="26.0.7"  # Version stable Keycloak Quarkus
KEYCLOAK_DOWNLOAD_URL="https://github.com/keycloak/keycloak/releases/download/${KEYCLOAK_VERSION}/keycloak-${KEYCLOAK_VERSION}.tar.gz"

DB_NAME="keycloak"
DB_USER="keycloak"
DB_PASSWORD=$(tr -dc 'A-Za-z0-9!@#$%^&*' < /dev/urandom | head -c 32)

KEYCLOAK_ADMIN_USER="kc_admin"
KEYCLOAK_ADMIN_PASSWORD=$(tr -dc 'A-Za-z0-9!@#$%^&*' < /dev/urandom | head -c 32)

BACKUP_DIR="/var/backups/postgresql/keycloak"
CREDENTIALS_DIR="/root"

# Variable pour restreindre SSH à un sous-réseau spécifique (commenté par défaut)
# Décommentez et modifiez si vous souhaitez restreindre l'accès SSH
# ADMIN_SSH_ALLOWED_SUBNET="192.168.1.0/24"

COLOR_GREEN='\033[0;32m'
COLOR_YELLOW='\033[1;33m'
COLOR_RED='\033[0;31m'
COLOR_RESET='\033[0m'

DNS_CHECK_PASSED=true

#===============================================================================
# FONCTIONS UTILITAIRES
#===============================================================================

log_info() {
    echo -e "${COLOR_GREEN}[INFO]${COLOR_RESET} $1"
}

log_warn() {
    echo -e "${COLOR_YELLOW}[WARN]${COLOR_RESET} $1"
}

log_error() {
    echo -e "${COLOR_RED}[ERROR]${COLOR_RESET} $1"
}

#===============================================================================
# A. PRÉ-REQUIS & VÉRIFICATIONS
#===============================================================================

log_info "=========================================="
log_info "IdentityGate - Installation Script"
log_info "Domaine: ${DOMAIN}"
log_info "=========================================="

# Vérification root
if [[ $EUID -ne 0 ]]; then
   log_error "Ce script doit être exécuté en tant que root"
   exit 1
fi

log_info "Vérification root: OK"

# Vérification DNS
log_info "Vérification DNS pour ${DOMAIN}..."
if command -v dig &> /dev/null; then
    RESOLVED_IP=$(dig +short ${DOMAIN} | tail -n1)
    SERVER_IP=$(hostname -I | awk '{print $1}')

    if [[ -z "$RESOLVED_IP" ]]; then
        log_warn "Impossible de résoudre ${DOMAIN}"
        DNS_CHECK_PASSED=false
    elif [[ "$RESOLVED_IP" != "$SERVER_IP" ]]; then
        log_warn "Le domaine ${DOMAIN} pointe vers ${RESOLVED_IP}, mais l'IP du serveur est ${SERVER_IP}"
        log_warn "Let's Encrypt risque d'échouer si le DNS n'est pas correctement configuré"
        DNS_CHECK_PASSED=false
    else
        log_info "Vérification DNS: OK (${RESOLVED_IP})"
    fi
else
    log_warn "L'outil 'dig' n'est pas installé, impossible de vérifier le DNS"
    DNS_CHECK_PASSED=false
fi

# Mise à jour du système
log_info "Mise à jour du système..."
apt update -qq
apt upgrade -y -qq

# Installation des paquets de base
log_info "Installation des paquets de base..."
apt install -y -qq curl wget git vim unzip net-tools software-properties-common \
    ca-certificates gnupg lsb-release tar gzip openssl

# Configuration du fuseau horaire
log_info "Configuration du fuseau horaire (Europe/Paris)..."
timedatectl set-timezone Europe/Paris

# Installation et activation NTP
log_info "Installation et activation de la synchronisation NTP..."
apt install -y -qq systemd-timesyncd
systemctl enable systemd-timesyncd
systemctl start systemd-timesyncd
timedatectl set-ntp true

log_info "Pré-requis installés avec succès"

#===============================================================================
# B. INSTALLATION DE POSTGRESQL
#===============================================================================

log_info "=========================================="
log_info "Installation de PostgreSQL"
log_info "=========================================="

apt install -y -qq postgresql postgresql-contrib

# Activation et démarrage
systemctl enable postgresql
systemctl start postgresql

# Attendre que PostgreSQL soit prêt
sleep 3

# Création de la base et de l'utilisateur
log_info "Création de la base de données et de l'utilisateur Keycloak..."

sudo -u postgres psql <<EOF
CREATE DATABASE ${DB_NAME};
CREATE USER ${DB_USER} WITH ENCRYPTED PASSWORD '${DB_PASSWORD}';
GRANT ALL PRIVILEGES ON DATABASE ${DB_NAME} TO ${DB_USER};
\c ${DB_NAME}
GRANT ALL ON SCHEMA public TO ${DB_USER};
EOF

# Configuration de PostgreSQL pour écouter uniquement sur localhost
log_info "Configuration de PostgreSQL (écoute localhost uniquement)..."

PG_CONF_DIR=$(sudo -u postgres psql -t -P format=unaligned -c 'SHOW config_file' | xargs dirname)
PG_HBA_CONF="${PG_CONF_DIR}/pg_hba.conf"
PG_CONF="${PG_CONF_DIR}/postgresql.conf"

# Backup des fichiers de configuration
cp ${PG_CONF} ${PG_CONF}.backup
cp ${PG_HBA_CONF} ${PG_HBA_CONF}.backup

# Modification de postgresql.conf pour écouter sur localhost uniquement
sed -i "s/#listen_addresses = 'localhost'/listen_addresses = 'localhost'/" ${PG_CONF}
sed -i "s/listen_addresses = '\*'/listen_addresses = 'localhost'/" ${PG_CONF}

# Configuration de pg_hba.conf
cat > ${PG_HBA_CONF} <<EOF
# PostgreSQL Client Authentication Configuration File
# TYPE  DATABASE        USER            ADDRESS                 METHOD

# Local connections
local   all             postgres                                peer
local   all             all                                     peer

# IPv4 local connections
host    ${DB_NAME}      ${DB_USER}      127.0.0.1/32            scram-sha-256
host    all             postgres        127.0.0.1/32            scram-sha-256

# IPv6 local connections
host    all             all             ::1/128                 scram-sha-256
EOF

# Redémarrage de PostgreSQL
systemctl restart postgresql

# Stockage des credentials
log_info "Stockage des identifiants PostgreSQL..."
cat > ${CREDENTIALS_DIR}/keycloak-db-credentials.txt <<EOF
# Identifiants PostgreSQL pour Keycloak
# Généré le: $(date)

Database: ${DB_NAME}
User: ${DB_USER}
Password: ${DB_PASSWORD}
Host: localhost
Port: 5432

# Chaîne de connexion JDBC:
jdbc:postgresql://localhost:5432/${DB_NAME}
EOF

chmod 600 ${CREDENTIALS_DIR}/keycloak-db-credentials.txt

log_info "PostgreSQL installé et configuré avec succès"

#===============================================================================
# C. INSTALLATION DE KEYCLOAK (QUARKUS)
#===============================================================================

log_info "=========================================="
log_info "Installation de Keycloak ${KEYCLOAK_VERSION}"
log_info "=========================================="

# Création de l'utilisateur système keycloak
log_info "Création de l'utilisateur système 'keycloak'..."
if ! id -u keycloak &>/dev/null; then
    useradd -r -s /usr/sbin/nologin -d ${KEYCLOAK_INSTALL_DIR} -m keycloak
fi

# Téléchargement de Keycloak
log_info "Téléchargement de Keycloak depuis ${KEYCLOAK_DOWNLOAD_URL}..."
cd /tmp
wget -q --show-progress ${KEYCLOAK_DOWNLOAD_URL} -O keycloak.tar.gz

# Extraction
log_info "Extraction de Keycloak..."
tar -xzf keycloak.tar.gz

# Installation dans /opt/keycloak
if [[ -d ${KEYCLOAK_INSTALL_DIR} ]]; then
    log_warn "Le répertoire ${KEYCLOAK_INSTALL_DIR} existe déjà, sauvegarde en .old"
    mv ${KEYCLOAK_INSTALL_DIR} ${KEYCLOAK_INSTALL_DIR}.old.$(date +%Y%m%d%H%M%S)
fi

mv keycloak-${KEYCLOAK_VERSION} ${KEYCLOAK_INSTALL_DIR}

# Attribution des droits
chown -R keycloak:keycloak ${KEYCLOAK_INSTALL_DIR}

# Configuration de Keycloak
log_info "Configuration de Keycloak..."

# Création du fichier de configuration
cat > ${KEYCLOAK_INSTALL_DIR}/conf/keycloak.conf <<EOF
# Keycloak Configuration for IdentityGate
# Generated: $(date)

# Database (PostgreSQL)
db=postgres
db-username=${DB_USER}
db-password=${DB_PASSWORD}
db-url=jdbc:postgresql://localhost:5432/${DB_NAME}

# Hostname
hostname=${DOMAIN}
hostname-strict=false
hostname-strict-https=false

# HTTP
http-enabled=true
http-host=127.0.0.1
http-port=8080

# HTTPS (géré par NGINX reverse proxy)
proxy=edge

# Logging
log-level=INFO
log-console-output=default

# Health
health-enabled=true

# Metrics
metrics-enabled=true
EOF

# Création du compte admin initial
log_info "Création du compte administrateur Keycloak..."
export KEYCLOAK_ADMIN=${KEYCLOAK_ADMIN_USER}
export KEYCLOAK_ADMIN_PASSWORD=${KEYCLOAK_ADMIN_PASSWORD}

# Build de Keycloak avec la configuration
log_info "Build de Keycloak (peut prendre quelques minutes)..."
cd ${KEYCLOAK_INSTALL_DIR}
sudo -u keycloak bash -c "export KEYCLOAK_ADMIN=${KEYCLOAK_ADMIN_USER}; export KEYCLOAK_ADMIN_PASSWORD=${KEYCLOAK_ADMIN_PASSWORD}; ${KEYCLOAK_INSTALL_DIR}/bin/kc.sh build"

# Stockage des credentials admin
cat > ${CREDENTIALS_DIR}/keycloak-admin-credentials.txt <<EOF
# Identifiants Administrateur Keycloak
# Généré le: $(date)

URL: https://${DOMAIN}
Admin User: ${KEYCLOAK_ADMIN_USER}
Admin Password: ${KEYCLOAK_ADMIN_PASSWORD}

Console d'administration: https://${DOMAIN}/admin
EOF

chmod 600 ${CREDENTIALS_DIR}/keycloak-admin-credentials.txt

log_info "Keycloak installé et configuré avec succès"

#===============================================================================
# D. SERVICE SYSTEMD
#===============================================================================

log_info "=========================================="
log_info "Création du service systemd"
log_info "=========================================="

cat > /etc/systemd/system/keycloak.service <<EOF
[Unit]
Description=Keycloak Identity Provider (IdentityGate)
After=network.target postgresql.service
Wants=postgresql.service

[Service]
Type=idle
User=keycloak
Group=keycloak
WorkingDirectory=${KEYCLOAK_INSTALL_DIR}

Environment="KEYCLOAK_ADMIN=${KEYCLOAK_ADMIN_USER}"
Environment="KEYCLOAK_ADMIN_PASSWORD=${KEYCLOAK_ADMIN_PASSWORD}"

ExecStart=${KEYCLOAK_INSTALL_DIR}/bin/kc.sh start

Restart=on-failure
RestartSec=10
StandardOutput=journal
StandardError=journal
SyslogIdentifier=keycloak

# Sécurité
NoNewPrivileges=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOF

# Rechargement de systemd et activation du service
systemctl daemon-reload
systemctl enable keycloak

log_info "Démarrage de Keycloak..."
systemctl start keycloak

# Attente du démarrage de Keycloak
log_info "Attente du démarrage de Keycloak (peut prendre 30-60 secondes)..."
for i in {1..60}; do
    if curl -sf http://localhost:8080/health/ready &>/dev/null; then
        log_info "Keycloak est prêt!"
        break
    fi
    sleep 2
done

#===============================================================================
# E. NGINX + LET'S ENCRYPT
#===============================================================================

log_info "=========================================="
log_info "Installation et configuration de NGINX"
log_info "=========================================="

apt install -y -qq nginx certbot python3-certbot-nginx

# Création de la configuration NGINX
log_info "Création de la configuration NGINX pour ${DOMAIN}..."

cat > /etc/nginx/sites-available/${DOMAIN} <<'NGINXCONF'
# IdentityGate - Keycloak Reverse Proxy Configuration

# Redirection HTTP vers HTTPS
server {
    listen 80;
    listen [::]:80;
    server_name idp.secure.logabax.fr;

    # Let's Encrypt ACME Challenge
    location /.well-known/acme-challenge/ {
        root /var/www/html;
    }

    # Redirection vers HTTPS
    location / {
        return 301 https://$server_name$request_uri;
    }
}

# Configuration HTTPS
server {
    listen 443 ssl http2;
    listen [::]:443 ssl http2;
    server_name idp.secure.logabax.fr;

    # Certificats SSL (seront générés par certbot)
    ssl_certificate /etc/letsencrypt/live/idp.secure.logabax.fr/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/idp.secure.logabax.fr/privkey.pem;

    # SSL Configuration (Mozilla Intermediate)
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers 'ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-CHACHA20-POLY1305:ECDHE-RSA-CHACHA20-POLY1305:DHE-RSA-AES128-GCM-SHA256:DHE-RSA-AES256-GCM-SHA384';
    ssl_prefer_server_ciphers off;
    ssl_session_cache shared:SSL:10m;
    ssl_session_timeout 10m;
    ssl_stapling on;
    ssl_stapling_verify on;

    # Security Headers
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header X-XSS-Protection "1; mode=block" always;
    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
    add_header Content-Security-Policy "default-src 'self' 'unsafe-inline' 'unsafe-eval'; img-src 'self' data: https:; font-src 'self' data:; connect-src 'self';" always;

    # Logging
    access_log /var/log/nginx/keycloak-access.log;
    error_log /var/log/nginx/keycloak-error.log;

    # Keycloak Reverse Proxy
    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_http_version 1.1;

        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-Host $host;
        proxy_set_header X-Forwarded-Port $server_port;

        proxy_buffer_size 128k;
        proxy_buffers 4 256k;
        proxy_busy_buffers_size 256k;

        proxy_connect_timeout 90;
        proxy_send_timeout 90;
        proxy_read_timeout 90;
    }

    # Health check endpoint
    location /health {
        proxy_pass http://127.0.0.1:8080/health;
        access_log off;
    }
}
NGINXCONF

# Activation du site
ln -sf /etc/nginx/sites-available/${DOMAIN} /etc/nginx/sites-enabled/

# Suppression du site par défaut
rm -f /etc/nginx/sites-enabled/default

# Test de la configuration NGINX
log_info "Test de la configuration NGINX..."
nginx -t

# Redémarrage de NGINX
systemctl restart nginx
systemctl enable nginx

# Génération du certificat Let's Encrypt
if [[ "$DNS_CHECK_PASSED" == true ]]; then
    log_info "Génération du certificat Let's Encrypt pour ${DOMAIN}..."

    # Création du répertoire webroot si nécessaire
    mkdir -p /var/www/html

    # Obtention du certificat
    certbot --nginx -d ${DOMAIN} --non-interactive --agree-tos --register-unsafely-without-email --redirect

    # Configuration du renouvellement automatique (cron)
    log_info "Configuration du renouvellement automatique..."
    (crontab -l 2>/dev/null; echo "0 3 * * * /usr/bin/certbot renew --quiet --post-hook 'systemctl reload nginx'") | crontab -

    log_info "Certificat Let's Encrypt généré avec succès"
else
    log_warn "Génération du certificat Let's Encrypt ignorée (problème DNS détecté)"
    log_warn "Vous devrez générer le certificat manuellement avec:"
    log_warn "  certbot --nginx -d ${DOMAIN}"

    # Configuration temporaire sans SSL pour les tests
    cat > /etc/nginx/sites-available/${DOMAIN} <<NGINXCONF_TEMP
server {
    listen 80;
    listen [::]:80;
    server_name ${DOMAIN};

    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
}
NGINXCONF_TEMP

    nginx -t && systemctl reload nginx
fi

#===============================================================================
# F. SÉCURISATION RÉSEAU & SSH
#===============================================================================

log_info "=========================================="
log_info "Configuration du pare-feu (UFW)"
log_info "=========================================="

apt install -y -qq ufw

# Configuration UFW
ufw --force reset
ufw default deny incoming
ufw default allow outgoing

# Autorisation SSH
if [[ -n "${ADMIN_SSH_ALLOWED_SUBNET:-}" ]]; then
    log_info "Restriction SSH au sous-réseau: ${ADMIN_SSH_ALLOWED_SUBNET}"
    ufw allow from ${ADMIN_SSH_ALLOWED_SUBNET} to any port 22 proto tcp
else
    ufw allow 22/tcp
fi

# Autorisation HTTP et HTTPS
ufw allow 80/tcp
ufw allow 443/tcp

# Activation UFW
ufw --force enable

log_info "Pare-feu UFW configuré et activé"

# Installation et configuration de Fail2ban
log_info "Installation de Fail2ban..."
apt install -y -qq fail2ban

# Configuration de Fail2ban pour SSH
cat > /etc/fail2ban/jail.local <<EOF
[DEFAULT]
bantime = 3600
findtime = 600
maxretry = 5
destemail = root@localhost
sendername = Fail2Ban-IdentityGate
action = %(action_mwl)s

[sshd]
enabled = true
port = 22
logpath = %(sshd_log)s
backend = %(sshd_backend)s
EOF

# Démarrage de Fail2ban
systemctl enable fail2ban
systemctl start fail2ban

log_info "Fail2ban configuré et activé"

#===============================================================================
# G. SAUVEGARDES & LOGS
#===============================================================================

log_info "=========================================="
log_info "Configuration des sauvegardes"
log_info "=========================================="

# Création du répertoire de backup
mkdir -p ${BACKUP_DIR}
chmod 700 ${BACKUP_DIR}

# Création du script de backup
cat > /usr/local/sbin/backup-keycloak-db.sh <<'BACKUPSCRIPT'
#!/usr/bin/env bash
#===============================================================================
# Script de sauvegarde PostgreSQL pour Keycloak
#===============================================================================

set -e

BACKUP_DIR="/var/backups/postgresql/keycloak"
DB_NAME="keycloak"
RETENTION_DAYS=7
TIMESTAMP=$(date +%Y%m%d-%H%M)
BACKUP_FILE="${BACKUP_DIR}/keycloak-${TIMESTAMP}.sql"

# Création du backup
sudo -u postgres pg_dump ${DB_NAME} | gzip > ${BACKUP_FILE}.gz

# Vérification
if [[ -f ${BACKUP_FILE}.gz ]]; then
    echo "[$(date)] Backup réussi: ${BACKUP_FILE}.gz"
else
    echo "[$(date)] ERREUR: Échec du backup" >&2
    exit 1
fi

# Suppression des anciens backups
find ${BACKUP_DIR} -name "keycloak-*.sql.gz" -type f -mtime +${RETENTION_DAYS} -delete

echo "[$(date)] Anciens backups supprimés (rétention: ${RETENTION_DAYS} jours)"
BACKUPSCRIPT

chmod 700 /usr/local/sbin/backup-keycloak-db.sh

# Ajout du cron pour backup quotidien à 3h du matin
(crontab -l 2>/dev/null | grep -v backup-keycloak-db.sh; echo "0 3 * * * /usr/local/sbin/backup-keycloak-db.sh >> /var/log/keycloak-backup.log 2>&1") | crontab -

log_info "Script de sauvegarde configuré (cron quotidien à 3h00)"

# Test du backup
log_info "Exécution d'un premier backup..."
/usr/local/sbin/backup-keycloak-db.sh

#===============================================================================
# H. FIN DE SCRIPT - RÉSUMÉ
#===============================================================================

log_info "=========================================="
log_info "Installation terminée avec succès!"
log_info "=========================================="

echo ""
echo "╔════════════════════════════════════════════════════════════════════╗"
echo "║                  IdentityGate - Installation Complete              ║"
echo "╚════════════════════════════════════════════════════════════════════╝"
echo ""
echo "🌐 URL d'accès:"
if [[ "$DNS_CHECK_PASSED" == true ]]; then
    echo "   https://${DOMAIN}"
    echo "   Console admin: https://${DOMAIN}/admin"
else
    echo "   ⚠️  http://${DOMAIN} (HTTP uniquement - DNS non configuré)"
    echo "   Console admin: http://${DOMAIN}/admin"
fi
echo ""
echo "📁 Fichiers de credentials:"
echo "   ${CREDENTIALS_DIR}/keycloak-db-credentials.txt"
echo "   ${CREDENTIALS_DIR}/keycloak-admin-credentials.txt"
echo ""
echo "🔐 Identifiants Administrateur Keycloak:"
echo "   User: ${KEYCLOAK_ADMIN_USER}"
echo "   Password: ${KEYCLOAK_ADMIN_PASSWORD}"
echo ""
echo "📊 Commandes utiles:"
echo "   systemctl status keycloak"
echo "   systemctl status nginx"
echo "   systemctl status postgresql"
echo "   journalctl -u keycloak -f"
echo ""
echo "💾 Sauvegardes:"
echo "   Répertoire: ${BACKUP_DIR}"
echo "   Script: /usr/local/sbin/backup-keycloak-db.sh"
echo "   Cron: Quotidien à 3h00"
echo ""
echo "🔧 Prochaines étapes:"
echo "   1. Vérifier l'accès à https://${DOMAIN}/admin"
echo "   2. Exécuter configure-keycloak-logabax.sh pour configurer le realm"
echo "   3. Changer les mots de passe par défaut"
echo ""

if [[ "$DNS_CHECK_PASSED" == false ]]; then
    echo "⚠️  AVERTISSEMENT:"
    echo "   Le DNS pour ${DOMAIN} n'a pas pu être vérifié correctement."
    echo "   Assurez-vous que le domaine pointe vers ce serveur avant d'utiliser"
    echo "   Let's Encrypt. Vous pouvez générer le certificat manuellement avec:"
    echo "   certbot --nginx -d ${DOMAIN}"
    echo ""
fi

echo "╚════════════════════════════════════════════════════════════════════╝"

log_info "Installation script completed successfully"
