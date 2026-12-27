# App administrativa GAMEA PKI — panel de solo lectura enriquecida (v2)
# - Imagen base fijada por tag y digest (Docker Hub, verificado 2026-12-15)
# - Usuario no root, healthcheck con Python stdlib
# - Sin secretos de step-ca: no monta token ni clave de provisioner
# - La contraseña de PostgreSQL llega por Docker secret en /run/secrets

FROM python:3.12-slim-bookworm@sha256:44cf1793efa7c7a476bb0f2cff81443f4a072c90c1cb127e2924933daa3e8c64

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

RUN groupadd --system --gid 10001 appuser \
 && useradd --system --uid 10001 --gid appuser --home-dir /app --shell /usr/sbin/nologin appuser \
 && mkdir -p /data /etc/gamea-pki \
 && chown appuser:appuser /data

WORKDIR /app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app.py .
COPY cert-meta.default.json .
COPY hosts-inventario.default.json .
COPY templates ./templates

USER appuser

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD python -c "import sys, urllib.request; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8080/admin/healthz', timeout=3).status == 200 else 1)"

# Un solo worker con hilos para que el rate limit en memoria sea consistente.
CMD ["gunicorn", "--bind", "0.0.0.0:8080", "--worker-class", "gthread", "--workers", "1", "--threads", "8", "--timeout", "30", "--graceful-timeout", "10", "--access-logfile", "-", "--error-logfile", "-", "app:app"]
