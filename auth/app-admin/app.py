#!/usr/bin/env python3
"""
App administrativa GAMEA PKI
- Protegida por Authelia forward-auth (middleware authelia@file)
- Recibe cabeceras Remote-* inyectadas por Traefik
- Proxy server-side a step-ca con provisioner admin
- RBAC y auditoría
"""

import os
import json
import logging
import time
from datetime import datetime, timezone
from functools import wraps
from typing import Dict, List, Optional, Tuple

import requests
from flask import Flask, request, jsonify, render_template_string, abort, g

# =============================================================================
# Configuración
# =============================================================================

class Config:
    # Entorno
    ENV = os.getenv('APP_ENV', 'production')
    DEBUG = ENV != 'production'

    # Host y puerto
    HOST = os.getenv('APP_HOST', '0.0.0.0')
    PORT = int(os.getenv('APP_PORT', '8080'))

    # step-ca
    STEP_CA_URL = os.getenv('STEP_CA_URL', 'https://ssl.ca.elalto.gob.bo:9000')
    STEP_CA_ROOT_CA = os.getenv('STEP_CA_ROOT_CA', '/home/step/certs/root_ca.crt')

    # Provisioner admin (token desde secret Coolify)
    ADMIN_PROVISIONER = os.getenv('ADMIN_PROVISIONER', 'admin')
    ADMIN_TOKEN_FILE = os.getenv('ADMIN_TOKEN_FILE', '/run/secrets/admin_token')

    # RBAC - Grupos permitidos y sus permisos
    RBAC = {
        'pki-admins': {
            'certificates:read': True,
            'certificates:issue': True,
            'certificates:revoke': True,
            'certificates:renew': True,
            'audit:read': True,
            'users:manage': True,
        },
        'pki-operators': {
            'certificates:read': True,
            'certificates:issue': True,
            'certificates:renew': True,
            'audit:read': True,
        },
        'pki-auditors': {
            'certificates:read': True,
            'audit:read': True,
        },
    }

    # Auditoría
    AUDIT_LOG_FILE = os.getenv('AUDIT_LOG_FILE', '/data/audit.log')

    # Rate limiting
    RATE_LIMIT = int(os.getenv('RATE_LIMIT', '100'))  # requests/min

    # Sesión
    SESSION_TIMEOUT = int(os.getenv('SESSION_TIMEOUT', '3600'))  # 1 hora


app = Flask(__name__)
app.config.from_object(Config)

# Configurar logging
logging.basicConfig(
    level=logging.INFO if not app.config['DEBUG'] else logging.DEBUG,
    format='%(asctime)s [%(levelname)s] %(name)s: %(message)s'
)
logger = logging.getLogger('pki-admin')

# Rate limiting simple en memoria
_rate_limit_cache: Dict[str, List[float]] = {}

# =============================================================================
# Utilidades
# =============================================================================

def get_admin_token() -> str:
    """Lee el token del provisioner admin desde archivo (Coolify secret)."""
    try:
        with open(app.config['ADMIN_TOKEN_FILE'], 'r') as f:
            return f.read().strip()
    except FileNotFoundError:
        logger.error(f"Token file not found: {app.config['ADMIN_TOKEN_FILE']}")
        raise RuntimeError("Admin token not configured")


def get_remote_user() -> Dict[str, Optional[str]]:
    """Extrae las cabeceras Remote-* inyectadas por Traefik/Authelia."""
    return {
        'user': request.headers.get('Remote-User'),
        'groups': request.headers.get('Remote-Groups', '').split(',') if request.headers.get('Remote-Groups') else [],
        'name': request.headers.get('Remote-Name'),
        'email': request.headers.get('Remote-Email'),
    }


def check_permission(user_groups: List[str], permission: str) -> bool:
    """Verifica si alguno de los grupos del usuario tiene el permiso."""
    for group in user_groups:
        group = group.strip()
        if group in app.config['RBAC'] and app.config['RBAC'][group].get(permission, False):
            return True
    return False


def require_permission(permission: str):
    """Decorador para requerir permiso específico."""
    def decorator(f):
        @wraps(f)
        def wrapped(*args, **kwargs):
            remote = get_remote_user()
            if not remote['user']:
                abort(401, description="No autenticado (falta Remote-User)")

            if not check_permission(remote['groups'], permission):
                audit_log('PERMISSION_DENIED', permission, remote['user'],
                         {'groups': remote['groups'], 'required': permission}, success=False)
                abort(403, description=f"Permiso requerido: {permission}")

            g.remote_user = remote
            return f(*args, **kwargs)
        return wrapped
    return decorator


def rate_limit(f):
    """Rate limiting simple por IP."""
    @wraps(f)
    def wrapped(*args, **kwargs):
        ip = request.remote_addr or 'unknown'
        now = time.time()
        minute_ago = now - 60

        if ip not in _rate_limit_cache:
            _rate_limit_cache[ip] = []

        # Limpiar requests antiguos
        _rate_limit_cache[ip] = [t for t in _rate_limit_cache[ip] if t > minute_ago]

        if len(_rate_limit_cache[ip]) >= app.config['RATE_LIMIT']:
            audit_log('RATE_LIMIT_EXCEEDED', 'rate_limit', ip,
                     {'count': len(_rate_limit_cache[ip])}, success=False)
            abort(429, description="Rate limit exceeded")

        _rate_limit_cache[ip].append(now)
        return f(*args, **kwargs)
    return wrapped


def audit_log(action: str, resource: str, user: str, details: Dict, success: bool = True):
    """Registra acción en log de auditoría."""
    entry = {
        'timestamp': datetime.now(timezone.utc).isoformat(),
        'action': action,
        'resource': resource,
        'user': user,
        'ip': request.remote_addr if request else 'unknown',
        'success': success,
        'details': details,
    }

    try:
        with open(app.config['AUDIT_LOG_FILE'], 'a') as f:
            f.write(json.dumps(entry, ensure_ascii=False) + '\n')
    except Exception as e:
        logger.error(f"Failed to write audit log: {e}")

    # También log a stdout para journalctl
    logger.info(f"AUDIT: {json.dumps(entry)}")


def step_ca_request(method: str, path: str, json_data: Optional[Dict] = None,
                    params: Optional[Dict] = None) -> Tuple[int, Dict]:
    """Realiza petición autenticada a step-ca."""
    token = get_admin_token()
    url = f"{app.config['STEP_CA_URL']}{path}"

    headers = {
        'Authorization': f'Bearer {token}',
        'Content-Type': 'application/json',
    }

    verify = app.config['STEP_CA_ROOT_CA'] if os.path.exists(app.config['STEP_CA_ROOT_CA']) else False

    try:
        resp = requests.request(
            method, url,
            headers=headers,
            json=json_data,
            params=params,
            verify=verify,
            timeout=30
        )
        return resp.status_code, resp.json() if resp.content else {}
    except requests.exceptions.RequestException as e:
        logger.error(f"step-ca request failed: {e}")
        return 502, {'error': 'step-ca unavailable', 'detail': str(e)}


# =============================================================================
# Rutas
# =============================================================================

@app.route('/healthz')
def healthz():
    """Health check - sin autenticación para Traefik."""
    return jsonify({'status': 'ok', 'service': 'pki-admin'})


@app.route('/')
@rate_limit
@require_permission('certificates:read')
def index():
    """Dashboard principal."""
    remote = g.remote_user
    return render_template_string(DASHBOARD_TEMPLATE,
        user=remote['user'],
        name=remote['name'],
        email=remote['email'],
        groups=remote['groups'],
        permissions={p: check_permission(remote['groups'], p)
                    for p in ['certificates:read', 'certificates:issue',
                             'certificates:revoke', 'certificates:renew',
                             'audit:read', 'users:manage']}
    )


# ---- Certificados ----

@app.route('/api/certificates')
@rate_limit
@require_permission('certificates:read')
def list_certificates():
    """Lista certificados emitidos."""
    status_code, data = step_ca_request('GET', '/1.0/certificates')
    audit_log('LIST_CERTIFICATES', 'certificates', g.remote_user['user'],
             {'count': len(data.get('certificates', [])) if isinstance(data, dict) else 0},
             success=status_code == 200)
    return jsonify(data), status_code


@app.route('/api/certificates/<serial>')
@rate_limit
@require_permission('certificates:read')
def get_certificate(serial: str):
    """Obtiene detalle de un certificado."""
    status_code, data = step_ca_request('GET', f'/1.0/certificates/{serial}')
    audit_log('GET_CERTIFICATE', f'certificate:{serial}', g.remote_user['user'],
             {'serial': serial}, success=status_code == 200)
    return jsonify(data), status_code


@app.route('/api/certificates', methods=['POST'])
@rate_limit
@require_permission('certificates:issue')
def issue_certificate():
    """Emite un nuevo certificado."""
    data = request.get_json()
    if not data:
        abort(400, description="JSON requerido")

    # Validar campos requeridos
    required = ['sans', 'not_after']
    for field in required:
        if field not in data:
            abort(400, description=f"Campo requerido: {field}")

    # Construir request para step-ca
    payload = {
        'sans': data['sans'] if isinstance(data['sans'], list) else [data['sans']],
        'not_after': data['not_after'],
    }

    # Opcionales
    for opt in ['key_type', 'key_size', 'curve', 'provisioner']:
        if opt in data:
            payload[opt] = data[opt]

    # Usar provisioner admin por defecto
    if 'provisioner' not in payload:
        payload['provisioner'] = app.config['ADMIN_PROVISIONER']

    status_code, result = step_ca_request('POST', '/1.0/sign', json_data=payload)

    audit_log('ISSUE_CERTIFICATE', 'certificates', g.remote_user['user'],
             {'sans': payload['sans'], 'provisioner': payload.get('provisioner'),
              'result': 'success' if status_code == 200 else 'failed'},
             success=status_code == 200)

    return jsonify(result), status_code


@app.route('/api/certificates/<serial>/revoke', methods=['POST'])
@rate_limit
@require_permission('certificates:revoke')
def revoke_certificate(serial: str):
    """Revoca un certificado."""
    data = request.get_json() or {}
    reason = data.get('reason', 'unspecified')
    reason_code = data.get('reason_code', 0)

    payload = {
        'serial': serial,
        'reason': reason,
        'reason_code': reason_code,
        'provisioner': app.config['ADMIN_PROVISIONER'],
    }

    status_code, result = step_ca_request('POST', '/1.0/revoke', json_data=payload)

    audit_log('REVOKE_CERTIFICATE', f'certificate:{serial}', g.remote_user['user'],
             {'serial': serial, 'reason': reason, 'reason_code': reason_code,
              'result': 'success' if status_code == 200 else 'failed'},
             success=status_code == 200)

    return jsonify(result), status_code


@app.route('/api/certificates/<serial>/renew', methods=['POST'])
@rate_limit
@require_permission('certificates:renew')
def renew_certificate(serial: str):
    """Renueva un certificado."""
    data = request.get_json() or {}
    not_after = data.get('not_after')

    payload = {
        'serial': serial,
        'provisioner': app.config['ADMIN_PROVISIONER'],
    }
    if not_after:
        payload['not_after'] = not_after

    status_code, result = step_ca_request('POST', '/1.0/renew', json_data=payload)

    audit_log('RENEW_CERTIFICATE', f'certificate:{serial}', g.remote_user['user'],
             {'serial': serial, 'not_after': not_after,
              'result': 'success' if status_code == 200 else 'failed'},
             success=status_code == 200)

    return jsonify(result), status_code


# ---- Auditoría ----

@app.route('/api/audit')
@rate_limit
@require_permission('audit:read')
def get_audit_log():
    """Obtiene log de auditoría con filtros."""
    # Parámetros de filtrado
    limit = min(int(request.args.get('limit', 100)), 1000)
    offset = int(request.args.get('offset', 0))
    user_filter = request.args.get('user')
    action_filter = request.args.get('action')
    success_filter = request.args.get('success')
    since = request.args.get('since')

    entries = []
    try:
        with open(app.config['AUDIT_LOG_FILE'], 'r') as f:
            for line in f:
                try:
                    entry = json.loads(line.strip())

                    # Filtros
                    if user_filter and entry.get('user') != user_filter:
                        continue
                    if action_filter and entry.get('action') != action_filter:
                        continue
                    if success_filter is not None:
                        if success_filter.lower() == 'true' and not entry.get('success'):
                            continue
                        if success_filter.lower() == 'false' and entry.get('success'):
                            continue
                    if since:
                        if entry.get('timestamp', '') < since:
                            continue

                    entries.append(entry)
                except json.JSONDecodeError:
                    continue
    except FileNotFoundError:
        pass

    # Ordenar por timestamp descendente
    entries.sort(key=lambda x: x.get('timestamp', ''), reverse=True)

    # Paginación
    total = len(entries)
    entries = entries[offset:offset + limit]

    audit_log('READ_AUDIT_LOG', 'audit', g.remote_user['user'],
             {'count': len(entries), 'total': total, 'filters': {
                 'user': user_filter, 'action': action_filter,
                 'success': success_filter, 'since': since
             }}, success=True)

    return jsonify({
        'entries': entries,
        'total': total,
        'limit': limit,
        'offset': offset,
    })


# ---- Usuarios (gestión de Authelia via CLI) ----

@app.route('/api/users')
@rate_limit
@require_permission('users:manage')
def list_users():
    """Lista usuarios (requiere acceso a Authelia CLI)."""
    # Esta funcionalidad requeriría ejecutar authelia storage user list
    # Por ahora devolvemos info básica
    audit_log('LIST_USERS', 'users', g.remote_user['user'], {}, success=True)
    return jsonify({'message': 'Use authelia CLI directly', 'endpoint': 'placeholder'})


# =============================================================================
# Template del dashboard
# =============================================================================

DASHBOARD_TEMPLATE = """
<!DOCTYPE html>
<html lang="es">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>GAMEA PKI - Panel Administrativo</title>
    <style>
        * { box-sizing: border-box; margin: 0; padding: 0; }
        body { font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif;
               background: #f5f5f5; color: #333; line-height: 1.6; }
        .header { background: #1a1a2e; color: white; padding: 1rem 2rem;
                  display: flex; justify-content: space-between; align-items: center; }
        .header h1 { font-size: 1.5rem; }
        .user-info { display: flex; align-items: center; gap: 1rem; font-size: 0.9rem; }
        .user-badge { background: #0f3460; padding: 0.25rem 0.75rem; border-radius: 9999px; }
        .container { max-width: 1200px; margin: 2rem auto; padding: 0 1rem; }
        .grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(300px, 1fr)); gap: 1.5rem; }
        .card { background: white; border-radius: 8px; box-shadow: 0 2px 4px rgba(0,0,0,0.1); padding: 1.5rem; }
        .card h2 { font-size: 1.1rem; margin-bottom: 1rem; color: #1a1a2e; border-bottom: 1px solid #eee; padding-bottom: 0.5rem; }
        .permission { display: flex; justify-content: space-between; padding: 0.5rem 0; border-bottom: 1px solid #f0f0f0; }
        .permission:last-child { border-bottom: none; }
        .perm-name { color: #666; }
        .perm-value { font-weight: 600; }
        .perm-value.allowed { color: #28a745; }
        .perm-value.denied { color: #dc3545; }
        .btn { display: inline-block; padding: 0.5rem 1rem; background: #1a1a2e; color: white;
               border: none; border-radius: 4px; cursor: pointer; text-decoration: none; font-size: 0.9rem; }
        .btn:hover { background: #0f3460; }
        .btn-secondary { background: #6c757d; }
        .btn-secondary:hover { background: #5a6268; }
        .btn-danger { background: #dc3545; }
        .btn-danger:hover { background: #c82333; }
        .section { margin-bottom: 2rem; }
        .form-group { margin-bottom: 1rem; }
        label { display: block; margin-bottom: 0.25rem; font-weight: 500; }
        input, select, textarea { width: 100%; padding: 0.5rem; border: 1px solid #ddd; border-radius: 4px; font-size: 1rem; }
        textarea { min-height: 80px; font-family: monospace; }
        .result { background: #f8f9fa; border: 1px solid #dee2e6; border-radius: 4px; padding: 1rem;
                  margin-top: 1rem; font-family: monospace; font-size: 0.85rem; max-height: 400px; overflow: auto; }
        .hidden { display: none; }
        .tabs { display: flex; border-bottom: 1px solid #dee2e6; margin-bottom: 1.5rem; }
        .tab { padding: 0.75rem 1.5rem; cursor: pointer; border-bottom: 2px solid transparent; }
        .tab.active { border-bottom-color: #1a1a2e; font-weight: 600; color: #1a1a2e; }
        .tab-content { display: none; }
        .tab-content.active { display: block; }
        table { width: 100%; border-collapse: collapse; font-size: 0.9rem; }
        th, td { padding: 0.75rem; text-align: left; border-bottom: 1px solid #eee; }
        th { background: #f8f9fa; font-weight: 600; }
        .badge { display: inline-block; padding: 0.2rem 0.5rem; border-radius: 3px; font-size: 0.75rem; font-weight: 600; }
        .badge-success { background: #d4edda; color: #155724; }
        .badge-danger { background: #f8d7da; color: #721c24; }
        .badge-warning { background: #fff3cd; color: #856404; }
    </style>
</head>
<body>
    <header class="header">
        <h1>🔐 GAMEA PKI - Panel Administrativo</h1>
        <div class="user-info">
            <span>{{ name }} ({{ user }})</span>
            <span class="user-badge">{{ email }}</span>
            <a href="/auth/api/logout" class="btn btn-secondary">Cerrar sesión</a>
        </div>
    </header>

    <div class="container">
        <!-- Permisos -->
        <div class="card section">
            <h2>Permisos (RBAC)</h2>
            <div class="grid">
                <div>
                    {% for perm, allowed in permissions.items() %}
                    <div class="permission">
                        <span class="perm-name">{{ perm }}</span>
                        <span class="perm-value {{ 'allowed' if allowed else 'denied' }}">
                            {{ '✓ Permitido' if allowed else '✗ Denegado' }}
                        </span>
                    </div>
                    {% endfor %}
                </div>
                <div>
                    <strong>Grupos:</strong>
                    <ul style="margin-top: 0.5rem;">
                    {% for group in groups %}
                        <li>{{ group }}</li>
                    {% endfor %}
                    </ul>
                </div>
            </div>
        </div>

        <!-- Tabs -->
        <div class="tabs">
            <button class="tab active" onclick="showTab('certificates')">📜 Certificados</button>
            <button class="tab" onclick="showTab('audit')">📋 Auditoría</button>
            <button class="tab" onclick="showTab('issue')">➕ Emitir</button>
        </div>

        <!-- Certificados -->
        <div id="tab-certificates" class="tab-content active">
            <div class="card">
                <h2>Certificados Emitidos</h2>
                <button class="btn" onclick="loadCertificates()">🔄 Actualizar</button>
                <div id="certificates-result" class="result hidden">Cargando...</div>
            </div>
        </div>

        <!-- Auditoría -->
        <div id="tab-audit" class="tab-content">
            <div class="card">
                <h2>Log de Auditoría</h2>
                <div style="display: flex; gap: 1rem; flex-wrap: wrap; margin-bottom: 1rem;">
                    <input type="text" id="audit-user" placeholder="Filtrar por usuario" style="width: 200px;">
                    <input type="text" id="audit-action" placeholder="Filtrar por acción" style="width: 200px;">
                    <select id="audit-success" style="width: 150px;">
                        <option value="">Todos</option>
                        <option value="true">Éxito</option>
                        <option value="false">Fallidos</option>
                    </select>
                    <button class="btn" onclick="loadAudit()">🔍 Buscar</button>
                </div>
                <div id="audit-result" class="result hidden">Resultados...</div>
            </div>
        </div>

        <!-- Emitir certificado -->
        <div id="tab-issue" class="tab-content">
            <div class="card">
                <h2>Emitir Nuevo Certificado</h2>
                <form id="issue-form" onsubmit="return issueCertificate(event)">
                    <div class="form-group">
                        <label>SANs (uno por línea o separados por coma)</label>
                        <textarea id="issue-sans" placeholder="ej: server1.elalto.gob.bo, server2.elalto.gob.bo" required></textarea>
                    </div>
                    <div class="form-group">
                        <label>Validez (not_after - RFC3339)</label>
                        <input type="text" id="issue-not-after" placeholder="ej: 2027-12-31T23:59:59Z" required>
                    </div>
                    <div class="form-group">
                        <label>Tipo de clave</label>
                        <select id="issue-key-type">
                            <option value="RSA">RSA</option>
                            <option value="ECDSA">ECDSA</option>
                            <option value="Ed25519">Ed25519</option>
                        </select>
                    </div>
                    <div class="form-group">
                        <label>Tamaño de clave / Curva</label>
                        <input type="text" id="issue-key-size" placeholder="ej: 2048 (RSA) o P-256 (ECDSA)">
                    </div>
                    <button type="submit" class="btn">Emitir Certificado</button>
                </form>
                <div id="issue-result" class="result hidden"></div>
            </div>
        </div>
    </div>

    <script>
        function showTab(tabName) {
            document.querySelectorAll('.tab').forEach(t => t.classList.remove('active'));
            document.querySelectorAll('.tab-content').forEach(c => c.classList.remove('active'));
            event.target.classList.add('active');
            document.getElementById('tab-' + tabName).classList.add('active');
        }

        function showResult(elementId, data, isError = false) {
            const el = document.getElementById(elementId);
            el.classList.remove('hidden');
            el.style.borderLeftColor = isError ? '#dc3545' : '#28a745';
            el.textContent = typeof data === 'string' ? data : JSON.stringify(data, null, 2);
        }

        async function loadCertificates() {
            const el = document.getElementById('certificates-result');
            el.classList.remove('hidden');
            el.textContent = 'Cargando...';
            try {
                const resp = await fetch('/api/certificates');
                const data = await resp.json();
                showResult('certificates-result', data, !resp.ok);
            } catch (e) {
                showResult('certificates-result', 'Error: ' + e.message, true);
            }
        }

        async function loadAudit() {
            const el = document.getElementById('audit-result');
            el.classList.remove('hidden');
            el.textContent = 'Cargando...';
            const params = new URLSearchParams();
            const user = document.getElementById('audit-user').value;
            const action = document.getElementById('audit-action').value;
            const success = document.getElementById('audit-success').value;
            if (user) params.set('user', user);
            if (action) params.set('action', action);
            if (success) params.set('success', success);
            params.set('limit', '100');
            try {
                const resp = await fetch('/api/audit?' + params.toString());
                const data = await resp.json();
                showResult('audit-result', data, !resp.ok);
            } catch (e) {
                showResult('audit-result', 'Error: ' + e.message, true);
            }
        }

        async function issueCertificate(event) {
            event.preventDefault();
            const el = document.getElementById('issue-result');
            el.classList.remove('hidden');
            el.textContent = 'Emitiendo...';

            const sans = document.getElementById('issue-sans').value
                .split(/[\n,]+/).map(s => s.trim()).filter(s => s);
            const notAfter = document.getElementById('issue-not-after').value.trim();
            const keyType = document.getElementById('issue-key-type').value;
            const keySize = document.getElementById('issue-key-size').value.trim();

            const payload = { sans, not_after: notAfter, key_type: keyType };
            if (keySize) payload.key_size = parseInt(keySize);

            try {
                const resp = await fetch('/api/certificates', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify(payload)
                });
                const data = await resp.json();
                showResult('issue-result', data, !resp.ok);
            } catch (e) {
                showResult('issue-result', 'Error: ' + e.message, true);
            }
        }

        // Cargar certificados al inicio
        loadCertificates();
    </script>
</body>
</html>
"""


# =============================================================================
# Entry point
# =============================================================================

if __name__ == '__main__':
    # Verificar token al inicio
    try:
        get_admin_token()
        logger.info("Admin token loaded successfully")
    except RuntimeError as e:
        logger.error(f"Cannot start: {e}")
        exit(1)

    # Crear directorio de auditoría
    os.makedirs(os.path.dirname(app.config['AUDIT_LOG_FILE']), exist_ok=True)

    logger.info(f"Starting PKI Admin on {app.config['HOST']}:{app.config['PORT']}")
    app.run(host=app.config['HOST'], port=app.config['PORT'], debug=app.config['DEBUG'])