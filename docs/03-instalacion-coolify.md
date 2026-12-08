# 03. Instalación y Despliegue en Coolify

## Configuración en Coolify (`4.7.10`)

- **Proyecto:** `GAMEA-PKI-SSL-TLS`
- **Entorno:** `production`
- **Tipo de recurso:** Aplicación pública Docker Compose desde `https://github.com/acpcristian/GAMEA-PKI-SSL-TLS` (rama `main`, archivo `/docker-compose.yml`).
- **Puerto expuesto:** `9000:9000` (directo, sin exponer la CA privada en el proxy público `80/443`).
- **Persistencia:** Volumen Docker `step_ca_data` montado en `/home/step`.
- **Variable secreta requerida en Coolify:** `STEPCA_INIT_PASSWORD`.
