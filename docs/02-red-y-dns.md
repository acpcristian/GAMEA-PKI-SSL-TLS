# 02. Red y DNS Institucional

## Resolución DNS Interna (`172.16.100.2`)

- Registro verificado: `ssl.ca.elalto.gob.bo` (`A`) → `172.16.100.120` (TTL `3600`).
- Zona interna `elalto.gob.bo`: NS `srv-dc-01`.
- Zona pública `elalto.gob.bo`: Cloudflare (`lilyana.ns.cloudflare.com`, `sonny.ns.cloudflare.com`).
- Zona `gamea.gob.bo`: NS `ns.gamea.gob.bo` (`186.121.212.157`).

## Verificación

```bash
./scripts/verificar-dns.sh
```

```powershell
Resolve-DnsName ssl.ca.elalto.gob.bo -Server 172.16.100.2
Test-NetConnection 172.16.100.120 -Port 9000
```
