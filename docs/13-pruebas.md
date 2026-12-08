# 13. Batería de Pruebas de Validación

1. **DNS:** `nslookup ssl.ca.elalto.gob.bo 172.16.100.2` → `172.16.100.120`.
2. **Conectividad TCP 9000:** `Test-NetConnection 172.16.100.120 -Port 9000` (desde administración y desde SIREGAR `172.16.0.41`).
3. **Salud CA:** `./scripts/healthcheck.sh` → `{"status":"ok"}`.
4. **Huella raíz:** `step certificate fingerprint /home/step/certs/root_ca.crt`.
5. **Emisión y verificación:** emitir certificado de prueba y validar SAN, emisor y vigencia con `./scripts/verificar-certificados.sh`.
6. **Nginx / Apache / IIS:** confirmar HTTPS sin advertencias en clientes con la CA raíz instalada.
7. **Renovación y restauración:** probar `step ca renew` y una restauración de respaldo en entorno aislado.
