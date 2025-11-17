#!/usr/bin/env bash
#===============================================================================
# Script: configure-keycloak-logabax.sh
# Description: Configuration du realm logabax-infra dans Keycloak
#              Création des rôles, groupes, clients OIDC et utilisateurs de test
# Auteur: IdentityGate Configuration Script
# Date: 2025
#===============================================================================

set -e  # Arrêt immédiat en cas d'erreur

#===============================================================================
# VARIABLES GLOBALES
#===============================================================================

KEYCLOAK_BASE_URL_INTERNAL="http://localhost:8080"
KEYCLOAK_ADMIN_USER="kc_admin"
KEYCLOAK_ADMIN_PASSWORD=""  # À RENSEIGNER (voir /root/keycloak-admin-credentials.txt)
REALM_NAME="logabax-infra"
KCADM="/opt/keycloak/bin/kcadm.sh"

# Option pour forcer la recréation du realm (avec suppression)
FORCE_REALM_RECREATE=false

COLOR_GREEN='\033[0;32m'
COLOR_YELLOW='\033[1;33m'
COLOR_RED='\033[0;31m'
COLOR_BLUE='\033[0;34m'
COLOR_RESET='\033[0m'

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

log_section() {
    echo ""
    echo -e "${COLOR_BLUE}========================================${COLOR_RESET}"
    echo -e "${COLOR_BLUE}$1${COLOR_RESET}"
    echo -e "${COLOR_BLUE}========================================${COLOR_RESET}"
}

#===============================================================================
# VÉRIFICATIONS PRÉALABLES
#===============================================================================

log_section "Configuration du realm Keycloak: ${REALM_NAME}"

# Vérification que le script est exécuté en root (recommandé)
if [[ $EUID -ne 0 ]]; then
    log_warn "Il est recommandé d'exécuter ce script en tant que root"
fi

# Vérification de l'existence de kcadm.sh
if [[ ! -f "${KCADM}" ]]; then
    log_error "kcadm.sh introuvable à ${KCADM}"
    log_error "Assurez-vous que Keycloak est installé correctement"
    exit 1
fi

# Récupération du mot de passe admin si vide
if [[ -z "${KEYCLOAK_ADMIN_PASSWORD}" ]]; then
    if [[ -f "/root/keycloak-admin-credentials.txt" ]]; then
        log_info "Lecture du mot de passe admin depuis /root/keycloak-admin-credentials.txt"
        KEYCLOAK_ADMIN_PASSWORD=$(grep "^Admin Password:" /root/keycloak-admin-credentials.txt | cut -d' ' -f3-)
    fi

    if [[ -z "${KEYCLOAK_ADMIN_PASSWORD}" ]]; then
        log_error "Le mot de passe administrateur Keycloak n'est pas renseigné"
        log_error "Veuillez modifier la variable KEYCLOAK_ADMIN_PASSWORD dans ce script"
        log_error "ou vérifier le fichier /root/keycloak-admin-credentials.txt"
        exit 1
    fi
fi

# Vérification que Keycloak est accessible
log_info "Vérification de l'accessibilité de Keycloak..."
if ! curl -sf ${KEYCLOAK_BASE_URL_INTERNAL}/health/ready &>/dev/null; then
    log_error "Keycloak n'est pas accessible à ${KEYCLOAK_BASE_URL_INTERNAL}"
    log_error "Vérifiez que le service est démarré: systemctl status keycloak"
    exit 1
fi

log_info "Keycloak est accessible"

#===============================================================================
# A. CONNEXION ADMIN
#===============================================================================

log_section "Connexion à l'administration Keycloak"

# Configuration des credentials pour kcadm
log_info "Authentification avec kcadm.sh..."

${KCADM} config credentials \
    --server ${KEYCLOAK_BASE_URL_INTERNAL} \
    --realm master \
    --user ${KEYCLOAK_ADMIN_USER} \
    --password ${KEYCLOAK_ADMIN_PASSWORD}

if [[ $? -ne 0 ]]; then
    log_error "Échec de l'authentification avec Keycloak"
    log_error "Vérifiez les credentials admin"
    exit 1
fi

log_info "Authentification réussie"

#===============================================================================
# B. REALM LOGABAX-INFRA
#===============================================================================

log_section "Configuration du realm: ${REALM_NAME}"

# Vérification de l'existence du realm
REALM_EXISTS=$(${KCADM} get realms/${REALM_NAME} 2>/dev/null && echo "true" || echo "false")

if [[ "${REALM_EXISTS}" == "true" ]]; then
    log_warn "Le realm ${REALM_NAME} existe déjà"

    if [[ "${FORCE_REALM_RECREATE}" == "true" ]]; then
        log_warn "FORCE_REALM_RECREATE=true : Suppression et recréation du realm..."
        log_warn "Cela supprimera TOUTES les données du realm (utilisateurs, clients, etc.)"
        read -p "Êtes-vous sûr de vouloir continuer? (yes/no): " confirm
        if [[ "${confirm}" == "yes" ]]; then
            ${KCADM} delete realms/${REALM_NAME}
            log_info "Realm supprimé"
            REALM_EXISTS="false"
        else
            log_info "Opération annulée, le realm existant sera mis à jour"
        fi
    else
        log_info "Le realm existant sera mis à jour (utilisez FORCE_REALM_RECREATE=true pour forcer la recréation)"
    fi
fi

# Création ou mise à jour du realm
if [[ "${REALM_EXISTS}" == "false" ]]; then
    log_info "Création du realm ${REALM_NAME}..."

    ${KCADM} create realms \
        -s realm=${REALM_NAME} \
        -s enabled=true \
        -s registrationAllowed=false \
        -s resetPasswordAllowed=true \
        -s rememberMe=true \
        -s loginWithEmailAllowed=true \
        -s duplicateEmailsAllowed=false \
        -s sslRequired=EXTERNAL \
        -s displayName="Logabax Infrastructure" \
        -s displayNameHtml="<b>Logabax</b> Infrastructure"

    log_info "Realm créé avec succès"
else
    log_info "Mise à jour de la configuration du realm..."

    ${KCADM} update realms/${REALM_NAME} \
        -s enabled=true \
        -s loginWithEmailAllowed=true \
        -s duplicateEmailsAllowed=false

    log_info "Realm mis à jour"
fi

#===============================================================================
# C. RÔLES & GROUPES
#===============================================================================

log_section "Configuration des rôles et groupes"

# Création des rôles realm
log_info "Création des rôles realm..."

ROLES=("admin_infra" "ops_infra" "user_infra" "read_only")

for role in "${ROLES[@]}"; do
    if ${KCADM} get roles -r ${REALM_NAME} --fields name | grep -q "\"${role}\""; then
        log_info "Rôle ${role} existe déjà"
    else
        ${KCADM} create roles -r ${REALM_NAME} -s name=${role} -s 'description=Role for '${role}
        log_info "Rôle créé: ${role}"
    fi
done

# Création des groupes et mapping des rôles
log_info "Création des groupes et mapping des rôles..."

declare -A GROUPS=(
    ["Admins Infra"]="admin_infra"
    ["Ops Infra"]="ops_infra"
    ["Utilisateurs"]="user_infra"
    ["Lecture seule"]="read_only"
)

for group_name in "${!GROUPS[@]}"; do
    role_name="${GROUPS[$group_name]}"

    # Vérification si le groupe existe
    GROUP_ID=$(${KCADM} get groups -r ${REALM_NAME} --fields id,name | grep -B1 "\"${group_name}\"" | grep '"id"' | cut -d'"' -f4)

    if [[ -z "${GROUP_ID}" ]]; then
        # Création du groupe
        ${KCADM} create groups -r ${REALM_NAME} -s name="${group_name}"
        GROUP_ID=$(${KCADM} get groups -r ${REALM_NAME} --fields id,name | grep -B1 "\"${group_name}\"" | grep '"id"' | cut -d'"' -f4)
        log_info "Groupe créé: ${group_name}"
    else
        log_info "Groupe ${group_name} existe déjà"
    fi

    # Récupération de l'ID du rôle
    ROLE_ID=$(${KCADM} get roles -r ${REALM_NAME} --fields id,name | grep -B1 "\"${role_name}\"" | grep '"id"' | cut -d'"' -f4)

    # Ajout du rôle au groupe
    if [[ -n "${GROUP_ID}" && -n "${ROLE_ID}" ]]; then
        ${KCADM} add-roles -r ${REALM_NAME} --gid ${GROUP_ID} --rolename ${role_name} 2>/dev/null || log_info "Rôle ${role_name} déjà assigné au groupe ${group_name}"
        log_info "Rôle ${role_name} mappé au groupe: ${group_name}"
    fi
done

#===============================================================================
# D. CLIENTS (APPLICATIONS) OIDC
#===============================================================================

log_section "Configuration des clients OIDC"

# Fonction pour créer un client OIDC
create_oidc_client() {
    local client_id=$1
    local redirect_uris=$2
    local description=$3
    local service_accounts=${4:-false}

    log_info "Configuration du client: ${client_id}"
    log_info "  Description: ${description}"

    # Vérification si le client existe
    if ${KCADM} get clients -r ${REALM_NAME} --fields clientId | grep -q "\"${client_id}\""; then
        log_warn "Client ${client_id} existe déjà, mise à jour..."
        CLIENT_UUID=$(${KCADM} get clients -r ${REALM_NAME} --fields id,clientId | grep -B1 "\"${client_id}\"" | grep '"id"' | cut -d'"' -f4)
        ${KCADM} update clients/${CLIENT_UUID} -r ${REALM_NAME} \
            -s enabled=true \
            -s 'redirectUris=["'${redirect_uris}'"]'
    else
        ${KCADM} create clients -r ${REALM_NAME} \
            -s clientId=${client_id} \
            -s enabled=true \
            -s protocol=openid-connect \
            -s publicClient=false \
            -s standardFlowEnabled=true \
            -s directAccessGrantsEnabled=false \
            -s serviceAccountsEnabled=${service_accounts} \
            -s 'redirectUris=["'${redirect_uris}'"]' \
            -s baseUrl=${redirect_uris%%\**} \
            -s 'webOrigins=["*"]' \
            -s fullScopeAllowed=true

        log_info "Client créé: ${client_id}"

        # Récupération du secret pour les clients confidentiels
        CLIENT_UUID=$(${KCADM} get clients -r ${REALM_NAME} --fields id,clientId | grep -B1 "\"${client_id}\"" | grep '"id"' | cut -d'"' -f4)
        CLIENT_SECRET=$(${KCADM} get clients/${CLIENT_UUID}/client-secret -r ${REALM_NAME} | grep '"value"' | cut -d'"' -f4)

        log_info "  Client ID: ${client_id}"
        log_info "  Client Secret: ${CLIENT_SECRET}"
    fi
}

# 1. Client Guacamole
create_oidc_client \
    "guacamole" \
    "https://guacamole.secure.logabax.fr/*" \
    "Apache Guacamole - Remote Desktop Gateway" \
    true

# Ajout de rôles spécifiques pour Guacamole
GUAC_CLIENT_UUID=$(${KCADM} get clients -r ${REALM_NAME} --fields id,clientId | grep -B1 '"guacamole"' | grep '"id"' | cut -d'"' -f4)
${KCADM} create clients/${GUAC_CLIENT_UUID}/roles -r ${REALM_NAME} -s name=guac_admin -s 'description=Guacamole Administrator' 2>/dev/null || true
${KCADM} create clients/${GUAC_CLIENT_UUID}/roles -r ${REALM_NAME} -s name=guac_user -s 'description=Guacamole User' 2>/dev/null || true

# 2. Client Bastion SSH Portal
create_oidc_client \
    "bastion-ssh-portal" \
    "https://bastion.secure.logabax.fr/*" \
    "SSH Bastion Portal - Secure Shell Access Gateway" \
    true

# 3. Client Admin Tools
# Choix: confidential pour plus de sécurité (recommandé pour applications web avec backend)
create_oidc_client \
    "admin-tools" \
    "https://admin.secure.logabax.fr/*" \
    "Admin Tools - Infrastructure Management Dashboard" \
    false

# 4. Client infra-apis (bearer-only pour APIs backend)
log_info "Configuration du client: infra-apis (bearer-only)"
if ${KCADM} get clients -r ${REALM_NAME} --fields clientId | grep -q '"infra-apis"'; then
    log_warn "Client infra-apis existe déjà"
else
    ${KCADM} create clients -r ${REALM_NAME} \
        -s clientId=infra-apis \
        -s enabled=true \
        -s protocol=openid-connect \
        -s publicClient=false \
        -s bearerOnly=true \
        -s standardFlowEnabled=false \
        -s directAccessGrantsEnabled=false \
        -s 'description=Bearer-only client for backend APIs protection'

    log_info "Client bearer-only créé: infra-apis"
    log_info "  Usage: Protection des APIs backend sans interface utilisateur"
fi

#===============================================================================
# E. POLITIQUE DE SÉCURITÉ DU REALM
#===============================================================================

log_section "Configuration des politiques de sécurité"

# Politique de mot de passe
log_info "Configuration de la politique de mot de passe..."

${KCADM} update realms/${REALM_NAME} -s 'passwordPolicy="length(12) and digits(1) and lowerCase(1) and upperCase(1) and specialChars(1) and notUsername(undefined)"'

log_info "Politique de mot de passe configurée:"
log_info "  - Longueur minimale: 12 caractères"
log_info "  - Au moins 1 chiffre, 1 minuscule, 1 majuscule, 1 caractère spécial"

# Brute Force Detection
log_info "Activation de la protection contre les attaques par force brute..."

${KCADM} update realms/${REALM_NAME} \
    -s bruteForceProtected=true \
    -s failureFactor=5 \
    -s maxFailureWaitSeconds=900 \
    -s maxDeltaTimeSeconds=43200 \
    -s minimumQuickLoginWaitSeconds=60 \
    -s waitIncrementSeconds=60 \
    -s quickLoginCheckMilliSeconds=1000 \
    -s permanentLockout=false

log_info "Protection brute force activée:"
log_info "  - Échecs max: 5"
log_info "  - Temps de verrouillage: 900 secondes (15 minutes)"

# Configuration OTP (2FA)
log_info "Configuration de l'authentification multi-facteurs (OTP)..."

# Activation de OTP comme option (suggérée mais non obligatoire)
# Pour rendre OTP obligatoire, décommentez la section ci-dessous

${KCADM} update realms/${REALM_NAME} \
    -s otpPolicyType=totp \
    -s otpPolicyAlgorithm=HmacSHA1 \
    -s otpPolicyDigits=6 \
    -s otpPolicyPeriod=30 \
    -s otpPolicyInitialCounter=0

log_info "OTP configuré (TOTP avec 6 chiffres, période 30s)"
log_info "  - Mode: Suggéré (non obligatoire)"
log_info "  - Pour rendre OTP obligatoire, configurez Required Actions dans la console"

# Pour rendre OTP obligatoire, décommentez:
# ${KCADM} update realms/${REALM_NAME} -s 'defaultRequiredActions=["CONFIGURE_TOTP"]'
# log_info "  - Mode: OBLIGATOIRE pour tous les nouveaux utilisateurs"

#===============================================================================
# F. UTILISATEURS DE TEST
#===============================================================================

log_section "Création des utilisateurs de test"

log_warn "⚠️  ATTENTION: Ces utilisateurs sont des comptes de TEST"
log_warn "⚠️  Changez IMMÉDIATEMENT les mots de passe en production!"

# Fonction pour créer un utilisateur
create_test_user() {
    local username=$1
    local email=$2
    local firstname=$3
    local lastname=$4
    local password=$5
    local group_name=$6

    log_info "Création de l'utilisateur: ${username}"

    # Vérification si l'utilisateur existe
    if ${KCADM} get users -r ${REALM_NAME} --fields username | grep -q "\"${username}\""; then
        log_warn "Utilisateur ${username} existe déjà"
        USER_ID=$(${KCADM} get users -r ${REALM_NAME} -q username=${username} --fields id | grep '"id"' | cut -d'"' -f4)
    else
        # Création de l'utilisateur
        ${KCADM} create users -r ${REALM_NAME} \
            -s username=${username} \
            -s email=${email} \
            -s firstName="${firstname}" \
            -s lastName="${lastname}" \
            -s enabled=true \
            -s emailVerified=true

        USER_ID=$(${KCADM} get users -r ${REALM_NAME} -q username=${username} --fields id | grep '"id"' | cut -d'"' -f4)
        log_info "Utilisateur créé: ${username} (${email})"
    fi

    # Définition du mot de passe (temporaire, doit être changé au premier login)
    ${KCADM} set-password -r ${REALM_NAME} --username ${username} --new-password ${password} --temporary

    log_info "Mot de passe défini (temporaire, doit être changé au premier login)"

    # Ajout au groupe
    GROUP_ID=$(${KCADM} get groups -r ${REALM_NAME} --fields id,name | grep -B1 "\"${group_name}\"" | grep '"id"' | cut -d'"' -f4)
    if [[ -n "${GROUP_ID}" && -n "${USER_ID}" ]]; then
        ${KCADM} update users/${USER_ID}/groups/${GROUP_ID} -r ${REALM_NAME} -s realm=${REALM_NAME} -s userId=${USER_ID} -s groupId=${GROUP_ID} -n 2>/dev/null || true
        log_info "Utilisateur ajouté au groupe: ${group_name}"
    fi

    echo "  👤 ${username} | ${email} | Mot de passe: ${password}"
}

echo ""
log_info "Création des utilisateurs de test..."
echo ""

# 1. admin.infra
create_test_user \
    "admin.infra" \
    "admin.infra@logabax.fr" \
    "Admin" \
    "Infrastructure" \
    "AdminInfra!2025" \
    "Admins Infra"

# 2. ops.infra
create_test_user \
    "ops.infra" \
    "ops.infra@logabax.fr" \
    "Ops" \
    "Infrastructure" \
    "OpsInfra!2025" \
    "Ops Infra"

# 3. user.test
create_test_user \
    "user.test" \
    "user.test@logabax.fr" \
    "Test" \
    "User" \
    "UserTest!2025" \
    "Utilisateurs"

#===============================================================================
# G. RÉSUMÉ FINAL
#===============================================================================

log_section "Configuration terminée"

echo ""
echo "╔════════════════════════════════════════════════════════════════════╗"
echo "║          Keycloak Realm Configuration - Résumé                    ║"
echo "╚════════════════════════════════════════════════════════════════════╝"
echo ""
echo "🏢 Realm: ${REALM_NAME}"
echo ""
echo "🎭 Rôles créés:"
echo "   - admin_infra    : Administrateur infrastructure"
echo "   - ops_infra      : Opérateur infrastructure"
echo "   - user_infra     : Utilisateur standard"
echo "   - read_only      : Lecture seule"
echo ""
echo "👥 Groupes créés:"
echo "   - Admins Infra        → admin_infra"
echo "   - Ops Infra           → ops_infra"
echo "   - Utilisateurs        → user_infra"
echo "   - Lecture seule       → read_only"
echo ""
echo "🔌 Clients OIDC créés:"
echo "   - guacamole           : https://guacamole.secure.logabax.fr"
echo "   - bastion-ssh-portal  : https://bastion.secure.logabax.fr"
echo "   - admin-tools         : https://admin.secure.logabax.fr"
echo "   - infra-apis          : Bearer-only (APIs backend)"
echo ""
echo "🔐 Politiques de sécurité:"
echo "   - Mots de passe: min 12 car., chiffres, maj, min, spéciaux"
echo "   - Brute force: 5 échecs max, lock 15 min"
echo "   - OTP/2FA: Activé (suggéré, non obligatoire)"
echo ""
echo "👤 Utilisateurs de test créés:"
echo "   - admin.infra@logabax.fr  | AdminInfra!2025  | Admins Infra"
echo "   - ops.infra@logabax.fr    | OpsInfra!2025    | Ops Infra"
echo "   - user.test@logabax.fr    | UserTest!2025    | Utilisateurs"
echo ""
echo "⚠️  IMPORTANT:"
echo "   - Changez immédiatement les mots de passe des utilisateurs de test"
echo "   - Les secrets des clients sont affichés ci-dessus (sauvegardez-les)"
echo "   - Consultez la console admin pour plus de détails"
echo ""
echo "🌐 Console d'administration:"
echo "   https://idp.secure.logabax.fr/admin"
echo ""
echo "╚════════════════════════════════════════════════════════════════════╝"

log_info "Script de configuration terminé avec succès"
