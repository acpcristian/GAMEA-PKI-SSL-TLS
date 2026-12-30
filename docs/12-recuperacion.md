# 12. Recuperación ante Desastres

1. Desplegar nuevo contenedor `smallstep/step-ca:0.31.0` con volumen `step_ca_data` limpio.
2. Descifrar el último respaldo válido: `gpg --decrypt -o step.tar.gz gamea-stepca-YYYYMMDD.tar.gz.gpg`.
3. Verificar integridad con `sha256sum -c` y restaurar el contenido en `/home/step` del volumen.
4. Reiniciar `gamea-step-ca` y validar `step ca health`.
5. En caso de compromiso de la CA intermedia, revocar/reemitir desde la CA raíz offline.
6. Si el respaldo incluye `admin-data/` y `host-config/`, validarlo antes de
   restaurar con `scripts/verificar-respaldo.sh` (comprueba `PRAGMA
   integrity_check` de `admin-requests.db` y la presencia de `admin-db.pass`).
   Restaurar el volumen `pki-admin-data` (`/data`) y los archivos
   `/etc/gamea-pki/{admin-db.pass,root_ca.crt}` solo en ventana autorizada,
   preservando permisos restrictivos; no reemplazar el volumen en caliente sin
   respaldo previo. El procedimiento operativo del panel está en
   `auth/app-admin/README.md` y `docs/11-respaldos.md`.
7. Authelia se restaura aparte con `auth/scripts/prueba-restauracion.sh` y su
   procedimiento de reemplazo controlado; no forma parte del arranque de la CA.
