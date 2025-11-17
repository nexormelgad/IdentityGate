#!/usr/bin/env bash
#===============================================================================
# Script: kc-user-manager.sh
# Description: Outil CLI interactif pour gérer les utilisateurs du realm
#              logabax-infra dans Keycloak
# Auteur: IdentityGate User Manager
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
    echo "║         IdentityGate - User Manager (realm: ${REALM_NAME})   ║"
    echo "╚════════════════════════════════════════════════════════════════════╝"
    echo -e "${COLOR_RESET}"
}

pause() {
    echo ""
    read -p "Appuyez sur Entrée pour continuer..."
}

generate_password() {
    # Génération d'un mot de passe aléatoire complexe
    tr -dc 'A-Za-z0-9!@#$%^&*' < /dev/urandom | head -c 16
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
# FONCTIONS DE GESTION DES UTILISATEURS
#===============================================================================

create_user() {
    header
    echo -e "${COLOR_BLUE}═══ Créer un utilisateur ═══${COLOR_RESET}"
    echo ""

    # Saisie des informations
    read -p "Nom d'utilisateur (username): " username
    if [[ -z "$username" ]]; then
        log_error "Le nom d'utilisateur ne peut pas être vide"
        pause
        return
    fi

    # Vérification si l'utilisateur existe déjà
    if ${KCADM} get users -r ${REALM_NAME} --fields username 2>/dev/null | grep -q "\"${username}\""; then
        log_error "L'utilisateur ${username} existe déjà"
        pause
        return
    fi

    read -p "Prénom: " firstname
    read -p "Nom: " lastname
    read -p "Email: " email

    if [[ -z "$email" ]]; then
        log_error "L'email ne peut pas être vide"
        pause
        return
    fi

    # Sélection du groupe
    echo ""
    echo "Groupes disponibles:"
    echo "  1) Admins Infra"
    echo "  2) Ops Infra"
    echo "  3) Utilisateurs"
    echo "  4) Lecture seule"
    echo "  5) Aucun groupe"
    read -p "Choisissez un groupe (1-5): " group_choice

    case $group_choice in
        1) group_name="Admins Infra" ;;
        2) group_name="Ops Infra" ;;
        3) group_name="Utilisateurs" ;;
        4) group_name="Lecture seule" ;;
        5) group_name="" ;;
        *) log_error "Choix invalide"; pause; return ;;
    esac

    # Mot de passe
    echo ""
    echo "Mot de passe:"
    echo "  1) Saisir manuellement"
    echo "  2) Générer automatiquement"
    read -p "Choisissez une option (1-2): " pwd_choice

    if [[ "$pwd_choice" == "1" ]]; then
        read -sp "Entrez le mot de passe: " password
        echo ""
        read -sp "Confirmez le mot de passe: " password_confirm
        echo ""

        if [[ "$password" != "$password_confirm" ]]; then
            log_error "Les mots de passe ne correspondent pas"
            pause
            return
        fi
    elif [[ "$pwd_choice" == "2" ]]; then
        password=$(generate_password)
        log_info "Mot de passe généré: ${password}"
    else
        log_error "Choix invalide"
        pause
        return
    fi

    # Réinitialisation obligatoire au premier login
    read -p "Obliger l'utilisateur à changer son mot de passe au premier login? (o/n): " reset_pwd
    if [[ "$reset_pwd" == "o" || "$reset_pwd" == "O" ]]; then
        temporary="true"
    else
        temporary="false"
    fi

    # Création de l'utilisateur
    echo ""
    log_info "Création de l'utilisateur en cours..."

    ${KCADM} create users -r ${REALM_NAME} \
        -s username=${username} \
        -s email=${email} \
        -s firstName="${firstname}" \
        -s lastName="${lastname}" \
        -s enabled=true \
        -s emailVerified=true

    if [[ $? -ne 0 ]]; then
        log_error "Échec de la création de l'utilisateur"
        pause
        return
    fi

    # Définition du mot de passe
    if [[ "$temporary" == "true" ]]; then
        ${KCADM} set-password -r ${REALM_NAME} --username ${username} --new-password "${password}" --temporary
    else
        ${KCADM} set-password -r ${REALM_NAME} --username ${username} --new-password "${password}"
    fi

    # Ajout au groupe
    if [[ -n "$group_name" ]]; then
        USER_ID=$(${KCADM} get users -r ${REALM_NAME} -q username=${username} --fields id 2>/dev/null | grep '"id"' | head -1 | cut -d'"' -f4)
        GROUP_ID=$(${KCADM} get groups -r ${REALM_NAME} --fields id,name 2>/dev/null | grep -B1 "\"${group_name}\"" | grep '"id"' | cut -d'"' -f4)

        if [[ -n "${USER_ID}" && -n "${GROUP_ID}" ]]; then
            ${KCADM} update users/${USER_ID}/groups/${GROUP_ID} -r ${REALM_NAME} -s realm=${REALM_NAME} -s userId=${USER_ID} -s groupId=${GROUP_ID} -n 2>/dev/null || true
        fi
    fi

    echo ""
    log_success "Utilisateur créé avec succès"
    echo ""
    echo "Récapitulatif:"
    echo "  Username: ${username}"
    echo "  Email: ${email}"
    echo "  Nom complet: ${firstname} ${lastname}"
    echo "  Groupe: ${group_name:-Aucun}"
    echo "  Mot de passe: ${password}"
    echo "  Réinitialisation requise: ${temporary}"

    pause
}

list_users() {
    header
    echo -e "${COLOR_BLUE}═══ Liste des utilisateurs ═══${COLOR_RESET}"
    echo ""

    read -p "Nombre d'utilisateurs à afficher (défaut: 50): " limit
    limit=${limit:-50}

    echo ""
    log_info "Récupération des utilisateurs..."
    echo ""

    # Récupération de la liste des utilisateurs
    USERS_JSON=$(${KCADM} get users -r ${REALM_NAME} --offset 0 --limit ${limit} 2>/dev/null)

    # Affichage formaté
    printf "%-25s %-35s %-10s\n" "USERNAME" "EMAIL" "STATUS"
    echo "--------------------------------------------------------------------------------"

    echo "${USERS_JSON}" | grep -E '"username"|"email"|"enabled"' | \
    awk '
    /"username"/ {
        gsub(/.*"username" : "/, "");
        gsub(/".*/, "");
        username = $0;
    }
    /"email"/ {
        gsub(/.*"email" : "/, "");
        gsub(/".*/, "");
        email = $0;
    }
    /"enabled"/ {
        gsub(/.*"enabled" : /, "");
        gsub(/,.*/, "");
        enabled = ($0 == "true") ? "Activé" : "Désactivé";
        printf "%-25s %-35s %-10s\n", username, email, enabled;
    }
    '

    echo ""
    pause
}

enable_disable_user() {
    header
    echo -e "${COLOR_BLUE}═══ Activer / Désactiver un utilisateur ═══${COLOR_RESET}"
    echo ""

    read -p "Nom d'utilisateur: " username

    if [[ -z "$username" ]]; then
        log_error "Le nom d'utilisateur ne peut pas être vide"
        pause
        return
    fi

    # Récupération de l'ID utilisateur
    USER_ID=$(${KCADM} get users -r ${REALM_NAME} -q username=${username} --fields id 2>/dev/null | grep '"id"' | head -1 | cut -d'"' -f4)

    if [[ -z "$USER_ID" ]]; then
        log_error "Utilisateur ${username} introuvable"
        pause
        return
    fi

    # Récupération du statut actuel
    ENABLED=$(${KCADM} get users/${USER_ID} -r ${REALM_NAME} --fields enabled 2>/dev/null | grep '"enabled"' | grep -o 'true\|false')

    echo ""
    if [[ "$ENABLED" == "true" ]]; then
        log_info "Utilisateur actuellement: ACTIVÉ"
        read -p "Voulez-vous DÉSACTIVER cet utilisateur? (o/n): " confirm
        if [[ "$confirm" == "o" || "$confirm" == "O" ]]; then
            ${KCADM} update users/${USER_ID} -r ${REALM_NAME} -s enabled=false
            log_success "Utilisateur désactivé avec succès"
        fi
    else
        log_info "Utilisateur actuellement: DÉSACTIVÉ"
        read -p "Voulez-vous ACTIVER cet utilisateur? (o/n): " confirm
        if [[ "$confirm" == "o" || "$confirm" == "O" ]]; then
            ${KCADM} update users/${USER_ID} -r ${REALM_NAME} -s enabled=true
            log_success "Utilisateur activé avec succès"
        fi
    fi

    pause
}

reset_password() {
    header
    echo -e "${COLOR_BLUE}═══ Réinitialiser le mot de passe ═══${COLOR_RESET}"
    echo ""

    read -p "Nom d'utilisateur: " username

    if [[ -z "$username" ]]; then
        log_error "Le nom d'utilisateur ne peut pas être vide"
        pause
        return
    fi

    # Vérification de l'existence de l'utilisateur
    if ! ${KCADM} get users -r ${REALM_NAME} -q username=${username} --fields id 2>/dev/null | grep -q '"id"'; then
        log_error "Utilisateur ${username} introuvable"
        pause
        return
    fi

    echo ""
    echo "Nouveau mot de passe:"
    echo "  1) Saisir manuellement"
    echo "  2) Générer automatiquement"
    read -p "Choisissez une option (1-2): " pwd_choice

    if [[ "$pwd_choice" == "1" ]]; then
        read -sp "Entrez le nouveau mot de passe: " password
        echo ""
        read -sp "Confirmez le mot de passe: " password_confirm
        echo ""

        if [[ "$password" != "$password_confirm" ]]; then
            log_error "Les mots de passe ne correspondent pas"
            pause
            return
        fi
    elif [[ "$pwd_choice" == "2" ]]; then
        password=$(generate_password)
        echo ""
        log_info "Mot de passe généré: ${password}"
    else
        log_error "Choix invalide"
        pause
        return
    fi

    # Réinitialisation obligatoire au premier login
    echo ""
    read -p "Obliger l'utilisateur à changer ce mot de passe à la prochaine connexion? (o/n): " reset_pwd
    if [[ "$reset_pwd" == "o" || "$reset_pwd" == "O" ]]; then
        ${KCADM} set-password -r ${REALM_NAME} --username ${username} --new-password "${password}" --temporary
    else
        ${KCADM} set-password -r ${REALM_NAME} --username ${username} --new-password "${password}"
    fi

    if [[ $? -eq 0 ]]; then
        echo ""
        log_success "Mot de passe réinitialisé avec succès"
        echo ""
        echo "Nouveau mot de passe: ${password}"
    else
        log_error "Échec de la réinitialisation du mot de passe"
    fi

    pause
}

add_user_to_group() {
    header
    echo -e "${COLOR_BLUE}═══ Ajouter un utilisateur à un groupe ═══${COLOR_RESET}"
    echo ""

    read -p "Nom d'utilisateur: " username

    if [[ -z "$username" ]]; then
        log_error "Le nom d'utilisateur ne peut pas être vide"
        pause
        return
    fi

    # Récupération de l'ID utilisateur
    USER_ID=$(${KCADM} get users -r ${REALM_NAME} -q username=${username} --fields id 2>/dev/null | grep '"id"' | head -1 | cut -d'"' -f4)

    if [[ -z "$USER_ID" ]]; then
        log_error "Utilisateur ${username} introuvable"
        pause
        return
    fi

    # Sélection du groupe
    echo ""
    echo "Groupes disponibles:"
    echo "  1) Admins Infra"
    echo "  2) Ops Infra"
    echo "  3) Utilisateurs"
    echo "  4) Lecture seule"
    read -p "Choisissez un groupe (1-4): " group_choice

    case $group_choice in
        1) group_name="Admins Infra" ;;
        2) group_name="Ops Infra" ;;
        3) group_name="Utilisateurs" ;;
        4) group_name="Lecture seule" ;;
        *) log_error "Choix invalide"; pause; return ;;
    esac

    # Récupération de l'ID du groupe
    GROUP_ID=$(${KCADM} get groups -r ${REALM_NAME} --fields id,name 2>/dev/null | grep -B1 "\"${group_name}\"" | grep '"id"' | cut -d'"' -f4)

    if [[ -z "$GROUP_ID" ]]; then
        log_error "Groupe ${group_name} introuvable"
        pause
        return
    fi

    # Ajout au groupe
    ${KCADM} update users/${USER_ID}/groups/${GROUP_ID} -r ${REALM_NAME} -s realm=${REALM_NAME} -s userId=${USER_ID} -s groupId=${GROUP_ID} -n 2>/dev/null

    if [[ $? -eq 0 ]]; then
        log_success "Utilisateur ${username} ajouté au groupe ${group_name}"
    else
        log_warn "L'utilisateur est peut-être déjà membre de ce groupe"
    fi

    pause
}

remove_user_from_group() {
    header
    echo -e "${COLOR_BLUE}═══ Retirer un utilisateur d'un groupe ═══${COLOR_RESET}"
    echo ""

    read -p "Nom d'utilisateur: " username

    if [[ -z "$username" ]]; then
        log_error "Le nom d'utilisateur ne peut pas être vide"
        pause
        return
    fi

    # Récupération de l'ID utilisateur
    USER_ID=$(${KCADM} get users -r ${REALM_NAME} -q username=${username} --fields id 2>/dev/null | grep '"id"' | head -1 | cut -d'"' -f4)

    if [[ -z "$USER_ID" ]]; then
        log_error "Utilisateur ${username} introuvable"
        pause
        return
    fi

    # Affichage des groupes de l'utilisateur
    echo ""
    log_info "Groupes actuels de l'utilisateur:"
    ${KCADM} get users/${USER_ID}/groups -r ${REALM_NAME} --fields name 2>/dev/null | grep '"name"' | cut -d'"' -f4

    # Sélection du groupe
    echo ""
    read -p "Nom du groupe à retirer: " group_name

    if [[ -z "$group_name" ]]; then
        log_error "Le nom du groupe ne peut pas être vide"
        pause
        return
    fi

    # Récupération de l'ID du groupe
    GROUP_ID=$(${KCADM} get groups -r ${REALM_NAME} --fields id,name 2>/dev/null | grep -B1 "\"${group_name}\"" | grep '"id"' | cut -d'"' -f4)

    if [[ -z "$GROUP_ID" ]]; then
        log_error "Groupe ${group_name} introuvable"
        pause
        return
    fi

    # Retrait du groupe
    ${KCADM} delete users/${USER_ID}/groups/${GROUP_ID} -r ${REALM_NAME} 2>/dev/null

    if [[ $? -eq 0 ]]; then
        log_success "Utilisateur ${username} retiré du groupe ${group_name}"
    else
        log_error "Échec du retrait (l'utilisateur n'est peut-être pas membre de ce groupe)"
    fi

    pause
}

list_groups_and_roles() {
    header
    echo -e "${COLOR_BLUE}═══ Groupes et rôles du realm ═══${COLOR_RESET}"
    echo ""

    log_info "Récupération des groupes et rôles..."
    echo ""

    # Liste des groupes
    GROUPS_JSON=$(${KCADM} get groups -r ${REALM_NAME} 2>/dev/null)

    echo -e "${COLOR_CYAN}GROUPES:${COLOR_RESET}"
    echo "--------------------------------------------------------------------------------"

    # Extraction des noms de groupes
    GROUP_NAMES=$(echo "${GROUPS_JSON}" | grep '"name"' | cut -d'"' -f4)

    for group_name in ${GROUP_NAMES}; do
        echo -e "${COLOR_GREEN}📁 ${group_name}${COLOR_RESET}"

        # Récupération de l'ID du groupe
        GROUP_ID=$(echo "${GROUPS_JSON}" | grep -B5 "\"name\" : \"${group_name}\"" | grep '"id"' | head -1 | cut -d'"' -f4)

        if [[ -n "$GROUP_ID" ]]; then
            # Récupération des rôles du groupe
            GROUP_ROLES=$(${KCADM} get groups/${GROUP_ID}/role-mappings/realm -r ${REALM_NAME} 2>/dev/null | grep '"name"' | cut -d'"' -f4)

            if [[ -n "$GROUP_ROLES" ]]; then
                echo "   Rôles associés:"
                for role in ${GROUP_ROLES}; do
                    echo "     - ${role}"
                done
            else
                echo "   (Aucun rôle associé)"
            fi
        fi
        echo ""
    done

    echo "--------------------------------------------------------------------------------"
    echo ""
    echo -e "${COLOR_CYAN}TOUS LES RÔLES DU REALM:${COLOR_RESET}"
    ${KCADM} get roles -r ${REALM_NAME} --fields name,description 2>/dev/null | grep -E '"name"|"description"' | \
    awk '
    /"name"/ {
        gsub(/.*"name" : "/, "");
        gsub(/".*/, "");
        name = $0;
    }
    /"description"/ {
        gsub(/.*"description" : "/, "");
        gsub(/".*/, "");
        printf "  🎭 %-20s : %s\n", name, $0;
    }
    '

    echo ""
    pause
}

#===============================================================================
# MENU PRINCIPAL
#===============================================================================

show_menu() {
    header
    echo "1) Créer un utilisateur"
    echo "2) Lister les utilisateurs"
    echo "3) Désactiver / Réactiver un utilisateur"
    echo "4) Réinitialiser le mot de passe d'un utilisateur"
    echo "5) Ajouter un utilisateur à un groupe"
    echo "6) Retirer un utilisateur d'un groupe"
    echo "7) Lister les groupes & rôles associés"
    echo "8) Quitter"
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
        1) create_user ;;
        2) list_users ;;
        3) enable_disable_user ;;
        4) reset_password ;;
        5) add_user_to_group ;;
        6) remove_user_from_group ;;
        7) list_groups_and_roles ;;
        8)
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
