import importlib
import os
import sys
import tempfile
import unittest
from pathlib import Path

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID
import datetime


def _write_test_root_ca(path: Path) -> None:
    key = ec.generate_private_key(ec.SECP256R1())
    subject = issuer = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, 'GAMEA Test Root')])
    now = datetime.datetime.now(datetime.timezone.utc)
    cert = (
        x509.CertificateBuilder()
        .subject_name(subject)
        .issuer_name(issuer)
        .public_key(key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - datetime.timedelta(days=1))
        .not_valid_after(now + datetime.timedelta(days=30))
        .sign(key, hashes.SHA256())
    )
    path.write_bytes(cert.public_bytes(serialization.Encoding.PEM))


class AdminV3Tests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.tmpdir = tempfile.TemporaryDirectory()
        base = Path(cls.tmpdir.name)
        cls.root_ca = base / 'root_ca.crt'
        _write_test_root_ca(cls.root_ca)

        os.environ['APP_ENV'] = 'testing'
        os.environ['CA_ROOT_CERT'] = str(cls.root_ca)
        os.environ['PORTAL_URL'] = 'https://ssl.ca.elalto.gob.bo'
        os.environ['AUDIT_LOG_FILE'] = str(base / 'audit.log')
        os.environ['HOSTS_INVENTORY_FILE'] = str(base / 'hosts.json')
        os.environ['HOSTS_DEFAULT_FILE'] = str(
            Path(__file__).resolve().parents[1] / 'hosts-inventario.default.json'
        )
        os.environ['REQUESTS_DB_FILE'] = str(base / 'requests.db')
        os.environ['CSRF_SECRET_FILE'] = str(base / '.csrf_key')
        os.environ['ENABLE_WRITE_ACTIONS'] = 'true'
        os.environ['ALLOW_SELF_APPROVAL'] = 'false'
        os.environ['RATE_LIMIT_PER_MINUTE'] = '1000'

        app_dir = str(Path(__file__).resolve().parents[1])
        if app_dir not in sys.path:
            sys.path.insert(0, app_dir)
        # test_app imports the module at collection time with write actions disabled;
        # force a fresh import so this class sees its own environment.
        sys.modules.pop('app', None)
        cls.mod = importlib.import_module('app')
        cls.client = cls.mod.app.test_client()

    @classmethod
    def tearDownClass(cls) -> None:
        sys.modules.pop('app', None)
        cls.tmpdir.cleanup()

    def _headers(self, user: str, groups: str, csrf: str = '', origin: str = 'https://ssl.ca.elalto.gob.bo'):
        h = {
            'Remote-User': user,
            'Remote-Groups': groups,
            'Remote-Name': user,
            'Remote-Email': f'{user}@elalto.gob.bo',
        }
        if origin:
            h['Origin'] = origin
        if csrf:
            h['X-CSRF-Token'] = csrf
        return h

    def _csrf_for(self, user: str, groups: str) -> str:
        res = self.client.get('/admin/api/me', headers=self._headers(user, groups, origin=''))
        self.assertEqual(res.status_code, 200)
        data = res.get_json()
        self.assertTrue(data['write_enabled'])
        return data['csrf_token']

    def test_auth_and_read_only_inventory(self):
        self.assertEqual(self.client.get('/admin/api/requests').status_code, 401)
        self.assertEqual(
            self.client.get('/admin/api/requests', headers=self._headers('u1', 'unknown')).status_code,
            403,
        )
        res = self.client.post('/admin/api/inventory', headers=self._headers('cponce', 'pki-admins'))
        self.assertEqual(res.status_code, 405)

    def test_csrf_and_origin_guards(self):
        csrf = self._csrf_for('op1', 'pki-operators')
        body = {
            'fqdn': 'app1.elalto.gob.bo',
            'server_ip': '172.16.100.50',
            'service_type': 'nginx',
            'validity_days': 30,
            'owner_name': 'Operador',
            'owner_unit': 'TI',
            'justification': 'Prueba HTTPS',
        }
        r_no_origin = self.client.post('/admin/api/requests', json=body, headers=self._headers('op1', 'pki-operators', csrf=csrf, origin=''))
        self.assertEqual(r_no_origin.status_code, 403)

        r_bad_origin = self.client.post('/admin/api/requests', json=body, headers=self._headers('op1', 'pki-operators', csrf=csrf, origin='https://evil.example'))
        self.assertEqual(r_bad_origin.status_code, 403)

        r_no_csrf = self.client.post('/admin/api/requests', json=body, headers=self._headers('op1', 'pki-operators', csrf=''))
        self.assertEqual(r_no_csrf.status_code, 403)

    def test_request_lifecycle_rbac_and_separation_of_duties(self):
        op_csrf = self._csrf_for('op1', 'pki-operators')
        adm_csrf = self._csrf_for('cponce', 'pki-admins')
        aud_csrf = self._csrf_for('aud1', 'pki-auditors')

        # Auditor cannot create
        r_aud = self.client.post('/admin/api/requests', json={
            'fqdn': 'app2.elalto.gob.bo', 'server_ip': '172.16.100.51', 'service_type': 'nginx',
            'validity_days': 30, 'owner_name': 'A', 'owner_unit': 'TI', 'justification': 'Test',
        }, headers=self._headers('aud1', 'pki-auditors', csrf=aud_csrf))
        self.assertEqual(r_aud.status_code, 403)

        # Invalid domain rejected
        r_bad_dom = self.client.post('/admin/api/requests', json={
            'fqdn': 'evil.com', 'server_ip': '172.16.100.51', 'service_type': 'nginx',
            'validity_days': 30, 'owner_name': 'Op', 'owner_unit': 'TI', 'justification': 'Test',
        }, headers=self._headers('op1', 'pki-operators', csrf=op_csrf))
        self.assertEqual(r_bad_dom.status_code, 400)

        # Operator creates request
        r_create = self.client.post('/admin/api/requests', json={
            'fqdn': 'portal2.gamea.gob.bo', 'sans': ['www.portal2.gamea.gob.bo'],
            'server_ip': '172.16.100.55', 'service_type': 'apache', 'validity_days': 30,
            'owner_name': 'Op Uno', 'owner_unit': 'Sistemas', 'justification': 'Nuevo servicio',
        }, headers=self._headers('op1', 'pki-operators', csrf=op_csrf))
        self.assertEqual(r_create.status_code, 201)
        req_id = r_create.get_json()['request']['id']

        # Operator cannot approve
        r_op_app = self.client.post(f'/admin/api/requests/{req_id}/approve', json={}, headers=self._headers('op1', 'pki-operators', csrf=op_csrf))
        self.assertEqual(r_op_app.status_code, 403)

        # Admin approves operator's request
        r_app = self.client.post(f'/admin/api/requests/{req_id}/approve', json={'note': 'OK'}, headers=self._headers('cponce', 'pki-admins', csrf=adm_csrf))
        self.assertEqual(r_app.status_code, 200)
        approved = r_app.get_json()['request']
        self.assertEqual(approved['status'], 'approved')
        self.assertIn('step ca certificate portal2.gamea.gob.bo', approved['cli_command'])

        # Admin cannot self-approve own request
        r_self = self.client.post('/admin/api/requests', json={
            'fqdn': 'self.elalto.gob.bo', 'server_ip': '172.16.100.60', 'service_type': 'nginx',
            'validity_days': 30, 'owner_name': 'Admin', 'owner_unit': 'TI', 'justification': 'Self',
        }, headers=self._headers('cponce', 'pki-admins', csrf=adm_csrf))
        self.assertEqual(r_self.status_code, 201)
        self_id = r_self.get_json()['request']['id']
        r_self_app = self.client.post(f'/admin/api/requests/{self_id}/approve', json={}, headers=self._headers('cponce', 'pki-admins', csrf=adm_csrf))
        self.assertEqual(r_self_app.status_code, 403)

    def test_hosts_inventory_crud(self):
        adm_csrf = self._csrf_for('cponce', 'pki-admins')
        aud_csrf = self._csrf_for('aud1', 'pki-auditors')

        r_list = self.client.get('/admin/api/hosts', headers=self._headers('aud1', 'pki-auditors'))
        self.assertEqual(r_list.status_code, 200)
        self.assertGreaterEqual(r_list.get_json()['total'], 2)

        r_aud_w = self.client.post('/admin/api/hosts', json={
            'id': 'web-01', 'fqdn': 'web01.elalto.gob.bo', 'ip': '172.16.100.80',
            'so': 'linux', 'servicio': 'nginx', 'puerto': 443,
        }, headers=self._headers('aud1', 'pki-auditors', csrf=aud_csrf))
        self.assertEqual(r_aud_w.status_code, 403)

        r_add = self.client.post('/admin/api/hosts', json={
            'id': 'web-01', 'fqdn': 'web01.elalto.gob.bo', 'ip': '172.16.100.80',
            'so': 'linux', 'servicio': 'nginx', 'puerto': 443,
            'responsable': 'Redes', 'unidad': 'TI', 'entorno': 'staging',
        }, headers=self._headers('cponce', 'pki-admins', csrf=adm_csrf))
        self.assertEqual(r_add.status_code, 201)

        r_del = self.client.delete('/admin/api/hosts/web-01', headers=self._headers('cponce', 'pki-admins', csrf=adm_csrf))
        self.assertEqual(r_del.status_code, 200)


if __name__ == '__main__':
    unittest.main(verbosity=2)
