#!/usr/bin/env python3
"""
Panel administrativo GAMEA PKI — v3 (consulta, solicitudes y hosts locales).

- Protegido por Authelia forward-auth (middleware `authelia@file` en Traefik).
- La identidad y los grupos llegan en cabeceras Remote-* que Traefik inyecta
  desde la respuesta de Authelia (`authResponseHeaders`). La app no lee cookies.
- NO contiene secretos ni credenciales de step-ca: no emite, renueva ni revoca.
  La emisión sigue siendo por CLI con aprobación humana (docs/05-provisioners.md).
- Inventario: consulta PostgreSQL con un rol dedicado de solo lectura
  (`pki_admin_ro`) sobre x509_certs/x509_certs_data/revoked_x509_certs.
  La contraseña se inyecta por archivo (Docker secret), nunca por el navegador.
- Salud: CA, PostgreSQL, portal HTTPS, Traefik, monitor local y timers systemd
  (estado habilitado + último disparo visible por stamp files montados en ro).
- Auditoría JSONL con rotación y exportación CSV/JSON.
- Escritura local limitada a solicitudes y hosts (`POST`/`DELETE` con
  `Origin`/CSRF y RBAC); el resto de métodos distintos de GET/HEAD/OPTIONS
  responde 405.
- Se sirve con gunicorn (no usar app.run / `flask run` en producción).
"""

import csv
import hashlib
import hmac
import io
import ipaddress
import json
import logging
import os
import re
import secrets
import sqlite3
import threading
import time
from datetime import datetime, timezone
from functools import wraps
from typing import Dict, Iterator, List, Optional, Tuple
from urllib.parse import urlparse

import psycopg
import requests
from cryptography import x509
from cryptography.hazmat.primitives import hashes
from cryptography.x509.oid import ExtensionOID, NameOID
from flask import (
    Blueprint,
    Flask,
    Response,
    g,
    jsonify,
    render_template,
    request,
)
from werkzeug.exceptions import HTTPException
from werkzeug.middleware.proxy_fix import ProxyFix

BASE_PATH = '/admin'
DEFAULT_INVENTORY_META_FILE = os.path.join(
    os.path.dirname(os.path.abspath(__file__)), 'cert-meta.default.json'
)
NON_PRODUCTION_CLASSIFICATIONS = frozenset({
    'test', 'prueba', 'diagnostic', 'diagnostico',
})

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


def _env_http_url(name: str, default: str) -> str:
    value = (os.getenv(name) or default).strip().rstrip('/')
    if not (value.startswith('http://') or value.startswith('https://')):
        raise SystemExit(f"Configuración inválida: {name} debe usar http(s)://")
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


def _read_secret_file(path: str) -> Optional[str]:
    if not path:
        return None
    try:
        with open(path, 'r', encoding='utf-8') as fh:
            value = fh.read().strip()
    except OSError:
        return None
    return value or None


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

    PORTAL_URL = _env_https_url('PORTAL_URL', 'https://ssl.ca.elalto.gob.bo')
    TRAEFIK_URL = _env_http_url('TRAEFIK_URL', 'http://coolify-proxy:80')
    HEALTH_TIMEOUT_SECONDS = _env_int('HEALTH_TIMEOUT_SECONDS', 5, 1, 30)

    EXPIRY_CRIT_DAYS = _env_int('EXPIRY_CRIT_DAYS', 7, 1, 365)
    EXPIRY_WARN_DAYS = _env_int('EXPIRY_WARN_DAYS', 15, 1, 365)
    if EXPIRY_WARN_DAYS < EXPIRY_CRIT_DAYS:
        raise SystemExit(
            f"Configuración inválida: EXPIRY_WARN_DAYS={EXPIRY_WARN_DAYS} "
            f"debe ser >= EXPIRY_CRIT_DAYS={EXPIRY_CRIT_DAYS}"
        )

    DB_HOST = (os.getenv('DB_HOST') or 'gamea-step-db').strip()
    DB_PORT = _env_int('DB_PORT', 5432, 1, 65535)
    DB_NAME = (os.getenv('DB_NAME') or 'stepca').strip()
    DB_USER = (os.getenv('DB_USER') or 'pki_admin_ro').strip()
    DB_PASSWORD_FILE = (
        os.getenv('DB_PASSWORD_FILE') or '/run/secrets/admin_db_password'
    ).strip()
    DB_PASSWORD = _read_secret_file(DB_PASSWORD_FILE)
    DB_CONNECT_TIMEOUT = _env_int('DB_CONNECT_TIMEOUT', 5, 1, 30)
    DB_STATEMENT_TIMEOUT_MS = _env_int('DB_STATEMENT_TIMEOUT_MS', 5000, 500, 60000)

    MONITOR_STATE_DIR = (
        os.getenv('MONITOR_STATE_DIR') or '/var/lib/gamea-pki-monitor'
    ).strip()
    SYSTEMD_TIMERS_DIR = (
        os.getenv('SYSTEMD_TIMERS_DIR')
        or '/etc/systemd/system/timers.target.wants'
    ).strip()
    SYSTEMD_STAMPS_DIR = (
        os.getenv('SYSTEMD_STAMPS_DIR') or '/var/lib/systemd/timers'
    ).strip()
    INVENTORY_META_FILE = (
        os.getenv('INVENTORY_META_FILE') or '/data/cert-meta.json'
    ).strip()

    AUDIT_LOG_FILE = os.getenv('AUDIT_LOG_FILE', '/data/audit.log')
    AUDIT_MAX_BYTES = _env_int('AUDIT_MAX_BYTES', 5242880, 65536, 104857600)
    AUDIT_BACKUPS = _env_int('AUDIT_BACKUPS', 5, 1, 50)

    RATE_LIMIT_PER_MINUTE = _env_int('RATE_LIMIT_PER_MINUTE', 60, 1, 10000)
    TRUSTED_PROXY_HOPS = _env_int('TRUSTED_PROXY_HOPS', 1, 0, 5)

    ENABLE_WRITE_ACTIONS = os.getenv('ENABLE_WRITE_ACTIONS', 'false').strip().lower() in (
        '1', 'true', 'yes', 'on'
    )
    ALLOW_SELF_APPROVAL = os.getenv('ALLOW_SELF_APPROVAL', 'false').strip().lower() in (
        '1', 'true', 'yes', 'on'
    )
    HOSTS_INVENTORY_FILE = (
        os.getenv('HOSTS_INVENTORY_FILE') or '/data/hosts-inventario.json'
    ).strip()
    HOSTS_DEFAULT_FILE = (
        os.getenv('HOSTS_DEFAULT_FILE') or '/app/hosts-inventario.default.json'
    ).strip()
    REQUESTS_DB_FILE = (
        os.getenv('REQUESTS_DB_FILE') or '/data/admin-requests.db'
    ).strip()
    CSRF_SECRET_FILE = (
        os.getenv('CSRF_SECRET_FILE') or '/data/.csrf_key'
    ).strip()


# RBAC v3 (lectura + flujo local de solicitudes/aprobación/hosts).
# Los grupos llegan en Remote-Groups desde Authelia.
RBAC: Dict[str, set] = {
    'pki-admins': {
        'ca:read', 'provisioners:read', 'audit:read', 'inventory:read', 'system:read',
        'hosts:read', 'hosts:write', 'requests:read', 'requests:create', 'requests:approve',
    },
    'pki-operators': {
        'ca:read', 'audit:read', 'inventory:read', 'system:read',
        'hosts:read', 'hosts:write', 'requests:read', 'requests:create',
    },
    'pki-auditors': {
        'ca:read', 'audit:read', 'inventory:read', 'system:read',
        'hosts:read', 'requests:read',
    },
}
ALL_PERMISSIONS = (
    'ca:read', 'provisioners:read', 'audit:read', 'inventory:read', 'system:read',
    'hosts:read', 'hosts:write', 'requests:read', 'requests:create', 'requests:approve',
)

app = Flask(__name__)
app.config.update(
    APP_ENV=Config.APP_ENV,
    APP_HOST=Config.APP_HOST,
    APP_PORT=Config.APP_PORT,
    CA_URL=Config.CA_URL,
    CA_ROOT_CERT=Config.CA_ROOT_CERT,
    CA_TIMEOUT_SECONDS=Config.CA_TIMEOUT_SECONDS,
    CA_MAX_RESPONSE_BYTES=Config.CA_MAX_RESPONSE_BYTES,
    PORTAL_URL=Config.PORTAL_URL,
    TRAEFIK_URL=Config.TRAEFIK_URL,
    HEALTH_TIMEOUT_SECONDS=Config.HEALTH_TIMEOUT_SECONDS,
    EXPIRY_CRIT_DAYS=Config.EXPIRY_CRIT_DAYS,
    EXPIRY_WARN_DAYS=Config.EXPIRY_WARN_DAYS,
    DB_HOST=Config.DB_HOST,
    DB_PORT=Config.DB_PORT,
    DB_NAME=Config.DB_NAME,
    DB_USER=Config.DB_USER,
    DB_PASSWORD_FILE=Config.DB_PASSWORD_FILE,
    DB_CONNECT_TIMEOUT=Config.DB_CONNECT_TIMEOUT,
    MONITOR_STATE_DIR=Config.MONITOR_STATE_DIR,
    SYSTEMD_TIMERS_DIR=Config.SYSTEMD_TIMERS_DIR,
    SYSTEMD_STAMPS_DIR=Config.SYSTEMD_STAMPS_DIR,
    INVENTORY_META_FILE=Config.INVENTORY_META_FILE,
    AUDIT_LOG_FILE=Config.AUDIT_LOG_FILE,
    AUDIT_MAX_BYTES=Config.AUDIT_MAX_BYTES,
    AUDIT_BACKUPS=Config.AUDIT_BACKUPS,
    RATE_LIMIT_PER_MINUTE=Config.RATE_LIMIT_PER_MINUTE,
    TRUSTED_PROXY_HOPS=Config.TRUSTED_PROXY_HOPS,
    ENABLE_WRITE_ACTIONS=Config.ENABLE_WRITE_ACTIONS,
    ALLOW_SELF_APPROVAL=Config.ALLOW_SELF_APPROVAL,
    HOSTS_INVENTORY_FILE=Config.HOSTS_INVENTORY_FILE,
    HOSTS_DEFAULT_FILE=Config.HOSTS_DEFAULT_FILE,
    REQUESTS_DB_FILE=Config.REQUESTS_DB_FILE,
    CSRF_SECRET_FILE=Config.CSRF_SECRET_FILE,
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


def utc_now() -> datetime:
    return datetime.now(timezone.utc)


def iso_utc(dt: Optional[datetime]) -> Optional[str]:
    if dt is None:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc).isoformat(timespec='seconds').replace('+00:00', 'Z')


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
    """Auditoría JSONL con rotación acotada (.1 el más reciente, .N el más antiguo)."""

    def __init__(self, path: str, max_bytes: int, backups: int):
        self.path = path
        self.max_bytes = max_bytes
        self.backups = backups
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
        if size + incoming <= self.max_bytes:
            return
        for index in range(self.backups - 1, 0, -1):
            source = f'{self.path}.{index}'
            if os.path.exists(source):
                os.replace(source, f'{self.path}.{index + 1}')
        os.replace(self.path, f'{self.path}.1')

    def write(self, entry: Dict) -> None:
        line = json.dumps(entry, ensure_ascii=False, separators=(',', ':'))
        try:
            with self._lock:
                self._rotate_if_needed(len(line.encode('utf-8')) + 1)
                with open(self.path, 'a', encoding='utf-8') as fh:
                    fh.write(line + '\n')
        except OSError as exc:
            logger.error('No se pudo escribir auditoría: %s', exc)
        logger.info('AUDIT %s', line)

    def iter_entries(self) -> Iterator[Dict]:
        """Recorre el historial completo, del evento más nuevo al más antiguo.

        Los archivos se abren juntos bajo el lock para que una rotación
        simultánea no omita ni duplique eventos. Se carga un archivo a la vez:
        el contenedor tiene 256 MiB y no debe materializar todo el historial.
        """
        paths = [self.path] + [f'{self.path}.{i}' for i in range(1, self.backups + 1)]
        snapshot = []
        with self._lock:
            for path in paths:
                try:
                    fh = open(path, 'rb')
                except FileNotFoundError:
                    continue
                snapshot.append((fh, os.fstat(fh.fileno()).st_size))
        return self._iter_snapshot(snapshot)

    @staticmethod
    def _iter_snapshot(snapshot) -> Iterator[Dict]:
        try:
            for fh, size in snapshot:
                for line in reversed(fh.read(size).splitlines()):
                    try:
                        entry = json.loads(line)
                    except ValueError:
                        continue
                    if isinstance(entry, dict):
                        yield entry
        finally:
            for fh, _size in snapshot:
                fh.close()


audit_store = AuditLog(
    app.config['AUDIT_LOG_FILE'],
    app.config['AUDIT_MAX_BYTES'],
    app.config['AUDIT_BACKUPS'],
)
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


class DbClient:
    """Cliente PostgreSQL de solo lectura con credenciales desde archivo."""

    def __init__(self, host: str, port: int, dbname: str, user: str,
                 password: Optional[str], connect_timeout: int, statement_timeout_ms: int):
        self.host = host
        self.port = port
        self.dbname = dbname
        self.user = user
        self._password = password
        self.connect_timeout = connect_timeout
        self.statement_timeout_ms = statement_timeout_ms

    @property
    def configured(self) -> bool:
        return bool(self._password)

    def _connect(self):
        if not self._password:
            raise RuntimeError('db_not_configured')
        return psycopg.connect(
            host=self.host,
            port=self.port,
            dbname=self.dbname,
            user=self.user,
            password=self._password,
            connect_timeout=self.connect_timeout,
            application_name='gamea-pki-admin',
        )

    def ping(self) -> Tuple[bool, Optional[str]]:
        if not self.configured:
            return False, 'db_not_configured'
        try:
            with self._connect() as conn:
                with conn.cursor() as cur:
                    cur.execute('SET TRANSACTION READ ONLY')
                    cur.execute(f'SET LOCAL statement_timeout = {int(self.statement_timeout_ms)}')
                    cur.execute('SELECT 1')
                    cur.fetchone()
            return True, None
        except Exception as exc:
            logger.warning('PostgreSQL no disponible: %s', exc.__class__.__name__)
            return False, exc.__class__.__name__

    def query(self, sql: str, params: Optional[Tuple] = None) -> List[Tuple]:
        with self._connect() as conn:
            with conn.cursor() as cur:
                cur.execute('SET TRANSACTION READ ONLY')
                cur.execute(f'SET LOCAL statement_timeout = {int(self.statement_timeout_ms)}')
                cur.execute(sql, params or ())
                return cur.fetchall()


db_client = DbClient(
    app.config['DB_HOST'],
    app.config['DB_PORT'],
    app.config['DB_NAME'],
    app.config['DB_USER'],
    Config.DB_PASSWORD,
    app.config['DB_CONNECT_TIMEOUT'],
    Config.DB_STATEMENT_TIMEOUT_MS,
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
        'timestamp': utc_now().isoformat(timespec='seconds').replace('+00:00', 'Z'),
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
        if app.config.get('ENABLE_WRITE_ACTIONS') and (
            request.path.startswith(f'{BASE_PATH}/api/requests')
            or request.path.startswith(f'{BASE_PATH}/api/hosts')
        ):
            return None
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
# Inventario y salud
# =============================================================================

def _cert_name_cn(name) -> str:
    attrs = name.get_attributes_for_oid(NameOID.COMMON_NAME)
    return str(attrs[0].value) if attrs else ''


def _aware_utc(value: datetime) -> datetime:
    if value.tzinfo is None:
        return value.replace(tzinfo=timezone.utc)
    return value.astimezone(timezone.utc)


def _read_inventory_meta(path: str) -> Dict:
    if not path:
        return {}
    try:
        with open(path, 'r', encoding='utf-8') as fh:
            data = json.load(fh)
        return data if isinstance(data, dict) else {}
    except FileNotFoundError:
        return {}
    except (OSError, json.JSONDecodeError) as exc:
        logger.warning('Metadatos de inventario no legibles: %s', exc.__class__.__name__)
        return {}


def _load_inventory_meta() -> Dict:
    """Carga la clasificación auditada incluida en la imagen y el override local."""
    merged: Dict = {}
    for path in (DEFAULT_INVENTORY_META_FILE, app.config['INVENTORY_META_FILE']):
        data = _read_inventory_meta(path)
        for key, value in data.items():
            if isinstance(value, dict) and isinstance(merged.get(key), dict):
                merged[key] = {**merged[key], **value}
            else:
                merged[key] = value
    return merged


def _inventory_classification(metadata: Dict) -> str:
    if not isinstance(metadata, dict):
        return 'production'
    classification = metadata.get('classification')
    if (isinstance(classification, str)
            and classification.strip().lower() in NON_PRODUCTION_CLASSIFICATIONS):
        return 'test'
    if metadata.get('test') is True:
        return 'test'
    return 'production'


def _parse_cert(serial: str, der: bytes, data_raw: Optional[bytes],
                revoked: set, meta_map: Dict, now: datetime) -> Dict:
    cert = x509.load_der_x509_certificate(der)
    cn = _cert_name_cn(cert.subject)
    issuer_cn = _cert_name_cn(cert.issuer)
    dns_names: List[str] = []
    ip_addresses: List[str] = []
    try:
        san = cert.extensions.get_extension_for_oid(ExtensionOID.SUBJECT_ALTERNATIVE_NAME).value
        dns_names = [str(v) for v in san.get_values_for_type(x509.DNSName)]
        ip_addresses = [str(v) for v in san.get_values_for_type(x509.IPAddress)]
    except x509.ExtensionNotFound:
        pass

    not_before = getattr(cert, 'not_valid_before_utc', None)
    if not_before is None:
        not_before = _aware_utc(cert.not_valid_before)
    not_after = getattr(cert, 'not_valid_after_utc', None)
    if not_after is None:
        not_after = _aware_utc(cert.not_valid_after)
    not_before = _aware_utc(not_before)
    not_after = _aware_utc(not_after)

    provisioner = ''
    provisioner_type = ''
    if data_raw:
        try:
            data_json = json.loads(bytes(data_raw).decode('utf-8'))
            prov = data_json.get('provisioner') if isinstance(data_json, dict) else {}
            if isinstance(prov, dict):
                provisioner = str(prov.get('name') or '')
                provisioner_type = str(prov.get('type') or '')
        except (UnicodeDecodeError, json.JSONDecodeError):
            pass

    metadata = meta_map.get(serial) or meta_map.get(cn) or {}
    if not isinstance(metadata, dict):
        metadata = {}
    classification = _inventory_classification(metadata)

    days_left = int((not_after - now).total_seconds() // 86400)
    crit_days = app.config['EXPIRY_CRIT_DAYS']
    warn_days = app.config['EXPIRY_WARN_DAYS']
    is_revoked = serial in revoked
    if is_revoked:
        status = 'revoked'
        severity = 'critical'
    elif not_after <= now:
        status = 'expired'
        severity = 'critical'
    elif days_left <= crit_days:
        status = 'expiring'
        severity = 'critical'
    elif days_left <= warn_days:
        status = 'expiring'
        severity = 'warning'
    else:
        status = 'active'
        severity = 'ok'

    return {
        'serial': serial,
        'serial_hex': format(cert.serial_number, 'x'),
        'cn': cn,
        'sans': {'dns': dns_names, 'ip': ip_addresses},
        'issuer_cn': issuer_cn,
        'not_before': iso_utc(not_before),
        'not_after': iso_utc(not_after),
        'days_left': days_left,
        'status': status,
        'severity': severity,
        'revoked': is_revoked,
        'provisioner': provisioner,
        'provisioner_type': provisioner_type,
        'fingerprint_sha256': cert.fingerprint(hashes.SHA256()).hex(),
        'classification': classification,
        'metadata': metadata,
    }


class RevocationDataError(RuntimeError):
    """Sin la lista de revocados no se puede afirmar qué certificados están activos."""


def _inventory_items() -> Tuple[List[Dict], int]:
    rows = db_client.query(
        'SELECT c.nkey, c.nvalue, d.nvalue '
        'FROM x509_certs c LEFT JOIN x509_certs_data d ON c.nkey = d.nkey'
    )
    try:
        revoked_rows = db_client.query(
            "SELECT convert_from(nkey, 'UTF8') FROM revoked_x509_certs"
        )
        revoked = {str(row[0]) for row in revoked_rows}
    except Exception as exc:
        # Falla cerrado: con una lista vacía los revocados figurarían como activos.
        logger.error('No se pudo leer revoked_x509_certs: %s', exc.__class__.__name__)
        raise RevocationDataError('revocation_data_unavailable') from exc

    meta_map = _load_inventory_meta()
    now = utc_now()
    items: List[Dict] = []
    parse_errors = 0
    for nkey, der, data_raw in rows:
        try:
            serial = bytes(nkey).decode('utf-8') if isinstance(
                nkey, (bytes, bytearray, memoryview)
            ) else str(nkey)
            der_bytes = bytes(der) if isinstance(
                der, (bytes, bytearray, memoryview)
            ) else bytes(der or b'')
            data_bytes = bytes(data_raw) if isinstance(
                data_raw, (bytes, bytearray, memoryview)
            ) else (data_raw if isinstance(data_raw, bytes) else None)
            items.append(_parse_cert(serial, der_bytes, data_bytes, revoked, meta_map, now))
        except Exception as exc:
            parse_errors += 1
            logger.warning('Certificado no parseable: %s', exc.__class__.__name__)
    items.sort(key=lambda item: item['not_after'] or '')
    return items, parse_errors


def _is_test_item(item: Dict) -> bool:
    return item.get('classification') == 'test'


def _test_item_count(items: List[Dict]) -> int:
    return sum(1 for item in items if _is_test_item(item))


def _inventory_summary(items: List[Dict]) -> Dict:
    production = [item for item in items if not _is_test_item(item)]
    summary = {'total': len(production), 'active': 0, 'expiring': 0, 'revoked': 0, 'expired': 0}
    for item in production:
        status = item.get('status')
        if status in summary:
            summary[status] += 1
    return summary


def _inventory_alerts(items: List[Dict], limit: int = 20) -> List[Dict]:
    """Primero lo accionable (por vencer); luego vencidos, del más reciente al más antiguo.

    Espera `items` ordenados por `not_after` ascendente, como los entrega
    `_inventory_items`. Los certificados clasificados como prueba/diagnóstico
    se excluyen de las alertas.
    """
    production = [item for item in items if not _is_test_item(item)]
    expiring = [item for item in production if item['status'] == 'expiring']
    expired = [item for item in reversed(production) if item['status'] == 'expired']
    fields = ('serial', 'cn', 'not_after', 'days_left', 'status', 'severity')
    return [{field: item[field] for field in fields} for item in (expiring + expired)[:limit]]


def _filter_inventory(items: List[Dict], q: str, status: str,
                      classification: str = 'production') -> List[Dict]:
    q_norm = (q or '').strip().lower()
    status_norm = (status or '').strip().lower()
    classification_norm = (classification or 'production').strip().lower()
    if classification_norm not in ('production', 'test', 'all'):
        classification_norm = 'production'
    filtered = []
    for item in items:
        test_item = _is_test_item(item)
        if classification_norm == 'production' and test_item:
            continue
        if classification_norm == 'test' and not test_item:
            continue
        if status_norm and item.get('status') != status_norm:
            continue
        if q_norm:
            haystack = ' '.join([
                str(item.get('serial', '')),
                str(item.get('serial_hex', '')),
                str(item.get('cn', '')),
                str(item.get('issuer_cn', '')),
                str(item.get('provisioner', '')),
                ' '.join(item.get('sans', {}).get('dns', [])),
                ' '.join(item.get('sans', {}).get('ip', [])),
                json.dumps(item.get('metadata', {}), ensure_ascii=False),
            ]).lower()
            if q_norm not in haystack:
                continue
        filtered.append(item)
    return filtered


def _ca_json(path: str) -> Tuple[Optional[Dict], Optional[Dict]]:
    result, error = ca_client.get(path)
    if error:
        return None, error
    _status, ctype, raw = result
    try:
        if 'json' in ctype.lower() or raw.lstrip().startswith((b'{', b'[')):
            return json.loads(raw.decode('utf-8')), None
    except (UnicodeDecodeError, json.JSONDecodeError):
        return None, {'error': 'ca_invalid_json'}
    return None, {'error': 'ca_non_json'}


def _root_ca_info() -> Dict:
    try:
        with open(app.config['CA_ROOT_CERT'], 'rb') as fh:
            raw = fh.read()
        cert = x509.load_pem_x509_certificate(raw)
        not_before = getattr(cert, 'not_valid_before_utc', None) or _aware_utc(cert.not_valid_before)
        not_after = getattr(cert, 'not_valid_after_utc', None) or _aware_utc(cert.not_valid_after)
        return {
            'ok': True,
            # Huella del certificado (DER): la que exige `step ca root --fingerprint`.
            # No es el hash del archivo PEM.
            'fingerprint_sha256': cert.fingerprint(hashes.SHA256()).hex(),
            'subject': cert.subject.rfc4514_string(),
            'issuer': cert.issuer.rfc4514_string(),
            'not_before': iso_utc(_aware_utc(not_before)),
            'not_after': iso_utc(_aware_utc(not_after)),
            'download_url': f'{BASE_PATH}/root-ca.crt',
        }
    except Exception as exc:
        logger.warning('No se pudo leer la raíz de la CA: %s', exc.__class__.__name__)
        return {'ok': False, 'error': 'root_ca_unreadable'}


def _read_monitor() -> Dict:
    state_dir = app.config['MONITOR_STATE_DIR']
    state_entries: List[Dict] = []
    history_entries: List[Dict] = []
    errors: List[str] = []

    state_path = os.path.join(state_dir, 'state.tsv')
    try:
        with open(state_path, 'r', encoding='utf-8') as fh:
            for line in fh:
                parts = line.rstrip('\n').split('\t')
                if len(parts) >= 2:
                    state_entries.append({
                        'key': parts[0],
                        'status': parts[1],
                        'updated_at': parts[2] if len(parts) > 2 else None,
                    })
    except OSError as exc:
        errors.append(f'state.tsv:{exc.__class__.__name__}')

    history_path = os.path.join(state_dir, 'history.log')
    try:
        with open(history_path, 'r', encoding='utf-8') as fh:
            lines = fh.readlines()[-40:]
        for line in lines:
            parts = line.rstrip('\n').split('\t')
            if len(parts) >= 4:
                history_entries.append({
                    'timestamp': parts[0],
                    'severity': parts[1],
                    'key': parts[2],
                    'status': parts[3],
                    'message': parts[4] if len(parts) > 4 else '',
                })
    except OSError as exc:
        errors.append(f'history.log:{exc.__class__.__name__}')

    return {'state': state_entries, 'history': history_entries, 'errors': errors}


def _read_timers() -> List[Dict]:
    timers = []
    for name in (
        'gamea-pki-backup.timer',
        'gamea-pki-monitor.timer',
        'gamea-pki-portal-tls.timer',
    ):
        link = os.path.join(app.config['SYSTEMD_TIMERS_DIR'], name)
        stamp = os.path.join(app.config['SYSTEMD_STAMPS_DIR'], f'stamp-{name}')
        last_trigger = None
        try:
            last_trigger = iso_utc(datetime.fromtimestamp(os.path.getmtime(stamp), tz=timezone.utc))
        except OSError:
            pass
        timers.append({
            'name': name,
            'enabled': os.path.islink(link) or os.path.exists(link),
            'last_trigger_utc': last_trigger,
        })
    return timers


def _check_http(url: str, verify=None) -> Dict:
    try:
        resp = requests.get(
            url,
            verify=verify if verify is not None else True,
            timeout=app.config['HEALTH_TIMEOUT_SECONDS'],
            allow_redirects=False,
        )
        return {'ok': True, 'status_code': resp.status_code}
    except requests.RequestException as exc:
        return {'ok': False, 'error': exc.__class__.__name__}


def _system_health_payload() -> Dict:
    checks: Dict[str, Dict] = {}
    ca_health, ca_error = _ca_json('/health')
    checks['ca_health'] = {
        'ok': bool(ca_health and ca_health.get('status') == 'ok'),
        'status': (ca_health or {}).get('status'),
        'error': (ca_error or {}).get('error'),
    }
    ca_version, version_error = _ca_json('/1.0/version')
    checks['ca_version'] = {
        'ok': bool(ca_version and ca_version.get('version')),
        'version': (ca_version or {}).get('version'),
        'error': (version_error or {}).get('error'),
    }
    db_ok, db_error = db_client.ping()
    checks['postgres'] = {
        'ok': db_ok,
        'database': app.config['DB_NAME'],
        'error': db_error,
    }
    checks['portal_https'] = _check_http(app.config['PORTAL_URL'] + '/', verify=app.config['CA_ROOT_CERT'])
    checks['traefik'] = _check_http(app.config['TRAEFIK_URL'] + '/')

    inventory_summary = None
    inventory_alerts: List[Dict] = []
    inventory_excluded_test: Optional[int] = None
    inventory_error = None
    if db_client.configured:
        try:
            items, parse_errors = _inventory_items()
            inventory_summary = _inventory_summary(items)
            inventory_summary['parse_errors'] = parse_errors
            inventory_excluded_test = _test_item_count(items)
            inventory_alerts = _inventory_alerts(items)
        except RevocationDataError as exc:
            inventory_error = str(exc)
        except Exception as exc:
            inventory_error = exc.__class__.__name__
    else:
        inventory_error = 'db_not_configured'

    monitor = _read_monitor()
    timers = _read_timers()
    critical = [
        name for name, check in checks.items()
        if not check.get('ok') and name not in ('traefik',)
    ]
    # Los vencidos se informan en el resumen y las alertas, pero no degradan el
    # estado: x509_certs conserva el histórico y un vencido nunca desaparece.
    # Los del portal y la CA los vigilan portal_https, ca_health y el monitor; los
    # de otros hosts solo se ven aquí, en las alertas.
    if inventory_error:
        critical.append('inventory')
    return {
        'ok': True,
        'timestamp': iso_utc(utc_now()),
        'status': 'degraded' if critical else 'ok',
        'degraded_by': critical,
        'checks': checks,
        'root_ca': _root_ca_info(),
        'inventory': {
            'summary': inventory_summary,
            'alerts': inventory_alerts,
            'excluded_test': inventory_excluded_test,
            'thresholds': {
                'expiring_days': app.config['EXPIRY_WARN_DAYS'],
                'critical_days': app.config['EXPIRY_CRIT_DAYS'],
            },
            'error': inventory_error,
        },
        'monitor': monitor,
        'timers': timers,
    }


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
    return render_template(
        'dashboard.html',
        nonce=nonce,
        identity=ident,
        perms=g.permissions,
        all_permissions=ALL_PERMISSIONS,
        expiry_warn_days=app.config['EXPIRY_WARN_DAYS'],
    )


@bp.route('/api/me')
@require_auth()
def api_me():
    ident = g.identity
    audit('ME_READ', 'identity')
    payload = {
        'ok': True,
        'user': ident['user'],
        'name': ident['name'],
        'email': ident['email'],
        'groups': ident['groups'],
        'permissions': sorted(g.permissions),
        'write_enabled': bool(app.config.get('ENABLE_WRITE_ACTIONS')),
    }
    if app.config.get('ENABLE_WRITE_ACTIONS'):
        payload['csrf_token'] = _csrf_token_for(ident['user'])
    return jsonify(payload)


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


@bp.route('/api/system/health')
@require_auth('system:read')
def api_system_health():
    payload = _system_health_payload()
    audit('SYSTEM_HEALTH_READ', 'system/health', {
        'status': payload.get('status'),
        'checks': {k: bool(v.get('ok')) for k, v in payload.get('checks', {}).items()},
    })
    return jsonify(payload)


@bp.route('/api/inventory')
@require_auth('inventory:read')
def api_inventory():
    if not db_client.configured:
        abort_json(503, 'db_not_configured', 'Inventario no configurado')
    limit = _query_int('limit', 200, 1, 1000)
    offset = _query_int('offset', 0, 0, 100000)
    q = request.args.get('q', '')
    status = request.args.get('status', '').strip().lower()
    classification = (request.args.get('classification') or 'production').strip().lower()
    if status and status not in ('active', 'expiring', 'revoked', 'expired'):
        abort_json(400, 'bad_request', 'status inválido')
    if classification not in ('production', 'test', 'all'):
        abort_json(400, 'bad_request', 'classification inválido')

    try:
        items, parse_errors = _inventory_items()
    except RevocationDataError as exc:
        audit('INVENTORY_READ', 'inventory', {'error': str(exc)}, success=False)
        abort_json(503, str(exc), 'No se pudo leer la lista de revocados; '
                                  'no se muestra el inventario para no dar revocados por activos')
    except Exception as exc:
        logger.warning('Inventario no disponible: %s', exc.__class__.__name__)
        audit('INVENTORY_READ', 'inventory', {'error': exc.__class__.__name__}, success=False)
        resp = jsonify({'ok': False, 'error': 'db_unavailable'})
        resp.status_code = 503
        return resp

    summary = _inventory_summary(items)
    summary['parse_errors'] = parse_errors
    excluded_test = _test_item_count(items)
    filtered = _filter_inventory(items, q, status, classification)
    total = len(filtered)
    page = filtered[offset:offset + limit]
    audit('INVENTORY_READ', 'inventory', {
        'returned': len(page),
        'total': total,
        'filters': {
            'q': q or None,
            'status': status or None,
            'classification': classification,
        },
        'excluded_test': excluded_test,
    })
    return jsonify({
        'ok': True,
        'items': page,
        'total': total,
        'limit': limit,
        'offset': offset,
        'summary': summary,
        'classification': classification,
        'excluded_test': excluded_test,
        'thresholds': {
            'expiring_days': app.config['EXPIRY_WARN_DAYS'],
            'critical_days': app.config['EXPIRY_CRIT_DAYS'],
        },
        'generated_at': iso_utc(utc_now()),
    })


@bp.route('/api/root-ca')
@require_auth('ca:read')
def api_root_ca_info():
    info = _root_ca_info()
    audit('ROOT_CA_INFO', 'root_ca', {'ok': info.get('ok')}, success=bool(info.get('ok')))
    if not info.get('ok'):
        resp = jsonify(info)
        resp.status_code = 503
        return resp
    return jsonify({'ok': True, **info})


@bp.route('/root-ca.crt')
@require_auth('ca:read')
def download_root_ca():
    try:
        with open(app.config['CA_ROOT_CERT'], 'rb') as fh:
            raw = fh.read()
    except OSError:
        abort_json(503, 'root_ca_unreadable', 'No se pudo leer la raíz de la CA')
    sha256 = hashlib.sha256(raw).hexdigest()
    audit('ROOT_CA_DOWNLOAD', 'root_ca', {'sha256': sha256})
    return Response(
        raw,
        mimetype='application/x-pem-file',
        headers={
            'Content-Disposition': 'attachment; filename="GAMEA-Root-CA.crt"',
            'X-Content-SHA256': sha256,
        },
    )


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


def _filtered_audit_entries() -> Tuple[Iterator[Dict], Dict]:
    user_filter = request.args.get('user') or None
    action_filter = request.args.get('action') or None
    success_filter = request.args.get('success') or None
    since = request.args.get('since') or None
    if success_filter is not None and success_filter.lower() not in ('true', 'false'):
        abort_json(400, 'bad_request', 'success debe ser true o false')
    wanted_success = None if success_filter is None else success_filter.lower() == 'true'

    def matches(entry: Dict) -> bool:
        if user_filter and entry.get('user') != user_filter:
            return False
        if action_filter and entry.get('action') != action_filter:
            return False
        if wanted_success is not None and bool(entry.get('success')) != wanted_success:
            return False
        return not (since and str(entry.get('timestamp', '')) < since)

    filters = {
        'user': user_filter,
        'action': action_filter,
        'success': success_filter,
        'since': since,
    }
    return filter(matches, audit_store.iter_entries()), filters


@bp.route('/api/audit')
@require_auth('audit:read')
def api_audit():
    limit = _query_int('limit', 100, 1, 200)
    offset = _query_int('offset', 0, 0, 100000)
    entries, filters = _filtered_audit_entries()
    total = 0
    page = []
    for entry in entries:
        if offset <= total < offset + limit:
            page.append(entry)
        total += 1
    audit('AUDIT_READ', 'audit', {
        'returned': len(page),
        'total': total,
        'filters': filters,
    })
    return jsonify({
        'ok': True,
        'entries': page,
        'total': total,
        'limit': limit,
        'offset': offset,
    })


@bp.route('/api/audit/export')
@require_auth('audit:read')
def api_audit_export():
    fmt = (request.args.get('format') or 'json').strip().lower()
    if fmt not in ('json', 'csv'):
        abort_json(400, 'bad_request', 'format debe ser json o csv')
    # Dos recorridos: uno para registrar el total y otro para emitir en streaming
    # sin cargar todo el historial. Ambos se abren antes de escribir AUDIT_EXPORT.
    count = sum(1 for _ in _filtered_audit_entries()[0])
    entries, filters = _filtered_audit_entries()
    audit('AUDIT_EXPORT', 'audit', {'format': fmt, 'count': count, 'filters': filters})
    if fmt == 'json':
        return Response(
            _audit_json(entries),
            mimetype='application/json',
            headers={'Content-Disposition': 'attachment; filename="gamea-pki-audit.json"'},
        )
    return Response(
        _audit_csv(entries),
        mimetype='text/csv',
        headers={'Content-Disposition': 'attachment; filename="gamea-pki-audit.csv"'},
    )


def _audit_json(entries: Iterator[Dict]) -> Iterator[str]:
    separator = '[\n'
    for entry in entries:
        yield separator + json.dumps(entry, ensure_ascii=False)
        separator = ',\n'
    yield '[]\n' if separator == '[\n' else '\n]\n'


def _audit_csv(entries: Iterator[Dict]) -> Iterator[str]:
    fieldnames = [
        'timestamp', 'action', 'resource', 'user', 'name', 'email',
        'groups', 'ip', 'success', 'details',
    ]
    output = io.StringIO()
    writer = csv.DictWriter(output, fieldnames=fieldnames)
    writer.writeheader()
    yield output.getvalue()
    for entry in entries:
        output.seek(0)
        output.truncate()
        row = {field: entry.get(field, '') for field in fieldnames}
        row['groups'] = ';'.join(entry.get('groups') or [])
        row['details'] = json.dumps(entry.get('details') or {}, ensure_ascii=False)
        writer.writerow(row)
        yield output.getvalue()


# =============================================================================
# Bloque 2.3 & 5.3: Seguridad CSRF/Origin, Inventario de Hosts y Solicitudes
# =============================================================================

_ALLOWED_SUFFIXES = ('elalto.gob.bo', 'gamea.gob.bo')
_FQDN_RE = re.compile(r'^(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$')
_HOST_ID_RE = re.compile(r'^[a-z0-9][a-z0-9_-]{1,63}$')
_csrf_lock = threading.Lock()
_csrf_fallback_key: Optional[bytes] = None


def _get_csrf_secret() -> bytes:
    global _csrf_fallback_key
    path = app.config.get('CSRF_SECRET_FILE') or '/data/.csrf_key'
    with _csrf_lock:
        if os.path.isfile(path):
            try:
                with open(path, 'rb') as fh:
                    data = fh.read().strip()
                if len(data) >= 16:
                    return data
            except OSError:
                pass
        key = secrets.token_bytes(32)
        try:
            parent = os.path.dirname(path)
            if parent:
                os.makedirs(parent, exist_ok=True)
            with open(path, 'wb') as fh:
                fh.write(key)
            os.chmod(path, 0o600)
            return key
        except OSError:
            if _csrf_fallback_key is None:
                _csrf_fallback_key = key
            return _csrf_fallback_key


def _csrf_token_for(username: str) -> str:
    mac = hmac.new(_get_csrf_secret(), username.encode('utf-8'), hashlib.sha256)
    return mac.hexdigest()


def _verify_origin_and_csrf() -> None:
    expected = urlparse(app.config['PORTAL_URL'])
    expected_origin = f'{expected.scheme}://{expected.netloc}'.lower()
    origin = (request.headers.get('Origin') or '').strip().rstrip('/').lower()
    referer = (request.headers.get('Referer') or '').strip().lower()

    if origin:
        if origin != expected_origin:
            audit('CSRF_BLOCKED', request.path, {'reason': 'origin_mismatch', 'origin': origin}, success=False)
            abort_json(403, 'csrf_origin_invalid', 'Origen no permitido')
    elif referer:
        ref_parsed = urlparse(referer)
        ref_origin = f'{ref_parsed.scheme}://{ref_parsed.netloc}'.lower()
        if ref_origin != expected_origin:
            audit('CSRF_BLOCKED', request.path, {'reason': 'referer_mismatch'}, success=False)
            abort_json(403, 'csrf_origin_invalid', 'Referer no permitido')
    else:
        audit('CSRF_BLOCKED', request.path, {'reason': 'missing_origin_referer'}, success=False)
        abort_json(403, 'csrf_origin_required', 'Cabecera Origin o Referer requerida')

    token = (request.headers.get('X-CSRF-Token') or '').strip()
    user = (getattr(g, 'identity', None) or {}).get('user') or ''
    if not token or not user or not hmac.compare_digest(token, _csrf_token_for(user)):
        audit('CSRF_BLOCKED', request.path, {'reason': 'invalid_csrf_token'}, success=False)
        abort_json(403, 'csrf_token_invalid', 'Token CSRF inválido o ausente')


def _is_allowed_fqdn(fqdn: str) -> bool:
    fqdn = fqdn.strip().lower().rstrip('.')
    if not _FQDN_RE.match(fqdn):
        return False
    return any(fqdn == suf or fqdn.endswith('.' + suf) for suf in _ALLOWED_SUFFIXES)


def _json_body() -> Dict:
    data = request.get_json(silent=True)
    if not isinstance(data, dict):
        abort_json(400, 'bad_request', 'Cuerpo JSON inválido')
    return data


class HostStore:
    def __init__(self) -> None:
        self._lock = threading.Lock()

    def _path(self) -> str:
        return app.config['HOSTS_INVENTORY_FILE']

    def _default_path(self) -> str:
        return app.config['HOSTS_DEFAULT_FILE']

    def list_hosts(self) -> List[Dict]:
        with self._lock:
            return self._read_unlocked()

    def _read_unlocked(self) -> List[Dict]:
        for candidate in (self._path(), self._default_path()):
            if candidate and os.path.isfile(candidate):
                try:
                    with open(candidate, 'r', encoding='utf-8') as fh:
                        raw = json.load(fh)
                    hosts = raw.get('hosts', []) if isinstance(raw, dict) else []
                    if isinstance(hosts, list):
                        return hosts
                except (OSError, json.JSONDecodeError):
                    continue
        return []

    def _write_unlocked(self, hosts: List[Dict]) -> None:
        path = self._path()
        parent = os.path.dirname(path)
        if parent:
            os.makedirs(parent, exist_ok=True)
        tmp = f'{path}.tmp.{os.getpid()}'
        with open(tmp, 'w', encoding='utf-8') as fh:
            json.dump({'hosts': hosts}, fh, indent=2, ensure_ascii=False)
        os.replace(tmp, path)

    def upsert(self, entry: Dict) -> Dict:
        with self._lock:
            hosts = self._read_unlocked()
            updated = False
            for idx, item in enumerate(hosts):
                if item.get('id') == entry['id']:
                    hosts[idx] = entry
                    updated = True
                    break
            if not updated:
                hosts.append(entry)
            self._write_unlocked(hosts)
            return entry

    def delete(self, host_id: str) -> bool:
        with self._lock:
            hosts = self._read_unlocked()
            filtered = [h for h in hosts if h.get('id') != host_id]
            if len(filtered) == len(hosts):
                return False
            self._write_unlocked(filtered)
            return True


class RequestStore:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._initialized_path: Optional[str] = None

    def _connect(self) -> sqlite3.Connection:
        path = app.config['REQUESTS_DB_FILE']
        parent = os.path.dirname(path)
        if parent:
            os.makedirs(parent, exist_ok=True)
        conn = sqlite3.connect(path, timeout=5)
        conn.row_factory = sqlite3.Row
        if self._initialized_path != path:
            conn.execute('PRAGMA journal_mode=WAL')
            conn.execute('''
                CREATE TABLE IF NOT EXISTS cert_requests (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    fqdn TEXT NOT NULL,
                    sans TEXT NOT NULL DEFAULT '[]',
                    server_ip TEXT NOT NULL,
                    owner_name TEXT NOT NULL,
                    owner_unit TEXT NOT NULL,
                    service_type TEXT NOT NULL,
                    validity_days INTEGER NOT NULL,
                    justification TEXT NOT NULL,
                    csr TEXT NOT NULL DEFAULT '',
                    status TEXT NOT NULL DEFAULT 'pending',
                    requested_by TEXT NOT NULL,
                    reviewed_by TEXT,
                    review_note TEXT,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                )
            ''')
            columns = {
                row[1] for row in conn.execute('PRAGMA table_info(cert_requests)').fetchall()
            }
            if 'csr' not in columns:
                conn.execute("ALTER TABLE cert_requests ADD COLUMN csr TEXT NOT NULL DEFAULT ''")
            conn.commit()
            self._initialized_path = path
        return conn

    def list_requests(self, status_filter: str = '') -> List[Dict]:
        with self._lock:
            conn = self._connect()
            try:
                if status_filter:
                    rows = conn.execute(
                        'SELECT * FROM cert_requests WHERE status = ? ORDER BY id DESC',
                        (status_filter,),
                    ).fetchall()
                else:
                    rows = conn.execute(
                        'SELECT * FROM cert_requests ORDER BY id DESC'
                    ).fetchall()
            finally:
                conn.close()
        return [self._row_to_dict(r) for r in rows]

    def get_request(self, req_id: int) -> Optional[Dict]:
        with self._lock:
            conn = self._connect()
            try:
                row = conn.execute(
                    'SELECT * FROM cert_requests WHERE id = ?', (req_id,)
                ).fetchone()
            finally:
                conn.close()
        return self._row_to_dict(row) if row else None

    def create(self, payload: Dict) -> Dict:
        now = iso_utc(utc_now())
        with self._lock:
            conn = self._connect()
            try:
                cur = conn.execute(
                    '''
                    INSERT INTO cert_requests (
                        fqdn, sans, server_ip, owner_name, owner_unit,
                        service_type, validity_days, justification, csr,
                        status, requested_by, created_at, updated_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'pending', ?, ?, ?)
                    ''',
                    (
                        payload['fqdn'],
                        json.dumps(payload['sans']),
                        payload['server_ip'],
                        payload['owner_name'],
                        payload['owner_unit'],
                        payload['service_type'],
                        payload['validity_days'],
                        payload['justification'],
                        payload.get('csr', ''),
                        payload['requested_by'],
                        now,
                        now,
                    ),
                )
                conn.commit()
                req_id = cur.lastrowid
            finally:
                conn.close()
        return self.get_request(int(req_id))  # type: ignore[arg-type]

    def review(self, req_id: int, new_status: str, reviewer: str, note: str) -> Optional[Dict]:
        now = iso_utc(utc_now())
        with self._lock:
            conn = self._connect()
            try:
                cur = conn.execute(
                    '''
                    UPDATE cert_requests
                    SET status = ?, reviewed_by = ?, review_note = ?, updated_at = ?
                    WHERE id = ? AND status = 'pending'
                    ''',
                    (new_status, reviewer, note, now, req_id),
                )
                conn.commit()
                changed = cur.rowcount
            finally:
                conn.close()
            if changed == 0:
                return None
        return self.get_request(req_id)

    @staticmethod
    def _row_to_dict(row: sqlite3.Row) -> Dict:
        d = dict(row)
        try:
            d['sans'] = json.loads(d.get('sans') or '[]')
        except json.JSONDecodeError:
            d['sans'] = []
        if d.get('status') == 'approved':
            san_flags = ' '.join(f'--san {s}' for s in ([d['fqdn']] + d['sans']))
            d['cli_command'] = (
                f"step ca certificate {d['fqdn']} /etc/ssl/gamea/{d['fqdn']}.crt "
                f"/etc/ssl/gamea/{d['fqdn']}.key {san_flags} "
                f"--provisioner clientes --not-after {d['validity_days'] * 24}h "
                f"--ca-url https://ssl.ca.elalto.gob.bo:9000 "
                f"--root /usr/local/share/ca-certificates/gamea-root-ca.crt"
            )
        return d


host_store = HostStore()
request_store = RequestStore()


def _validate_host_payload(data: Dict) -> Dict:
    host_id = str(data.get('id') or '').strip().lower()
    if not _HOST_ID_RE.match(host_id):
        abort_json(400, 'bad_request', 'id inválido (minúsculas, dígitos, - o _)')
    fqdn = str(data.get('fqdn') or '').strip().lower()
    if not _is_allowed_fqdn(fqdn):
        abort_json(400, 'bad_request', 'fqdn debe pertenecer a elalto.gob.bo o gamea.gob.bo')
    ip_str = str(data.get('ip') or '').strip()
    try:
        ipaddress.ip_address(ip_str)
    except ValueError:
        abort_json(400, 'bad_request', 'ip inválida')
    so = str(data.get('so') or '').strip().lower()
    if so not in ('linux', 'windows', 'other'):
        abort_json(400, 'bad_request', 'so debe ser linux, windows u other')
    servicio = str(data.get('servicio') or '').strip().lower()
    if servicio not in ('nginx', 'apache', 'iis', 'traefik', 'step-ca', 'other'):
        abort_json(400, 'bad_request', 'servicio inválido')
    try:
        puerto = int(data.get('puerto', 443))
    except (TypeError, ValueError):
        abort_json(400, 'bad_request', 'puerto inválido')
    if puerto < 1 or puerto > 65535:
        abort_json(400, 'bad_request', 'puerto fuera de rango')
    entorno = str(data.get('entorno') or 'produccion').strip().lower()
    if entorno not in ('produccion', 'staging'):
        abort_json(400, 'bad_request', 'entorno debe ser produccion o staging')
    return {
        'id': host_id,
        'fqdn': fqdn,
        'ip': ip_str,
        'so': so,
        'servicio': servicio,
        'puerto': puerto,
        'responsable': str(data.get('responsable') or '').strip()[:120] or '-',
        'unidad': str(data.get('unidad') or '').strip()[:120] or '-',
        'entorno': entorno,
        'notas': str(data.get('notas') or '').strip()[:240],
    }


@bp.route('/api/hosts', methods=['GET'])
@require_auth('hosts:read')
def api_hosts_list():
    hosts = host_store.list_hosts()
    cert_by_dns: Dict[str, Dict] = {}
    if db_client.configured:
        try:
            items, _ = _inventory_items()
            for item in items:
                if _is_test_item(item):
                    continue
                names = [str(item.get('cn') or '').lower()] + [
                    str(s).lower() for s in (item.get('sans_dns') or [])
                ]
                for name in names:
                    if name and name not in cert_by_dns:
                        cert_by_dns[name] = {
                            'serial': item.get('serial'),
                            'status': item.get('status'),
                            'not_after': item.get('not_after'),
                            'days_left': item.get('days_left'),
                        }
        except Exception:
            pass
    enriched = []
    for h in hosts:
        copy = dict(h)
        copy['certificate'] = cert_by_dns.get(str(h.get('fqdn') or '').lower())
        enriched.append(copy)
    audit('HOSTS_READ', 'hosts', {'count': len(enriched)})
    return jsonify({'ok': True, 'hosts': enriched, 'total': len(enriched)})


@bp.route('/api/hosts', methods=['POST'])
@require_auth('hosts:write')
def api_hosts_upsert():
    _verify_origin_and_csrf()
    entry = _validate_host_payload(_json_body())
    saved = host_store.upsert(entry)
    audit('HOST_UPSERT', f"hosts/{saved['id']}", {'fqdn': saved['fqdn'], 'ip': saved['ip']})
    return jsonify({'ok': True, 'host': saved}), 201


@bp.route('/api/hosts/<host_id>', methods=['DELETE'])
@require_auth('hosts:write')
def api_hosts_delete(host_id: str):
    _verify_origin_and_csrf()
    clean_id = host_id.strip().lower()
    if not _HOST_ID_RE.match(clean_id):
        abort_json(400, 'bad_request', 'id inválido')
    if not host_store.delete(clean_id):
        abort_json(404, 'not_found', 'Host no encontrado')
    audit('HOST_DELETE', f'hosts/{clean_id}')
    return jsonify({'ok': True, 'deleted': clean_id})


@bp.route('/api/requests', methods=['GET'])
@require_auth('requests:read')
def api_requests_list():
    status_filter = (request.args.get('status') or '').strip().lower()
    if status_filter and status_filter not in ('pending', 'approved', 'rejected'):
        abort_json(400, 'bad_request', 'status inválido')
    items = request_store.list_requests(status_filter)
    audit('REQUESTS_READ', 'requests', {'count': len(items), 'status': status_filter or None})
    return jsonify({'ok': True, 'requests': items, 'total': len(items)})


@bp.route('/api/requests', methods=['POST'])
@require_auth('requests:create')
def api_requests_create():
    _verify_origin_and_csrf()
    data = _json_body()
    fqdn = str(data.get('fqdn') or '').strip().lower()
    if not _is_allowed_fqdn(fqdn):
        abort_json(400, 'bad_request', 'fqdn debe pertenecer a elalto.gob.bo o gamea.gob.bo')

    raw_sans = data.get('sans') or []
    if isinstance(raw_sans, str):
        raw_sans = [s.strip() for s in raw_sans.split(',') if s.strip()]
    if not isinstance(raw_sans, list) or len(raw_sans) > 20:
        abort_json(400, 'bad_request', 'sans inválido (máximo 20)')
    sans: List[str] = []
    for s in raw_sans:
        clean_s = str(s).strip().lower()
        if clean_s and clean_s != fqdn:
            if not _is_allowed_fqdn(clean_s):
                abort_json(400, 'bad_request', f'SAN no autorizado: {clean_s}')
            sans.append(clean_s)

    server_ip = str(data.get('server_ip') or '').strip()
    try:
        ipaddress.ip_address(server_ip)
    except ValueError:
        abort_json(400, 'bad_request', 'server_ip inválida')

    service_type = str(data.get('service_type') or '').strip().lower()
    if service_type not in ('nginx', 'apache', 'iis', 'traefik', 'other'):
        abort_json(400, 'bad_request', 'service_type inválido')

    try:
        validity_days = int(data.get('validity_days', 30))
    except (TypeError, ValueError):
        abort_json(400, 'bad_request', 'validity_days debe ser entero')
    if validity_days < 1 or validity_days > 365:
        abort_json(400, 'bad_request', 'validity_days debe estar entre 1 y 365')

    owner_name = str(data.get('owner_name') or '').strip()[:120]
    owner_unit = str(data.get('owner_unit') or '').strip()[:120]
    justification = str(data.get('justification') or '').strip()[:300]
    if not owner_name or not owner_unit or not justification:
        abort_json(400, 'bad_request', 'owner_name, owner_unit y justification son obligatorios')

    raw_csr = data.get('csr')
    if raw_csr is None:
        csr = ''
    elif not isinstance(raw_csr, str):
        abort_json(400, 'bad_request', 'csr debe ser texto PEM')
    else:
        csr = raw_csr.strip()
    if len(csr) > 16384:
        abort_json(400, 'bad_request', 'csr demasiado grande (máximo 16 KiB)')
    if csr:
        if not csr.startswith('-----BEGIN CERTIFICATE REQUEST-----') or not csr.endswith('-----END CERTIFICATE REQUEST-----'):
            abort_json(400, 'bad_request', 'csr debe estar en formato PEM (CERTIFICATE REQUEST)')
        try:
            x509.load_pem_x509_csr(csr.encode('utf-8'))
        except Exception:
            abort_json(400, 'bad_request', 'csr PEM inválido')

    created = request_store.create({
        'fqdn': fqdn,
        'sans': sans,
        'server_ip': server_ip,
        'owner_name': owner_name,
        'owner_unit': owner_unit,
        'service_type': service_type,
        'validity_days': validity_days,
        'justification': justification,
        'csr': csr,
        'requested_by': g.identity['user'],
    })
    audit('REQUEST_CREATE', f"requests/{created['id']}", {'fqdn': fqdn, 'server_ip': server_ip})
    return jsonify({'ok': True, 'request': created}), 201


@bp.route('/api/requests/<int:req_id>/approve', methods=['POST'])
@require_auth('requests:approve')
def api_requests_approve(req_id: int):
    _verify_origin_and_csrf()
    existing = request_store.get_request(req_id)
    if not existing:
        abort_json(404, 'not_found', 'Solicitud no encontrada')
    if existing['status'] != 'pending':
        abort_json(409, 'invalid_state', 'La solicitud ya fue procesada')
    actor = g.identity['user']
    if not app.config.get('ALLOW_SELF_APPROVAL') and existing['requested_by'] == actor:
        audit('REQUEST_APPROVE_DENIED', f'requests/{req_id}', {'reason': 'self_approval_blocked'}, success=False)
        abort_json(403, 'self_approval_forbidden', 'El solicitante no puede aprobar su propia solicitud')
    note = str(_json_body().get('note') or '').strip()[:240]
    updated = request_store.review(req_id, 'approved', actor, note)
    if not updated:
        abort_json(409, 'invalid_state', 'No se pudo aprobar la solicitud')
    audit('REQUEST_APPROVE', f'requests/{req_id}', {'fqdn': updated['fqdn'], 'requested_by': updated['requested_by']})
    return jsonify({'ok': True, 'request': updated})


@bp.route('/api/requests/<int:req_id>/reject', methods=['POST'])
@require_auth('requests:approve')
def api_requests_reject(req_id: int):
    _verify_origin_and_csrf()
    existing = request_store.get_request(req_id)
    if not existing:
        abort_json(404, 'not_found', 'Solicitud no encontrada')
    if existing['status'] != 'pending':
        abort_json(409, 'invalid_state', 'La solicitud ya fue procesada')
    note = str(_json_body().get('note') or '').strip()[:240]
    if not note:
        abort_json(400, 'bad_request', 'Debe indicar el motivo del rechazo (note)')
    updated = request_store.review(req_id, 'rejected', g.identity['user'], note)
    if not updated:
        abort_json(409, 'invalid_state', 'No se pudo rechazar la solicitud')
    audit('REQUEST_REJECT', f'requests/{req_id}', {'fqdn': updated['fqdn'], 'note': note})
    return jsonify({'ok': True, 'request': updated})


app.register_blueprint(bp)


if __name__ == '__main__':
    # Solo para desarrollo local; en producción se usa gunicorn.
    if Config.APP_ENV == 'production':
        raise SystemExit('Usar gunicorn en producción: ver Dockerfile (app:app)')
    app.run(host=Config.APP_HOST, port=Config.APP_PORT, debug=False)
