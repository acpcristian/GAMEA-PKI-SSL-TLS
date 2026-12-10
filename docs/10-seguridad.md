# 10. Seguridad y Firewall

## Reglas UFW recomendadas en `172.16.100.120`

- `TCP 9000` (Smallstep CA): permitir únicamente desde `172.16.100.64/26`, `172.16.0.41` (SIREGAR) y subredes institucionales autorizadas. **Nunca abrir a `0.0.0.0/0`**.
- `TCP 22` (SSH) y `TCP 8000` (Coolify): restringidos a equipos de administración.
- **Claves privadas:** Nunca almacenar claves privadas de servidores clientes dentro de `gamea-step-ca`.
- **Raíz offline:** Retirar `/home/step/secrets/root_ca_key` tras la inicialización.

## Docker y UFW: cadena `DOCKER-USER`

UFW está inactivo y, aunque se activara, Docker publica `80/443/9000` sin pasar por él. El control efectivo es la cadena `DOCKER-USER`.

`linux/firewall-docker-user.sh` crea la cadena `GAMEA-PKI` y la engancha al inicio de `DOCKER-USER`. Las reglas usan `-i "${WAN_IF}"`, por lo que **solo restringen la entrada por la interfaz física**; no bloquean la salida de los contenedores (pulls, webhooks, ACME) ni el tráfico entre contenedores.

### Estrategia en dos etapas

1. **Cerrar Internet sin romper clientes internos:** permitir `172.16.0.0/16` y `10.0.0.0/8` a `80/443/9000`. El portal y la CA siguen disponibles en la red interna, pero se descarta cualquier origen público.
2. **Endurecer el API de la CA:** reducir `CA_CIDRS` a `172.16.100.64/26`, `172.16.0.41` y las subredes concretas de clientes que solicitan certificados.

```bash
cd /root/gamea-pki

# Dry-run: muestra las reglas sin aplicarlas
sudo ./linux/firewall-docker-user.sh

# Aplicar etapa 1 (cerrar Internet, permitir red interna)
sudo PORTAL_CIDRS="172.16.0.0/16 10.0.0.0/8" \
     CA_CIDRS="172.16.0.0/16 10.0.0.0/8" \
     ./linux/firewall-docker-user.sh --apply

# Ver estado
sudo ./linux/firewall-docker-user.sh --status
```

- `WAN_IF` se autodetecta desde el default route (`ens160`); se puede forzar con `WAN_IF=ens160`.
- `PORTAL_PORTS=80,443`; `CA_PORTS=9000`.
- Persistencia: `linux/systemd/gamea-pki-firewall.service` (revisar los `*_CIDRS` antes de habilitarlo).
- **SSH (22) no se toca**: si una red autorizada queda mal configurada, se puede entrar por SSH y revertir.
- **IPv6:** el script es IPv4. Verificar `ip -6 addr show scope global`; si hay IPv6 global, replicar las reglas en `ip6tables`.
- **Validación:** probar desde **otro equipo** de la red interna; desde el propio servidor el tráfico es local y no pasa por `DOCKER-USER`.

### Reversión

```bash
sudo iptables -D DOCKER-USER -j GAMEA-PKI
sudo iptables -F GAMEA-PKI
sudo iptables -X GAMEA-PKI
```
