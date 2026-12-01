# Layered Jenkins Platform (Linux / systemd / JCasC / OpenLDAP)

A modular, idempotent, distribution-agnostic Jenkins platform built layer by layer. Each layer has its own standalone deployment script, declarative Configuration as Code (JCasC) slice, and plugin manifest—ready to run on Debian, Ubuntu, RHEL, Rocky, AlmaLinux, Fedora, openSUSE, and Arch Linux machines using `systemd`.

---

## System Design Architecture

```mermaid
flowchart TD
    L0["Shared System Design Library (lib/common.sh)<br/>OS/PKG detection · Java 17/21 · FHS layout · Plugin Manager · Safe Templates"]
    L1["Layer 1: scripts/01-install-jenkins-base.sh<br/>systemd unit · runSetupWizard=false · No initialAdminPassword · Core Plugins · JCasC Local Security"]
    L2["Layer 2: scripts/02-configure-openldap.sh<br/>Verifies Layer 1 · LDAP/RBAC Plugins · LDAPS Truststore · Pre-flight ldapsearch · JCasC LDAP Realm"]
    V["Verification: scripts/verify-platform.sh<br/>Service Health · Wizard Bypass · Plugins · HTTP Check · LDAP Config"]

    L0 --> L1
    L1 --> L2
    L2 --> V
```

### Core System Design Principles

1. **Cross-Distro Uniformity**: Uses official Jenkins LTS WAR (`/opt/jenkins/jenkins.war`) + `jenkins-plugin-manager.jar` + a unified `systemd` unit (`/etc/systemd/system/jenkins.service`), avoiding distro-specific repo/packaging drift while automatically installing Java 17/21 and OS packages via `apt`, `dnf`, `yum`, `zypper`, or `pacman`.
2. **Zero-Wizard Bootstrap (No `initialAdminPassword`)**: Sets `-Djenkins.install.runSetupWizard=false`, writes version state files (`InstallUtil.lastExecVersion` / `UpgradeWizard.state`), removes any legacy `initialAdminPassword`, and provisions security declaratively through JCasC.
3. **Composable Non-Conflicting JCasC Slices**:
   - `/etc/jenkins/jcasc/00-system.yaml` — owned by **Layer 1** (executors, CSRF, agent port, URL, markup formatter).
   - `/etc/jenkins/jcasc/10-security.yaml` — initialized by **Layer 1** (`local` realm + `globalMatrix`) and cleanly backed up & replaced by **Layer 2** (`ldap` realm + group/user `globalMatrix`), avoiding JCasC duplicate-key conflicts.
4. **Secret Isolation**: Secrets (`JENKINS_ADMIN_PASSWORD`, `LDAP_MANAGER_PASSWORD`) are stored in `/etc/jenkins/jenkins.env` (`0600`, `jenkins:jenkins`) loaded by `systemd` `EnvironmentFile=` and interpolated at runtime via `${VAR}` inside JCasC YAML.
5. **Safety-First Layer Transitions & Idempotency**:
   - Layer 2 verifies Layer 1 exists (or auto-runs it with `--with-base`).
   - Layer 2 validates OpenLDAP bind connectivity (`ldapsearch`) and imports LDAPS CA certificates into a cloned JVM truststore **before** replacing Layer 1 authentication, backing up the previous `10-security.yaml` into `/etc/jenkins/backups/`.
   - Re-running Layer 1 preserves an active Layer 2 OpenLDAP security configuration unless `--reset-security` is explicitly passed.

---

## Directory Layout

```text
.
├── config/
│   ├── platform.env.example        # Reference environment configuration for all layers
│   └── plugins/
│       ├── 01-base-plugins.txt     # Layer 1 essential plugins (JCasC, Matrix Auth, Pipeline, Git, Metrics)
│       └── 02-ldap-plugins.txt     # Layer 2 plugins (ldap, role-strategy, audit-trail)
├── lib/
│   └── common.sh                   # Cross-distro OS/Java/systemd/JCasC/plugin primitives
├── scripts/
│   ├── 01-install-jenkins-base.sh  # Layer 1: Base systemd Jenkins (HTTPS + no initialAdminPassword + plugins)
│   ├── 02-configure-openldap.sh    # Layer 2: OpenLDAP integration on top of Layer 1
│   ├── 03-configure-https.sh       # Layer 3 (TLS): Enable/rotate OpenSSL HTTPS or custom certificates
│   └── verify-platform.sh          # Post-deploy health and compliance verification
└── templates/
    ├── systemd/jenkins.service.tpl
    └── jcasc/
        ├── 00-system.yaml.tpl
        ├── 10-security-local.yaml.tpl
        ├── 10-security-unsecured.yaml.tpl
        └── 10-security-ldap.yaml.tpl
```

---

## Quick Start

### 1. Prepare Configuration (Optional)

```bash
cp config/platform.env.example config/platform.env
chmod 600 config/platform.env
# Edit config/platform.env with your Jenkins URL and OpenLDAP details
```

You can also pass settings directly via environment variables or CLI flags (precedence: **CLI flags > Environment variables > `config/platform.env` > Defaults**).

### 2. Deploy Layer 1 (systemd Jenkins without `initialAdminPassword` + Plugins)

```bash
sudo ./scripts/01-install-jenkins-base.sh
```

Custom example:
```bash
sudo ./scripts/01-install-jenkins-base.sh \
  --port 8080 \
  --admin-user admin \
  --admin-password 'StrongBootstrapPassword!'
```

- If `--admin-password` is omitted, a 24-character password is generated once and saved to `/etc/jenkins/admin-credentials` (`0600`).
- `systemd` manages Jenkins (`systemctl status jenkins`, `journalctl -u jenkins -f`).

### 3. Deploy Layer 2 (OpenLDAP Integration on Top of Layer 1)

```bash
sudo ./scripts/02-configure-openldap.sh \
  --ldap-server "ldaps://ldap.example.com:636" \
  --root-dn "dc=example,dc=com" \
  --manager-dn "cn=readonly,dc=example,dc=com" \
  --manager-password "BindPasswordHere" \
  --admin-groups "jenkins-admins" \
  --ca-cert "/path/to/ldap-ca.crt"
```

- Pass `--with-base` if running Layer 2 on a fresh machine to automatically execute Layer 1 first.
- Pass `--skip-ldap-check` when staging an image offline before the OpenLDAP server is reachable.

### 4. HTTPS with OpenSSL & Using Your Own Certificate

HTTPS is **enabled by default** on port `8443` (with plain HTTP disabled via `--httpPort=-1`) using an OpenSSL PKCS12 keystore at `/etc/jenkins/certs/jenkins.p12`.

- **Auto-generated self-signed certificate (default)**: When no certificate paths are passed, `01-install-jenkins-base.sh` (or `03-configure-https.sh`) generates an RSA 2048 X.509 certificate + key using `openssl` with SANs (`DNS:<fqdn>,DNS:localhost,IP:127.0.0.1`) at `/etc/jenkins/certs/jenkins.crt` and `/etc/jenkins/certs/jenkins.key`, and packages them into `/etc/jenkins/certs/jenkins.p12`.
- **Using your own CA-signed certificate**: You can supply your own PEM certificate (`*.crt`/`*.pem`), private key (`*.key`), and optional intermediate CA chain in any of three ways:
  1. **Via CLI on Layer 1** (`01-install-jenkins-base.sh`):
     ```bash
     sudo ./scripts/01-install-jenkins-base.sh \
       --ssl-cert /path/to/your-jenkins.crt \
       --ssl-key /path/to/your-jenkins.key \
       --ssl-chain /path/to/ca-chain.crt
     ```
  2. **Via dedicated TLS script** (`03-configure-https.sh`) on an existing Layer 1 / Layer 2 deployment:
     ```bash
     sudo ./scripts/03-configure-https.sh \
       --ssl-cert /path/to/your-jenkins.crt \
       --ssl-key /path/to/your-jenkins.key \
       --ssl-chain /path/to/ca-chain.crt \
       --jenkins-url "https://jenkins.example.com:8443/"
     ```
  3. **Via `config/platform.env`**:
     ```bash
     JENKINS_HTTPS_ENABLED="true"
     JENKINS_HTTPS_PORT="8443"
     JENKINS_SSL_CERT_FILE="/etc/jenkins/certs/custom/jenkins.crt"
     JENKINS_SSL_KEY_FILE="/etc/jenkins/certs/custom/jenkins.key"
     JENKINS_SSL_CHAIN_FILE="/etc/jenkins/certs/custom/ca-chain.crt"
     ```
  The scripts validate that your certificate and unencrypted PEM private key match using `openssl`, copy them to `/etc/jenkins/certs/jenkins.crt`, `/etc/jenkins/certs/jenkins.key` (`0640`), and `/etc/jenkins/certs/jenkins-chain.crt`, and export `/etc/jenkins/certs/jenkins.p12` (`0640`, `root:jenkins`).

### 5. Verify Deployment

```bash
sudo ./scripts/verify-platform.sh
```
