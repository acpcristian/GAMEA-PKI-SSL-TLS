# 08. Automatización de Renovaciones

- **Vigencia recomendada inicial:** 30 días (`720h`), renovando al cumplir ~2/3 de su vida útil (día 20).
- **Linux (`systemd` timer):** Ejecutar `linux/renovar-certificado.sh <fqdn> <nginx|apache2>` cada 12 horas.
- **Windows (`Task Scheduler`):** Ejecutar `windows/renovar-certificado.ps1 -Fqdn <fqdn>` diariamente.
- **Coolify:** No sobrescribir certificados del proxy Traefik; usar volúmenes o hooks dedicados si un servicio requiere certificado interno de Smallstep.
