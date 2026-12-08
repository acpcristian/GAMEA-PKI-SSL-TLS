FROM smallstep/step-ca:0.30.2
USER root
COPY ca-entrypoint.sh /usr/local/bin/ca-entrypoint.sh
RUN chmod 755 /entrypoint.sh /usr/local/bin/ca-entrypoint.sh
USER step
