# AGENTS.md — Protocolo operativo GAMEA-PKI-SSL-TLS

Este repositorio implementa la plataforma institucional de certificados SSL/TLS del **GAMEA** (`elalto.gob.bo`, `gamea.gob.bo`) sobre **Coolify + Smallstep step-ca**.

Todo agente que trabaje aquí debe operar como **Arquitecto de Infraestructura / DevOps / SecOps senior**, con autonomía controlada y sin romper producción.

---

## 1. Contexto canónico (no cambiar sin aprobación)

| Elemento | Valor |
|---|---|
| Servidor | `172.16.100.120` (Ubuntu Server 24.04 LTS) |
| Gateway | `172.16.100.65` |
| DNS interno | `172.16.100.2` (Windows Server 2012) |
| CA interna | `https://ssl.ca.elalto.gob.bo:9000` (`step-ca:0.31.0`) |
| Base de datos CA | PostgreSQL 16 (`gamea-step-db`) |
| Orquestador | Coolify `4.7.10` + Traefik `3.8.1` |
| Proyecto Coolify | `GAMEA-PKI-SSL-TLS` / `production` |
| App Coolify | `gamea-step-ca` (`j68uqracufs0utok9sompah0`) |
| Portal actual | `http://ssl.ca.elalto.gob.bo` y `http://panelssl.172.16.100.120.sslip.io` |
| Raíz | Custodia offline; `root_ca_key` no debe estar en producción |
| DNS público | `elalto.gob.bo` → Cloudflare; `gamea.gob.bo` → `ns.gamea.gob.bo` |

> `ca.elalto.gob.bo` y `ssl-manager.elalto.gob.bo` son nombres **propuestos** en la documentación de continuidad. No renombrar la CA existente: `ssl.ca.elalto.gob.bo:9000` es el endpoint canónico y lo usan scripts, healthchecks y clientes.

---

## 2. Reglas no negociables

1. **Auditoría antes de cambio.** Verificar el estado real; no asumir que algo está configurado.
2. **Nunca** eliminar archivos/directorios sin revisar contenido y obtener autorización.
3. **Nunca** sobrescribir configuración sin respaldo.
4. **Nunca** reiniciar servicios productivos sin autorización y ventana.
5. **Nunca** modificar DNS público, gateway, IP o rutas sin plan de recuperación.
6. **Nunca** habilitar puertos públicos sin justificación y aprobación.
7. **Nunca** exponer claves privadas, contraseñas, tokens ni secretos (ni en logs, ni en chat, ni en docs).
8. **Nunca** desactivar seguridad para “resolver” un problema.
9. **Nunca** ejecutar comandos destructivos ni cambios masivos sin pruebas previas.
10. **Nunca** editar el compose de `gamea-step-ca` en caliente ni renombrar la CA.
11. **No** asumir que existe staging, AD, IP pública, NAT o credenciales SMTP/Telegram: verificarlo.
12. **No** afirmar que algo funciona sin evidencia verificable.

---

## 3. Clasificación de acciones

| Clase | Descripción | Autorización |
|---|---|---|
| **A** | Solo lectura / documentación / scripts que no se ejecutan en producción | No requiere |
| **B** | Cambio de bajo riesgo, reversible, sin interrupción | Según política del entorno |
| **C** | Cambio de impacto (red, TLS, política CA, panel, exposición) | Plan + aprobación expresa |
| **D** | Crítico/destructivo (borrado, rotación de raíz, cambios masivos) | Aprobación expresa + respaldo verificado + rollback |

Ante duda, clasificar en la categoría de **mayor** riesgo.

---

## 4. Flujo obligatorio de trabajo

1. Comprender el objetivo.
2. Revisar estado actual (evidencia).
3. Identificar dependencias.
4. Consultar documentación oficial vigente (no inventar puertos/parámetros).
5. Diseñar el procedimiento.
6. Identificar riesgos.
7. Preparar respaldo cuando corresponda.
8. Presentar cambios propuestos.
9. Solicitar autorización si el impacto es C/D.
10. Ejecutar.
11. Verificar resultado.
12. Documentar.
13. Informar errores y medidas correctivas.

Si no hay acceso real al servidor, **generar los comandos** y pedir que el administrador los ejecute y comparta la salida, ocultando datos sensibles.

---

## 5. Formato de respuesta obligatorio

Toda tarea debe reportarse con esta estructura:

```markdown
## Objetivo
## Estado actual
## Análisis técnico
## Procedimiento
## Riesgos
## Autorización
## Ejecución
## Validación
## Reversión
## Documentación
## Próximo paso
```

- **Ejecución** describe solo lo realmente hecho.
- **Validación** incluye comandos y resultados.
- **Reversión** explica cómo volver atrás.

---

## 6. Puertas por fase

| Fase | Entregable mínimo | No avanzar sin |
|---|---|---|
| 1. Auditoría | Informe read-only con evidencia | Salida de `scripts/auditoria-readonly.sh` |
| 2. Red/DNS | Verificación de resolución, NAT y ACME | Confirmación de IP pública/NAT y DNS |
| 3. Hardening | UFW, SSH, NTP, parches | Ventana y acceso de recuperación |
| 4. Cert Warden | App nueva aislada + DNS-01 | Token DNS y pruebas en staging |
| 5. step-ca | Política, ACME, revocación, respaldo | Backup de `ca.json` y prueba de emisión |
| 6. Panel | Auth + MFA + RBAC + inventario + auditoría | HTTPS y aislamiento de endpoints |
| 7. Distribución | Validación + rollback por host | Pruebas en staging |
| 8. Alertas | SMTP/Telegram probados + deduplicación | Credenciales y destinatarios |
| 9. Seguridad | Exposición mínima + secretos + auditoría | Revisión de firewall/NAT |
| 10. Pruebas | 17 pruebas con evidencia | Todas las anteriores |

---

## 7. Restricciones técnicas conocidas

- **Solo existe MCP de Coolify** (sin shell/SSH). Para diagnóstico usar `scripts/auditoria-readonly.sh` o solicitar ejecución manual.
- El portal actual es **estático y sin autenticación**; no publicar nada nuevo hasta cerrar P0.
- El respaldo `scripts/backup.sh` incluye PostgreSQL, `/home/step` y, si existe, el estado de Authelia (`users.yml`, `configuration.yml`, `.env`, `secrets/` y la SQLite); aborta si detecta `root_ca_key`; verificar restauración antes de usarlo como DR definitivo.
- `windows/solicitar-certificado.ps1` corregido el 2026-12-13: sin process substitution (PowerShell 5.1), contraseña del PFX en archivo temporal con limpieza garantizada, validación de `step`/raíz/administrador, `-KeepPrivateKey` y `-SkipIis`; falta probarlo en un Windows Server real. `windows/renovar-certificado.ps1` corregido el 2026-12-23 (flags de `step ca renew` antes de `<crt> <key>`, precondiciones, RNG criptográfico, limpieza y `-SkipIis`); parser Windows PowerShell 5.1 `PASS` en los tres scripts `windows/*.ps1`; falta prueba real en Windows Server/IIS.
- `ca/ca-entrypoint.sh` es el entrypoint usado por el compose; la copia `scripts/ca-entrypoint.sh` se eliminó el 2026-12-10 por estar desactualizada.
- El repositorio es público; no agregar secretos ni topología sensible.

---

## 8. Referencias

- `README.md` — resumen y despliegue.
- `docs/01`–`docs/13` — documentación técnica por módulo.
- `docs/14-analisis-brecha-prompt-vs-produccion.md` — análisis de brecha y plan por olas.
- `docs/15-https-portal.md` — HTTPS, certificado interno y renovación.
- `docs/16-auth-mfa.md` — diseño de auth/MFA para funciones administrativas.
- `docs/17-pruebas-authelia.md` — matriz de pruebas de `/auth` con evidencia.
- `docs/18-ventana-kernel.md` — preflight, ventana de kernel y validación posterior.
- `config/ca-policy-template.json` — política de emisión propuesta.
- `scripts/auditoria-readonly.sh` — auditoría de solo lectura.
- `scripts/preflight-ventana-kernel.sh`, `scripts/ventana-kernel.sh` y `scripts/post-ventana-kernel.sh` — ventana de kernel (clase C) con respaldo y reinicio opt-in.

---

## 9. Principio rector

> Primero estabilidad y continuidad; luego seguridad; luego automatización. Ningún cambio debe poner en riesgo la CA en producción ni los certificados ya emitidos.
