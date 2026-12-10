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

## Estado de custodia (2026-12-10)

- **Raíz offline:** `root-ca-offline.tar.gz.gpg` (SHA-256 `C3B3ED34E25EA4BC25F19E07A39BE0F42113872DAB579486323CF6189DC8120E`) verificado (`certificado raiz coincide`) y trasladado a medio offline sellado. Se retiró `/root/gamea-root-ca-offline` del servidor.
- **Respaldo viejo destruido:** `gamea-stepca-20261209-040227.tar.gz.gpg` contenía `root_ca_key`; se eliminó del servidor y de `D:\respaldo` después de verificar la copia de la raíz.
- **Respaldos vigentes sin raíz:** `gamea-stepca-20261210-042113.tar.gz.gpg` y `gamea-stepca-20261210-043420.tar.gz.gpg` (este último con hash externo `ABAD3EB743E9D050E349C7E8669CE9A6111FA61193E0FDF6785478B2DEA489F0`).
- **Passphrases:** la de la raíz y la del respaldo están custodiadas por separado en gestor de secretos/sobre sellado; no se almacenan junto a los `.gpg`.
