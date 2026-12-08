# 05. Provisioners y Flujo de Aprobación Administrativa

## Provisioner Inicial

- Provisioner JWK administrativo: `admin@elalto.gob.bo`.
- **Importante:** Un provisioner JWK autentica al operador, pero **no implementa aprobación humana por sí solo**.

## Flujo Institucional de Aprobación

1. El responsable del servicio registra: servidor, FQDN, IP, SANs, vigencia (por defecto `720h` / 30 días) y justificación.
2. El administrador de PKI valida la solicitud y la pertenencia al dominio autorizado (`elalto.gob.bo` o `gamea.gob.bo`).
3. El servidor cliente genera su clave privada localmente (`step ca certificate` o CSR).
4. El administrador autoriza la emisión mediante el provisioner JWK (o token OTT de un solo uso generado tras aprobación).
5. Se registra el número de serie, huella y responsable en el inventario institucional.
