#!/usr/bin/env bash
# ==============================================================================
# Layer 2: OpenLDAP Integration on Top of Layer 1 Jenkins Platform
#
# Responsibilities:
#   1. Verify Layer 1 (base Jenkins systemd + JCasC) is present (or auto-install)
#   2. Validate OpenLDAP parameters and optional LDAPS CA certificate truststore
#   3. Run pre-flight OpenLDAP bind/search test before mutating Jenkins auth
#   4. Install LDAP, Role Strategy, and Audit Trail plugins via plugin-manager
#   5. Safely back up Layer 1 security YAML and apply OpenLDAP JCasC realm
#   6. Store bind secret in 0600 EnvironmentFile, restart Jenkins, verify health
# ==============================================================================

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

CUSTOM_ENV_FILE=""

usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Layer 2: Integrate existing Layer 1 Jenkins deployment with OpenLDAP.

Options:
  --env-file PATH          Path to platform.env file (default: config/platform.env)
  --with-base              Automatically run Layer 1 first if not installed
  --ldap-server URL        OpenLDAP URI (e.g. ldap://ldap.example.com:389 or ldaps://...)
  --root-dn DN             LDAP root DN (e.g. dc=example,dc=com)
  --manager-dn DN          Bind service account DN
  --manager-password PWD   Bind service account password
  --user-search-base BASE  User search base relative to rootDN (default: ou=people)
  --group-search-base BASE Group search base relative to rootDN (default: ou=groups)
  --admin-groups LIST      Comma-separated LDAP admin groups (default: jenkins-admins)
  --admin-users LIST       Comma-separated LDAP admin usernames
  --read-groups LIST       Comma-separated LDAP read-only groups (default: authenticated)
  --ca-cert PATH           Path to CA certificate (.crt/.pem) for LDAPS/TLS
  --skip-ldap-check        Skip live ldapsearch connectivity test before applying
  --skip-plugins           Skip installing Layer 2 plugins
  -h, --help               Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --env-file)          CUSTOM_ENV_FILE="$2"; shift 2 ;;
    --with-base)         export AUTO_INSTALL_BASE="true"; shift ;;
    --ldap-server)       export LDAP_SERVER="$2"; shift 2 ;;
    --root-dn)           export LDAP_ROOT_DN="$2"; shift 2 ;;
    --manager-dn)        export LDAP_MANAGER_DN="$2"; shift 2 ;;
    --manager-password)  export LDAP_MANAGER_PASSWORD="$2"; shift 2 ;;
    --user-search-base)  export LDAP_USER_SEARCH_BASE="$2"; shift 2 ;;
    --group-search-base) export LDAP_GROUP_SEARCH_BASE="$2"; shift 2 ;;
    --admin-groups)      export LDAP_ADMIN_GROUPS="$2"; shift 2 ;;
    --admin-users)       export LDAP_ADMIN_USERS="$2"; shift 2 ;;
    --read-groups)       export LDAP_READ_GROUPS="$2"; shift 2 ;;
    --ca-cert)           export LDAP_CA_CERT_FILE="$2"; shift 2 ;;
    --skip-ldap-check)   export LDAP_SKIP_CONNECTIVITY_CHECK="true"; shift ;;
    --skip-plugins)      export JENKINS_SKIP_PLUGIN_INSTALL="true"; shift ;;
    -h|--help)           usage; exit 0 ;;
    *)                   die "Unknown argument: $1 (use --help)" ;;
  esac
done

ensure_layer1_prerequisite() {
  if is_layer1_installed; then
    log_ok "Layer 1 prerequisite verified (${JENKINS_CONFIG_DIR}/layer-state/01-base.done)."
    return 0
  fi

  if [[ "$AUTO_INSTALL_BASE" == "true" ]]; then
    log_warn "Layer 1 is not installed yet; running 01-install-jenkins-base.sh first..."
    local base_args=()
    [[ -n "$CUSTOM_ENV_FILE" ]] && base_args+=(--env-file "$CUSTOM_ENV_FILE")
    "${SCRIPT_DIR}/01-install-jenkins-base.sh" ${base_args[@]+"${base_args[@]}"}
  else
    die "Layer 1 is not installed. Run '${SCRIPT_DIR}/01-install-jenkins-base.sh' first or pass '--with-base'."
  fi
}

validate_ldap_inputs() {
  local env_file="${JENKINS_CONFIG_DIR}/jenkins.env"
  if [[ -z "$LDAP_MANAGER_PASSWORD" && -f "$env_file" ]]; then
    LDAP_MANAGER_PASSWORD="$(awk -F= '/^LDAP_MANAGER_PASSWORD=/ {sub(/^[^=]*=/, ""); print; exit}' "$env_file" || true)"
  fi

  [[ -n "$LDAP_SERVER" ]] || die "LDAP_SERVER is required (e.g. ldap://ldap.example.com:389 or ldaps://...)."
  [[ "$LDAP_SERVER" =~ ^ldaps?:// ]] || die "LDAP_SERVER must start with ldap:// or ldaps:// (got: ${LDAP_SERVER})."
  [[ -n "$LDAP_ROOT_DN" ]] || die "LDAP_ROOT_DN is required (e.g. dc=example,dc=com)."
  [[ -n "$LDAP_MANAGER_DN" ]] || die "LDAP_MANAGER_DN is required (e.g. cn=readonly,dc=example,dc=com)."
  [[ -n "$LDAP_MANAGER_PASSWORD" ]] || die "LDAP_MANAGER_PASSWORD is required."

  if [[ -z "$LDAP_ADMIN_GROUPS" && -z "$LDAP_ADMIN_USERS" ]]; then
    die "At least one of LDAP_ADMIN_GROUPS or LDAP_ADMIN_USERS must be set to prevent admin lockout."
  fi

  if [[ "$LDAP_EMAIL_ATTR" == *"@"* ]]; then
    log_warn "LDAP_EMAIL_ATTR='${LDAP_EMAIL_ATTR}' looks like an email address rather than an LDAP attribute name (usually 'mail')."
  fi
}

find_jvm_cacerts() {
  local java_home
  java_home="$(dirname "$(dirname "$JAVA_BIN")")"
  local candidates=(
    "${java_home}/lib/security/cacerts"
    "${java_home}/jre/lib/security/cacerts"
    "/etc/ssl/certs/java/cacerts"
    "/etc/pki/ca-trust/extracted/java/cacerts"
  )
  local c
  for c in "${candidates[@]}"; do
    if [[ -f "$c" ]]; then
      printf '%s' "$c"
      return 0
    fi
  done
  return 1
}

configure_ldap_truststore() {
  [[ -n "$LDAP_CA_CERT_FILE" ]] || return 0
  [[ -f "$LDAP_CA_CERT_FILE" ]] || die "LDAP_CA_CERT_FILE not found: ${LDAP_CA_CERT_FILE}"

  local keytool_bin
  keytool_bin="$(dirname "$JAVA_BIN")/keytool"
  [[ -x "$keytool_bin" ]] || keytool_bin="$(command -v keytool || true)"
  [[ -n "$keytool_bin" ]] || die "keytool binary not found alongside Java; cannot import LDAP CA certificate."

  local jvm_cacerts
  jvm_cacerts="$(find_jvm_cacerts)" || die "Could not locate JVM cacerts truststore."

  local dest_cert="${JENKINS_CONFIG_DIR}/certs/ldap-ca.crt"
  local truststore="${JENKINS_CONFIG_DIR}/certs/ldap-cacerts"

  cp "$LDAP_CA_CERT_FILE" "$dest_cert"
  chmod 0644 "$dest_cert"
  chown root:"$JENKINS_GROUP" "$dest_cert"

  cp "$jvm_cacerts" "$truststore"
  if [[ "$LDAP_TRUSTSTORE_PASSWORD" != "changeit" ]]; then
    "$keytool_bin" -storepasswd \
      -keystore "$truststore" \
      -storepass changeit \
      -new "$LDAP_TRUSTSTORE_PASSWORD" >/dev/null
  fi

  "$keytool_bin" -delete -alias jenkins-openldap-ca \
    -keystore "$truststore" \
    -storepass "$LDAP_TRUSTSTORE_PASSWORD" >/dev/null 2>&1 || true

  "$keytool_bin" -importcert -noprompt -trustcacerts \
    -alias jenkins-openldap-ca \
    -file "$dest_cert" \
    -keystore "$truststore" \
    -storepass "$LDAP_TRUSTSTORE_PASSWORD" >/dev/null

  chown root:"$JENKINS_GROUP" "$truststore"
  chmod 0640 "$truststore"
  log_ok "Imported LDAP CA certificate into ${truststore}"
}

test_openldap_connectivity() {
  if [[ "$LDAP_SKIP_CONNECTIVITY_CHECK" == "true" ]]; then
    log_warn "LDAP_SKIP_CONNECTIVITY_CHECK=true; skipping live OpenLDAP bind test."
    return 0
  fi

  install_ldap_client_tools
  log_info "Testing OpenLDAP bind and base search against ${LDAP_SERVER}..."

  local tls_env=()
  if [[ -f "${JENKINS_CONFIG_DIR}/certs/ldap-ca.crt" ]]; then
    tls_env=("LDAPTLS_CACERT=${JENKINS_CONFIG_DIR}/certs/ldap-ca.crt" "LDAPTLS_REQCERT=demand")
  fi

  if ! env ${tls_env[@]+"${tls_env[@]}"} ldapsearch -LLL -o nettimeout=10 \
    -H "$LDAP_SERVER" \
    -D "$LDAP_MANAGER_DN" \
    -w "$LDAP_MANAGER_PASSWORD" \
    -b "$LDAP_ROOT_DN" \
    -s base "(objectClass=*)" dn >/dev/null 2>&1; then
    die "OpenLDAP pre-flight bind failed for server '${LDAP_SERVER}' with DN '${LDAP_MANAGER_DN}'. Fix parameters or pass --skip-ldap-check to stage offline."
  fi

  log_ok "OpenLDAP bind and rootDN query succeeded."

  local user_search_dn="$LDAP_ROOT_DN"
  if [[ -n "$LDAP_USER_SEARCH_BASE" ]]; then
    user_search_dn="${LDAP_USER_SEARCH_BASE},${LDAP_ROOT_DN}"
  fi

  local sample_users=""
  if ! sample_users="$(env ${tls_env[@]+"${tls_env[@]}"} ldapsearch -LLL -o nettimeout=10 \
    -H "$LDAP_SERVER" \
    -D "$LDAP_MANAGER_DN" \
    -w "$LDAP_MANAGER_PASSWORD" \
    -b "$user_search_dn" \
    -s sub -z 5 "(|(uid=*)(cn=*))" dn 2>&1)"; then
    log_warn "LDAP user search base '${user_search_dn}' query failed: ${sample_users}"
    log_warn "Check LDAP_USER_SEARCH_BASE (leave empty \"\" to search all of ${LDAP_ROOT_DN})."
  elif ! printf '%s\n' "$sample_users" | grep -q '^dn: '; then
    log_warn "No user entries found under '${user_search_dn}'. Users will not be able to log in unless LDAP_USER_SEARCH_BASE matches where your users live."
  else
    log_ok "Verified user entries exist under '${user_search_dn}'."
  fi
}

build_matrix_entries_yaml() {
  local entries="" item

  if [[ -n "$LDAP_ADMIN_GROUPS" ]]; then
    IFS=',' read -ra items <<< "$LDAP_ADMIN_GROUPS"
    for item in "${items[@]}"; do
      item="${item#"${item%%[![:space:]]*}"}"
      item="${item%"${item##*[![:space:]]}"}"
      [[ -n "$item" ]] || continue
      entries+="        - group:"$'\n'
      entries+="            name: \"$(yaml_escape "$item")\""$'\n'
      entries+="            permissions:"$'\n'
      entries+="              - \"Overall/Administer\""$'\n'
    done
  fi

  if [[ -n "$LDAP_ADMIN_USERS" ]]; then
    IFS=',' read -ra items <<< "$LDAP_ADMIN_USERS"
    for item in "${items[@]}"; do
      item="${item#"${item%%[![:space:]]*}"}"
      item="${item%"${item##*[![:space:]]}"}"
      [[ -n "$item" ]] || continue
      entries+="        - user:"$'\n'
      entries+="            name: \"$(yaml_escape "$item")\""$'\n'
      entries+="            permissions:"$'\n'
      entries+="              - \"Overall/Administer\""$'\n'
    done
  fi

  if [[ -n "$LDAP_READ_GROUPS" ]]; then
    IFS=',' read -ra items <<< "$LDAP_READ_GROUPS"
    for item in "${items[@]}"; do
      item="${item#"${item%%[![:space:]]*}"}"
      item="${item%"${item##*[![:space:]]}"}"
      [[ -n "$item" ]] || continue
      entries+="        - group:"$'\n'
      entries+="            name: \"$(yaml_escape "$item")\""$'\n'
      entries+="            permissions:"$'\n'
      entries+="              - \"Overall/Read\""$'\n'
    done
  else
    entries+="        - group:"$'\n'
    entries+="            name: \"authenticated\""$'\n'
    entries+="            permissions:"$'\n'
    entries+="              - \"Overall/Read\""$'\n'
  fi

  # Strip trailing newline for clean template injection
  printf '%s' "${entries%$'\n'}"
}

configure_layer2_jcasc() {
  local jcasc_sec="${JENKINS_CONFIG_DIR}/jcasc/10-security.yaml"
  local backup_dir="${JENKINS_CONFIG_DIR}/backups"

  if [[ -f "$jcasc_sec" ]]; then
    local backup_path="${backup_dir}/10-security.yaml.$(date +%Y%m%d%H%M%S)"
    cp "$jcasc_sec" "$backup_path"
    chmod 0640 "$backup_path"
    log_info "Backed up previous security configuration to ${backup_path}"
  fi

  local membership_block=""
  if [[ -n "$LDAP_GROUP_MEMBERSHIP_FILTER" ]]; then
    membership_block="          groupMembershipStrategy:"$'\n'
    membership_block+="            fromGroupSearch:"$'\n'
    membership_block+="              filter: \"$(yaml_escape "$LDAP_GROUP_MEMBERSHIP_FILTER")\""
  fi

  local matrix_entries
  matrix_entries="$(build_matrix_entries_yaml)"

  local env_file="${JENKINS_CONFIG_DIR}/jenkins.env"
  upsert_env_var "$env_file" "LDAP_MANAGER_PASSWORD" "$LDAP_MANAGER_PASSWORD"
  upsert_env_var "$env_file" "JAVA_OPTS" "$(build_java_opts)"

  render_template "${PLATFORM_ROOT}/templates/jcasc/10-security-ldap.yaml.tpl" \
    "$jcasc_sec" \
    "__LDAP_SERVER__=$(yaml_escape "$LDAP_SERVER")" \
    "__LDAP_ROOT_DN__=$(yaml_escape "$LDAP_ROOT_DN")" \
    "__LDAP_INHIBIT_INFER_ROOT_DN__=${LDAP_INHIBIT_INFER_ROOT_DN}" \
    "__LDAP_USER_SEARCH_BASE__=$(yaml_escape "$LDAP_USER_SEARCH_BASE")" \
    "__LDAP_USER_SEARCH_FILTER__=$(yaml_escape "$LDAP_USER_SEARCH_FILTER")" \
    "__LDAP_GROUP_SEARCH_BASE__=$(yaml_escape "$LDAP_GROUP_SEARCH_BASE")" \
    "__LDAP_GROUP_SEARCH_FILTER__=$(yaml_escape "$LDAP_GROUP_SEARCH_FILTER")" \
    "__LDAP_GROUP_MEMBERSHIP_BLOCK__=${membership_block}" \
    "__LDAP_MANAGER_DN__=$(yaml_escape "$LDAP_MANAGER_DN")" \
    "__LDAP_DISPLAY_NAME_ATTR__=$(yaml_escape "$LDAP_DISPLAY_NAME_ATTR")" \
    "__LDAP_EMAIL_ATTR__=$(yaml_escape "$LDAP_EMAIL_ATTR")" \
    "__LDAP_CACHE_SIZE__=${LDAP_CACHE_SIZE}" \
    "__LDAP_CACHE_TTL__=${LDAP_CACHE_TTL}" \
    "__LDAP_MATRIX_ENTRIES__=${matrix_entries}"

  chown root:"$JENKINS_GROUP" "$jcasc_sec"
  chmod 0640 "$jcasc_sec"
  log_ok "Rendered OpenLDAP JCasC configuration to ${jcasc_sec}"
}

verify_jcasc_startup_logs() {
  if journalctl -u jenkins -n 120 --no-pager 2>/dev/null | grep -qE "ConfiguratorException|Invalid configuration"; then
    log_error "JCasC reported configuration errors in journalctl:"
    journalctl -u jenkins -n 60 --no-pager >&2 || true
    die "OpenLDAP JCasC configuration failed validation."
  fi
}

main() {
  log_info "=== Starting Layer 2: Jenkins OpenLDAP Integration ==="

  require_root
  require_systemd
  init_platform_defaults "$CUSTOM_ENV_FILE"
  detect_os_info
  detect_pkg_manager

  ensure_layer1_prerequisite
  ensure_java
  validate_ldap_inputs
  configure_ldap_truststore
  test_openldap_connectivity

  install_plugins_from_file "${PLATFORM_ROOT}/config/plugins/02-ldap-plugins.txt"
  configure_layer2_jcasc

  log_info "Restarting jenkins.service to load LDAP plugins and JCasC security realm..."
  systemctl restart jenkins
  wait_for_jenkins_ready 180
  verify_jcasc_startup_logs

  mark_layer_done "02-openldap"
  log_ok "=== Layer 2 complete! Jenkins is now integrated with OpenLDAP ==="
  log_info "LDAP Server    : ${LDAP_SERVER} (Root DN: ${LDAP_ROOT_DN})"
  log_info "Admin Groups   : ${LDAP_ADMIN_GROUPS:-<none>}"
  log_info "Security YAML  : ${JENKINS_CONFIG_DIR}/jcasc/10-security.yaml"
}

main "$@"
