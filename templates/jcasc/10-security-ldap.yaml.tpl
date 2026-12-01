jenkins:
  securityRealm:
    ldap:
      configurations:
        - server: "__LDAP_SERVER__"
          rootDN: "__LDAP_ROOT_DN__"
          inhibitInferRootDN: __LDAP_INHIBIT_INFER_ROOT_DN__
          userSearchBase: "__LDAP_USER_SEARCH_BASE__"
          userSearch: "__LDAP_USER_SEARCH_FILTER__"
          groupSearchBase: "__LDAP_GROUP_SEARCH_BASE__"
          groupSearchFilter: "__LDAP_GROUP_SEARCH_FILTER__"
__LDAP_GROUP_MEMBERSHIP_BLOCK__
          managerDN: "__LDAP_MANAGER_DN__"
          managerPasswordSecret: "${LDAP_MANAGER_PASSWORD}"
          displayNameAttributeName: "__LDAP_DISPLAY_NAME_ATTR__"
          mailAddressAttributeName: "__LDAP_EMAIL_ATTR__"
      disableMailAddressResolver: false
      disableRolePrefixing: true
      groupIdStrategy: "caseInsensitive"
      userIdStrategy: "caseInsensitive"
      cache:
        size: __LDAP_CACHE_SIZE__
        ttl: __LDAP_CACHE_TTL__
  authorizationStrategy:
    globalMatrix:
      entries:
__LDAP_MATRIX_ENTRIES__
