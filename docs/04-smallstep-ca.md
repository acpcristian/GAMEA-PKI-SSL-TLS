# 04. Smallstep CA (`step-ca:0.30.2`)

## Inicialización y Custodia de Raíz

En el primer arranque con `STEPCA_INIT_PASSWORD` configurado, el contenedor inicializa `/home/step`:
- `certs/root_ca.crt` y `certs/intermediate_ca.crt`
- `secrets/root_ca_key` y `secrets/intermediate_ca_key`
- `config/ca.json` y `config/defaults.json`
- Base de datos BadgerDB en `/home/step/db`

### Retiro obligatorio de `root_ca_key`

Una vez verificado el healthcheck, ejecutar en el host `172.16.100.120`:

```bash
./scripts/retirar-root-key.sh /root/gamea-root-ca-offline
```

Trasladar `root_ca_key` a almacenamiento cifrado offline y borrar la copia temporal del servidor.
