#!/usr/bin/env bash
# ==============================================================================
# Shared System Design Library for Layered Jenkins Platform Deployment
# Portable across Debian, Ubuntu, RHEL, Rocky, Alma, Fedora, SUSE, and Arch.
# ==============================================================================

set -Eeuo pipefail

PLATFORM_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
_APT_UPDATED=0

# ------------------------------------------------------------------------------
# Logging
# ------------------------------------------------------------------------------
if [[ -t 1 ]]; then
  _C_RESET=$'\033[0m'
  _C_INFO=$'\033[0;34m'
  _C_OK=$'\033[0;32m'
  _C_WARN=$'\033[0;33m'
  _C_ERR=$'\033[0;31m'
else
  _C_RESET=""
  _C_INFO=""
  _C_OK=""
  _C_WARN=""
  _C_ERR=""
fi

log_info()  { printf '%s[INFO  %s]%s %s\n' "$_C_INFO" "$(date '+%Y-%m-%d %H:%M:%S')" "$_C_RESET" "$*"; }
log_ok()    { printf '%s[OK    %s]%s %s\n' "$_C_OK"   "$(date '+%Y-%m-%d %H:%M:%S')" "$_C_RESET" "$*"; }
log_warn()  { printf '%s[WARN  %s]%s %s\n' "$_C_WARN" "$(date '+%Y-%m-%d %H:%M:%S')" "$_C_RESET" "$*" >&2; }
log_error() { printf '%s[ERROR %s]%s %s\n' "$_C_ERR"  "$(date '+%Y-%m-%d %H:%M:%S')" "$_C_RESET" "$*" >&2; }
die()       { log_error "$*"; exit 1; }

# ------------------------------------------------------------------------------
# Configuration Loading (CLI > Caller Env > platform.env > Defaults)
# ------------------------------------------------------------------------------
load_env_file_preserving_caller() {
  local env_file="$1"
  [[ -f "$env_file" ]] || return 0

  log_info "Loading configuration from ${env_file}"

  local clean_env
  clean_env="$(mktemp)"
  tr -d '\r' < "$env_file" > "$clean_env"

  if ! bash -n "$clean_env" 2>&1; then
    rm -f "$clean_env"
    die "Syntax error in config file: ${env_file}"
  fi

  local line key keys=()
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line#"${line%%[![:space:]]*}"}"
    [[ -z "$line" || "$line" == \#* ]] && continue
    [[ "$line" == *=* ]] || continue
    key="${line%%=*}"
    key="${key%"${key##*[![:space:]]}"}"
    [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
    if [[ -z "${!key+x}" ]]; then
      keys+=("$key")
    fi
  done < "$clean_env"

  if [[ ${#keys[@]} -gt 0 ]]; then
    local val
    while IFS= read -r -d '' key && IFS= read -r -d '' val; do
      export "$key=$val"
    done < <(
      set -a
      # shellcheck disable=SC1090
      source "$clean_env"
      for key in "${keys[@]}"; do
        printf '%s\0%s\0' "$key" "${!key-}"
      done
    )
  fi

  rm -f "$clean_env"
}

init_platform_defaults() {
  local explicit_env="${1:-${PLATFORM_ENV_FILE:-}}"
  local resolved_env=""

  if [[ -n "$explicit_env" ]]; then
    [[ -f "$explicit_env" ]] || die "Specified config file not found: ${explicit_env}"
    resolved_env="$explicit_env"
  elif [[ -f "${PLATFORM_ROOT}/config/platform.env" ]]; then
    resolved_env="${PLATFORM_ROOT}/config/platform.env"
  elif [[ -f "${PLATFORM_ROOT}/platform.env" ]]; then
    resolved_env="${PLATFORM_ROOT}/platform.env"
  fi

  if [[ -n "$resolved_env" ]]; then
    load_env_file_preserving_caller "$resolved_env"
  else
    log_warn "No config/platform.env found; using CLI flags, environment variables, and defaults."
  fi

  export JENKINS_VERSION="${JENKINS_VERSION:-latest}"
  export PLUGIN_MANAGER_VERSION="${PLUGIN_MANAGER_VERSION:-2.13.2}"
  export JENKINS_USER="${JENKINS_USER:-jenkins}"
  export JENKINS_GROUP="${JENKINS_GROUP:-jenkins}"
  export JENKINS_HOME="${JENKINS_HOME:-/var/lib/jenkins}"
  export JENKINS_OPT_DIR="${JENKINS_OPT_DIR:-/opt/jenkins}"
  export JENKINS_CONFIG_DIR="${JENKINS_CONFIG_DIR:-/etc/jenkins}"
  export JENKINS_LOG_DIR="${JENKINS_LOG_DIR:-/var/log/jenkins}"

  export JENKINS_PORT="${JENKINS_PORT:-8080}"
  export JENKINS_LISTEN_ADDRESS="${JENKINS_LISTEN_ADDRESS:-0.0.0.0}"
  export JENKINS_AGENT_PORT="${JENKINS_AGENT_PORT:-50000}"
  export JENKINS_EXECUTORS="${JENKINS_EXECUTORS:-2}"
  export JENKINS_SYSTEM_MESSAGE="${JENKINS_SYSTEM_MESSAGE:-Managed Jenkins Platform (Layer-by-Layer JCasC Deployment)}"

  # HTTPS / TLS (OpenSSL) defaults
  export JENKINS_HTTPS_ENABLED="${JENKINS_HTTPS_ENABLED:-true}"
  export JENKINS_HTTPS_PORT="${JENKINS_HTTPS_PORT:-8443}"
  export JENKINS_DISABLE_HTTP="${JENKINS_DISABLE_HTTP:-true}"
  export JENKINS_SSL_CERT_FILE="${JENKINS_SSL_CERT_FILE:-}"
  export JENKINS_SSL_KEY_FILE="${JENKINS_SSL_KEY_FILE:-}"
  export JENKINS_SSL_CHAIN_FILE="${JENKINS_SSL_CHAIN_FILE:-}"
  export JENKINS_HTTPS_KEYSTORE_PASSWORD="${JENKINS_HTTPS_KEYSTORE_PASSWORD:-}"
  export JENKINS_SSL_CN="${JENKINS_SSL_CN:-}"
  export JENKINS_SSL_SAN="${JENKINS_SSL_SAN:-}"
  export JENKINS_SSL_DAYS="${JENKINS_SSL_DAYS:-825}"
  export JENKINS_FORCE_SSL_REGEN="${JENKINS_FORCE_SSL_REGEN:-false}"

  if [[ -z "${JENKINS_URL:-}" ]]; then
    if [[ "$JENKINS_HTTPS_ENABLED" == "true" ]]; then
      export JENKINS_URL="https://localhost:${JENKINS_HTTPS_PORT}/"
    else
      export JENKINS_URL="http://localhost:${JENKINS_PORT}/"
    fi
  else
    export JENKINS_URL
  fi

  export JENKINS_JAVA_XMS="${JENKINS_JAVA_XMS:-512m}"
  export JENKINS_JAVA_XMX="${JENKINS_JAVA_XMX:-2048m}"
  export JENKINS_EXTRA_JAVA_OPTS="${JENKINS_EXTRA_JAVA_OPTS:-}"

  export JENKINS_ENABLE_SECURITY="${JENKINS_ENABLE_SECURITY:-true}"
  export JENKINS_ADMIN_USER="${JENKINS_ADMIN_USER:-admin}"
  export JENKINS_ADMIN_PASSWORD="${JENKINS_ADMIN_PASSWORD:-}"

  export JENKINS_FORCE_WAR_DOWNLOAD="${JENKINS_FORCE_WAR_DOWNLOAD:-false}"
  export JENKINS_SKIP_PLUGIN_INSTALL="${JENKINS_SKIP_PLUGIN_INSTALL:-false}"

  # Layer 2 defaults
  export AUTO_INSTALL_BASE="${AUTO_INSTALL_BASE:-false}"
  export LDAP_SERVER="${LDAP_SERVER:-}"
  export LDAP_ROOT_DN="${LDAP_ROOT_DN:-}"
  export LDAP_USER_SEARCH_BASE="${LDAP_USER_SEARCH_BASE:-ou=people}"
  if [[ -z "${LDAP_USER_SEARCH_FILTER:-}" ]]; then
    LDAP_USER_SEARCH_FILTER='uid={0}'
  fi
  export LDAP_USER_SEARCH_FILTER
  export LDAP_GROUP_SEARCH_BASE="${LDAP_GROUP_SEARCH_BASE:-ou=groups}"
  if [[ -z "${LDAP_GROUP_SEARCH_FILTER:-}" ]]; then
    LDAP_GROUP_SEARCH_FILTER='(&(cn={0})(|(objectClass=groupOfNames)(objectClass=groupOfUniqueNames)(objectClass=posixGroup)))'
  fi
  export LDAP_GROUP_SEARCH_FILTER
  if [[ -z "${LDAP_GROUP_MEMBERSHIP_FILTER:-}" ]]; then
    LDAP_GROUP_MEMBERSHIP_FILTER='(|(member={0})(uniqueMember={0})(memberUid={1}))'
  fi
  export LDAP_GROUP_MEMBERSHIP_FILTER
  export LDAP_MANAGER_DN="${LDAP_MANAGER_DN:-}"
  export LDAP_MANAGER_PASSWORD="${LDAP_MANAGER_PASSWORD:-}"
  export LDAP_DISPLAY_NAME_ATTR="${LDAP_DISPLAY_NAME_ATTR:-cn}"
  export LDAP_EMAIL_ATTR="${LDAP_EMAIL_ATTR:-mail}"
  export LDAP_INHIBIT_INFER_ROOT_DN="${LDAP_INHIBIT_INFER_ROOT_DN:-false}"
  export LDAP_CACHE_SIZE="${LDAP_CACHE_SIZE:-100}"
  export LDAP_CACHE_TTL="${LDAP_CACHE_TTL:-300}"
  export LDAP_ADMIN_GROUPS="${LDAP_ADMIN_GROUPS:-jenkins-admins}"
  export LDAP_ADMIN_USERS="${LDAP_ADMIN_USERS:-}"
  export LDAP_READ_GROUPS="${LDAP_READ_GROUPS:-}"
  export LDAP_CA_CERT_FILE="${LDAP_CA_CERT_FILE:-}"
  export LDAP_TRUSTSTORE_PASSWORD="${LDAP_TRUSTSTORE_PASSWORD:-changeit}"
  export LDAP_SKIP_CONNECTIVITY_CHECK="${LDAP_SKIP_CONNECTIVITY_CHECK:-false}"
}

# ------------------------------------------------------------------------------
# System Pre-flight Checks
# ------------------------------------------------------------------------------
require_root() {
  if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    die "This script must be run as root (try: sudo $0 $*)"
  fi
}

require_systemd() {
  command -v systemctl >/dev/null 2>&1 || die "systemctl not found. systemd is required."
  if [[ ! -d /run/systemd/system ]]; then
    die "systemd does not appear to be running as PID 1 (/run/systemd/system missing)."
  fi
}

detect_os_info() {
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    source /etc/os-release
    OS_ID="${ID:-linux}"
    OS_PRETTY="${PRETTY_NAME:-$OS_ID}"
  else
    OS_ID="unknown"
    OS_PRETTY="Linux"
  fi
  ARCH="$(uname -m)"
  log_info "Detected OS: ${OS_PRETTY} (${ARCH})"
}

detect_pkg_manager() {
  if command -v apt-get >/dev/null 2>&1; then
    PKG_MGR="apt"
  elif command -v dnf >/dev/null 2>&1; then
    PKG_MGR="dnf"
  elif command -v yum >/dev/null 2>&1; then
    PKG_MGR="yum"
  elif command -v zypper >/dev/null 2>&1; then
    PKG_MGR="zypper"
  elif command -v pacman >/dev/null 2>&1; then
    PKG_MGR="pacman"
  else
    die "No supported package manager found (apt-get, dnf, yum, zypper, pacman)."
  fi
  log_info "Detected package manager: ${PKG_MGR}"
}

_is_pkg_installed() {
  local pkg="$1"
  case "$PKG_MGR" in
    apt)         dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q "install ok installed" ;;
    dnf|yum|zypper) rpm -q "$pkg" >/dev/null 2>&1 ;;
    pacman)      pacman -Q "$pkg" >/dev/null 2>&1 ;;
    *)           return 1 ;;
  esac
}

_apt_update_with_retry() {
  local attempt max_attempts=3
  local apt_opts=(
    -o Acquire::Retries=3
    -o Acquire::http::No-Cache=true
    -o Acquire::https::No-Cache=true
    -o Acquire::BrokenProxy=true
  )

  for (( attempt=1; attempt<=max_attempts; attempt++ )); do
    if DEBIAN_FRONTEND=noninteractive apt-get update -qq "${apt_opts[@]}"; then
      return 0
    fi
    if (( attempt < max_attempts )); then
      log_warn "apt-get update failed (attempt ${attempt}/${max_attempts}, possible mirror sync); clearing stale apt lists and retrying in 5s..."
      rm -rf /var/lib/apt/lists/*
      sleep 5
    fi
  done

  die "apt-get update failed after ${max_attempts} attempts. The APT mirror may still be syncing or unreachable."
}

pkg_install() {
  local requested=("$@")
  local packages=() pkg
  for pkg in "${requested[@]}"; do
    if ! _is_pkg_installed "$pkg"; then
      packages+=("$pkg")
    fi
  done

  if [[ ${#packages[@]} -eq 0 ]]; then
    return 0
  fi

  case "$PKG_MGR" in
    apt)
      if [[ "$_APT_UPDATED" -eq 0 ]]; then
        _apt_update_with_retry
        _APT_UPDATED=1
      fi
      DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
        -o Acquire::Retries=3 \
        -o Acquire::http::No-Cache=true \
        -o Acquire::https::No-Cache=true \
        "${packages[@]}"
      ;;
    dnf)
      dnf install -y -q "${packages[@]}"
      ;;
    yum)
      yum install -y -q "${packages[@]}"
      ;;
    zypper)
      zypper --non-interactive install --no-recommends "${packages[@]}"
      ;;
    pacman)
      pacman -Sy --noconfirm --needed "${packages[@]}"
      ;;
  esac
}

install_base_packages() {
  log_info "Checking/installing base system dependencies..."
  pkg_install curl ca-certificates fontconfig git unzip openssl
}

install_ldap_client_tools() {
  if command -v ldapsearch >/dev/null 2>&1; then
    return 0
  fi
  log_info "Installing OpenLDAP client tools for verification..."
  case "$PKG_MGR" in
    apt)    pkg_install ldap-utils ;;
    dnf|yum) pkg_install openldap-clients ;;
    zypper) pkg_install openldap2-client ;;
    pacman) pkg_install openldap ;;
  esac
}

get_java_major_version() {
  local java_cmd="$1"
  local raw ver
  raw="$("$java_cmd" -version 2>&1 | head -n 1 || true)"
  if [[ "$raw" =~ \"([0-9]+)(\.[0-9]+)? ]]; then
    ver="${BASH_REMATCH[1]}"
    if [[ "$ver" == "1" ]] && [[ "$raw" =~ \"1\.([0-9]+) ]]; then
      ver="${BASH_REMATCH[1]}"
    fi
    printf '%s' "$ver"
  fi
}

ensure_java() {
  local current_java="" current_ver=""
  if command -v java >/dev/null 2>&1; then
    current_java="$(command -v java)"
    current_ver="$(get_java_major_version "$current_java")"
    if [[ "$current_ver" == "17" || "$current_ver" == "21" ]]; then
      JAVA_BIN="$(readlink -f "$current_java")"
      log_ok "Using existing Java ${current_ver} at ${JAVA_BIN}"
      export JAVA_BIN
      return 0
    fi
    log_warn "Found Java ${current_ver:-unknown}, but Jenkins LTS requires Java 17 or 21."
  fi

  log_info "Installing OpenJDK 17 (or 21 fallback)..."
  case "$PKG_MGR" in
    apt)
      pkg_install openjdk-17-jre-headless || pkg_install openjdk-21-jre-headless
      ;;
    dnf|yum)
      pkg_install java-17-openjdk-headless || pkg_install java-21-openjdk-headless
      ;;
    zypper)
      pkg_install java-17-openjdk-headless || pkg_install java-21-openjdk-headless
      ;;
    pacman)
      pkg_install jre17-openjdk-headless || pkg_install jre21-openjdk-headless
      ;;
  esac

  command -v java >/dev/null 2>&1 || die "Java installation succeeded but 'java' binary not found in PATH."
  JAVA_BIN="$(readlink -f "$(command -v java)")"
  current_ver="$(get_java_major_version "$JAVA_BIN")"
  [[ "$current_ver" == "17" || "$current_ver" == "21" ]] || die "Installed Java version '${current_ver}' is unsupported (need 17 or 21)."
  log_ok "Java ${current_ver} ready at ${JAVA_BIN}"
  export JAVA_BIN
}

# ------------------------------------------------------------------------------
# User, Group, and Filesystem Layout
# ------------------------------------------------------------------------------
ensure_jenkins_user_and_dirs() {
  if ! getent group "$JENKINS_GROUP" >/dev/null 2>&1; then
    log_info "Creating system group '${JENKINS_GROUP}'..."
    groupadd --system "$JENKINS_GROUP"
  fi

  if ! getent passwd "$JENKINS_USER" >/dev/null 2>&1; then
    log_info "Creating system user '${JENKINS_USER}'..."
    useradd --system \
      --gid "$JENKINS_GROUP" \
      --home-dir "$JENKINS_HOME" \
      --shell /bin/false \
      --comment "Jenkins Automation Server" \
      "$JENKINS_USER"
  fi

  install -d -m 0755 "$JENKINS_OPT_DIR"
  install -d -m 0755 -o "$JENKINS_USER" -g "$JENKINS_GROUP" "$JENKINS_HOME"
  install -d -m 0755 -o "$JENKINS_USER" -g "$JENKINS_GROUP" "${JENKINS_HOME}/plugins"
  install -d -m 0750 -o root -g "$JENKINS_GROUP" "$JENKINS_CONFIG_DIR"
  install -d -m 0750 -o root -g "$JENKINS_GROUP" "${JENKINS_CONFIG_DIR}/jcasc"
  install -d -m 0750 -o root -g "$JENKINS_GROUP" "${JENKINS_CONFIG_DIR}/certs"
  install -d -m 0750 -o root -g "$JENKINS_GROUP" "${JENKINS_CONFIG_DIR}/backups"
  install -d -m 0750 -o root -g "$JENKINS_GROUP" "${JENKINS_CONFIG_DIR}/layer-state"
  install -d -m 0750 -o "$JENKINS_USER" -g "$JENKINS_GROUP" "$JENKINS_LOG_DIR"
}

# ------------------------------------------------------------------------------
# Template Rendering (Safe against &, /, \, | in values)
# ------------------------------------------------------------------------------
replace_literal() {
  local haystack="$1" needle="$2" replacement="$3" out=""
  while [[ "$haystack" == *"$needle"* ]]; do
    out+="${haystack%%"$needle"*}${replacement}"
    haystack="${haystack#*"$needle"}"
  done
  printf '%s%s' "$out" "$haystack"
}

yaml_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  printf '%s' "$s"
}

render_template() {
  local tpl_path="$1"
  local dest_path="$2"
  shift 2

  [[ -f "$tpl_path" ]] || die "Template not found: $tpl_path"
  local content
  content="$(<"$tpl_path")"

  local pair key val
  for pair in "$@"; do
    key="${pair%%=*}"
    val="${pair#*=}"
    content="$(replace_literal "$content" "$key" "$val")"
  done

  printf '%s\n' "$content" > "$dest_path"
}

# ------------------------------------------------------------------------------
# Environment File (/etc/jenkins/jenkins.env) Management
# ------------------------------------------------------------------------------
upsert_env_var() {
  local env_file="$1"
  local key="$2"
  local value="$3"

  if [[ ! -f "$env_file" ]]; then
    install -m 0600 -o "$JENKINS_USER" -g "$JENKINS_GROUP" /dev/null "$env_file"
  fi

  local tmp_file
  tmp_file="$(mktemp)"
  if grep -qE "^${key}=" "$env_file" 2>/dev/null; then
    while IFS= read -r line || [[ -n "$line" ]]; do
      if [[ "$line" == "${key}="* ]]; then
        printf '%s=%s\n' "$key" "$value"
      else
        printf '%s\n' "$line"
      fi
    done < "$env_file" > "$tmp_file"
  else
    cat "$env_file" > "$tmp_file"
    printf '%s=%s\n' "$key" "$value" >> "$tmp_file"
  fi

  mv "$tmp_file" "$env_file"
  chown "$JENKINS_USER:$JENKINS_GROUP" "$env_file"
  chmod 0600 "$env_file"
}

get_env_var() {
  local env_file="$1"
  local key="$2"
  [[ -f "$env_file" ]] || return 1
  awk -F= -v k="$key" '$1 == k {sub(/^[^=]*=/, ""); print; exit}' "$env_file"
}

# ------------------------------------------------------------------------------
# HTTPS / TLS Configuration (OpenSSL PKCS12 Keystore)
# ------------------------------------------------------------------------------
resolve_https_keystore_password() {
  if [[ -n "$JENKINS_HTTPS_KEYSTORE_PASSWORD" ]]; then
    return 0
  fi

  local existing=""
  existing="$(get_env_var "${JENKINS_CONFIG_DIR}/jenkins.env" "JENKINS_HTTPS_KEYSTORE_PASSWORD" || true)"
  if [[ -n "$existing" ]]; then
    JENKINS_HTTPS_KEYSTORE_PASSWORD="$existing"
    return 0
  fi

  JENKINS_HTTPS_KEYSTORE_PASSWORD="$(openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | head -c 24)"
  export JENKINS_HTTPS_KEYSTORE_PASSWORD
}

_build_default_san_list() {
  local fqdn short_host san
  fqdn="$(hostname -f 2>/dev/null || hostname 2>/dev/null || printf 'localhost')"
  short_host="$(hostname -s 2>/dev/null || printf '%s' "$fqdn")"
  san="DNS:${fqdn},DNS:localhost,IP:127.0.0.1"
  if [[ "$short_host" != "$fqdn" && "$short_host" != "localhost" ]]; then
    san+=",DNS:${short_host}"
  fi
  if [[ -n "$JENKINS_SSL_SAN" ]]; then
    san+=",${JENKINS_SSL_SAN}"
  fi
  printf '%s' "$san"
}

configure_jenkins_https() {
  [[ "$JENKINS_HTTPS_ENABLED" == "true" ]] || return 0

  local cert_dir="${JENKINS_CONFIG_DIR}/certs"
  local dest_cert="${cert_dir}/jenkins.crt"
  local dest_key="${cert_dir}/jenkins.key"
  local dest_chain="${cert_dir}/jenkins-chain.crt"
  local dest_p12="${cert_dir}/jenkins.p12"
  local env_file="${JENKINS_CONFIG_DIR}/jenkins.env"

  resolve_https_keystore_password

  if [[ -n "$JENKINS_SSL_CERT_FILE" || -n "$JENKINS_SSL_KEY_FILE" ]]; then
    [[ -n "$JENKINS_SSL_CERT_FILE" && -n "$JENKINS_SSL_KEY_FILE" ]] \
      || die "Both JENKINS_SSL_CERT_FILE and JENKINS_SSL_KEY_FILE must be provided together."
    [[ -f "$JENKINS_SSL_CERT_FILE" ]] || die "SSL certificate not found: ${JENKINS_SSL_CERT_FILE}"
    [[ -f "$JENKINS_SSL_KEY_FILE" ]]  || die "SSL private key not found: ${JENKINS_SSL_KEY_FILE}"

    openssl x509 -in "$JENKINS_SSL_CERT_FILE" -noout >/dev/null 2>&1 \
      || die "Invalid X.509 certificate: ${JENKINS_SSL_CERT_FILE}"
    openssl pkey -in "$JENKINS_SSL_KEY_FILE" -noout >/dev/null 2>&1 \
      || die "Invalid or encrypted private key (unencrypted PEM key required): ${JENKINS_SSL_KEY_FILE}"

    local cert_pub key_pub
    cert_pub="$(openssl x509 -in "$JENKINS_SSL_CERT_FILE" -pubkey -noout 2>/dev/null | openssl pkey -pubin -outform DER 2>/dev/null | openssl sha256)"
    key_pub="$(openssl pkey -in "$JENKINS_SSL_KEY_FILE" -pubout -outform DER 2>/dev/null | openssl sha256)"
    [[ "$cert_pub" == "$key_pub" ]] || die "SSL certificate (${JENKINS_SSL_CERT_FILE}) does not match private key (${JENKINS_SSL_KEY_FILE})."

    cp "$JENKINS_SSL_CERT_FILE" "$dest_cert"
    cp "$JENKINS_SSL_KEY_FILE" "$dest_key"
    if [[ -n "$JENKINS_SSL_CHAIN_FILE" ]]; then
      [[ -f "$JENKINS_SSL_CHAIN_FILE" ]] || die "SSL chain file not found: ${JENKINS_SSL_CHAIN_FILE}"
      cp "$JENKINS_SSL_CHAIN_FILE" "$dest_chain"
      chmod 0644 "$dest_chain"
      chown root:"$JENKINS_GROUP" "$dest_chain"
    else
      rm -f "$dest_chain"
    fi
    log_ok "Validated custom SSL certificate and private key."
  elif [[ -s "$dest_p12" && -s "$dest_cert" && -s "$dest_key" && "$JENKINS_FORCE_SSL_REGEN" != "true" ]]; then
    log_info "Reusing existing OpenSSL TLS keystore at ${dest_p12} (use JENKINS_FORCE_SSL_REGEN=true to regenerate)."
  else
    local cn="${JENKINS_SSL_CN:-$(hostname -f 2>/dev/null || hostname 2>/dev/null || printf 'localhost')}"
    local san_list
    san_list="$(_build_default_san_list)"

    log_info "Generating self-signed OpenSSL TLS certificate (CN=${cn}, SAN=${san_list})..."
    openssl req -x509 -newkey rsa:2048 -nodes \
      -keyout "$dest_key" \
      -out "$dest_cert" \
      -days "$JENKINS_SSL_DAYS" \
      -subj "/CN=${cn}" \
      -addext "subjectAltName=${san_list}" >/dev/null 2>&1
    rm -f "$dest_chain"
    log_ok "Generated self-signed OpenSSL certificate at ${dest_cert}"
  fi

  chmod 0644 "$dest_cert"
  chmod 0640 "$dest_key"
  chown root:"$JENKINS_GROUP" "$dest_cert" "$dest_key"

  local chain_args=()
  if [[ -f "$dest_chain" ]]; then
    chain_args=(-certfile "$dest_chain")
  fi

  local tmp_p12="${dest_p12}.tmp.$$"
  openssl pkcs12 -export \
    -in "$dest_cert" \
    -inkey "$dest_key" \
    ${chain_args[@]+"${chain_args[@]}"} \
    -name "jenkins" \
    -out "$tmp_p12" \
    -passout "pass:${JENKINS_HTTPS_KEYSTORE_PASSWORD}"

  mv "$tmp_p12" "$dest_p12"
  chown root:"$JENKINS_GROUP" "$dest_p12"
  chmod 0640 "$dest_p12"
  upsert_env_var "$env_file" "JENKINS_HTTPS_KEYSTORE_PASSWORD" "$JENKINS_HTTPS_KEYSTORE_PASSWORD"
  log_ok "PKCS12 keystore ready at ${dest_p12}"
}

build_winstone_args() {
  local args=""
  if [[ "$JENKINS_HTTPS_ENABLED" == "true" ]]; then
    if [[ "$JENKINS_DISABLE_HTTP" == "true" ]]; then
      args+="--httpPort=-1"
    else
      args+="--httpPort=${JENKINS_PORT} --httpListenAddress=${JENKINS_LISTEN_ADDRESS}"
    fi
    args+=" --httpsPort=${JENKINS_HTTPS_PORT}"
    args+=" --httpsListenAddress=${JENKINS_LISTEN_ADDRESS}"
    args+=" --httpsKeyStore=${JENKINS_CONFIG_DIR}/certs/jenkins.p12"
    args+=" --httpsKeyStorePassword=${JENKINS_HTTPS_KEYSTORE_PASSWORD}"
  else
    args+="--httpPort=${JENKINS_PORT} --httpListenAddress=${JENKINS_LISTEN_ADDRESS}"
  fi
  printf '%s' "$args"
}

build_java_opts() {
  local opts="-Djava.awt.headless=true"
  opts+=" -Xms${JENKINS_JAVA_XMS}"
  opts+=" -Xmx${JENKINS_JAVA_XMX}"
  opts+=" -Djenkins.install.runSetupWizard=false"
  opts+=" -Dcasc.jenkins.config=${JENKINS_CONFIG_DIR}/jcasc"
  opts+=" -Dhudson.model.DirectoryBrowserSupport.CSP="

  if [[ -f "${JENKINS_CONFIG_DIR}/certs/ldap-cacerts" ]]; then
    opts+=" -Djavax.net.ssl.trustStore=${JENKINS_CONFIG_DIR}/certs/ldap-cacerts"
    opts+=" -Djavax.net.ssl.trustStorePassword=${LDAP_TRUSTSTORE_PASSWORD}"
  fi

  if [[ -n "${JENKINS_EXTRA_JAVA_OPTS}" ]]; then
    opts+=" ${JENKINS_EXTRA_JAVA_OPTS}"
  fi

  printf '%s' "$opts"
}

# ------------------------------------------------------------------------------
# Artifacts & Plugin Management
# ------------------------------------------------------------------------------
download_file() {
  local url="$1"
  local dest="$2"
  local tmp_dest="${dest}.tmp.$$"

  log_info "Downloading ${url} ..."
  if ! curl -fsSL --retry 3 --retry-delay 3 --connect-timeout 15 -o "$tmp_dest" "$url"; then
    rm -f "$tmp_dest"
    die "Failed to download: $url"
  fi
  mv "$tmp_dest" "$dest"
}

ensure_plugin_manager() {
  local jar_path="${JENKINS_OPT_DIR}/jenkins-plugin-manager.jar"
  if [[ -s "$jar_path" ]]; then
    return 0
  fi
  local url="https://github.com/jenkinsci/plugin-installation-manager-tool/releases/download/${PLUGIN_MANAGER_VERSION}/jenkins-plugin-manager-${PLUGIN_MANAGER_VERSION}.jar"
  download_file "$url" "$jar_path"
  chmod 0644 "$jar_path"
}

install_plugins_from_file() {
  local plugin_list_file="$1"
  [[ -f "$plugin_list_file" ]] || die "Plugin list not found: $plugin_list_file"

  if [[ "$JENKINS_SKIP_PLUGIN_INSTALL" == "true" ]]; then
    log_warn "JENKINS_SKIP_PLUGIN_INSTALL=true; skipping plugin installation for ${plugin_list_file}."
    return 0
  fi

  ensure_plugin_manager

  local tmp_dir filtered_file log_file
  tmp_dir="$(mktemp -d)"
  filtered_file="${tmp_dir}/plugins.txt"
  log_file="${tmp_dir}/plugin-manager.log"
  grep -Ev '^[[:space:]]*(#|$)' "$plugin_list_file" > "$filtered_file" || true

  if [[ ! -s "$filtered_file" ]]; then
    rm -rf "$tmp_dir"
    log_info "No plugins listed in ${plugin_list_file}; skipping."
    return 0
  fi

  local attempt max_attempts=3 success="false"
  for (( attempt=1; attempt<=max_attempts; attempt++ )); do
    log_info "Installing plugins from $(basename "$plugin_list_file") (attempt ${attempt}/${max_attempts})..."
    # Unset JENKINS_VERSION for plugin-manager so it reads the exact core version from --war
    # instead of treating JENKINS_VERSION="latest" as a literal version string.
    if env -u JENKINS_VERSION "$JAVA_BIN" -jar "${JENKINS_OPT_DIR}/jenkins-plugin-manager.jar" \
      --war "${JENKINS_OPT_DIR}/jenkins.war" \
      --plugin-download-directory "${JENKINS_HOME}/plugins" \
      --plugin-file "$filtered_file" 2>&1 | tee "$log_file"; then
      success="true"
      break
    fi

    if (( attempt < max_attempts )); then
      log_warn "Plugin installation attempt ${attempt}/${max_attempts} failed; clearing plugin-manager cache and retrying in 5s..."
      tail -n 15 "$log_file" >&2 || true
      rm -rf "${HOME}/.cache/jenkins-plugin-management-cli"
      sleep 5
    fi
  done

  if [[ "$success" != "true" ]]; then
    log_error "Plugin manager output (last 30 lines):"
    tail -n 30 "$log_file" >&2 || true
    rm -rf "$tmp_dir"
    die "Failed to install plugins from $(basename "$plugin_list_file") after ${max_attempts} attempts."
  fi

  if [[ -d "$JENKINS_LOG_DIR" && -w "$JENKINS_LOG_DIR" ]]; then
    cp "$log_file" "${JENKINS_LOG_DIR}/plugin-install-$(basename "$plugin_list_file" .txt).log" || true
  fi
  rm -rf "$tmp_dir"
  chown -R "${JENKINS_USER}:${JENKINS_GROUP}" "${JENKINS_HOME}/plugins"
  log_ok "Plugins from $(basename "$plugin_list_file") installed."
}

# ------------------------------------------------------------------------------
# Systemd & Health Checks
# ------------------------------------------------------------------------------
wait_for_jenkins_ready() {
  local timeout="${1:-180}"
  local elapsed=0
  local url curl_flags=("-s" "-o" "/dev/null" "-w" "%{http_code}" "--max-time" "3")

  if [[ "$JENKINS_HTTPS_ENABLED" == "true" ]]; then
    url="https://127.0.0.1:${JENKINS_HTTPS_PORT}/login"
    curl_flags+=("-k")
  else
    url="http://127.0.0.1:${JENKINS_PORT}/login"
  fi

  log_info "Waiting for Jenkins endpoint (${url}) up to ${timeout}s..."
  while (( elapsed < timeout )); do
    if ! systemctl is-active --quiet jenkins; then
      log_error "jenkins.service stopped unexpectedly. Recent logs:"
      journalctl -u jenkins -n 40 --no-pager >&2 || true
      die "Jenkins service failed during startup."
    fi

    local code
    code="$(curl "${curl_flags[@]}" "$url" || true)"
    if [[ "$code" == "200" || "$code" == "403" ]]; then
      log_ok "Jenkins is up and serving HTTP ${code} over $( [[ "$JENKINS_HTTPS_ENABLED" == "true" ]] && echo "HTTPS" || echo "HTTP" ) (${elapsed}s)."
      return 0
    fi

    sleep 3
    elapsed=$((elapsed + 3))
  done

  log_error "Timed out waiting for Jenkins after ${timeout}s. Recent logs:"
  journalctl -u jenkins -n 50 --no-pager >&2 || true
  die "Jenkins readiness check timed out."
}

# ------------------------------------------------------------------------------
# Layer State Tracking
# ------------------------------------------------------------------------------
mark_layer_done() {
  local layer_id="$1"
  local state_file="${JENKINS_CONFIG_DIR}/layer-state/${layer_id}.done"
  {
    printf 'LAYER=%s\n' "$layer_id"
    printf 'APPLIED_AT=%s\n' "$(date -Iseconds)"
    printf 'JENKINS_HOME=%s\n' "$JENKINS_HOME"
    printf 'JENKINS_PORT=%s\n' "$JENKINS_PORT"
  } > "$state_file"
  chmod 0640 "$state_file"
  chown root:"$JENKINS_GROUP" "$state_file"
}

is_layer1_installed() {
  [[ -f "${JENKINS_CONFIG_DIR}/layer-state/01-base.done" ]] \
    && [[ -s "${JENKINS_OPT_DIR}/jenkins.war" ]] \
    && [[ -f /etc/systemd/system/jenkins.service ]]
}
