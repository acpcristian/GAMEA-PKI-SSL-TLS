"""Pruebas aisladas del panel: sin red, sin PostgreSQL y sin CA real."""

import csv
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest import mock

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID

NOW = datetime.now(timezone.utc)
KEY = ec.generate_private_key(ec.SECP256R1())


def make_cert(cn, days):
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, cn)])
    return (
        x509.CertificateBuilder()
        .subject_name(name)
        .issuer_name(name)
        .public_key(KEY.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(NOW - timedelta(days=400))
        .not_valid_after(NOW + timedelta(days=days, hours=1))
        .sign(KEY, hashes.SHA256())
    )


TMP = tempfile.TemporaryDirectory()
ROOT = make_cert('Raiz de prueba', 3650)
ROOT_PATH = Path(TMP.name, 'root.crt')
ROOT_PATH.write_bytes(ROOT.public_bytes(serialization.Encoding.PEM))
os.environ.update(
    CA_ROOT_CERT=str(ROOT_PATH),
    AUDIT_LOG_FILE=str(Path(TMP.name, 'audit.log')),
    MONITOR_STATE_DIR=TMP.name,
    INVENTORY_META_FILE=str(Path(TMP.name, 'meta.json')),
    RATE_LIMIT_PER_MINUTE='10000',
)
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import app as panel  # noqa: E402

HEADERS = {'Remote-User': 'prueba', 'Remote-Groups': 'pki-admins'}


class FakeDb:
    configured = True

    def __init__(self, certs, revoked=(), revoked_error=None):
        self.rows = [
            (str(c.serial_number).encode(), c.public_bytes(serialization.Encoding.DER), None)
            for c in certs
        ]
        self.revoked = [(str(c.serial_number),) for c in revoked]
        self.revoked_error = revoked_error

    def ping(self):
        return True, None

    def query(self, sql, params=None):
        if 'revoked_x509_certs' in sql:
            if self.revoked_error:
                raise self.revoked_error
            return self.revoked
        return self.rows


class PanelTest(unittest.TestCase):
    def setUp(self):
        self.client = panel.app.test_client()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.audit_path = Path(tmp.name, 'audit.log')
        self.use_audit(1_000_000, 5)
        ca = {'/health': {'status': 'ok'}, '/1.0/version': {'version': 'x'}}
        self.patch('_ca_json', lambda path: (ca[path], None))
        self.patch('_check_http', lambda url, verify=None: {'ok': True, 'status_code': 200})

    def patch(self, name, value):
        patcher = mock.patch.object(panel, name, value)
        patcher.start()
        self.addCleanup(patcher.stop)

    def use_audit(self, max_bytes, backups):
        self.patch('audit_store', panel.AuditLog(str(self.audit_path), max_bytes, backups))

    def use_meta(self, data):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        path = Path(tmp.name, 'cert-meta.json')
        path.write_text(json.dumps(data, ensure_ascii=False), encoding='utf-8')
        patcher = mock.patch.dict(panel.app.config, {'INVENTORY_META_FILE': str(path)})
        patcher.start()
        self.addCleanup(patcher.stop)

    def get(self, path):
        return self.client.get('/admin' + path, headers=HEADERS)

    # --- Huella de la raíz -------------------------------------------------

    def test_huella_es_la_del_certificado_der(self):
        info = self.get('/api/root-ca').get_json()
        self.assertEqual(info['fingerprint_sha256'], ROOT.fingerprint(hashes.SHA256()).hex())
        self.assertNotIn('sha256', info)

    def test_huella_coincide_con_openssl(self):
        try:
            out = subprocess.run(
                ['openssl', 'x509', '-in', str(ROOT_PATH), '-noout', '-fingerprint', '-sha256'],
                capture_output=True, text=True, check=True,
            ).stdout
        except FileNotFoundError:
            self.skipTest('openssl no disponible')
        expected = out.strip().split('=')[1].replace(':', '').lower()
        self.assertEqual(self.get('/api/root-ca').get_json()['fingerprint_sha256'], expected)

    # --- Revocados ---------------------------------------------------------

    def test_revocado_se_muestra_revocado(self):
        cert = make_cert('revocado', 100)
        self.patch('db_client', FakeDb([cert], revoked=[cert]))
        self.assertEqual(self.get('/api/inventory').get_json()['items'][0]['status'], 'revoked')

    def test_falla_cerrado_si_no_hay_lista_de_revocados(self):
        cert = make_cert('revocado', 100)
        self.patch('db_client', FakeDb([cert], [cert], RuntimeError('sin permiso')))
        resp = self.get('/api/inventory')
        self.assertEqual(resp.status_code, 503)
        self.assertEqual(resp.get_json()['error'], 'revocation_data_unavailable')
        self.assertNotIn('items', resp.get_json())

        health = self.get('/api/system/health').get_json()
        self.assertEqual(health['status'], 'degraded')
        self.assertEqual(health['degraded_by'], ['inventory'])
        self.assertEqual(health['inventory']['error'], 'revocation_data_unavailable')
        self.assertIsNone(health['inventory']['summary'])

    # --- Clasificación de prueba/diagnóstico --------------------------------

    def test_meta_por_defecto_marca_historicos_de_prueba(self):
        path = Path(panel.DEFAULT_INVENTORY_META_FILE)
        data = json.loads(path.read_text(encoding='utf-8'))
        self.assertEqual(len(data), 33)
        self.assertTrue(all(
            entry.get('classification') == 'test' for entry in data.values()
        ))
        self.assertIn('249008106078714307632562172766241517077', data)
        self.assertNotIn('298036346518290325296776895091163522316', data)

    def test_override_local_se_fusiona_con_meta_por_defecto(self):
        serial = '249008106078714307632562172766241517077'
        self.use_meta({serial: {'server': 'servidor-prueba'}})
        meta = panel._load_inventory_meta()
        self.assertEqual(meta[serial]['classification'], 'test')
        self.assertEqual(meta[serial]['server'], 'servidor-prueba')

    def test_clasificacion_explicita(self):
        self.assertEqual(panel._inventory_classification({}), 'production')
        self.assertEqual(panel._inventory_classification({'classification': 'production'}), 'production')
        self.assertEqual(panel._inventory_classification({'classification': 'test'}), 'test')
        self.assertEqual(panel._inventory_classification({'classification': 'diagnostic'}), 'test')
        self.assertEqual(panel._inventory_classification({'test': True}), 'test')

    def test_prueba_excluida_de_alertas_resumen_e_inventario(self):
        prod = make_cert('ssl.ca.elalto.gob.bo', 12)
        test_exp = make_cert('test-default.elalto.gob.bo', 3)
        test_expired = make_cert('step', -5)
        self.patch('db_client', FakeDb([prod, test_exp, test_expired]))
        self.use_meta({
            str(test_exp.serial_number): {'classification': 'test'},
            'step': {'classification': 'diagnostic'},
        })

        health = self.get('/api/system/health').get_json()
        inv = health['inventory']
        self.assertEqual(inv['summary'], {
            'total': 1, 'active': 0, 'expiring': 1, 'revoked': 0, 'expired': 0,
            'parse_errors': 0,
        })
        self.assertEqual(inv['excluded_test'], 2)
        self.assertEqual([a['cn'] for a in inv['alerts']], ['ssl.ca.elalto.gob.bo'])
        self.assertEqual(health['status'], 'ok')

        data = self.get('/api/inventory').get_json()
        self.assertEqual(data['classification'], 'production')
        self.assertEqual(data['total'], 1)
        self.assertEqual(data['excluded_test'], 2)
        self.assertEqual([i['cn'] for i in data['items']], ['ssl.ca.elalto.gob.bo'])
        self.assertEqual(data['items'][0]['classification'], 'production')
        self.assertEqual(data['summary']['total'], 1)

        tests = self.get('/api/inventory?classification=test').get_json()
        self.assertEqual(tests['classification'], 'test')
        self.assertEqual(tests['total'], 2)
        self.assertEqual({i['classification'] for i in tests['items']}, {'test'})
        self.assertEqual(tests['summary']['total'], 1)

        all_items = self.get('/api/inventory?classification=all').get_json()
        self.assertEqual(all_items['total'], 3)
        self.assertEqual(
            self.get('/api/inventory?classification=otro').status_code, 400
        )

    # --- Estado general y alertas -------------------------------------------

    def test_vencidos_historicos_no_degradan(self):
        self.patch('db_client', FakeDb([make_cert('viejo', -200), make_cert('activo', 100)]))
        health = self.get('/api/system/health').get_json()
        self.assertEqual(health['status'], 'ok')
        self.assertEqual(health['inventory']['summary']['expired'], 1)
        self.assertEqual(health['inventory']['alerts'][0]['cn'], 'viejo')

    def test_fallo_real_si_degrada(self):
        self.patch('db_client', FakeDb([]))
        self.patch('_check_http', lambda url, verify=None: {'ok': False, 'error': 'SSLError'})
        health = self.get('/api/system/health').get_json()
        self.assertEqual(health['status'], 'degraded')
        self.assertEqual(health['degraded_by'], ['portal_https'])

    def test_por_vencer_va_antes_que_los_vencidos(self):
        certs = [make_cert(f'viejo-{i}', -i) for i in range(1, 31)]
        certs += [make_cert('vence-12', 12), make_cert('vence-3', 3)]
        self.patch('db_client', FakeDb(certs))
        alerts = self.get('/api/system/health').get_json()['inventory']['alerts']
        self.assertEqual(len(alerts), 20)
        self.assertEqual([a['cn'] for a in alerts[:3]], ['vence-3', 'vence-12', 'viejo-1'])

    def test_umbral_15_dias_y_critico_7_dias(self):
        certs = [
            make_cert('nuevo-30', 30),
            make_cert('activo-16', 16),
            make_cert('aviso-15', 15),
            make_cert('aviso-8', 8),
            make_cert('critico-7', 7),
        ]
        self.patch('db_client', FakeDb(certs))
        health = self.get('/api/system/health').get_json()
        inv = health['inventory']
        self.assertEqual(inv['thresholds'], {'expiring_days': 15, 'critical_days': 7})
        self.assertEqual(inv['summary']['active'], 2)
        self.assertEqual(inv['summary']['expiring'], 3)
        self.assertEqual([a['cn'] for a in inv['alerts']], ['critico-7', 'aviso-8', 'aviso-15'])
        self.assertEqual(
            [(a['cn'], a['severity']) for a in inv['alerts']],
            [('critico-7', 'critical'), ('aviso-8', 'warning'), ('aviso-15', 'warning')],
        )
        items = {item['cn']: item for item in self.get('/api/inventory').get_json()['items']}
        self.assertEqual(items['nuevo-30']['status'], 'active')
        self.assertEqual(items['activo-16']['status'], 'active')
        self.assertEqual(items['aviso-15']['status'], 'expiring')
        self.assertEqual(items['aviso-15']['severity'], 'warning')
        self.assertEqual(items['critico-7']['severity'], 'critical')
        self.assertEqual(
            self.get('/api/inventory').get_json()['thresholds'],
            {'expiring_days': 15, 'critical_days': 7},
        )

    # --- Auditoría -----------------------------------------------------------

    def fill(self, count):
        for i in range(count):
            panel.audit_store.write({
                'timestamp': f'2026-01-01T00:00:{i:02d}Z', 'action': 'PRUEBA',
                'user': 'ñandú', 'success': True, 'details': {'n': i},
            })

    def test_consulta_incluye_archivos_rotados(self):
        self.use_audit(400, 10)
        self.fill(12)
        self.assertTrue(Path(f'{self.audit_path}.2').exists())
        data = self.get('/api/audit?action=PRUEBA&limit=5&offset=4').get_json()
        self.assertEqual(data['total'], 12)
        self.assertEqual([e['details']['n'] for e in data['entries']], [7, 6, 5, 4, 3])

    def test_retencion_acotada_y_tamano_en_bytes(self):
        self.use_audit(400, 3)
        self.fill(40)
        files = sorted(self.audit_path.parent.iterdir())
        self.assertEqual(
            [f.name for f in files], ['audit.log', 'audit.log.1', 'audit.log.2', 'audit.log.3'])
        self.assertTrue(all(f.stat().st_size <= 400 for f in files))
        kept = [e['details']['n'] for e in panel.audit_store.iter_entries()]
        self.assertEqual(kept, list(range(39, 39 - len(kept), -1)))

    def test_lineas_danadas_se_omiten(self):
        self.audit_path.write_bytes(b'{"action":"A"}\n\xff\xfe\n{roto\n[1]\n{"action":"B"}\n')
        self.assertEqual([e['action'] for e in panel.audit_store.iter_entries()], ['B', 'A'])

    def test_exportacion_incluye_rotados(self):
        self.use_audit(400, 20)
        self.fill(12)
        # Windows no permite rotar archivos abiertos; Linux (producción) sí.
        self.use_audit(1_000_000, 20)
        exported = json.loads(self.get('/api/audit/export?format=json&action=PRUEBA').data)
        self.assertEqual([e['details']['n'] for e in exported], list(range(11, -1, -1)))
        text = self.get('/api/audit/export?format=csv&action=PRUEBA').data.decode('utf-8')
        rows = list(csv.DictReader(io.StringIO(text, newline='')))
        self.assertEqual(len(rows), 12)
        self.assertEqual(rows[0]['user'], 'ñandú')
        logged = [e for e in panel.audit_store.iter_entries() if e['action'] == 'AUDIT_EXPORT']
        self.assertEqual([e['details']['count'] for e in logged], [12, 12])

    def test_exportacion_vacia_es_json_valido(self):
        resp = self.get('/api/audit/export?format=json&action=NO_EXISTE')
        self.assertEqual(json.loads(resp.data), [])

    def test_filtro_de_exito(self):
        panel.audit_store.write({'action': 'X', 'success': False})
        panel.audit_store.write({'action': 'X', 'success': True})
        data = self.get('/api/audit?action=X&success=false').get_json()
        self.assertEqual([e['success'] for e in data['entries']], [False])

    def test_dashboard_se_renderiza(self):
        html = self.get('/').data.decode('utf-8')
        self.assertIn('function groupByDomain', html)
        self.assertIn('function renderInventoryGroup', html)
        self.assertIn('group-detail', html)
        self.assertIn('emisiones', html)
        self.assertIn('Por vencer en 15 días o menos', html)
        self.assertIn('var EXPIRY_WINDOW_DAYS = 15;', html)

    def test_dashboard_compatible_con_csp(self):
        """La CSP solo admite bloques con nonce: nada en línea ni de otros sitios."""
        resp = self.get('/')
        html = resp.data.decode('utf-8')
        nonce = re.search(r"script-src 'nonce-([^']+)'", resp.headers['Content-Security-Policy']).group(1)
        self.assertEqual(re.findall(r'<(?:style|script)[^>]*>', html),
                         [f'<style nonce="{nonce}">', f'<script nonce="{nonce}">'])
        self.assertIsNone(re.search(r'<[^>]*\s(?:style|on\w+)=|https?://', html))
        self.assertNotIn('innerHTML', html)


if __name__ == '__main__':
    unittest.main()
