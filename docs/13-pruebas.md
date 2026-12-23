# 13. Batería de Pruebas de Validación

1. **DNS:** `nslookup ssl.ca.elalto.gob.bo 172.16.100.2` → `172.16.100.120`.
2. **Conectividad TCP 9000:** `Test-NetConnection 172.16.100.120 -Port 9000` (desde administración y desde SIREGAR `172.16.0.41`).
3. **Salud CA:** `./scripts/healthcheck.sh` → `{"status":"ok"}`.
4. **Huella raíz:** `step certificate fingerprint /home/step/certs/root_ca.crt`.
5. **Emisión y verificación:** emitir certificado de prueba y validar SAN, emisor y vigencia con `./scripts/verificar-certificados.sh`.
6. **Nginx / Apache / IIS:** confirmar HTTPS sin advertencias en clientes con la CA raíz instalada.
7. **Renovación y restauración:** probar `step ca renew` y una restauración de respaldo en entorno aislado.

## Evidencias recientes (2026-12-23)

- Renovación Linux: `linux/test/test-renovar.sh` `PASS=33 FAIL=0` en Git Bash y `srv-sslpanel`; integración contra CA real con certificado temporal, `nginx`/`systemctl` simulados y certificados de prueba revocados (`docs/08`).
- DR cronometrado aislado CA+DB: `scripts/simulacro-dr.sh` con `RTO=16s`, `RPO=80001s` (~22h13m21s); restauración Authelia B2a/B2b/B2c/B3 PASS (`docs/11`).
- Rotación aislada de intermedia: `scripts/lab-rotacion-intermedia.sh` `PASS=8 FAIL=0` con raíz sintética (`docs/19` §2.1).
- Windows (validación estática): parser Windows PowerShell 5.1 `PASS` en `windows/instalar-ca.ps1`, `windows/solicitar-certificado.ps1` y `windows/renovar-certificado.ps1`; corregido en `renovar-certificado.ps1` el orden de flags de `step ca renew` y endurecidas precondiciones/limpieza (`docs/07`, `docs/08`). Falta prueba real en Windows Server + IIS (bloque 5.1).
