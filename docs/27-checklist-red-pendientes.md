# 27. Checklist para el administrador de red: bloqueos externos

> **Fecha:** 2026-12-23 (revalidado por lectura el 2026-12-24 y el 2026-12-29)
> **Clase:** A (documento de coordinación; no ejecuta cambios).
> **Revalidación 2026-12-24T04:13Z:** desde `srv-sslpanel`, SIREGAR `172.16.0.41:9000/3389` y `correo.gamea.gob.bo:25/465/587` siguen sin conexión; la estación de administración mantiene TCP `25` con banner Postfix. Los tres bloqueos continúan vigentes.
> **Revalidación 2026-12-29T12:58–13:06Z:** desde `srv-sslpanel`, SIREGAR `172.16.0.41:9000/443/3389` y `correo.gamea.gob.bo:25/465/587` siguen sin conexión (timeout); desde la estación de administración SIREGAR solo responde TCP `80` (`443/9000/3389` cerrados) y `correo.gamea.gob.bo` responde `25/443` (`465/587` cerrados); `ssl.ca.elalto.gob.bo` sigue NXDOMAIN en `1.1.1.1` y los NS públicos no cambian. Los tres bloqueos continúan vigentes.
> **Objetivo:** solicitar al administrador de red la confirmación o habilitación de los tres bloqueos externos que impiden cerrar tareas de la PKI. No incluir contraseñas, tokens ni secretos en correos, chat o este documento; entregarlos por canal seguro.

## 1. Resumen de bloqueos

| # | Bloqueo | Evidencia actual | Solicitud concreta | Criterio de cierre |
|---|---|---|---|---|
| 1 | Acceso desde `srv-sslpanel` (`172.16.100.120`) a SIREGAR (`172.16.0.41`) | Timeout TCP en `9000`, `443` y RDP `3389` desde `srv-sslpanel`; desde la estación solo responde TCP `80`; ruta vía gateway `172.16.100.65` | Habilitar o confirmar ruta/firewall para TCP `9000` desde `172.16.100.120` hacia `172.16.0.41`; confirmar acceso RDP `3389` para la prueba en ventana acordada | `nc -vz -w 5 172.16.0.41 9000` o `Test-NetConnection 172.16.0.41 -Port 9000` con `TcpTestSucceeded: True` |
| 2 | Relay SMTP institucional | `correo.gamea.gob.bo` responde HTTP `200` en `443` y TCP `25` con banner `220 correo.gamea.gob.bo ESMTP Postfix` desde la estación interna de administración (`172.16.230.5`); `465/587` no responden desde la estación y `25/465/587` dan timeout desde `srv-sslpanel` (revalidado 2026-12-29); `notificar-smtp.py --test` devuelve `ERROR SMTP: timed out` | Confirmar relay interno/alternativo, puerto, TLS, usuario/remitente y regla de egreso desde `172.16.100.120` (o habilitar `25/587` hacia `correo.gamea.gob.bo`); entregar credenciales por canal seguro | `scripts/notificar-smtp.py --test` con entrega verificada en el buzón institucional; solo entonces habilitar `NOTIFY_CMD` |
| 3 | Confirmación de NAT/IP pública y mecanismo DNS-01 | Auditoría de solo lectura hecha: NS públicos `elalto.gob.bo` → `ns1.elalto.gob.bo` y `gamea.gob.bo` → `ns.gamea.gob.bo`; `ssl.ca.elalto.gob.bo` NXDOMAIN en `1.1.1.1` (revalidado 2026-12-29); sin NAT entrante/IP pública confirmada ni mecanismo DNS-01 definido | Confirmar si existe IP pública/NAT para `80/443`, quién administra las zonas públicas y qué mecanismo DNS-01 es viable: API, RFC2136/TSIG o delegación `CNAME` a `acme-dns` | Mecanismo documentado y prueba controlada de creación/borrado de registro `_acme-challenge` sin exponer el DNS interno |

## 2. Mensaje listo para enviar

Asunto sugerido: **GAMEA-PKI: confirmación de acceso a SIREGAR, relay SMTP y DNS/NAT para cierre de pendientes**

```text
Estimado equipo de Redes,

Para cerrar las pruebas pendientes de la plataforma GAMEA-PKI necesitamos
confirmar o habilitar tres puntos. No solicitamos cambios inmediatos sin
coordinación; agradecemos su confirmación y ventana propuesta.

1) Acceso a SIREGAR (172.16.0.41)
- Desde srv-sslpanel (172.16.100.120) el puerto TCP 9000 hacia 172.16.0.41
  no responde (timeout). RDP 3389 tampoco responde desde la estación de
  administración.
- Necesitamos validar emisión/renovación de certificados en Windows Server
  con PowerShell 5.1 e IIS.
- ¿Pueden confirmar la ruta/firewall y habilitar TCP 9000 desde 172.16.100.120
  hacia 172.16.0.41, e indicar una ventana para RDP 3389?

2) Relay SMTP institucional
- correo.gamea.gob.bo responde en 443 y, desde la estación de administración,
  TCP 25 devuelve banner Postfix (465/587 no responden desde la estación).
  Desde srv-sslpanel, 25/465/587 dan timeout y el helper de notificaciones falla
  con "ERROR SMTP: timed out".
- ¿Nos confirman el relay interno/alternativo, puerto, modo TLS y cuenta
  remitente, o la regla de egreso desde 172.16.100.120 hacia ese relay?
  La contraseña debe entregarse por canal seguro, no por correo.
- Necesitamos una prueba de envío al buzón institucional antes de activar
  NOTIFY_CMD.

3) NAT/IP pública y DNS-01
- Necesitamos confirmar si existe IP pública/NAT entrante para 80/443 y quién
  administra las zonas públicas de elalto.gob.bo y gamea.gob.bo.
- Para certificados públicos con validación DNS-01, ¿qué mecanismo es viable:
  API del proveedor DNS, RFC2136/TSIG o delegación CNAME de _acme-challenge
  hacia acme-dns?
- No se compartirán tokens ni claves por correo/chat; se coordinará entrega
  por canal seguro y prueba controlada.

Quedamos atentos a su confirmación para agendar las pruebas.

Saludos cordiales,
Equipo GAMEA-PKI
```

## 3. Comandos de verificación (solo lectura)

Desde `srv-sslpanel`:

```bash
# 1. SIREGAR
ip route get 172.16.0.41
timeout 5 bash -c '</dev/tcp/172.16.0.41/9000' && echo "SIREGAR_9000_OK" || echo "SIREGAR_9000_FAIL"
timeout 5 bash -c '</dev/tcp/172.16.0.41/3389' && echo "SIREGAR_3389_OK" || echo "SIREGAR_3389_FAIL"

# 2. SMTP (sin enviar correo)
getent hosts correo.gamea.gob.bo
timeout 5 bash -c '</dev/tcp/correo.gamea.gob.bo/587' && echo "SMTP_587_OK" || echo "SMTP_587_FAIL"
timeout 10 openssl s_client -starttls smtp -connect correo.gamea.gob.bo:587 \
  -servername correo.gamea.gob.bo </dev/null 2>&1 | head -20

# 3. DNS público (sin modificar registros)
dig +short NS elalto.gob.bo
dig +short NS gamea.gob.bo
dig +short A ssl.ca.elalto.gob.bo @1.1.1.1
```

Desde un Windows de administración:

```powershell
Test-NetConnection 172.16.0.41 -Port 9000
Test-NetConnection 172.16.0.41 -Port 3389
```

## 4. Datos que debe confirmar el administrador de red

- **SIREGAR:** origen permitido (`172.16.100.120`), destino (`172.16.0.41`), puertos (`9000` y `3389`), ventana de prueba y responsable.
- **SMTP:** host, puerto, TLS (`STARTTLS`/`SMTPS`), usuario/remitente, si requiere autenticación, IP de origen permitida y destinatario de prueba. Credenciales por canal seguro.
- **DNS/NAT:** titular de las zonas, mecanismo DNS-01, servidor/API/TSIG o destino `CNAME` de `acme-dns`, TTL sugerido, ventana de prueba y responsable de aplicar/retirar el registro de prueba.
- **Confirmación de no exposición:** cualquier prueba DNS-01 debe usar un registro temporal y retirarse al finalizar; no exponer `172.16.100.2` ni servicios internos.

## 5. Pruebas que se desbloquean

| Bloqueo resuelto | Tareas que se desbloquean |
|---|---|
| SIREGAR `9000`/`3389` | Bloque 5.1 (Windows Server + IIS), parte de 6.2 |
| Relay SMTP | Bloque 1.2 (`NOTIFY_CMD`), parte de 6.2 |
| NAT/IP pública y DNS-01 | Bloques 4.1 y 4.2 (`acme-dns` + Cert Warden), parte de 6.2 |

> Mantener `NOTIFY_CMD` desactivado y no desplegar `acme-dns`/Cert Warden hasta contar con prueba verificada y autorización de ventana.
