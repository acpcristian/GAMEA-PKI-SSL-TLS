# 09. ACME, DNS-01 y acme-dns (Servicios Públicos)

- **Principio rector:** Smallstep CA privada es solo para servicios internos. Los sitios públicos expuestos a Internet deben usar **Let's Encrypt** (o ACME público confiable).
- **`elalto.gob.bo`:** Delegado públicamente en Cloudflare (`lilyana.ns.cloudflare.com`, `sonny.ns.cloudflare.com`), compatible con `DNS-01` mediante API Token restringido a edición de registros DNS de la zona.
- **`gamea.gob.bo`:** Delegado públicamente en `ns.gamea.gob.bo` (`186.121.212.157`). Se recomienda delegar `_acme-challenge.gamea.gob.bo` mediante `CNAME` hacia una instancia aislada de `acme-dns` sin exponer el DNS interno (`172.16.100.2`).
