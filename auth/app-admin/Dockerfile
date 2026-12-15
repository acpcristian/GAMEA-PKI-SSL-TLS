# App administrativa GAMEA PKI
# - Imagen base Python slim
# - Usuario no root
# - Solo dependencias necesarias

FROM python:3.12-slim@sha256:8b4b0f5f7c8c5e2f5b8f5b8f5b8f5b8f5b8f5b8f5b8f5b8f5b8f5b8f5b8f5b8f

# Instalar dependencias del sistema
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    && rm -rf /var/lib/apt/lists/*

# Crear usuario no root
RUN groupadd -r appuser && useradd -r -g appuser -d /app -s /sbin/nologin appuser

# Directorio de trabajo
WORKDIR /app

# Copiar requirements primero (cache layer)
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# Copiar aplicación
COPY app.py .

# Crear directorio para auditoría
RUN mkdir -p /data && chown appuser:appuser /data

# Cambiar a usuario no root
USER appuser

# Puerto
EXPOSE 8080

# Health check
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD curl -f http://localhost:8080/healthz || exit 1

# Entry point
CMD ["python", "app.py"]