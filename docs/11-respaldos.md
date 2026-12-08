# 11. Respaldos y Monitoreo

- **Respaldo diario cifrado:** `BACKUP_PASSPHRASE="..." ./scripts/backup.sh` (AES-256 + SHA-256 en `/var/backups/gamea-pki/`).
- **Copia externa semanal:** Sincronizar archivos `.tar.gz.gpg` y `.sha256` hacia almacenamiento externo institucional.
- **Monitoreo:** `./scripts/healthcheck.sh`, logs en Coolify (`docker logs gamea-step-ca`) y verificación periódica de expiración con `./scripts/verificar-certificados.sh`.
