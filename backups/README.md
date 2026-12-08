# Respaldos GAMEA-PKI-SSL-TLS

Este directorio documenta la política de respaldos institucionales. **Nunca almacene archivos `.tar.gz`, `.gpg`, `.key` ni contraseñas dentro del repositorio Git.**

- **Respaldo diario automatizado:** `/var/backups/gamea-pki/` mediante `scripts/backup.sh` (cifrado AES-256 con GPG + hash SHA-256).
- **Copia semanal externa:** Transferencia cifrada fuera del servidor `172.16.100.120` (NAS / repositorio institucional de respaldos).
- **Custodia Root CA:** `root_ca_key` se retira de producción con `scripts/retirar-root-key.sh` y se resguarda en medio offline cifrado.
