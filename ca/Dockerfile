FROM smallstep/step-ca:0.31.0@sha256:6ff9152b060fda4002b866be24f483d2ec306e73ddcf5be7a6b0dea0c4da296a
USER root
# Parchea paquetes Alpine (brotli, curl, openssl) sin cambiar el binario de
# step-ca; los módulos Go se corrigen con la base 0.31.0.
RUN apk upgrade --no-cache
COPY ca-entrypoint.sh /usr/local/bin/ca-entrypoint.sh
RUN chmod 755 /entrypoint.sh /usr/local/bin/ca-entrypoint.sh
USER step
