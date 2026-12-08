# 10. Seguridad y Firewall

## Reglas UFW recomendadas en `172.16.100.120`

- `TCP 9000` (Smallstep CA): permitir únicamente desde `172.16.100.64/26`, `172.16.0.41` (SIREGAR) y subredes institucionales autorizadas. **Nunca abrir a `0.0.0.0/0`**.
- `TCP 22` (SSH) y `TCP 8000` (Coolify): restringidos a equipos de administración.
- **Claves privadas:** Nunca almacenar claves privadas de servidores clientes dentro de `gamea-step-ca`.
- **Raíz offline:** Retirar `/home/step/secrets/root_ca_key` tras la inicialización.
