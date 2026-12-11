# GAMEA-PKI-SSL-TLS

Infraestructura centralizada de gestión de certificados SSL/TLS para el **Gobierno Autónomo Municipal de El Alto (GAMEA)**, desplegada mediante **Coolify** y **Smallstep CA (`step-ca:0.30.2`)**.

## Resumen de Arquitectura

- **Plataforma de despliegue:** Coolify (`4.7.10`) sobre `172.16.100.120` (Ubuntu Server 24.04.1 LTS, Docker `29.10.1`, Docker Compose `5.8.1`).
- **Autoridad Certificadora:** `https://ssl.ca.elalto.gob.bo:9000` (`smallstep/step-ca:0.30.2`).
- **Jerarquía PKI:** CA Raíz (retirada a custodia offline tras inicialización) → CA Intermedia operativa en Coolify.
- **Dominios internos cubiertos:** `elalto.gob.bo` y `gamea.gob.bo`.
- **DNS interno:** Windows Server 2012 (`172.16.100.2`) con registro `ssl.ca.elalto.gob.bo -> 172.16.100.120`.

## Estructura del Repositorio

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
- `auth/`: Scaffold de Authelia para `/admin` (configuración, compose aislado, middleware, rutas de secretos y rollback). **No desplegado.**
- `auth/scripts/ventana-authelia.sh`: Activación controlada de `/auth` con preflight, respaldo y rollback; dry-run por defecto.
- `AGENTS.md`: Protocolo operativo, reglas de seguridad y formato de respuesta para agentes.
- `scripts/auditoria-readonly.sh`: Auditoría de solo lectura para la Fase 1 (no modifica el sistema).
- `scripts/preflight-ventana-p0.sh`: Preflight de solo lectura para firewall + renovación TLS.
- `scripts/ventana-p0.sh`: Ventana P0 con respaldo, firewall etapa 1, timer TLS y rollback generado (dry-run por defecto).
- `backups/`: Política de respaldos externos cifrados.

## Despliegue en Coolify

1. Crear proyecto `GAMEA-PKI-SSL-TLS` (entorno `production`).
2. Configurar el recurso Docker Compose apuntando a este repositorio (`main`, `/docker-compose.yml`).
3. Definir la variable secreta `STEPCA_INIT_PASSWORD` en Coolify.
4. Desplegar el servicio y verificar `step ca health`.
5. Ejecutar `scripts/retirar-root-key.sh` para mover `root_ca_key` fuera de línea.
