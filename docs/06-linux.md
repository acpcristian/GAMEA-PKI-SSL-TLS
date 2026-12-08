# 06. Certificados en Linux (Ubuntu / Debian / Nginx / Apache)

## 1. Instalar CA Raíz
```bash
sudo ./linux/instalar-ca.sh <FINGERPRINT_ROOT_CA>
```

## 2. Emitir Certificado
```bash
./linux/solicitar-certificado.sh app.elalto.gob.bo
```

## 3. Nginx
```nginx
ssl_certificate     /etc/ssl/gamea/app.elalto.gob.bo.crt;
ssl_certificate_key /etc/ssl/gamea/app.elalto.gob.bo.key;
```

## 4. Apache
```apache
SSLEngine on
SSLCertificateFile    /etc/ssl/gamea/app.elalto.gob.bo.crt
SSLCertificateKeyFile /etc/ssl/gamea/app.elalto.gob.bo.key
```
