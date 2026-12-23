# 06. Certificados en Linux (Ubuntu / Debian / Nginx / Apache)

## 1. Instalar CA Raíz
```bash
sudo ./linux/instalar-ca.sh <FINGERPRINT_ROOT_CA>
```

## 2. Emitir Certificado
```bash
sudo ./linux/solicitar-certificado.sh app.elalto.gob.bo
# Opcional: segundo argumento con un SAN adicional
sudo ./linux/solicitar-certificado.sh app.elalto.gob.bo otro.elalto.gob.bo
```

- Requiere ejecución como root para crear `/etc/ssl/gamea` con permisos correctos.
- El script no sobrescribe un certificado o clave existentes; para renovar use
  `linux/renovar-certificado.sh` o el timer de `docs/08-renovaciones.md`.
- Al emitir valida que el PEM sea válido, que cubra el FQDN, que la clave
  privada corresponda al certificado y que la cadena valide contra la Root CA.
- Permisos resultantes: certificado `0644`, clave privada `0600`.

## 3. Renovación automática
Ver `docs/08-renovaciones.md` para el timer `systemd` por FQDN, validación
previa (`nginx -t` / `apache2ctl configtest`) y rollback automático.

## 4. Nginx
```nginx
ssl_certificate     /etc/ssl/gamea/app.elalto.gob.bo.crt;
ssl_certificate_key /etc/ssl/gamea/app.elalto.gob.bo.key;
```

## 5. Apache
```apache
SSLEngine on
SSLCertificateFile    /etc/ssl/gamea/app.elalto.gob.bo.crt
SSLCertificateKeyFile /etc/ssl/gamea/app.elalto.gob.bo.key
```
