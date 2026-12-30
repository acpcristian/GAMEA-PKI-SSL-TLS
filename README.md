# GAMEA-PKI-SSL-TLS

Infraestructura centralizada de gestión de certificados SSL/TLS para el **Gobierno Autónomo Municipal de El Alto (GAMEA)**, desplegada mediante **Coolify** y **Smallstep CA (`step-ca:0.31.0`)**.

## Resumen de Arquitectura

- **Plataforma de despliegue:** Coolify (`4.7.10`) sobre `172.16.100.120` (Ubuntu Server 24.04.1 LTS, Docker `29.10.2`, Docker Compose `5.8.1`).
- **Autoridad Certificadora:** `https://ssl.ca.elalto.gob.bo:9000` (`smallstep/step-ca:0.31.0`, digest `sha256:6ff915…`).
- **Jerarquía PKI:** CA Raíz (retirada a custodia offline tras inicialización) → CA Intermedia operativa en Coolify.
- **Dominios internos cubiertos:** `elalto.gob.bo` y `gamea.gob.bo`.
- **DNS interno:** Windows Server 2012 (`172.16.100.2`) con registro `ssl.ca.elalto.gob.bo -> 172.16.100.120`.

## Estructura del Repositorio

- `.github/workflows/ci.yml`: CI en GitHub Actions para pruebas del panel, sintaxis Bash/Python, renovación Linux aislada, exportación y respaldo/verificación aislados y parser Windows PowerShell 5.1.
- `scripts/exportar-respaldo.sh`: exporta y verifica el respaldo cifrado más reciente a un directorio de tránsito; `--dry-run` disponible.
- `docker-compose.yml`: Definición del servicio `gamea-step-ca` con volumen persistente `step_ca_data` y healthcheck.
- `.env.example`: Plantilla de variables de entorno (sin secretos).
- `config/`: Plantillas de políticas PKI (`ca-policy-template.json`).
- `scripts/`: Scripts operativos de salud, DNS, verificación, respaldo cifrado y retiro de `root_ca_key`.
- `linux/`: Scripts de confianza, emisión y renovación para Ubuntu/Debian (Nginx/Apache).
- `windows/`: Scripts PowerShell para Windows Server / IIS.
- `docs/`: Manual técnico institucional completo por módulo.
- `docs/14-analisis-brecha-prompt-vs-produccion.md`: Análisis de brecha, riesgos P0 y plan de implementación por olas.
- `docs/15-https-portal.md`: HTTPS del portal, certificado interno, router Traefik y renovación automática.
- `docs/16-auth-mfa.md`: Diseño de autenticación/MFA para funciones administrativas (Authelia + forward-auth).
- `docs/17-pruebas-authelia.md`: Matriz de pruebas de `/auth`, evidencias y runbook de sesión/recarga.
- `docs/18-ventana-kernel.md`: Preflight, ventana y validación del reinicio de kernel (`6.8.0-41` → `6.8.0-155`).
- `docs/19-runbooks-incidentes.md`: Runbooks de incidentes (CA caída, clave comprometida, vencimiento masivo, restauración, fallo de `/auth` o `/admin`).
- `docs/20-pendientes.md`: Estado consolidado de pendientes por clase (A/B/C/D), evidencia y próximos comandos.
- `docs/21-monitor-salud.md`: Monitor de salud, vencimientos y disco (`scripts/monitor-salud.sh` + unidades systemd preparadas).
- `docs/22-evaluacion-imagenes.md`: Evaluación de vulnerabilidades de imágenes, digests fijados y ventana de actualización de portal/PostgreSQL.
- `docs/23-ventana-step-ca-0.31.0.md`: Runbook de la ventana `step-ca 0.30.2 → 0.31.0`, rotación de la passphrase del provisioner de clientes y verificación de la clave SSH temporal.
- `docs/28-ventana-despliegue-correcciones-panel.md`: Ventana de correcciones del panel y del portal (ejecutada 2026-12-23; despliegue, validación y rollback).
- `docs/29-ventana-actualizacion-hardening.md`: Ventana clase C del 2026-12-24 (paquetes/Docker `29.10.2`, SSH, `fail2ban`, `auditd`, incidencias corregidas y pendientes).
- `docs/30-ventana-solicitudes-hosts-panel.md`: Ventana clase C del 2026-12-27 (despliegue del panel v3 con pestañas Solicitudes y Hosts, validación y rollback).
- `docs/31-clasificacion-pruebas-inventario-panel.md`: Clasificación explícita de certificados de prueba/diagnóstico (opción A), exclusión de alertas/resumen/inventario visible y evidencia de despliegue del 2026-12-27.
- `docs/32-agrupado-dominio-panel-y-renovacion-portal.md`: Agrupado visual por dominio en el panel, renovación automática del certificado del portal (2026-12-27) y decisión de no revocar certificados antiguos.
- `docs/33-umbral-vencimiento-15-dias.md`: Revisión del umbral de vencimiento (15 días de aviso / 7 crítico), alineación de scripts operativos, vencimiento natural de los certificados anteriores y evidencia de despliegue del 2026-12-28.
- `docs/34-operaciones-ssh-pendientes.md`: Procedimiento y estado de operaciones SSH/exportación pendientes con `sudo`.
- `docs/35-verificacion-brecha-desarrollo.md`: Verificación exhaustiva de brecha 2026-12-30, matriz de pendientes y cierre en repositorio del respaldo del panel.
- `auth/`: Authelia para `/auth` y `/admin` (configuración, compose aislado, middleware, rutas de secretos y rollback) y la app administrativa `auth/app-admin/` v3 (consulta, solicitudes y hosts locales; sin emisión directa). `/auth` desplegado el 2026-12-13; panel v3 validado el 2026-12-27 (`docs/30`).
- `auth/scripts/ventana-authelia.sh`: Activación controlada de `/auth` con preflight, respaldo y rollback; dry-run por defecto.
- `auth/scripts/prueba-restauracion.sh`: Restauración aislada de Authelia (B2) y control negativo (B3), sin tocar producción.
- `AGENTS.md`: Protocolo operativo, reglas de seguridad y formato de respuesta para agentes.
- `scripts/auditoria-readonly.sh`: Auditoría de solo lectura para la Fase 1 (no modifica el sistema).
- `scripts/preflight-ventana-p0.sh`: Preflight de solo lectura para firewall + renovación TLS.
- `scripts/ventana-p0.sh`: Ventana P0 con respaldo, firewall etapa 1, timer TLS y rollback generado (dry-run por defecto).
- `scripts/preflight-ventana-kernel.sh`: Preflight de solo lectura para la ventana de kernel.
- `scripts/ventana-kernel.sh`: Respaldo verificado, parcheo opcional y reinicio opt-in (`CONFIRM_REBOOT=YES`).
- `scripts/post-ventana-kernel.sh`: Validación posterior al reinicio con evidencia en `post-check.log`.
- `backups/`: Política de respaldos externos cifrados.

## Despliegue en Coolify

1. Crear proyecto `GAMEA-PKI-SSL-TLS` (entorno `production`).
2. Configurar el recurso Docker Compose apuntando a este repositorio (`main`, `/docker-compose.yml`).
3. Definir la variable secreta `STEPCA_INIT_PASSWORD` en Coolify.
4. Desplegar el servicio y verificar `step ca health`.
5. Ejecutar `scripts/retirar-root-key.sh` para mover `root_ca_key` fuera de línea.
