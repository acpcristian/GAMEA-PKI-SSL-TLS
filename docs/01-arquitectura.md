# 01. Arquitectura e Inventario GAMEA

## Inventario Base

| Componente | Dirección IP | Función |
|---|---|---|
| DNS institucional Windows Server 2012 | `172.16.100.2` | Resolución DNS interna (`elalto.gob.bo`, `gamea.gob.bo`) |
| Servidor Coolify / Smallstep CA | `172.16.100.120` | Coolify `4.7.10` + contenedor `gamea-step-ca` (`TCP 9000`) |
| Gateway segmento certificador | `172.16.100.65` | Enrutamiento (`172.16.100.64/26`) |
| Servidor institucional SIREGAR | `172.16.0.41` | Servicios institucionales objetivo de HTTPS |

## Jerarquía de Confianza

```text
CA RAÍZ OFFLINE (GAMEA Root CA) ──► Resguardada fuera de línea
        │
        ▼
CA INTERMEDIA (en Coolify) ──► smallstep/step-ca:0.30.2 (TCP 9000)
        │
        ├──► Servidores Linux (Nginx / Apache)
        └──► Servidores Windows (IIS / SIREGAR)
```
