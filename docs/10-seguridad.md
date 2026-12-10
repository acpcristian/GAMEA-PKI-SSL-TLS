# 10. Seguridad y Firewall

## Reglas UFW recomendadas en `172.16.100.120`

- `TCP 9000` (Smallstep CA): permitir únicamente desde `172.16.100.64/26`, `172.16.0.41` (SIREGAR) y subredes institucionales autorizadas. **Nunca abrir a `0.0.0.0/0`**.
- `TCP 22` (SSH) y `TCP 8000` (Coolify): restringidos a equipos de administración.
- **Claves privadas:** Nunca almacenar claves privadas de servidores clientes dentro de `gamea-step-ca`.
- **Raíz offline:** Retirar `/home/step/secrets/root_ca_key` tras la inicialización.

## Docker y UFW: cadena `DOCKER-USER`

Docker publica `80/443/9000` sin pasar por UFW. Para restringir esos puertos a las redes autorizadas:

```bash
# Dry-run: muestra las reglas sin aplicarlas
sudo ALLOW_CIDRS="172.16.100.64/26 172.16.0.41" ./linux/firewall-docker-user.sh

# Aplicar
sudo ALLOW_CIDRS="172.16.100.64/26 172.16.0.41" ./linux/firewall-docker-user.sh --apply

# Ver estado
sudo ./linux/firewall-docker-user.sh --status
```

- La cadena propia es `GAMEA-PKI`; se engancha al inicio de `DOCKER-USER`.
- `PORTS` por defecto: `80,443,9000`. Ajustar si el portal debe ser público.
- Persistencia: `linux/systemd/gamea-pki-firewall.service` (revisar `ALLOW_CIDRS` antes de habilitarlo).
- **Advertencia:** aplicarlo por SSH puede cortar el acceso si la red de administración no está incluida. Mantener consola/IPMI y probar primero en dry-run.
