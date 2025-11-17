#!/usr/bin/env bash
#===============================================================================
# Script: kc-client-manager.sh
# Description: Outil CLI interactif pour gérer les clients OIDC/SAML
#              et exporter la configuration du realm logabax-infra
# Auteur: IdentityGate Client Manager
# Date: 2025
#===============================================================================

set -e  # Arrêt immédiat en cas d'erreur (désactivé dans le menu interactif)

#===============================================================================
# VARIABLES GLOBALES
#===============================================================================

KEYCLOAK_BASE_URL_INTERNAL="http://localhost:8080"
KEYCLOAK_ADMIN_USER="kc_admin"
KEYCLOAK_ADMIN_PASSWORD=""  # À RENSEIGNER (voir /root/keycloak-admin-credentials.txt)
REALM_NAME="logabax-infra"
KCADM="/opt/keycloak/bin/kcadm.sh"
BACKUP_DIR="/var/backups/keycloak-config"

COLOR_GREEN='\033[0;32m'
COLOR_YELLOW='\033[1;33m'
COLOR_RED='\033[0;31m'
COLOR_BLUE='\033[0;34m'
COLOR_CYAN='\033[0;36m'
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

log_success() {
    echo -e "${COLOR_GREEN}✓${COLOR_RESET} $1"
}

header() {
    clear
    echo -e "${COLOR_CYAN}"
    echo "╔════════════════════════════════════════════════════════════════════╗"
    echo "║   IdentityGate - Client & Config Manager (realm: ${REALM_NAME})  ║"
    echo "╚════════════════════════════════════════════════════════════════════╝"
    echo -e "${COLOR_RESET}"
}

pause() {
    echo ""
    read -p "Appuyez sur Entrée pour continuer..."
}

#===============================================================================
# VÉRIFICATIONS PRÉALABLES
#===============================================================================

check_prerequisites() {
    # Vérification de l'existence de kcadm.sh
    if [[ ! -f "${KCADM}" ]]; then
        log_error "kcadm.sh introuvable à ${KCADM}"
        exit 1
    fi

    # Création du répertoire de backup si nécessaire
    if [[ ! -d "${BACKUP_DIR}" ]]; then
        mkdir -p ${BACKUP_DIR}
        chmod 700 ${BACKUP_DIR}
        log_info "Répertoire de backup créé: ${BACKUP_DIR}"
    fi

    # Récupération du mot de passe admin si vide
    if [[ -z "${KEYCLOAK_ADMIN_PASSWORD}" ]]; then
        if [[ -f "/root/keycloak-admin-credentials.txt" ]]; then
            KEYCLOAK_ADMIN_PASSWORD=$(grep "^Admin Password:" /root/keycloak-admin-credentials.txt | cut -d' ' -f3-)
        fi

        if [[ -z "${KEYCLOAK_ADMIN_PASSWORD}" ]]; then
            log_error "Le mot de passe administrateur Keycloak n'est pas renseigné"
            log_error "Veuillez modifier la variable KEYCLOAK_ADMIN_PASSWORD dans ce script"
            exit 1
        fi
    fi

    # Vérification que Keycloak est accessible
    if ! curl -sf ${KEYCLOAK_BASE_URL_INTERNAL}/health/ready &>/dev/null; then
        log_error "Keycloak n'est pas accessible à ${KEYCLOAK_BASE_URL_INTERNAL}"
        exit 1
    fi

    # Connexion admin
    ${KCADM} config credentials \
        --server ${KEYCLOAK_BASE_URL_INTERNAL} \
        --realm master \
        --user ${KEYCLOAK_ADMIN_USER} \
        --password ${KEYCLOAK_ADMIN_PASSWORD} &>/dev/null

    if [[ $? -ne 0 ]]; then
        log_error "Échec de l'authentification avec Keycloak"
        exit 1
    fi
}

#===============================================================================
# FONCTIONS DE GESTION DES CLIENTS
#===============================================================================

create_oidc_client() {
    header
    echo -e "${COLOR_BLUE}═══ Créer un client OIDC ═══${COLOR_RESET}"
    echo ""

    # Saisie du Client ID
    read -p "Client ID (identifiant unique du client): " client_id

    if [[ -z "$client_id" ]]; then
        log_error "Le Client ID ne peut pas être vide"
        pause
        return
    fi

    # Vérification si le client existe déjà
    if ${KCADM} get clients -r ${REALM_NAME} --fields clientId 2>/dev/null | grep -q "\"${client_id}\""; then
        log_error "Le client ${client_id} existe déjà"
        pause
        return
    fi

    # Type de client
    echo ""
    echo "Type de client:"
    echo "  1) Confidential (recommandé - avec secret, pour applications web avec backend)"
    echo "  2) Public (sans secret, pour applications JavaScript/mobile)"
    read -p "Choisissez le type (1-2): " client_type_choice

    case $client_type_choice in
        1)
            public_client="false"
            log_info "Type sélectionné: Confidential"
            ;;
        2)
            public_client="true"
            log_info "Type sélectionné: Public"
            ;;
        *)
            log_error "Choix invalide"
            pause
            return
            ;;
    esac

    # Redirect URIs
    echo ""
    echo "Redirect URIs (URLs de redirection après authentification)"
    echo "Exemple: https://myapp.example.com/callback, https://myapp.example.com/*"
    read -p "Redirect URIs (séparées par des virgules): " redirect_uris_input

    if [[ -z "$redirect_uris_input" ]]; then
        log_error "Au moins une Redirect URI est nécessaire"
        pause
        return
    fi

    # Conversion des URIs en tableau JSON
    IFS=',' read -ra URIS_ARRAY <<< "$redirect_uris_input"
    redirect_uris_json="["
    for i in "${!URIS_ARRAY[@]}"; do
        uri=$(echo "${URIS_ARRAY[$i]}" | xargs)  # Trim whitespace
        if [[ $i -gt 0 ]]; then
            redirect_uris_json+=","
        fi
        redirect_uris_json+="\"$uri\""
    done
    redirect_uris_json+="]"

    # Base URL
    read -p "Base URL (optionnel, ex: https://myapp.example.com): " base_url

    # Service Accounts (pour clients confidentiels uniquement)
    service_accounts="false"
    if [[ "$public_client" == "false" ]]; then
        echo ""
        read -p "Activer les Service Accounts (authentification machine-to-machine)? (o/n): " enable_sa
        if [[ "$enable_sa" == "o" || "$enable_sa" == "O" ]]; then
            service_accounts="true"
        fi
    fi

    # Direct Access Grants
    echo ""
    read -p "Activer Direct Access Grants (Resource Owner Password Credentials)? (o/n): " enable_direct
    if [[ "$enable_direct" == "o" || "$enable_direct" == "O" ]]; then
        direct_access="true"
    else
        direct_access="false"
    fi

    # Création du client
    echo ""
    log_info "Création du client OIDC en cours..."

    CREATE_CMD="${KCADM} create clients -r ${REALM_NAME} \
        -s clientId=${client_id} \
        -s enabled=true \
        -s protocol=openid-connect \
        -s publicClient=${public_client} \
        -s standardFlowEnabled=true \
        -s directAccessGrantsEnabled=${direct_access} \
        -s serviceAccountsEnabled=${service_accounts} \
        -s 'redirectUris=${redirect_uris_json}' \
        -s 'webOrigins=[\"*\"]' \
        -s fullScopeAllowed=true"

    if [[ -n "$base_url" ]]; then
        CREATE_CMD+=" -s baseUrl=${base_url}"
    fi

    eval ${CREATE_CMD}

    if [[ $? -ne 0 ]]; then
        log_error "Échec de la création du client"
        pause
        return
    fi

    log_success "Client OIDC créé avec succès: ${client_id}"

    # Récupération du secret pour les clients confidentiels
    if [[ "$public_client" == "false" ]]; then
        CLIENT_UUID=$(${KCADM} get clients -r ${REALM_NAME} --fields id,clientId 2>/dev/null | grep -B1 "\"${client_id}\"" | grep '"id"' | cut -d'"' -f4)
        CLIENT_SECRET=$(${KCADM} get clients/${CLIENT_UUID}/client-secret -r ${REALM_NAME} 2>/dev/null | grep '"value"' | cut -d'"' -f4)

        echo ""
        echo "╔════════════════════════════════════════════════════════════════════╗"
        echo "║ IMPORTANT: Sauvegardez ces informations de manière sécurisée      ║"
        echo "╚════════════════════════════════════════════════════════════════════╝"
        echo ""
        echo "Client ID: ${client_id}"
        echo "Client Secret: ${CLIENT_SECRET}"
        echo ""
        log_warn "Le secret ne sera plus affiché. Sauvegardez-le maintenant!"
    fi

    pause
}

create_saml_client() {
    header
    echo -e "${COLOR_BLUE}═══ Créer un client SAML ═══${COLOR_RESET}"
    echo ""

    # Saisie du Client ID
    read -p "Client ID (Entity ID SAML): " client_id

    if [[ -z "$client_id" ]]; then
        log_error "Le Client ID ne peut pas être vide"
        pause
        return
    fi

    # Vérification si le client existe déjà
    if ${KCADM} get clients -r ${REALM_NAME} --fields clientId 2>/dev/null | grep -q "\"${client_id}\""; then
        log_error "Le client ${client_id} existe déjà"
        pause
        return
    fi

    # Assertion Consumer Service URL
    echo ""
    read -p "Assertion Consumer Service URL (ACS): " acs_url

    if [[ -z "$acs_url" ]]; then
        log_error "L'URL ACS est obligatoire"
        pause
        return
    fi

    # Single Logout Service URL
    read -p "Single Logout Service URL (optionnel): " slo_url

    # Name ID Format
    echo ""
    echo "Name ID Format:"
    echo "  1) username"
    echo "  2) email"
    echo "  3) persistent"
    echo "  4) transient"
    read -p "Choisissez le format (1-4, défaut: 1): " nameid_choice
    nameid_choice=${nameid_choice:-1}

    case $nameid_choice in
        1) nameid_format="username" ;;
        2) nameid_format="email" ;;
        3) nameid_format="persistent" ;;
        4) nameid_format="transient" ;;
        *) nameid_format="username" ;;
    esac

    # Création du client SAML
    echo ""
    log_info "Création du client SAML en cours..."

    CREATE_CMD="${KCADM} create clients -r ${REALM_NAME} \
        -s clientId=${client_id} \
        -s enabled=true \
        -s protocol=saml \
        -s 'attributes={\"saml.authnstatement\":\"true\",\"saml.server.signature\":\"true\",\"saml.client.signature\":\"false\",\"saml_name_id_format\":\"${nameid_format}\"}' \
        -s 'redirectUris=[\"${acs_url}\"]' \
        -s baseUrl=${acs_url}"

    eval ${CREATE_CMD}

    if [[ $? -ne 0 ]]; then
        log_error "Échec de la création du client SAML"
        pause
        return
    fi

    # Configuration additionnelle pour SAML
    CLIENT_UUID=$(${KCADM} get clients -r ${REALM_NAME} --fields id,clientId 2>/dev/null | grep -B1 "\"${client_id}\"" | grep '"id"' | cut -d'"' -f4)

    if [[ -n "$slo_url" ]]; then
        ${KCADM} update clients/${CLIENT_UUID} -r ${REALM_NAME} \
            -s 'attributes.saml_single_logout_service_url_post'="${slo_url}" 2>/dev/null || true
    fi

    log_success "Client SAML créé avec succès: ${client_id}"
    echo ""
    echo "Configuration SAML:"
    echo "  Entity ID: ${client_id}"
    echo "  ACS URL: ${acs_url}"
    echo "  Name ID Format: ${nameid_format}"
    if [[ -n "$slo_url" ]]; then
        echo "  SLO URL: ${slo_url}"
    fi

    pause
}

list_clients() {
    header
    echo -e "${COLOR_BLUE}═══ Liste des clients ═══${COLOR_RESET}"
    echo ""

    log_info "Récupération des clients..."
    echo ""

    # Récupération de la liste des clients
    CLIENTS_JSON=$(${KCADM} get clients -r ${REALM_NAME} 2>/dev/null)

    # Affichage formaté
    printf "%-30s %-15s %-15s %-10s\n" "CLIENT ID" "PROTOCOL" "TYPE" "STATUS"
    echo "--------------------------------------------------------------------------------"

    # Extraction et affichage des informations des clients
    echo "${CLIENTS_JSON}" | grep -E '"clientId"|"protocol"|"publicClient"|"bearerOnly"|"enabled"' | \
    awk '
    BEGIN { client_id=""; protocol=""; public=""; bearer=""; enabled=""; }
    /"clientId"/ {
        if (client_id != "") {
            # Afficher le client précédent
            type = (bearer == "true") ? "bearer-only" : ((public == "true") ? "public" : "confidential");
            status = (enabled == "true") ? "Activé" : "Désactivé";
            printf "%-30s %-15s %-15s %-10s\n", client_id, protocol, type, status;
        }
        gsub(/.*"clientId" : "/, "");
        gsub(/".*/, "");
        client_id = $0;
    }
    /"protocol"/ {
        gsub(/.*"protocol" : "/, "");
        gsub(/".*/, "");
        protocol = $0;
    }
    /"publicClient"/ {
        gsub(/.*"publicClient" : /, "");
        gsub(/,.*/, "");
        public = $0;
    }
    /"bearerOnly"/ {
        gsub(/.*"bearerOnly" : /, "");
        gsub(/,.*/, "");
        bearer = $0;
    }
    /"enabled"/ {
        gsub(/.*"enabled" : /, "");
        gsub(/,.*/, "");
        enabled = $0;
    }
    END {
        if (client_id != "") {
            type = (bearer == "true") ? "bearer-only" : ((public == "true") ? "public" : "confidential");
            status = (enabled == "true") ? "Activé" : "Désactivé";
            printf "%-30s %-15s %-15s %-10s\n", client_id, protocol, type, status;
        }
    }
    '

    echo ""
    pause
}

export_realm_config() {
    header
    echo -e "${COLOR_BLUE}═══ Exporter la configuration du realm ═══${COLOR_RESET}"
    echo ""

    log_info "Export de la configuration du realm ${REALM_NAME}..."

    # Export via l'API admin
    REALM_CONFIG=$(${KCADM} get realms/${REALM_NAME} 2>/dev/null)

    if [[ $? -ne 0 ]]; then
        log_error "Échec de l'export de la configuration"
        pause
        return
    fi

    echo ""
    echo "╔════════════════════════════════════════════════════════════════════╗"
    echo "║ Configuration du realm (JSON)                                     ║"
    echo "╚════════════════════════════════════════════════════════════════════╝"
    echo ""
    echo "${REALM_CONFIG}" | head -50
    echo ""
    log_info "... (tronqué, utilisez l'option 5 pour sauvegarder dans un fichier)"

    pause
}

backup_realm_config() {
    header
    echo -e "${COLOR_BLUE}═══ Sauvegarder la configuration du realm ═══${COLOR_RESET}"
    echo ""

    TIMESTAMP=$(date +%Y%m%d-%H%M)
    BACKUP_FILE="${BACKUP_DIR}/${REALM_NAME}-config-${TIMESTAMP}.json"

    log_info "Sauvegarde de la configuration du realm ${REALM_NAME}..."
    log_info "Fichier: ${BACKUP_FILE}"

    # Export de la configuration complète du realm
    ${KCADM} get realms/${REALM_NAME} 2>/dev/null > ${BACKUP_FILE}

    if [[ $? -ne 0 ]]; then
        log_error "Échec de l'export de la configuration"
        pause
        return
    fi

    # Export des clients
    CLIENTS_FILE="${BACKUP_DIR}/${REALM_NAME}-clients-${TIMESTAMP}.json"
    ${KCADM} get clients -r ${REALM_NAME} 2>/dev/null > ${CLIENTS_FILE}

    # Export des utilisateurs (sans les credentials pour sécurité)
    USERS_FILE="${BACKUP_DIR}/${REALM_NAME}-users-${TIMESTAMP}.json"
    ${KCADM} get users -r ${REALM_NAME} 2>/dev/null > ${USERS_FILE}

    # Export des groupes
    GROUPS_FILE="${BACKUP_DIR}/${REALM_NAME}-groups-${TIMESTAMP}.json"
    ${KCADM} get groups -r ${REALM_NAME} 2>/dev/null > ${GROUPS_FILE}

    # Export des rôles
    ROLES_FILE="${BACKUP_DIR}/${REALM_NAME}-roles-${TIMESTAMP}.json"
    ${KCADM} get roles -r ${REALM_NAME} 2>/dev/null > ${ROLES_FILE}

    # Permissions restrictives
    chmod 600 ${BACKUP_FILE} ${CLIENTS_FILE} ${USERS_FILE} ${GROUPS_FILE} ${ROLES_FILE}

    log_success "Sauvegarde terminée avec succès!"
    echo ""
    echo "Fichiers créés:"
    echo "  - Configuration realm: ${BACKUP_FILE}"
    echo "  - Clients: ${CLIENTS_FILE}"
    echo "  - Utilisateurs: ${USERS_FILE}"
    echo "  - Groupes: ${GROUPS_FILE}"
    echo "  - Rôles: ${ROLES_FILE}"

    # Nettoyage des anciennes sauvegardes (> 30 jours)
    RETENTION_DAYS=30
    OLD_BACKUPS=$(find ${BACKUP_DIR} -name "${REALM_NAME}-*-*.json" -type f -mtime +${RETENTION_DAYS} 2>/dev/null)

    if [[ -n "$OLD_BACKUPS" ]]; then
        echo ""
        log_info "Suppression des sauvegardes de plus de ${RETENTION_DAYS} jours..."
        find ${BACKUP_DIR} -name "${REALM_NAME}-*-*.json" -type f -mtime +${RETENTION_DAYS} -delete
        log_info "Anciennes sauvegardes supprimées"
    fi

    pause
}

delete_or_disable_client() {
    header
    echo -e "${COLOR_BLUE}═══ Supprimer ou désactiver un client ═══${COLOR_RESET}"
    echo ""

    read -p "Client ID: " client_id

    if [[ -z "$client_id" ]]; then
        log_error "Le Client ID ne peut pas être vide"
        pause
        return
    fi

    # Récupération de l'UUID du client
    CLIENT_UUID=$(${KCADM} get clients -r ${REALM_NAME} --fields id,clientId 2>/dev/null | grep -B1 "\"${client_id}\"" | grep '"id"' | cut -d'"' -f4)

    if [[ -z "$CLIENT_UUID" ]]; then
        log_error "Client ${client_id} introuvable"
        pause
        return
    fi

    # Récupération du statut actuel
    ENABLED=$(${KCADM} get clients/${CLIENT_UUID} -r ${REALM_NAME} --fields enabled 2>/dev/null | grep '"enabled"' | grep -o 'true\|false')

    echo ""
    log_info "Client trouvé: ${client_id}"
    log_info "Statut actuel: $([ "$ENABLED" == "true" ] && echo "Activé" || echo "Désactivé")"
    echo ""
    echo "Options:"
    echo "  1) Désactiver le client (enabled=false)"
    echo "  2) Activer le client (enabled=true)"
    echo "  3) Supprimer définitivement le client"
    echo "  4) Annuler"
    read -p "Votre choix (1-4): " action_choice

    case $action_choice in
        1)
            ${KCADM} update clients/${CLIENT_UUID} -r ${REALM_NAME} -s enabled=false
            log_success "Client désactivé avec succès"
            ;;
        2)
            ${KCADM} update clients/${CLIENT_UUID} -r ${REALM_NAME} -s enabled=true
            log_success "Client activé avec succès"
            ;;
        3)
            echo ""
            log_warn "⚠️  ATTENTION: Cette action est IRRÉVERSIBLE!"
            read -p "Tapez 'DELETE' pour confirmer la suppression: " confirm
            if [[ "$confirm" == "DELETE" ]]; then
                ${KCADM} delete clients/${CLIENT_UUID} -r ${REALM_NAME}
                log_success "Client supprimé définitivement"
            else
                log_info "Suppression annulée"
            fi
            ;;
        4)
            log_info "Opération annulée"
            ;;
        *)
            log_error "Choix invalide"
            ;;
    esac

    pause
}

#===============================================================================
# MENU PRINCIPAL
#===============================================================================

show_menu() {
    header
    echo "1) Créer un client OIDC (confidential/public)"
    echo "2) Créer un client SAML"
    echo "3) Lister les clients existants"
    echo "4) Exporter la configuration du realm (JSON)"
    echo "5) Sauvegarder la configuration du realm avec horodatage"
    echo "6) Supprimer ou désactiver un client"
    echo "7) Quitter"
    echo ""
    read -p "Votre choix: " choice
    echo "$choice"
}

#===============================================================================
# PROGRAMME PRINCIPAL
#===============================================================================

# Vérifications initiales
check_prerequisites

# Boucle du menu
while true; do
    choice=$(show_menu)

    case $choice in
        1) create_oidc_client ;;
        2) create_saml_client ;;
        3) list_clients ;;
        4) export_realm_config ;;
        5) backup_realm_config ;;
        6) delete_or_disable_client ;;
        7)
            header
            log_info "Au revoir!"
            echo ""
            exit 0
            ;;
        *)
            log_error "Choix invalide, veuillez réessayer"
            sleep 2
            ;;
    esac
done
