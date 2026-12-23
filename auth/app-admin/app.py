#!/usr/bin/env python3
"""
Panel administrativo GAMEA PKI — v2 (solo lectura enriquecida).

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
- Todos los métodos distintos de GET/HEAD/OPTIONS siguen respondiendo 405.
- Se sirve con gunicorn (no usar app.run / `flask run` en producción).
"""

import csv
import hashlib
import io
import json
import logging
import os
import secrets
import threading
import time
from datetime import datetime, timezone
from functools import wraps
from typing import Dict, Iterator, List, Optional, Tuple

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


# RBAC v2 (solo lectura). Los grupos llegan en Remote-Groups desde Authelia.
RBAC: Dict[str, set] = {
    'pki-admins': {
        'ca:read', 'provisioners:read', 'audit:read', 'inventory:read', 'system:read',
    },
    'pki-operators': {
        'ca:read', 'audit:read', 'inventory:read', 'system:read',
    },
    'pki-auditors': {
        'ca:read', 'audit:read', 'inventory:read', 'system:read',
    },
}
ALL_PERMISSIONS = (
    'ca:read', 'provisioners:read', 'audit:read', 'inventory:read', 'system:read',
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


def _load_inventory_meta() -> Dict:
    path = app.config['INVENTORY_META_FILE']
    try:
        with open(path, 'r', encoding='utf-8') as fh:
            data = json.load(fh)
        return data if isinstance(data, dict) else {}
    except FileNotFoundError:
        return {}
    except (OSError, json.JSONDecodeError) as exc:
        logger.warning('Metadatos de inventario no legibles: %s', exc.__class__.__name__)
        return {}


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

    days_left = int((not_after - now).total_seconds() // 86400)
    is_revoked = serial in revoked
    if is_revoked:
        status = 'revoked'
        severity = 'critical'
    elif not_after <= now:
        status = 'expired'
        severity = 'critical'
    elif days_left <= 7:
        status = 'expiring'
        severity = 'critical'
    elif days_left <= 30:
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


def _inventory_summary(items: List[Dict]) -> Dict:
    summary = {'total': len(items), 'active': 0, 'expiring': 0, 'revoked': 0, 'expired': 0}
    for item in items:
        status = item.get('status')
        if status in summary:
            summary[status] += 1
    return summary


def _inventory_alerts(items: List[Dict], limit: int = 20) -> List[Dict]:
    """Primero lo accionable (por vencer); luego vencidos, del más reciente al más antiguo.

    Espera `items` ordenados por `not_after` ascendente, como los entrega
    `_inventory_items`.
    """
    expiring = [item for item in items if item['status'] == 'expiring']
    expired = [item for item in reversed(items) if item['status'] == 'expired']
    fields = ('serial', 'cn', 'not_after', 'days_left', 'status', 'severity')
    return [{field: item[field] for field in fields} for item in (expiring + expired)[:limit]]


def _filter_inventory(items: List[Dict], q: str, status: str) -> List[Dict]:
    q_norm = (q or '').strip().lower()
    status_norm = (status or '').strip().lower()
    filtered = []
    for item in items:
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
    inventory_error = None
    if db_client.configured:
        try:
            items, parse_errors = _inventory_items()
            inventory_summary = _inventory_summary(items)
            inventory_summary['parse_errors'] = parse_errors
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
    if status and status not in ('active', 'expiring', 'revoked', 'expired'):
        abort_json(400, 'bad_request', 'status inválido')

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
    filtered = _filter_inventory(items, q, status)
    total = len(filtered)
    page = filtered[offset:offset + limit]
    audit('INVENTORY_READ', 'inventory', {
        'returned': len(page),
        'total': total,
        'filters': {'q': q or None, 'status': status or None},
    })
    return jsonify({
        'ok': True,
        'items': page,
        'total': total,
        'limit': limit,
        'offset': offset,
        'summary': summary,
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


app.register_blueprint(bp)


if __name__ == '__main__':
    # Solo para desarrollo local; en producción se usa gunicorn.
    if Config.APP_ENV == 'production':
        raise SystemExit('Usar gunicorn en producción: ver Dockerfile (app:app)')
    app.run(host=Config.APP_HOST, port=Config.APP_PORT, debug=False)
