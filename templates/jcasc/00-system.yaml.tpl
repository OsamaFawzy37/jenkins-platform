# Managed by Jenkins Platform Layer 1 (01-install-jenkins-base.sh)
jenkins:
  systemMessage: "__JENKINS_SYSTEM_MESSAGE__"
  numExecutors: __JENKINS_EXECUTORS__
  mode: NORMAL
  scmCheckoutRetryCount: 2
  quietPeriod: 5
  slaveAgentPort: __JENKINS_AGENT_PORT__
  crumbIssuer:
    standard:
      excludeClientIPFromCrumb: false

unclassified:
  location:
    url: "__JENKINS_URL__"
