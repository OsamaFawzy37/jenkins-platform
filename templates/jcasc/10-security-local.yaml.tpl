# Managed by Jenkins Platform Layer 1 (01-install-jenkins-base.sh)
# Replaces the interactive initialAdminPassword wizard with declarative JCasC auth.
jenkins:
  securityRealm:
    local:
      allowsSignup: false
      users:
        - id: "__JENKINS_ADMIN_USER__"
          password: "${JENKINS_ADMIN_PASSWORD}"
  authorizationStrategy:
    globalMatrix:
      entries:
        - user:
            name: "__JENKINS_ADMIN_USER__"
            permissions:
              - "Overall/Administer"
