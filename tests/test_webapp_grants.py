"""Verify migration ACL contracts on the labelled disposable database only."""
import json
import os
from pathlib import Path
import subprocess
import unittest


ROOT = Path(__file__).resolve().parents[1]
CONTAINER = os.environ.get('STRUCTS_INTEGRATION_PG', 'structs-v022-pg')
CHANGES = {
    'address-permission': 'role-structs-webapp-20261030-address-permission',
    'device-metadata': 'role-structs-webapp-20261030-device-metadata',
    'work': 'role-structs-webapp-20261030-work',
    'production': 'v024-webapp-reads',
}


class WebappGrantCompatibilityTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        inspect = subprocess.run(['docker', 'inspect', CONTAINER], check=True, capture_output=True, text=True)
        labels = json.loads(inspect.stdout)[0]['Config']['Labels'] or {}
        if labels.get('structs.task') != 'v022-integration':
            raise RuntimeError('This test requires the labelled disposable integration database')

    def verify(self, change, superuser=False, setup='', expected=True):
        source = (ROOT / 'verify' / (CHANGES[change] + '.sql')).read_text()
        # All role attributes/ACL mutations are transactional and rolled back,
        # including when a negative verification makes psql exit early.
        source = source.replace('BEGIN;', 'BEGIN;\nALTER ROLE structs_webapp ' +
            ('SUPERUSER' if superuser else 'NOSUPERUSER') + ';\n' + setup, 1)
        result = subprocess.run(['docker', 'exec', '-i', '--user', 'structs', CONTAINER,
            'psql', '-X', '-h', '/var/run/postgresql', '-v', 'ON_ERROR_STOP=1', '-d', 'structs'], input=source,
            capture_output=True, text=True)
        if expected:
            self.assertEqual(result.returncode, 0, result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0, 'Unexpectedly accepted an incorrect grant')
            self.assertIn('ERROR:', result.stderr)

    def test_deployed_grants_pass_with_legacy_and_restricted_service_roles(self):
        for superuser in (False, True):
            for change in CHANGES:
                with self.subTest(superuser=superuser, change=change):
                    self.verify(change, superuser)

    def test_explicit_write_grants_remain_rejected(self):
        cases = [('address-permission', 'UPDATE', 'structs.permission'),
                 ('device-metadata', 'DELETE', 'structs.player_address_meta'),
                 ('device-metadata', 'INSERT', 'structs.player_address_activity'),
                 ('device-metadata', 'UPDATE', 'view.address_inventory'),
                 ('work', 'INSERT', 'view.work'), ('work', 'UPDATE', 'structs.api_work'),
                 ('production', 'UPDATE', 'view.grid'),
                 ('production', 'DELETE', 'view.struct_attribute_effective'),
                 ('production', 'UPDATE', 'structs.production_slot')]
        for superuser in (False, True):
            for change, privilege, relation in cases:
                for grantee in ('structs_webapp', 'PUBLIC'):
                    with self.subTest(superuser=superuser, change=change, relation=relation, grantee=grantee):
                        self.verify(change, superuser, f'GRANT {privilege} ON {relation} TO {grantee};', False)

    def test_legacy_superuser_cannot_hide_missing_explicit_read_grants(self):
        for change, relation in [('address-permission', 'structs.permission'),
                                 ('device-metadata', 'structs.player_address_activity'), ('work', 'view.work'),
                                 ('production', 'view.grid'), ('production', 'view.struct_attribute_effective')]:
            with self.subTest(change=change):
                self.verify(change, True, f'REVOKE SELECT ON {relation} FROM structs_webapp;', False)

    def test_production_slot_only_exposes_the_binding(self):
        for column in ('player_id', 'kind', 'struct_id'):
            with self.subTest(column=column):
                self.verify('production', True,
                    f'REVOKE SELECT ({column}) ON structs.production_slot FROM structs_webapp;', False)
        for privilege in ('SELECT', 'SELECT (challenge)', 'UPDATE (progress)'):
            for grantee in ('structs_webapp', 'PUBLIC'):
                with self.subTest(privilege=privilege, grantee=grantee):
                    self.verify('production', True,
                        f'GRANT {privilege} ON structs.production_slot TO {grantee};', False)

    def test_restricted_role_cannot_inherit_write_access(self):
        self.verify('address-permission', False,
            'CREATE ROLE webapp_grant_test_group; GRANT UPDATE ON structs.permission TO webapp_grant_test_group; '
            'GRANT webapp_grant_test_group TO structs_webapp;', False)


if __name__ == '__main__':
    unittest.main()
