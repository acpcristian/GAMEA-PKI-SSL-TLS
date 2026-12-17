#!/usr/bin/env python3
"""
Panel administrativo GAMEA PKI — v1 (solo lectura).

- Protegido por Authelia forward-auth (middleware `authelia@file` en Traefik).
- La identidad y los grupos llegan en cabeceras Remote-* que Traefik inyecta
  desde la respuesta de Authelia (`authResponseHeaders`). La app no lee cookies.
- NO contiene secretos ni credenciales de step-ca: no emite, renueva ni revoca.
  La emisión sigue siendo por CLI con aprobación humana (docs/05-provisioners.md).
- Solo consulta endpoints públicos de la CA (`/health`, `/1.0/version`,
  `/1.0/roots`, `/1.0/crl`, `/1.0/provisioners`) con TLS verificado contra la
  raíz montada en solo lectura. Si falta la raíz, la app no arranca.
  Un `404` en `/1.0/crl` se informa como CRL deshabilitada, no como error.
- RBAC por grupos, auditoría JSONL con rotación y rate limit por IP real.
- Se sirve con gunicorn (no usar app.run / `flask run` en producción).
"""

import json
import logging
import os
import secrets
import threading
import time
from datetime import datetime, timezone
from functools import wraps
from typing import Dict, List, Optional, Tuple

import requests
from flask import Flask, Blueprint, g, jsonify, render_template_string, request
from werkzeug.exceptions import HTTPException
from werkzeug.middleware.proxy_fix import ProxyFix

BASE_PATH = '/admin'

# =============================================================================
# Configuración (validada al arrancar; falla cerrado)
# =============================================================================

logger = logging.getLogger('pki-admin')


def _env_int(name: str, default: int, minimum: int, maximum: int) -> int:
    raw = os.getenv(name)
    if raw is None or raw.strip() == '':
        return default
    try:
        value = int(raw.strip())
    except ValueError:
        raise SystemExit(f"Configuración inválida: {name} no es un entero")
    if value < minimum or value > maximum:
        raise SystemExit(
            f"Configuración inválida: {name}={value} fuera de rango [{minimum}, {maximum}]"
        )
    return value


def _env_https_url(name: str, default: str) -> str:
    value = (os.getenv(name) or default).strip().rstrip('/')
    if not value.startswith('https://'):
        raise SystemExit(f"Configuración inválida: {name} debe usar https://")
    return value


def _require_root_cert(path: str) -> str:
    if not os.path.isfile(path) or os.path.getsize(path) == 0:
        raise SystemExit(
            f"Configuración inválida: falta la raíz de la CA en {path} "
            "(montarla en solo lectura; no se desactiva la verificación TLS)"
        )
    try:
        with open(path, 'r', encoding='ascii') as fh:
            head = fh.read(64)
    except (OSError, UnicodeDecodeError) as exc:
        raise SystemExit(f"Configuración inválida: no se pudo leer {path}: {exc}")
    if 'BEGIN CERTIFICATE' not in head:
        raise SystemExit(f"Configuración inválida: {path} no parece un certificado PEM")
    return path


class Config:
    APP_ENV = os.getenv('APP_ENV', 'production').strip().lower()
    APP_HOST = os.getenv('APP_HOST', '0.0.0.0')
    APP_PORT = _env_int('APP_PORT', 8080, 1, 65535)

    CA_URL = _env_https_url('CA_URL', 'https://ssl.ca.elalto.gob.bo:9000')
    CA_ROOT_CERT = _require_root_cert(
        os.getenv('CA_ROOT_CERT', '/etc/gamea-pki/root_ca.crt')
    )
    CA_TIMEOUT_SECONDS = _env_int('CA_TIMEOUT_SECONDS', 5, 1, 30)
    CA_MAX_RESPONSE_BYTES = _env_int('CA_MAX_RESPONSE_BYTES', 262144, 1024, 4194304)

    AUDIT_LOG_FILE = os.getenv('AUDIT_LOG_FILE', '/data/audit.log')
    AUDIT_MAX_BYTES = _env_int('AUDIT_MAX_BYTES', 5242880, 65536, 104857600)

    RATE_LIMIT_PER_MINUTE = _env_int('RATE_LIMIT_PER_MINUTE', 60, 1, 10000)
    TRUSTED_PROXY_HOPS = _env_int('TRUSTED_PROXY_HOPS', 1, 0, 5)


# RBAC v1 (solo lectura). Los grupos llegan en Remote-Groups desde Authelia.
RBAC: Dict[str, set] = {
    'pki-admins': {'ca:read', 'provisioners:read', 'audit:read'},
    'pki-operators': {'ca:read', 'audit:read'},
    'pki-auditors': {'ca:read', 'audit:read'},
}
ALL_PERMISSIONS = ('ca:read', 'provisioners:read', 'audit:read')

app = Flask(__name__)
app.config.update(
    APP_ENV=Config.APP_ENV,
    APP_HOST=Config.APP_HOST,
    APP_PORT=Config.APP_PORT,
    CA_URL=Config.CA_URL,
    CA_ROOT_CERT=Config.CA_ROOT_CERT,
    CA_TIMEOUT_SECONDS=Config.CA_TIMEOUT_SECONDS,
    CA_MAX_RESPONSE_BYTES=Config.CA_MAX_RESPONSE_BYTES,
    AUDIT_LOG_FILE=Config.AUDIT_LOG_FILE,
    AUDIT_MAX_BYTES=Config.AUDIT_MAX_BYTES,
    RATE_LIMIT_PER_MINUTE=Config.RATE_LIMIT_PER_MINUTE,
    TRUSTED_PROXY_HOPS=Config.TRUSTED_PROXY_HOPS,
)
app.wsgi_app = ProxyFix(
    app.wsgi_app,
    x_for=Config.TRUSTED_PROXY_HOPS,
    x_proto=Config.TRUSTED_PROXY_HOPS,
    x_host=0,
    x_port=0,
    x_prefix=0,
)

logging.basicConfig(
    level=logging.INFO,
    format='%(asctime)s [%(levelname)s] %(name)s: %(message)s',
)


# =============================================================================
# Utilidades
# =============================================================================

def client_ip() -> str:
    return request.remote_addr or 'unknown'


class SlidingWindowLimiter:
    """Rate limit en memoria por clave (IP). Un solo worker de gunicorn."""

    def __init__(self, limit: int, window_seconds: float = 60.0):
        self.limit = limit
        self.window = window_seconds
        self._hits: Dict[str, List[float]] = {}
        self._lock = threading.Lock()

    def allow(self, key: str) -> bool:
        now = time.monotonic()
        cutoff = now - self.window
        with self._lock:
            hits = self._hits.setdefault(key, [])
            while hits and hits[0] <= cutoff:
                hits.pop(0)
            if len(hits) >= self.limit:
                return False
            hits.append(now)
            if len(self._hits) > 2048:
                expired = [k for k, v in self._hits.items() if not v or v[-1] <= cutoff]
                for k in expired:
                    self._hits.pop(k, None)
            return True


class AuditLog:
    """Auditoría JSONL con rotación acotada (un respaldo .1)."""

    def __init__(self, path: str, max_bytes: int):
        self.path = path
        self.max_bytes = max_bytes
        self._lock = threading.Lock()
        parent = os.path.dirname(path)
        if parent:
            try:
                os.makedirs(parent, exist_ok=True)
            except OSError as exc:
                raise SystemExit(f"No se pudo crear el directorio de auditoría {parent}: {exc}")

    def _rotate_if_needed(self, incoming: int) -> None:
        try:
            size = os.path.getsize(self.path)
        except OSError:
            return
        if size + incoming > self.max_bytes:
            os.replace(self.path, self.path + '.1')

    def write(self, entry: Dict) -> None:
        line = json.dumps(entry, ensure_ascii=False, separators=(',', ':'))
        try:
            with self._lock:
                self._rotate_if_needed(len(line) + 1)
                with open(self.path, 'a', encoding='utf-8') as fh:
                    fh.write(line + '\n')
        except OSError as exc:
            # No romper la petición por un fallo de disco; dejar rastro en stderr.
            logger.error('No se pudo escribir auditoría: %s', exc)
        logger.info('AUDIT %s', line)

    def read_entries(self) -> List[Dict]:
        entries: List[Dict] = []
        try:
            with open(self.path, 'r', encoding='utf-8') as fh:
                for line in fh:
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        entry = json.loads(line)
                    except json.JSONDecodeError:
                        continue
                    if isinstance(entry, dict):
                        entries.append(entry)
        except FileNotFoundError:
            return []
        return entries


audit_store = AuditLog(app.config['AUDIT_LOG_FILE'], app.config['AUDIT_MAX_BYTES'])
limiter = SlidingWindowLimiter(app.config['RATE_LIMIT_PER_MINUTE'], 60.0)


class CaClient:
    """Cliente GET de solo lectura contra step-ca, con TLS verificado."""

    def __init__(self, base_url: str, root_cert: str, timeout: int, max_bytes: int):
        self.base_url = base_url
        self.root_cert = root_cert
        self.timeout = timeout
        self.max_bytes = max_bytes
        self._session = requests.Session()
        self._session.trust_env = False

    def get(self, path: str) -> Tuple[Optional[Tuple[int, str, bytes]], Optional[Dict]]:
        url = self.base_url + path
        try:
            with self._session.get(
                url,
                verify=self.root_cert,
                timeout=self.timeout,
                allow_redirects=False,
                stream=True,
                headers={'Accept': 'application/json, application/pkix-crl, */*'},
            ) as resp:
                raw = resp.raw.read(self.max_bytes + 1, decode_content=True)
                status = resp.status_code
                ctype = resp.headers.get('Content-Type', '')
        except requests.RequestException as exc:
            logger.warning('CA inaccesible (%s): %s', path, exc.__class__.__name__)
            return None, {'error': 'ca_unreachable'}
        if len(raw) > self.max_bytes:
            logger.warning('Respuesta de CA demasiado grande (%s)', path)
            return None, {'error': 'ca_response_too_large'}
        if status >= 300:
            logger.warning('CA respondió %s en %s', status, path)
            if status in (401, 403):
                return None, {'error': 'ca_requires_auth', 'upstream_status': status}
            return None, {'error': 'ca_error', 'upstream_status': status}
        return (status, ctype, raw), None


ca_client = CaClient(
    app.config['CA_URL'],
    app.config['CA_ROOT_CERT'],
    app.config['CA_TIMEOUT_SECONDS'],
    app.config['CA_MAX_RESPONSE_BYTES'],
)


def get_remote_identity() -> Dict:
    headers = request.headers
    raw_groups = headers.get('Remote-Groups', '')
    groups = [grp.strip() for grp in raw_groups.split(',') if grp.strip()]
    return {
        'user': (headers.get('Remote-User') or '').strip(),
        'groups': groups,
        'name': (headers.get('Remote-Name') or '').strip(),
        'email': (headers.get('Remote-Email') or '').strip(),
    }


def permissions_for(groups: List[str]) -> set:
    allowed: set = set()
    for group in groups:
        allowed |= RBAC.get(group, set())
    return allowed


def audit(action: str, resource: str, details: Optional[Dict] = None,
          success: bool = True) -> None:
    ident = getattr(g, 'identity', None) or {}
    entry = {
        'timestamp': datetime.now(timezone.utc).isoformat(timespec='seconds'),
        'action': action,
        'resource': resource,
        'user': ident.get('user') or '-',
        'name': ident.get('name') or '-',
        'email': ident.get('email') or '-',
        'groups': ident.get('groups', []),
        'ip': client_ip(),
        'success': bool(success),
        'details': details or {},
    }
    audit_store.write(entry)


def require_auth(*required_permissions: str):
    """Exige Remote-User y, opcionalmente, permisos RBAC concretos."""

    def decorator(fn):
        @wraps(fn)
        def wrapped(*args, **kwargs):
            ident = get_remote_identity()
            g.identity = ident
            if not ident['user']:
                audit('AUTH_MISSING', request.path, {'reason': 'sin Remote-User'}, success=False)
                abort_json(401, 'unauthenticated', 'No autenticado')
            perms = permissions_for(ident['groups'])
            if not perms:
                audit('ACCESS_DENIED', request.path, {'reason': 'sin grupo autorizado'}, success=False)
                abort_json(403, 'forbidden', 'Sin permisos en el panel')
            for perm in required_permissions:
                if perm not in perms:
                    audit('ACCESS_DENIED', request.path, {'required': perm}, success=False)
                    abort_json(403, 'forbidden', 'Permiso insuficiente')
            g.permissions = perms
            return fn(*args, **kwargs)
        return wrapped
    return decorator


def abort_json(code: int, error: str, message: str):
    resp = jsonify({'ok': False, 'error': error, 'message': message})
    resp.status_code = code
    raise _ResponseException(resp)


class _ResponseException(Exception):
    def __init__(self, response):
        super().__init__('response')
        self.response = response


@app.errorhandler(_ResponseException)
def _handle_response_exception(exc: _ResponseException):
    return exc.response


@app.errorhandler(HTTPException)
def _handle_http_exception(exc: HTTPException):
    if request.path.startswith(BASE_PATH + '/api/'):
        resp = jsonify({
            'ok': False,
            'error': (exc.name or 'error').lower().replace(' ', '_'),
            'message': exc.description,
        })
        resp.status_code = exc.code or 500
        return resp
    return exc.get_response()


@app.errorhandler(Exception)
def _handle_unexpected(exc: Exception):
    if isinstance(exc, HTTPException):
        return _handle_http_exception(exc)
    logger.exception('Error no controlado')
    resp = jsonify({'ok': False, 'error': 'internal_error'})
    resp.status_code = 500
    return resp


# =============================================================================
# Guardas globales: rate limit y panel solo lectura
# =============================================================================

@app.before_request
def guard_request():
    if not request.path.startswith(BASE_PATH):
        return None
    if request.path == f'{BASE_PATH}/healthz':
        return None

    ip = client_ip()
    if not limiter.allow(ip):
        audit('RATE_LIMIT_EXCEEDED', request.path, {'window_seconds': 60}, success=False)
        resp = jsonify({'ok': False, 'error': 'rate_limited'})
        resp.status_code = 429
        resp.headers['Retry-After'] = '60'
        return resp

    if request.method not in ('GET', 'HEAD', 'OPTIONS'):
        resp = jsonify({
            'ok': False,
            'error': 'read_only_panel',
            'message': 'El panel es de solo lectura',
        })
        resp.status_code = 405
        resp.headers['Allow'] = 'GET, HEAD, OPTIONS'
        return resp
    return None


@app.after_request
def security_headers(response):
    response.headers.setdefault('X-Content-Type-Options', 'nosniff')
    response.headers.setdefault('X-Frame-Options', 'DENY')
    response.headers.setdefault('Referrer-Policy', 'no-referrer')
    response.headers.setdefault('Permissions-Policy', 'camera=(), microphone=(), geolocation=()')
    response.headers.setdefault('Cache-Control', 'no-store')
    response.headers.setdefault('Strict-Transport-Security', 'max-age=31536000')
    nonce = getattr(g, 'csp_nonce', None)
    if nonce:
        response.headers['Content-Security-Policy'] = (
            "default-src 'none'; "
            f"style-src 'nonce-{nonce}'; "
            f"script-src 'nonce-{nonce}'; "
            "connect-src 'self'; "
            "img-src 'self' data:; "
            "base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
        )
    else:
        response.headers.setdefault(
            'Content-Security-Policy', "default-src 'none'; frame-ancestors 'none'"
        )
    return response


# =============================================================================
# Blueprint /admin
# =============================================================================

bp = Blueprint('admin', __name__, url_prefix=BASE_PATH)


@bp.route('/healthz')
def healthz():
    """Health check interno (Docker/Traefik); sin datos sensibles."""
    return jsonify({'status': 'ok', 'service': 'pki-admin'})


@bp.route('/readyz')
def readyz():
    """Disponibilidad de la CA vista desde el contenedor (sin autenticación)."""
    result, error = ca_client.get('/health')
    if error:
        resp = jsonify({'status': 'degraded', 'ca': error.get('error', 'ca_unreachable')})
        resp.status_code = 503
        return resp
    status, _ctype, raw = result
    ca_status = 'ok'
    try:
        payload = json.loads(raw.decode('utf-8'))
        if isinstance(payload, dict) and payload.get('status'):
            ca_status = str(payload['status'])
    except (UnicodeDecodeError, json.JSONDecodeError):
        ca_status = 'unknown'
    return jsonify({'status': 'ready', 'ca': ca_status, 'upstream_status': status})


@bp.route('/')
@require_auth()
def dashboard():
    nonce = secrets.token_urlsafe(16)
    g.csp_nonce = nonce
    ident = g.identity
    audit('PANEL_VIEW', 'dashboard')
    return render_template_string(
        DASHBOARD_TEMPLATE,
        nonce=nonce,
        identity=ident,
        perms=g.permissions,
        all_permissions=ALL_PERMISSIONS,
    )


@bp.route('/api/me')
@require_auth()
def api_me():
    ident = g.identity
    audit('ME_READ', 'identity')
    return jsonify({
        'ok': True,
        'user': ident['user'],
        'name': ident['name'],
        'email': ident['email'],
        'groups': ident['groups'],
        'permissions': sorted(g.permissions),
    })


def _ca_endpoint(path: str, action: str, not_found_message: Optional[str] = None):
    result, error = ca_client.get(path)
    if error:
        if not_found_message and error.get('upstream_status') == 404:
            audit(action, path, {
                'endpoint': path,
                'upstream_status': 404,
                'state': 'not_enabled',
            }, success=True)
            return jsonify({
                'ok': True,
                'enabled': False,
                'upstream_status': 404,
                'message': not_found_message,
            })
        audit(action, path, {'endpoint': path, 'error': error.get('error')}, success=False)
        payload = {'ok': False, **error}
        resp = jsonify(payload)
        resp.status_code = 502
        return resp
    status, ctype, raw = result
    data = None
    if 'json' in ctype.lower() or raw.lstrip().startswith((b'{', b'[')):
        try:
            data = json.loads(raw.decode('utf-8'))
        except (UnicodeDecodeError, json.JSONDecodeError):
            resp = jsonify({'ok': False, 'error': 'ca_invalid_json'})
            resp.status_code = 502
            return resp
    else:
        data = raw.decode('utf-8', errors='replace')
    audit(action, path, {'endpoint': path, 'upstream_status': status})
    return jsonify({'ok': True, 'upstream_status': status, 'data': data})


@bp.route('/api/ca/health')
@require_auth('ca:read')
def api_ca_health():
    return _ca_endpoint('/health', 'CA_HEALTH')


@bp.route('/api/ca/version')
@require_auth('ca:read')
def api_ca_version():
    return _ca_endpoint('/1.0/version', 'CA_VERSION')


@bp.route('/api/ca/roots')
@require_auth('ca:read')
def api_ca_roots():
    return _ca_endpoint('/1.0/roots', 'CA_ROOTS')


@bp.route('/api/ca/crl')
@require_auth('ca:read')
def api_ca_crl():
    return _ca_endpoint(
        '/1.0/crl',
        'CA_CRL',
        not_found_message='CRL no habilitada en step-ca',
    )


@bp.route('/api/ca/provisioners')
@require_auth('provisioners:read')
def api_ca_provisioners():
    return _ca_endpoint('/1.0/provisioners', 'CA_PROVISIONERS')


def _query_int(name: str, default: int, minimum: int, maximum: int) -> int:
    raw = request.args.get(name)
    if raw is None or raw == '':
        return default
    try:
        value = int(raw)
    except ValueError:
        abort_json(400, 'bad_request', f'{name} debe ser entero')
    if value < minimum or value > maximum:
        abort_json(400, 'bad_request', f'{name} fuera de rango')
    return value


@bp.route('/api/audit')
@require_auth('audit:read')
def api_audit():
    limit = _query_int('limit', 100, 1, 200)
    offset = _query_int('offset', 0, 0, 100000)
    user_filter = request.args.get('user') or None
    action_filter = request.args.get('action') or None
    success_filter = request.args.get('success') or None
    since = request.args.get('since') or None
    if success_filter is not None and success_filter.lower() not in ('true', 'false'):
        abort_json(400, 'bad_request', 'success debe ser true o false')

    entries = []
    for entry in audit_store.read_entries():
        if user_filter and entry.get('user') != user_filter:
            continue
        if action_filter and entry.get('action') != action_filter:
            continue
        if success_filter is not None:
            is_success = bool(entry.get('success'))
            if success_filter.lower() == 'true' and not is_success:
                continue
            if success_filter.lower() == 'false' and is_success:
                continue
        if since and str(entry.get('timestamp', '')) < since:
            continue
        entries.append(entry)

    entries.sort(key=lambda item: str(item.get('timestamp', '')), reverse=True)
    total = len(entries)
    page = entries[offset:offset + limit]

    audit('AUDIT_READ', 'audit', {
        'returned': len(page),
        'total': total,
        'filters': {
            'user': user_filter,
            'action': action_filter,
            'success': success_filter,
            'since': since,
        },
    })
    return jsonify({
        'ok': True,
        'entries': page,
        'total': total,
        'limit': limit,
        'offset': offset,
    })


app.register_blueprint(bp)


# =============================================================================
# Plantilla del dashboard (sin recursos externos, CSP con nonce)
# =============================================================================

DASHBOARD_TEMPLATE = """
<!DOCTYPE html>
<html lang="es">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>GAMEA PKI — Panel administrativo</title>
    <style nonce="{{ nonce }}">
        * { box-sizing: border-box; margin: 0; padding: 0; }
        body { font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif;
               background: #f2f4f7; color: #1f2933; line-height: 1.55; }
        header { background: #14213d; color: #fff; padding: 1rem 2rem;
                 display: flex; flex-wrap: wrap; gap: 1rem; justify-content: space-between;
                 align-items: center; }
        header h1 { font-size: 1.25rem; font-weight: 600; }
        .identity { display: flex; flex-wrap: wrap; align-items: center; gap: .75rem; font-size: .9rem; }
        .pill { background: #1f3a68; padding: .2rem .7rem; border-radius: 999px; }
        a.logout { color: #fff; background: #6b7280; padding: .35rem .8rem; border-radius: 4px;
                   text-decoration: none; font-size: .85rem; }
        a.logout:hover { background: #4b5563; }
        .banner { background: #fff4d6; color: #7a4b00; border-bottom: 1px solid #f0d58a;
                  padding: .55rem 2rem; font-size: .88rem; }
        main { max-width: 1100px; margin: 1.5rem auto; padding: 0 1rem; }
        .tabs { display: flex; gap: .25rem; border-bottom: 1px solid #d9dee7; margin-bottom: 1rem; }
        .tab { background: none; border: none; border-bottom: 2px solid transparent;
               padding: .7rem 1.1rem; cursor: pointer; font-size: .95rem; color: #475569; }
        .tab.active { color: #14213d; border-bottom-color: #14213d; font-weight: 600; }
        .panel { display: none; }
        .panel.active { display: block; }
        .card { background: #fff; border: 1px solid #dde3ec; border-radius: 8px;
                padding: 1.25rem; margin-bottom: 1rem; }
        .card h2 { font-size: 1rem; margin-bottom: .75rem; color: #14213d; }
        .row { display: flex; flex-wrap: wrap; gap: .6rem; align-items: center; margin-bottom: .75rem; }
        .btn { background: #14213d; color: #fff; border: none; border-radius: 4px;
               padding: .5rem .9rem; cursor: pointer; font-size: .88rem; }
        .btn:hover { background: #1f3a68; }
        .btn[disabled] { opacity: .5; cursor: not-allowed; }
        input, select { padding: .45rem .55rem; border: 1px solid #cbd5e1; border-radius: 4px;
                        font-size: .9rem; background: #fff; }
        output, pre { display: block; white-space: pre-wrap; word-break: break-word;
                      background: #0f172a; color: #e2e8f0; border-radius: 6px; padding: .85rem;
                      font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
                      font-size: .82rem; max-height: 420px; overflow: auto; }
        output.error { background: #7f1d1d; }
        table { width: 100%; border-collapse: collapse; font-size: .85rem; }
        th, td { text-align: left; padding: .45rem .5rem; border-bottom: 1px solid #e5e9f0;
                 vertical-align: top; }
        .ok { color: #166534; font-weight: 600; }
        .bad { color: #b91c1c; font-weight: 600; }
        .perm { display: flex; justify-content: space-between; padding: .3rem 0;
                border-bottom: 1px dashed #e5e9f0; }
        .muted { color: #64748b; font-size: .85rem; }
        code { font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
               background: #eef2f7; padding: .05rem .3rem; border-radius: 3px; }
        .spaced-top { margin-top: .75rem; }
    </style>
</head>
<body>
    <header>
        <h1>GAMEA PKI · Panel administrativo</h1>
        <div class="identity">
            <span class="pill">{{ identity['name'] or identity['user'] }} ({{ identity['user'] }})</span>
            <span class="pill">{{ identity['email'] or 'sin correo' }}</span>
            <a class="logout" href="/auth/api/logout">Cerrar sesión</a>
        </div>
    </header>
    <div class="banner">
        Panel de <strong>solo lectura</strong>: consulta estado de la CA, raíces y auditoría.
        La emisión, renovación y revocación se realizan por CLI con aprobación (docs/05).
    </div>
    <main>
        <div class="tabs" role="tablist">
            <button class="tab active" data-tab="resumen" type="button">Resumen</button>
            <button class="tab" data-tab="ca" type="button">Autoridad Certificadora</button>
            <button class="tab" data-tab="auditoria" type="button">Auditoría</button>
        </div>

        <section id="panel-resumen" class="panel active">
            <div class="card">
                <h2>Identidad y permisos</h2>
                <p class="muted">Grupos: {{ identity['groups'] | join(', ') or 'ninguno' }}</p>
                <div class="spaced-top">
                    {% for perm in all_permissions %}
                    <div class="perm">
                        <span>{{ perm }}</span>
                        <span class="{{ 'ok' if perm in perms else 'bad' }}">
                            {{ 'permitido' if perm in perms else 'denegado' }}
                        </span>
                    </div>
                    {% endfor %}
                </div>
            </div>
        </section>

        <section id="panel-ca" class="panel">
            <div class="card">
                <h2>Estado de la CA</h2>
                <div class="row">
                    <button class="btn" type="button" data-action="health">Consultar /health</button>
                    <button class="btn" type="button" data-action="version">Consultar versión</button>
                    <button class="btn" type="button" data-action="roots">Ver raíces</button>
                    <button class="btn" type="button" data-action="crl">Ver CRL</button>
                    {% if 'provisioners:read' in perms %}
                    <button class="btn" type="button" data-action="provisioners">Ver provisioners</button>
                    {% endif %}
                </div>
                <output id="ca-output" hidden></output>
            </div>
        </section>

        <section id="panel-auditoria" class="panel">
            <div class="card">
                <h2>Log de auditoría del panel</h2>
                <div class="row">
                    <input id="audit-user" type="text" placeholder="Usuario" aria-label="Filtrar por usuario">
                    <input id="audit-action" type="text" placeholder="Acción" aria-label="Filtrar por acción">
                    <select id="audit-success" aria-label="Filtrar por resultado">
                        <option value="">Todos</option>
                        <option value="true">Éxito</option>
                        <option value="false">Fallido</option>
                    </select>
                    <button class="btn" type="button" data-action="audit">Buscar</button>
                </div>
                <output id="audit-output" hidden></output>
            </div>
        </section>
    </main>

    <script nonce="{{ nonce }}">
    (function () {
        'use strict';
        var BASE = '/admin';

        function el(id) { return document.getElementById(id); }

        function showOutput(id, payload, isError) {
            var node = el(id);
            node.hidden = false;
            node.classList.toggle('error', Boolean(isError));
            node.textContent = typeof payload === 'string'
                ? payload
                : JSON.stringify(payload, null, 2);
        }

        function activateTab(name) {
            document.querySelectorAll('.tab').forEach(function (tab) {
                tab.classList.toggle('active', tab.getAttribute('data-tab') === name);
            });
            document.querySelectorAll('.panel').forEach(function (panel) {
                panel.classList.toggle('active', panel.id === 'panel-' + name);
            });
        }

        async function apiGet(path) {
            var resp = await fetch(BASE + path, {
                method: 'GET',
                credentials: 'same-origin',
                headers: { 'Accept': 'application/json' }
            });
            var data;
            try {
                data = await resp.json();
            } catch (e) {
                data = { ok: false, error: 'invalid_response' };
            }
            var ok = resp.ok && data && data.ok !== false;
            return { ok: ok, status: resp.status, data: data };
        }

        var CA_ENDPOINTS = {
            health: '/api/ca/health',
            version: '/api/ca/version',
            roots: '/api/ca/roots',
            crl: '/api/ca/crl',
            provisioners: '/api/ca/provisioners'
        };

        async function queryCa(kind) {
            var path = CA_ENDPOINTS[kind];
            if (!path) { return; }
            showOutput('ca-output', 'Consultando ' + path + ' ...', false);
            try {
                var res = await apiGet(path);
                showOutput('ca-output', res.data, !res.ok);
            } catch (e) {
                showOutput('ca-output', 'Error de red: ' + e.message, true);
            }
        }

        async function queryAudit() {
            var params = new URLSearchParams();
            var user = el('audit-user').value.trim();
            var action = el('audit-action').value.trim();
            var success = el('audit-success').value;
            if (user) { params.set('user', user); }
            if (action) { params.set('action', action); }
            if (success) { params.set('success', success); }
            params.set('limit', '100');
            showOutput('audit-output', 'Consultando auditoría ...', false);
            try {
                var res = await apiGet('/api/audit?' + params.toString());
                showOutput('audit-output', res.data, !res.ok);
            } catch (e) {
                showOutput('audit-output', 'Error de red: ' + e.message, true);
            }
        }

        document.querySelectorAll('.tab').forEach(function (tab) {
            tab.addEventListener('click', function () {
                activateTab(tab.getAttribute('data-tab'));
            });
        });

        document.querySelectorAll('[data-action]').forEach(function (button) {
            button.addEventListener('click', function () {
                var action = button.getAttribute('data-action');
                if (action === 'audit') {
                    queryAudit();
                } else {
                    queryCa(action);
                }
            });
        });
    })();
    </script>
</body>
</html>
"""


if __name__ == '__main__':
    # Solo para desarrollo local; en producción se usa gunicorn.
    if Config.APP_ENV == 'production':
        raise SystemExit('Usar gunicorn en producción: ver Dockerfile (app:app)')
    app.run(host=Config.APP_HOST, port=Config.APP_PORT, debug=False)
