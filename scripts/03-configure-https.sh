#!/usr/bin/env bash
# ==============================================================================
# Layer 3 (TLS / HTTPS): Configure or Rotate Jenkins HTTPS via OpenSSL
#
# Responsibilities:
#   1. Verify Layer 1 is installed
#   2. Accept a user-provided cert/key/chain OR generate a self-signed OpenSSL cert
#   3. Build PKCS12 keystore (/etc/jenkins/certs/jenkins.p12) with 0640 permissions
#   4. Update jenkins.env (JENKINS_WINSTONE_ARGS) & JCasC 00-system.yaml location URL
#   5. Restart jenkins.service and verify HTTPS readiness
# ==============================================================================

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

CUSTOM_ENV_FILE=""

usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Configure or rotate HTTPS/TLS for Jenkins using OpenSSL (self-signed or your own certificate).

Options:
  --env-file PATH       Path to platform.env file (default: config/platform.env)
  --https-port PORT     HTTPS port (default: 8443)
  --allow-http          Keep plain HTTP port open alongside HTTPS
  --disable-http        Disable plain HTTP (--httpPort=-1) (default)
  --ssl-cert PATH       Path to your TLS certificate (.crt/.pem)
  --ssl-key PATH        Path to your TLS private key (.key)
  --ssl-chain PATH      Optional CA/intermediate chain (.crt/.pem)
  --cn NAME             Common Name for self-signed cert (default: host FQDN)
  --san LIST            Extra SANs for self-signed cert (e.g. "DNS:ci.corp,IP:10.0.0.5")
  --days DAYS           Validity days for self-signed cert (default: 825)
  --regen               Force regeneration of self-signed cert
  --jenkins-url URL     Override Jenkins external URL in JCasC 00-system.yaml
  -h, --help            Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --env-file)     CUSTOM_ENV_FILE="$2"; shift 2 ;;
    --https-port)   export JENKINS_HTTPS_PORT="$2"; shift 2 ;;
    --allow-http)   export JENKINS_DISABLE_HTTP="false"; shift ;;
    --disable-http) export JENKINS_DISABLE_HTTP="true"; shift ;;
    --ssl-cert)     export JENKINS_SSL_CERT_FILE="$2"; shift 2 ;;
    --ssl-key)      export JENKINS_SSL_KEY_FILE="$2"; shift 2 ;;
    --ssl-chain)    export JENKINS_SSL_CHAIN_FILE="$2"; shift 2 ;;
    --cn)           export JENKINS_SSL_CN="$2"; shift 2 ;;
    --san)          export JENKINS_SSL_SAN="$2"; shift 2 ;;
    --days)         export JENKINS_SSL_DAYS="$2"; shift 2 ;;
    --regen)        export JENKINS_FORCE_SSL_REGEN="true"; shift ;;
    --jenkins-url)  export JENKINS_URL="$2"; shift 2 ;;
    -h|--help)      usage; exit 0 ;;
    *)              die "Unknown argument: $1 (use --help)" ;;
  esac
done

main() {
  log_info "=== Starting HTTPS/TLS Configuration (OpenSSL) ==="
  require_root
  require_systemd

  export JENKINS_HTTPS_ENABLED="true"
  init_platform_defaults "$CUSTOM_ENV_FILE"
  detect_pkg_manager

  is_layer1_installed || die "Layer 1 is not installed. Run '${SCRIPT_DIR}/01-install-jenkins-base.sh' first."
  command -v openssl >/dev/null 2>&1 || pkg_install openssl
  ensure_java

  configure_jenkins_https

  local env_file="${JENKINS_CONFIG_DIR}/jenkins.env"
  upsert_env_var "$env_file" "JENKINS_HTTPS_PORT" "$JENKINS_HTTPS_PORT"
  upsert_env_var "$env_file" "JENKINS_WINSTONE_ARGS" "$(build_winstone_args)"

  # Keep 00-system.yaml location URL aligned with HTTPS
  render_template "${PLATFORM_ROOT}/templates/jcasc/00-system.yaml.tpl" \
    "${JENKINS_CONFIG_DIR}/jcasc/00-system.yaml" \
    "__JENKINS_EXECUTORS__=${JENKINS_EXECUTORS}" \
    "__JENKINS_SYSTEM_MESSAGE__=$(yaml_escape "$JENKINS_SYSTEM_MESSAGE")" \
    "__JENKINS_AGENT_PORT__=${JENKINS_AGENT_PORT}" \
    "__JENKINS_URL__=$(yaml_escape "$JENKINS_URL")"
  chown root:"$JENKINS_GROUP" "${JENKINS_CONFIG_DIR}/jcasc/00-system.yaml"
  chmod 0640 "${JENKINS_CONFIG_DIR}/jcasc/00-system.yaml"

  # Refresh systemd unit in case it was upgraded from HTTP-only template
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

  log_info "Restarting jenkins.service over HTTPS..."
  systemctl restart jenkins
  wait_for_jenkins_ready 180

  mark_layer_done "03-https"
  log_ok "=== HTTPS Configuration Complete ==="
  log_info "HTTPS URL    : ${JENKINS_URL} (listening on ${JENKINS_LISTEN_ADDRESS}:${JENKINS_HTTPS_PORT})"
  log_info "Certificate  : ${JENKINS_CONFIG_DIR}/certs/jenkins.crt"
  log_info "Private Key  : ${JENKINS_CONFIG_DIR}/certs/jenkins.key"
  log_info "PKCS12 Store : ${JENKINS_CONFIG_DIR}/certs/jenkins.p12"
}

main "$@"

