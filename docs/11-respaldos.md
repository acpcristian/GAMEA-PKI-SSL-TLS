# 11. Respaldos y Monitoreo

- **Respaldo diario cifrado:** `BACKUP_PASSPHRASE="..." ./scripts/backup.sh` (AES-256 + SHA-256 en `/var/backups/gamea-pki/`).
- **Raíz offline:** `backup.sh` aborta si detecta `secrets/root_ca_key` en `/home/step`; la raíz se custodia aparte con `scripts/retirar-root-key.sh` (override de contingencia: `ALLOW_ROOT_KEY_IN_BACKUP=1`).
- **Copia externa semanal:** Sincronizar archivos `.tar.gz.gpg` y `.sha256` hacia almacenamiento externo institucional.
- **Monitoreo:** `./scripts/healthcheck.sh`, logs en Coolify (`docker logs gamea-step-ca`) y verificación periódica de expiración con `./scripts/verificar-certificados.sh`.

## Custodia de secretos de respaldo

- La passphrase del respaldo (`BACKUP_PASSPHRASE`) y la de la raíz offline son **distintas** y no se guardan junto a los archivos `.gpg`.
- Custodiar cada passphrase en un gestor de secretos institucional o sobre sellado, con custodio y fecha registrados; nunca en el repositorio, el chat o el mismo medio que el respaldo.
- Verificar la copia externa con `sha256sum -c` o `Get-FileHash` antes de considerarla válida.
- Rotar una passphrase solo después de generar y verificar un respaldo nuevo; no re-cifrar el único respaldo existente.
