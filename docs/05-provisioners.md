# 05. Provisioners y Flujo de Aprobación Administrativa

## Provisioner Inicial

- Provisioner JWK administrativo en producción: `Admin JWK` (sujeto admin `step`).
- **Importante:** Un provisioner JWK autentica al operador, pero **no implementa aprobación humana por sí solo**.
- **Nombre real:** el compose define `DOCKER_STEPCA_INIT_PROVISIONER_NAME=admin@elalto.gob.bo` para una inicialización limpia, pero la base de datos existente tiene `Admin JWK`. Usar siempre el nombre que devuelve `step ca provisioner list`.

## Flujo Institucional de Aprobación

1. El responsable del servicio registra: servidor, FQDN, IP, SANs, vigencia (por defecto `720h` / 30 días) y justificación.
2. El administrador de PKI valida la solicitud y la pertenencia al dominio autorizado (`elalto.gob.bo` o `gamea.gob.bo`).
3. El servidor cliente genera su clave privada localmente (`step ca certificate` o CSR).
4. El administrador autoriza la emisión mediante el provisioner JWK (o token OTT de un solo uso generado tras aprobación).
5. Se registra el número de serie, huella y responsable en el inventario institucional.

## Separación de provisioners (P2, ejecutado el 2026-12-10)

Estado resultante: `clientes` (JWK, `defaultTLSCertDuration: 720h`, SSH CA deshabilitado, passphrase propia en `/home/step/secrets/clientes-password`) y `Admin JWK` (`defaultTLSCertDuration: 5m`). Pruebas de emisión verificadas (ver `docs/14`, 14.12.D).

> Cambio de clase C ejecutado en ventana con respaldo previo `gamea-stepca-20261210-042113.tar.gz.gpg`. Se conserva el procedimiento como referencia y para rollback.

```bash
CONT=$(docker ps --filter 'name=gamea-step-ca' --format '{{.Names}}' | head -n1)

# 0) Estado actual (solo lectura)
docker exec "$CONT" step ca health \
  --ca-url https://ssl.ca.elalto.gob.bo:9000 --root /home/step/certs/root_ca.crt
docker exec "$CONT" step ca provisioner list

# 0.1) Passphrase NUEVA para el provisioner de clientes (no reutilizar la de la CA)
docker exec "$CONT" sh -c 'umask 077; head -c 48 /dev/urandom | base64 | tr -d "\n" > /home/step/secrets/clientes-password'

# 1) Crear provisioner de clientes (JWK, 720 h)
docker exec -it "$CONT" step ca provisioner add clientes --type JWK --create \
  --x509-min-dur 5m --x509-default-dur 720h --x509-max-dur 720h \
  --admin-subject step --admin-provisioner "Admin JWK" \
  --admin-password-file /home/step/secrets/password \
  --password-file /home/step/secrets/clientes-password \
  --ca-url https://ssl.ca.elalto.gob.bo:9000 --root /home/step/certs/root_ca.crt

# 2) Verificar que aparece "clientes"
docker exec "$CONT" step ca provisioner list

# 3) Probar emisión con "clientes" y confirmar 720 h antes de tocar el admin
#    (usar un FQDN de prueba, no un host real)

# 4) Solo tras validar: devolver "Admin JWK" a 5 min
docker exec -it "$CONT" step ca provisioner update "Admin JWK" \
  --x509-min-dur 5m --x509-default-dur 5m --x509-max-dur 720h \
  --admin-subject step --admin-provisioner "Admin JWK" \
  --password-file /home/step/secrets/password \
  --ca-url https://ssl.ca.elalto.gob.bo:9000 --root /home/step/certs/root_ca.crt
```

Notas:

- En este entorno, `provisioner add` con `--admin-password-file` mostró `No admin credentials found` y usó selección interactiva de `Admin JWK`; ejecutar con `-it`. `provisioner update` funcionó con `--password-file` (password de la clave admin). **Aclaración 2026-12-22:** para actualizar claims no hace falta `--password-file`; si se pasa **sin** `--private-key`, no re-cifra la clave (`encryptedKey` queda igual). La rotación real de la passphrase usa `--private-key` con la clave descifrada y `--password-file` con la nueva (ver `docs/23` §7.2).
- `step ca revoke` no acepta `--provisioner`: usar `--cert` + `--key` (mTLS) o un token generado con `step ca token --revoke <serial>`.
- El material del provisioner de clientes (clave/passphrase) se distribuye por canal seguro; no va al repositorio, al chat ni a la documentación.
- `--password-file` cifra la clave del nuevo provisioner y **debe ser una passphrase distinta de la de la CA**; `--admin-password-file` autentica al admin ante la CA (esa sí es la de la CA).
- La passphrase de clientes queda en `/home/step/secrets/clientes-password` (volumen respaldado) y debe custodiarse también en el gestor de secretos. **Rotación probada 2026-12-22:** se conserva la clave y el `kid` descifrando el `encryptedKey` vigente con la passphrase anterior y re-cifrándolo con `provisioner update --private-key … --password-file …` (procedimiento y validación en `docs/23` §7.2); después hay que redistribuir la passphrase nueva por canal seguro. Alternativa: recrear el provisioner (cambia el `kid`).
- Un provisioner JWK compartido no implementa aprobación por solicitud: es un *stopgap*. El objetivo institucional es OIDC (AD/IdP) o ACME con DNS-01 cuando estén disponibles.
- Validar primero en un entorno de prueba si se dispone de uno; en producción, emitir un certificado descartable y revocarlo.
- Reversión: `step ca provisioner remove clientes`, `shred -u /home/step/secrets/clientes-password` y restaurar el admin a 720 h si fuera necesario.

## Política de emisión en producción (2026-12-22)

Con `authority.enableAdmin=true`, **step-ca 0.31.0 carga provisioners, admins y la política de emisión desde PostgreSQL** (`authority_policies`); la sección `authority.policy` de `ca.json` se ignora. La política activa debe administrarse con la CLI oficial y credenciales de `Admin JWK` (sujeto admin `step`):

```bash
CONT=$(docker ps --filter 'name=gamea-step-ca' --format '{{.Names}}' | head -n1)
ADMIN=(--admin-subject step --admin-provisioner "Admin JWK"
  --admin-password-file /home/step/secrets/password
  --ca-url https://ssl.ca.elalto.gob.bo:9000
  --root /home/step/certs/root_ca.crt)

# Ver política vigente (puede mostrar "No admin credentials found" y aun así funcionar)
docker exec "$CONT" step ca policy authority view "${ADMIN[@]}"

# Permitir dominios institucionales (agregar/actualizar sin quitar 'step')
docker exec "$CONT" step ca policy authority x509 allow dns "*.elalto.gob.bo" "${ADMIN[@]}"
docker exec "$CONT" step ca policy authority x509 allow dns "elalto.gob.bo" "${ADMIN[@]}"
docker exec "$CONT" step ca policy authority x509 allow dns "*.ca.elalto.gob.bo" "${ADMIN[@]}"
docker exec "$CONT" step ca policy authority x509 allow dns "*.gamea.gob.bo" "${ADMIN[@]}"
docker exec "$CONT" step ca policy authority x509 allow dns "gamea.gob.bo" "${ADMIN[@]}"

# Denegar nombres comodín literales (*.dominio) y mantener SAN IP denegados
docker exec "$CONT" step ca policy authority x509 wildcards deny "${ADMIN[@]}"
```

Estado activo el 2026-12-22:

- `allow.dns`: `step`, `*.elalto.gob.bo`, `elalto.gob.bo`, `*.ca.elalto.gob.bo`, `*.gamea.gob.bo`, `gamea.gob.bo`.
- `allowWildcardNames: false`; sin `allow.ip`, por lo que los SAN IP quedan denegados.
- **`step` debe permanecer permitido:** step-ca valida el sujeto del admin (`step`) contra la política; si se retira, la actualización falla con bloqueo de admin (`AdminLockOut`).
- Pruebas de aceptación: FQDN institucional emitido y revocado; `example.com` rechazado con `dns name "example.com" not allowed`; SAN `10.0.0.1` rechazado con `ip name "10.0.0.1" not allowed`. Evidencia completa en `docs/26-politica-crl-red.md`.
- ACME interno sigue **deshabilitado**: no hay registro DNS público/NAT entrante confirmado ni credenciales DNS-01.
- `scripts/aplicar-politica.sh` ahora detecta `enableAdmin=true` y se niega a modificar `ca.json` para evitar una falsa sensación de política aplicada; `config/ca-policy-template.json` se conserva como referencia y respaldo de la política.
- Respaldo/rollback de la política: la base se respalda con `scripts/backup.sh`; para retirar la política activa (clase C) usar `step ca policy authority remove ...` solo con autorización, o restaurar el respaldo verificado. No editar `authority_policies` directamente en SQL.
