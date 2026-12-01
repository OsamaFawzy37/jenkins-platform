#!/usr/bin/env bash
# ==============================================================================
# Jenkins Platform Verification Script
# Verifies systemd service, initialAdminPassword bypass, plugins, JCasC,
# HTTP readiness, and Layer 2 OpenLDAP integration (if applied).
# ==============================================================================

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

CUSTOM_ENV_FILE=""
FAILURES=0

pass() { log_ok "PASS: $*"; }
fail() { log_error "FAIL: $*"; FAILURES=$((FAILURES + 1)); }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --env-file) CUSTOM_ENV_FILE="$2"; shift 2 ;;
    -h|--help)
      printf 'Usage: %s [--env-file PATH]\n' "$(basename "$0")"
      exit 0
      ;;
    *) die "Unknown argument: $1" ;;
  esac
done

require_root
init_platform_defaults "$CUSTOM_ENV_FILE"

log_info "=== Verifying Jenkins Platform Deployment ==="

# 1. Layer 1 state & systemd
if is_layer1_installed; then
  pass "Layer 1 base installation detected"
else
  fail "Layer 1 base installation missing"
fi

if systemctl is-enabled --quiet jenkins 2>/dev/null; then
  pass "jenkins.service is enabled at boot"
else
  fail "jenkins.service is NOT enabled"
fi

if systemctl is-active --quiet jenkins 2>/dev/null; then
  pass "jenkins.service is active/running"
else
  fail "jenkins.service is NOT running"
fi

# 2. Verify initialAdminPassword bypass
if [[ ! -f "${JENKINS_HOME}/secrets/initialAdminPassword" ]]; then
  pass "No initialAdminPassword file present"
else
  fail "Unexpected initialAdminPassword file exists at ${JENKINS_HOME}/secrets/initialAdminPassword"
fi

if grep -q -- "-Djenkins.install.runSetupWizard=false" "${JENKINS_CONFIG_DIR}/jenkins.env" 2>/dev/null; then
  pass "Setup wizard disabled in ${JENKINS_CONFIG_DIR}/jenkins.env"
else
  fail "runSetupWizard=false missing from ${JENKINS_CONFIG_DIR}/jenkins.env"
fi

# 3. Verify Layer 1 essential plugins
for plugin in configuration-as-code matrix-auth workflow-aggregator git prometheus; do
  if [[ -f "${JENKINS_HOME}/plugins/${plugin}.jpi" || -f "${JENKINS_HOME}/plugins/${plugin}.hpi" ]]; then
    pass "Core plugin '${plugin}' installed"
  else
    fail "Core plugin '${plugin}' missing"
  fi
done

# 4. Verify HTTP/HTTPS readiness
if [[ "$JENKINS_HTTPS_ENABLED" == "true" ]]; then
  if [[ -s "${JENKINS_CONFIG_DIR}/certs/jenkins.p12" ]]; then
    pass "HTTPS PKCS12 keystore present (${JENKINS_CONFIG_DIR}/certs/jenkins.p12)"
  else
    fail "HTTPS PKCS12 keystore missing (${JENKINS_CONFIG_DIR}/certs/jenkins.p12)"
  fi

  https_code="$(curl -sk -o /dev/null -w '%{http_code}' --max-time 5 "https://127.0.0.1:${JENKINS_HTTPS_PORT}/login" || true)"
  if [[ "$https_code" == "200" || "$https_code" == "403" ]]; then
    pass "Jenkins HTTPS endpoint responding (${https_code} on port ${JENKINS_HTTPS_PORT})"
  else
    fail "Jenkins HTTPS endpoint returned '${https_code}' on port ${JENKINS_HTTPS_PORT}"
  fi
fi

if [[ "$JENKINS_HTTPS_ENABLED" != "true" || "$JENKINS_DISABLE_HTTP" != "true" ]]; then
  http_code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://127.0.0.1:${JENKINS_PORT}/login" || true)"
  if [[ "$http_code" == "200" || "$http_code" == "403" ]]; then
    pass "Jenkins HTTP endpoint responding (${http_code} on port ${JENKINS_PORT})"
  else
    fail "Jenkins HTTP endpoint returned '${http_code}' on port ${JENKINS_PORT}"
  fi
fi

# 5. Layer 2 OpenLDAP verification (when applied)
if [[ -f "${JENKINS_CONFIG_DIR}/layer-state/02-openldap.done" ]]; then
  log_info "Layer 2 (OpenLDAP) state detected; running Layer 2 checks..."
  for plugin in ldap role-strategy audit-trail; do
    if [[ -f "${JENKINS_HOME}/plugins/${plugin}.jpi" || -f "${JENKINS_HOME}/plugins/${plugin}.hpi" ]]; then
      pass "LDAP layer plugin '${plugin}' installed"
    else
      fail "LDAP layer plugin '${plugin}' missing"
    fi
  done

  if grep -qE '^[[:space:]]*ldap:' "${JENKINS_CONFIG_DIR}/jcasc/10-security.yaml" 2>/dev/null; then
    pass "JCasC 10-security.yaml configures LDAP securityRealm"
  else
    fail "JCasC 10-security.yaml missing LDAP securityRealm"
  fi

  if grep -q '^LDAP_MANAGER_PASSWORD=' "${JENKINS_CONFIG_DIR}/jenkins.env" 2>/dev/null; then
    pass "LDAP_MANAGER_PASSWORD present in ${JENKINS_CONFIG_DIR}/jenkins.env (0600)"
  else
    fail "LDAP_MANAGER_PASSWORD missing from ${JENKINS_CONFIG_DIR}/jenkins.env"
  fi
fi

if (( FAILURES > 0 )); then
  die "Platform verification finished with ${FAILURES} failure(s)."
fi

log_ok "All platform verification checks passed!"
