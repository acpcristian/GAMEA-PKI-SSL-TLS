# 09. ACME, DNS-01 y acme-dns (Servicios Públicos)

- **Principio rector:** Smallstep CA privada es solo para servicios internos. Los sitios públicos expuestos a Internet deben usar **Let's Encrypt** (o ACME público confiable).
- **`elalto.gob.bo`:** **verificado 2026-12-09** — NS público `ns1.elalto.gob.bo` (`200.105.141.130`), **no Cloudflare**. Para `DNS-01` se requiere RFC2136/TSIG o delegar `_acme-challenge` a acme-dns; no hay API Cloudflare confirmada.
- **`gamea.gob.bo`:** Delegado públicamente en `ns.gamea.gob.bo` (`186.121.212.157`). Se recomienda delegar `_acme-challenge.gamea.gob.bo` mediante `CNAME` hacia una instancia aislada de `acme-dns` sin exponer el DNS interno (`172.16.100.2`).
