FROM smallstep/step-ca:0.30.2@sha256:a2b17872915c193259b75a5474c398326f41bd199f0842093e52cf4182bc8270
USER root
COPY ca-entrypoint.sh /usr/local/bin/ca-entrypoint.sh
RUN chmod 755 /entrypoint.sh /usr/local/bin/ca-entrypoint.sh
USER step
