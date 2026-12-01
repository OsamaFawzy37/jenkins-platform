[Unit]
Description=Jenkins Automation Server (Managed Platform)
Documentation=https://www.jenkins.io/doc/
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=__JENKINS_USER__
Group=__JENKINS_GROUP__
WorkingDirectory=__JENKINS_HOME__
EnvironmentFile=__JENKINS_CONFIG_DIR__/jenkins.env
ExecStart=__JAVA_BIN__ $JAVA_OPTS -jar __JENKINS_OPT_DIR__/jenkins.war $JENKINS_WINSTONE_ARGS

Restart=on-failure
RestartSec=10
TimeoutStartSec=300
TimeoutStopSec=60
SuccessExitStatus=143

LimitNOFILE=65536
LimitNPROC=16384
UMask=0027

StandardOutput=journal
StandardError=journal
SyslogIdentifier=jenkins

[Install]
WantedBy=multi-user.target
