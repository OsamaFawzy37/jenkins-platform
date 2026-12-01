#!/usr/bin/env bash
# ==============================================================================
# Layer 1: Base Jenkins Platform Deployment (systemd + no initialAdminPassword)
#
# Responsibilities:
#   1. Cross-distro system setup (Java 17/21, tools, jenkins user & FHS layout)
#   2. Official Jenkins LTS WAR installation
#   3. Setup wizard & initialAdminPassword bypass (JVM flag + state files)
#   4. Essential production plugins via jenkins-plugin-manager
#   5. Declarative JCasC base system & local admin security configuration
#   6. Hardened systemd service enablement, startup, and HTTP readiness check
# ==============================================================================

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

RESET_SECURITY="false"
CUSTOM_ENV_FILE=""

usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Layer 1: Install Jenkins as a systemd service without initialAdminPassword
and with essential production plugins via JCasC.

Options:
  --env-file PATH       Path to platform.env file (default: config/platform.env)
  --port PORT           HTTP listen port (default: 8080)
  --https-port PORT     HTTPS listen port (default: 8443)
  --no-https            Disable HTTPS and serve HTTP only
  --allow-http          Keep HTTP port open alongside HTTPS
  --ssl-cert PATH       Path to your TLS certificate (.crt/.pem)
  --ssl-key PATH        Path to your TLS private key (.key)
  --ssl-chain PATH      Optional CA/intermediate chain file (.crt/.pem)
  --version VERSION     Jenkins LTS version or "latest" (default: latest)
  --admin-user USER     Bootstrap admin username (default: admin)
  --admin-password PWD  Bootstrap admin password (auto-generated if omitted)
  --unsecured           Disable authentication for Layer 1 (lab use only)
  --force-war           Re-download jenkins.war even if already present
  --skip-plugins        Skip plugin installation
  --reset-security      Overwrite Layer 2 security config if already present
  -h, --help            Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --env-file)       CUSTOM_ENV_FILE="$2"; shift 2 ;;
    --port)           export JENKINS_PORT="$2"; shift 2 ;;
    --https-port)     export JENKINS_HTTPS_PORT="$2"; shift 2 ;;
    --no-https)       export JENKINS_HTTPS_ENABLED="false"; shift ;;
    --allow-http)     export JENKINS_DISABLE_HTTP="false"; shift ;;
    --ssl-cert)       export JENKINS_SSL_CERT_FILE="$2"; shift 2 ;;
    --ssl-key)        export JENKINS_SSL_KEY_FILE="$2"; shift 2 ;;
    --ssl-chain)      export JENKINS_SSL_CHAIN_FILE="$2"; shift 2 ;;
    --version)        export JENKINS_VERSION="$2"; shift 2 ;;
    --admin-user)     export JENKINS_ADMIN_USER="$2"; shift 2 ;;
    --admin-password) export JENKINS_ADMIN_PASSWORD="$2"; shift 2 ;;
    --unsecured)      export JENKINS_ENABLE_SECURITY="false"; shift ;;
    --force-war)      export JENKINS_FORCE_WAR_DOWNLOAD="true"; shift ;;
    --skip-plugins)   export JENKINS_SKIP_PLUGIN_INSTALL="true"; shift ;;
    --reset-security) RESET_SECURITY="true"; shift ;;
    -h|--help)        usage; exit 0 ;;
    *)                die "Unknown argument: $1 (use --help)" ;;
  esac
done

install_jenkins_war() {
  local war_path="${JENKINS_OPT_DIR}/jenkins.war"
  local war_url
  if [[ "$JENKINS_VERSION" == "latest" ]]; then
    war_url="https://get.jenkins.io/war-stable/latest/jenkins.war"
  else
    war_url="https://get.jenkins.io/war-stable/${JENKINS_VERSION}/jenkins.war"
  fi

  if [[ ! -s "$war_path" || "$JENKINS_FORCE_WAR_DOWNLOAD" == "true" ]]; then
    download_file "$war_url" "$war_path"
    chmod 0644 "$war_path"
  else
    log_info "Jenkins WAR already exists at ${war_path} (use --force-war to re-download)."
  fi

  # Extract exact WAR version so we can mark installation/upgrade state done
  local war_version
  war_version="$(unzip -p "$war_path" META-INF/MANIFEST.MF 2>/dev/null \
    | awk -F': ' '/^Jenkins-Version:/ {gsub(/\r/, "", $2); print $2; exit}')"

  if [[ -n "$war_version" ]]; then
    log_info "Detected Jenkins WAR version: ${war_version}"
    printf '%s\n' "$war_version" > "${JENKINS_HOME}/jenkins.install.InstallUtil.lastExecVersion"
    printf '%s\n' "$war_version" > "${JENKINS_HOME}/jenkins.install.UpgradeWizard.state"
    chown "${JENKINS_USER}:${JENKINS_GROUP}" \
      "${JENKINS_HOME}/jenkins.install.InstallUtil.lastExecVersion" \
      "${JENKINS_HOME}/jenkins.install.UpgradeWizard.state"
  fi

  # Remove any leftover initialAdminPassword file
  rm -f "${JENKINS_HOME}/secrets/initialAdminPassword"
}

resolve_admin_password() {
  local cred_file="${JENKINS_CONFIG_DIR}/admin-credentials"
  local env_file="${JENKINS_CONFIG_DIR}/jenkins.env"

  if [[ -n "$JENKINS_ADMIN_PASSWORD" ]]; then
    return 0
  fi

  if [[ -f "$env_file" ]]; then
    local env_pass
    env_pass="$(awk -F= '/^JENKINS_ADMIN_PASSWORD=/ {sub(/^[^=]*=/, ""); print; exit}' "$env_file" || true)"
    if [[ -n "$env_pass" ]]; then
      JENKINS_ADMIN_PASSWORD="$env_pass"
      log_info "Reusing existing Layer 1 admin password from ${env_file}"
      return 0
    fi
  fi

  if [[ -f "$cred_file" ]]; then
    local saved_pass
    saved_pass="$(awk -F= '/^JENKINS_ADMIN_PASSWORD=/ {sub(/^[^=]*=/, ""); print; exit}' "$cred_file" || true)"
    if [[ -n "$saved_pass" ]]; then
      JENKINS_ADMIN_PASSWORD="$saved_pass"
      log_info "Reusing existing Layer 1 admin credentials from ${cred_file}"
      return 0
    fi
  fi

  JENKINS_ADMIN_PASSWORD="$(openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | head -c 24)"
  {
    printf 'JENKINS_ADMIN_USER=%s\n' "$JENKINS_ADMIN_USER"
    printf 'JENKINS_ADMIN_PASSWORD=%s\n' "$JENKINS_ADMIN_PASSWORD"
  } > "$cred_file"
  chmod 0600 "$cred_file"
  chown root:root "$cred_file"
  log_ok "Generated Layer 1 bootstrap admin credentials in ${cred_file} (0600)"
}

configure_layer1_jcasc() {
  local jcasc_dir="${JENKINS_CONFIG_DIR}/jcasc"

  render_template "${PLATFORM_ROOT}/templates/jcasc/00-system.yaml.tpl" \
    "${jcasc_dir}/00-system.yaml" \
    "__JENKINS_EXECUTORS__=${JENKINS_EXECUTORS}" \
    "__JENKINS_SYSTEM_MESSAGE__=$(yaml_escape "$JENKINS_SYSTEM_MESSAGE")" \
    "__JENKINS_AGENT_PORT__=${JENKINS_AGENT_PORT}" \
    "__JENKINS_URL__=$(yaml_escape "$JENKINS_URL")"

  if [[ -f "${JENKINS_CONFIG_DIR}/layer-state/02-openldap.done" && "$RESET_SECURITY" != "true" ]]; then
    log_info "Layer 2 (OpenLDAP) is already active; preserving ${jcasc_dir}/10-security.yaml."
  elif [[ "$JENKINS_ENABLE_SECURITY" == "true" ]]; then
    resolve_admin_password
    upsert_env_var "${JENKINS_CONFIG_DIR}/jenkins.env" "JENKINS_ADMIN_PASSWORD" "$JENKINS_ADMIN_PASSWORD"
    render_template "${PLATFORM_ROOT}/templates/jcasc/10-security-local.yaml.tpl" \
      "${jcasc_dir}/10-security.yaml" \
      "__JENKINS_ADMIN_USER__=$(yaml_escape "$JENKINS_ADMIN_USER")"
  else
    log_warn "JENKINS_ENABLE_SECURITY=false: configuring unsecured mode."
    render_template "${PLATFORM_ROOT}/templates/jcasc/10-security-unsecured.yaml.tpl" \
      "${jcasc_dir}/10-security.yaml"
  fi

  chown root:"$JENKINS_GROUP" "${jcasc_dir}/"*.yaml
  chmod 0640 "${jcasc_dir}/"*.yaml
}

configure_systemd_service() {
  local env_file="${JENKINS_CONFIG_DIR}/jenkins.env"
  local java_opts winstone_args
  java_opts="$(build_java_opts)"
  winstone_args="$(build_winstone_args)"

  upsert_env_var "$env_file" "JENKINS_HOME" "$JENKINS_HOME"
  upsert_env_var "$env_file" "JENKINS_PORT" "$JENKINS_PORT"
  upsert_env_var "$env_file" "JENKINS_HTTPS_PORT" "$JENKINS_HTTPS_PORT"
  upsert_env_var "$env_file" "JENKINS_LISTEN_ADDRESS" "$JENKINS_LISTEN_ADDRESS"
  upsert_env_var "$env_file" "CASC_JENKINS_CONFIG" "${JENKINS_CONFIG_DIR}/jcasc"
  upsert_env_var "$env_file" "JAVA_OPTS" "$java_opts"
  upsert_env_var "$env_file" "JENKINS_WINSTONE_ARGS" "$winstone_args"

  render_template "${PLATFORM_ROOT}/templates/systemd/jenkins.service.tpl" \
    "/etc/systemd/system/jenkins.service" \
    "__JENKINS_USER__=${JENKINS_USER}" \
    "__JENKINS_GROUP__=${JENKINS_GROUP}" \
    "__JENKINS_HOME__=${JENKINS_HOME}" \
    "__JENKINS_CONFIG_DIR__=${JENKINS_CONFIG_DIR}" \
    "__JENKINS_OPT_DIR__=${JENKINS_OPT_DIR}" \
    "__JAVA_BIN__=${JAVA_BIN}"

  chmod 0644 /etc/systemd/system/jenkins.service
  systemctl daemon-reload
  systemctl enable jenkins
}

main() {
  log_info "=== Starting Layer 1: Base Jenkins Platform Installation ==="

  require_root
  require_systemd
  init_platform_defaults "$CUSTOM_ENV_FILE"
  detect_os_info
  detect_pkg_manager

  install_base_packages
  ensure_java
  ensure_jenkins_user_and_dirs

  install_jenkins_war
  install_plugins_from_file "${PLATFORM_ROOT}/config/plugins/01-base-plugins.txt"
  configure_jenkins_https
  configure_layer1_jcasc
  configure_systemd_service

  log_info "Starting/restarting jenkins.service..."
  systemctl restart jenkins
  wait_for_jenkins_ready 180

  mark_layer_done "01-base"
  log_ok "=== Layer 1 complete! Jenkins is running as a systemd service without initialAdminPassword ==="
  if [[ "$JENKINS_HTTPS_ENABLED" == "true" ]]; then
    log_info "URL            : ${JENKINS_URL} (HTTPS on ${JENKINS_LISTEN_ADDRESS}:${JENKINS_HTTPS_PORT})"
    log_info "TLS Keystore   : ${JENKINS_CONFIG_DIR}/certs/jenkins.p12 (cert: jenkins.crt, key: jenkins.key)"
  else
    log_info "URL            : ${JENKINS_URL} (HTTP on ${JENKINS_LISTEN_ADDRESS}:${JENKINS_PORT})"
  fi
  log_info "JCasC Config   : ${JENKINS_CONFIG_DIR}/jcasc"
  log_info "Service Check  : systemctl status jenkins"
  if [[ "$JENKINS_ENABLE_SECURITY" == "true" && -f "${JENKINS_CONFIG_DIR}/admin-credentials" ]]; then
    log_info "Bootstrap Auth : User '${JENKINS_ADMIN_USER}' (credentials saved in ${JENKINS_CONFIG_DIR}/admin-credentials)"
  fi
}

main "$@"
