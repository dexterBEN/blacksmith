"""Configuration checks using synthetic temporary .env values; never read backend/.env.

Run: python3 -m unittest discover -s backend/tests/tooling -v
Compose model checks need the Docker Compose CLI, but do not contact its daemon.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


BACKEND = Path(__file__).resolve().parents[2]
REPO = BACKEND.parent
REQUIRED = {
    'POSTGRES_USER': 'tooling_test',
    'POSTGRES_PASSWORD': 'synthetic$only;with space',
    'POSTGRES_DB': 'tooling_test',
    'PGADMIN_DEFAULT_EMAIL': 'tooling@example.test',
    'PGADMIN_DEFAULT_PASSWORD': 'synthetic_pgadmin_only',
    'ConnectionStrings__BlacksmithDb': 'Host=db;Database=tooling_test;Username=tooling_test;Password="synthetic$only;with space"',
}


def clean_environment():
    return {k: v for k, v in os.environ.items() if not k.startswith(
        ('COMPOSE_', 'POSTGRES_', 'PGADMIN_', 'ConnectionStrings__',
         'BlacksmithDeployment__', 'GOOGLE_', 'BLACKSMITH_ADC_'))}


class ComposeFixture:
    """An independent config tree: production .env and Docker volumes are never used."""
    def __init__(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='blacksmith-config-test-')
        self.root = Path(self.temporary.name)
        shutil.copyfile(BACKEND / 'docker-compose.yml', self.root / 'docker-compose.yml')
        (self.root / '.devcontainer').mkdir()
        shutil.copyfile(BACKEND / '.devcontainer/docker-compose.cloud.yml',
                        self.root / '.devcontainer/docker-compose.cloud.yml')
        self.values = dict(REQUIRED)
        # An old private cloud flag must not accidentally enable the local service.
        self.values['BlacksmithDeployment__Enabled'] = 'true'
        self.write_env()

    def write_env(self):
        # Compose single quoting preserves literal dollars and spaces, without shell execution.
        content = ''.join(f"{key}='{value}'\n" for key, value in self.values.items())
        (self.root / '.env').write_text(content)
        (self.root / '.env').chmod(0o600)

    def command(self, *args, cloud=False, project=None):
        command = ['docker', 'compose', '--project-directory', str(self.root),
                   '-f', str(self.root / 'docker-compose.yml')]
        if cloud:
            command += ['-f', str(self.root / '.devcontainer/docker-compose.cloud.yml')]
        if project:
            command += ['-p', project]
        return command + ['--profile', 'devcontainer', *args]

    def run(self, *args, cloud=False, project=None, timeout=20, env=None):
        return subprocess.run(self.command(*args, cloud=cloud, project=project),
                              cwd=self.root, env=env or clean_environment(),
                              capture_output=True, text=True, timeout=timeout)

    def model(self, **kwargs):
        result = self.run('config', '--format', 'json', **kwargs)
        if result.returncode:
            raise AssertionError('Synthetic Compose configuration failed to resolve.')
        return json.loads(result.stdout)

    def cleanup(self):
        self.temporary.cleanup()


class PreparationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='blacksmith prep with spaces ')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / 'scripts').mkdir()
        self.script = self.root / 'scripts/install_dependencies.sh'
        shutil.copyfile(BACKEND / 'scripts/install_dependencies.sh', self.script)
        self.log = self.root / 'calls.jsonl'
        self.env = dict(os.environ, PATH=str(self.root), CALLS=str(self.log))
        self.env.pop('FAIL_TOOL', None)
        self.env.pop('FAIL_SOLUTION', None)

    def fake_dotnet(self):
        command = self.root / 'dotnet'
        command.write_text('''#!/usr/bin/python3
import json, os, sys
with open(os.environ['CALLS'], 'a') as f:
    f.write(json.dumps([os.getcwd(), sys.argv[1:]]) + '\\n')
if sys.argv[1:3] == ['tool', 'restore']:
    sys.exit(int(os.environ.get('FAIL_TOOL', '0')))
sys.exit(int(os.environ.get('FAIL_SOLUTION', '0')))
''')
        command.chmod(0o700)
        # dirname is used by the shell script after its dependency preflight.
        (self.root / 'dirname').symlink_to(shutil.which('dirname'))

    def run_script(self, *args):
        return subprocess.run(['/bin/bash', str(self.script), *args], cwd='/tmp',
                              env=self.env, capture_output=True, text=True, timeout=10)

    def calls(self):
        return [json.loads(line) for line in self.log.read_text().splitlines()]

    def test_help_needs_no_sdk_or_cloud(self):
        self.assertEqual(self.run_script('--help').returncode, 0)
        self.assertFalse(self.log.exists())

    def test_invalid_arguments_do_not_prepare(self):
        self.assertEqual(self.run_script('--unexpected').returncode, 2)
        self.assertFalse(self.log.exists())

    def test_missing_sdk_fails_clearly(self):
        result = self.run_script()
        self.assertEqual(result.returncode, 1)
        self.assertIn('.NET SDK 8 is required', result.stderr)

    def test_restores_tools_before_solution_from_backend_directory(self):
        self.fake_dotnet()
        self.assertEqual(self.run_script().returncode, 0)
        self.assertEqual(self.calls(), [[str(self.root), ['tool', 'restore']],
                                       [str(self.root), ['restore', 'BlacksmithBackend.sln']]])

    def test_tool_failure_stops_solution_restore(self):
        self.fake_dotnet()
        self.env['FAIL_TOOL'] = '17'
        self.assertEqual(self.run_script().returncode, 17)
        self.assertEqual(len(self.calls()), 1)

    def test_solution_failure_propagates(self):
        self.fake_dotnet()
        self.env['FAIL_SOLUTION'] = '23'
        self.assertEqual(self.run_script().returncode, 23)


@unittest.skipUnless(shutil.which('docker'), 'Docker Compose CLI is unavailable')
class ComposeTests(unittest.TestCase):
    def setUp(self):
        self.fixture = ComposeFixture()
        self.addCleanup(self.fixture.cleanup)

    def test_default_bindings_and_historical_identity(self):
        model = self.fixture.model()
        self.assertEqual(model['name'], 'backend')
        self.assertEqual(model['volumes']['blacksmith_pgdata']['name'], 'backend_blacksmith_pgdata')
        self.assertEqual(model['networks']['default']['name'], 'backend_default')
        for service, port in [('db', '5432'), ('pgadmin', '8081')]:
            binding = model['services'][service]['ports'][0]
            self.assertEqual(binding['host_ip'], '127.0.0.1')
            self.assertEqual(binding['published'], port)
            self.assertNotIn('container_name', model['services'][service])

    def test_explicit_ports_bindings_and_project_override(self):
        self.fixture.values.update(POSTGRES_BIND_ADDRESS='0.0.0.0', POSTGRES_PORT='15432',
                                   PGADMIN_BIND_ADDRESS='127.0.0.2', PGADMIN_PORT='18081')
        self.fixture.write_env()
        model = self.fixture.model(project='blacksmith_synthetic')
        self.assertEqual(model['volumes']['blacksmith_pgdata']['name'], 'blacksmith_synthetic_blacksmith_pgdata')
        self.assertEqual(model['networks']['default']['name'], 'blacksmith_synthetic_default')
        db = model['services']['db']['ports'][0]
        self.assertEqual((db['host_ip'], db['published']), ('0.0.0.0', '15432'))
        admin = model['services']['pgadmin']['ports'][0]
        self.assertEqual((admin['host_ip'], admin['published']), ('127.0.0.2', '18081'))

    def test_each_missing_required_variable_fails_without_values(self):
        for key in REQUIRED:
            for empty in (False, True):
                with self.subTest(variable=key, empty=empty):
                    self.fixture.values = {k: v for k, v in REQUIRED.items() if k != key}
                    if empty:
                        self.fixture.values[key] = ''
                    self.fixture.write_env()
                    result = self.fixture.run('config', '--quiet')
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(key, result.stderr)
                    for secret_key in ('POSTGRES_PASSWORD', 'PGADMIN_DEFAULT_PASSWORD', 'ConnectionStrings__BlacksmithDb'):
                        self.assertNotIn(REQUIRED[secret_key], result.stdout + result.stderr)

    def test_local_sdk_propagation_and_cloud_disabled(self):
        sdk = self.fixture.model()['services']['sdk']
        # `compose config` escapes dollars for a reusable model; runtime checks
        # separately verify the literal value delivered to the application.
        self.assertTrue(sdk['environment']['ConnectionStrings__BlacksmithDb'] ==
                        REQUIRED['ConnectionStrings__BlacksmithDb'].replace('$', '$$'))
        self.assertEqual(sdk['environment']['BlacksmithDeployment__Enabled'], 'false')
        self.assertEqual(sdk['environment']['GOOGLE_APPLICATION_CREDENTIALS'], '')
        self.assertEqual(sdk['environment']['ASPNETCORE_URLS'], 'http://0.0.0.0:5100')
        self.assertEqual(sdk['user'], 'root')
        self.assertEqual(sdk['working_dir'], '/workspaces/backend')
        self.assertNotIn('ports', sdk)  # Host API access is a deliberate VS Code forward.
        self.assertEqual(len(sdk['volumes']), 1)

    def test_readiness_is_bounded_and_dependencies_require_health(self):
        services = self.fixture.model()['services']
        health = services['db']['healthcheck']
        self.assertEqual((health['interval'], health['timeout'], health['retries'], health['start_period']),
                         ('2s', '3s', 20, '5s'))
        self.assertIn('${POSTGRES_USER}', health['test'][1])
        for name in ('sdk', 'pgadmin'):
            self.assertEqual(services[name]['depends_on']['db']['condition'], 'service_healthy')

    def test_cloud_requires_explicit_external_path(self):
        result = self.fixture.run('config', '--quiet', cloud=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('BLACKSMITH_ADC_FILE', result.stderr)

    def test_cloud_mount_is_read_only_and_enablement_remains_explicit(self):
        self.fixture.values['BLACKSMITH_ADC_FILE'] = str(self.fixture.root / 'synthetic-adc.json')
        self.fixture.values.pop('BlacksmithDeployment__Enabled')
        self.fixture.write_env()
        sdk = self.fixture.model(cloud=True)['services']['sdk']
        self.assertEqual(sdk['environment']['BlacksmithDeployment__Enabled'], 'false')
        mount = next(v for v in sdk['volumes'] if v['target'].startswith('/run/secrets/'))
        self.assertTrue(mount['read_only'])
        self.assertFalse(mount['bind'].get('create_host_path', False))
        self.fixture.values['BlacksmithDeployment__Enabled'] = 'true'
        self.fixture.write_env()
        self.assertEqual(self.fixture.model(cloud=True)['services']['sdk']['environment']['BlacksmithDeployment__Enabled'], 'true')


class RepositoryContractTests(unittest.TestCase):
    def test_devcontainer_configs_share_preparation_and_user_contract(self):
        local = json.loads((BACKEND / '.devcontainer/devcontainer.json').read_text())
        cloud = json.loads((BACKEND / '.devcontainer/cloud/devcontainer.json').read_text())
        for relative, config in [('.devcontainer', local), ('.devcontainer/cloud', cloud)]:
            self.assertEqual(config['remoteUser'], 'root')
            self.assertEqual(config['service'], 'sdk')
            self.assertEqual(config['workspaceFolder'], '/workspaces/backend')
            self.assertEqual(config['postCreateCommand'], 'bash scripts/install_dependencies.sh')
            self.assertEqual(config['shutdownAction'], 'none')
            self.assertEqual(config['forwardPorts'], [5100])
            self.assertEqual(config['customizations']['vscode']['settings']['remote.localPortHost'], 'localhost')
            for path in config['dockerComposeFile']:
                self.assertTrue((BACKEND / relative / path).resolve().is_file())
        self.assertEqual(len(local['dockerComposeFile']), 1)
        self.assertEqual(len(cloud['dockerComposeFile']), 2)
        # Keep the untouched frontend fixture's root cache expectation visible.
        fixture = (REPO / 'frontend/scripts/fixtures/start-design-test-backend.py').read_text()
        self.assertIn("'--source', '/root/.nuget/packages'", fixture)

    def test_http_profiles_and_existing_ping_endpoint(self):
        settings = json.loads((BACKEND / 'src/CloudServices.Api/Properties/launchSettings.json').read_text(encoding='utf-8-sig'))
        profiles = settings['profiles']
        self.assertEqual(profiles['http']['applicationUrl'], 'http://localhost:5100')
        self.assertEqual(profiles['https']['applicationUrl'], 'https://localhost:7147;http://localhost:5100')
        self.assertEqual(settings['iisSettings']['iisExpress']['applicationUrl'], 'http://localhost:5100')
        self.assertEqual(settings['iisSettings']['iisExpress']['sslPort'], 44342)
        request = (BACKEND / 'src/CloudServices.Api/CloudServices.Api.http').read_text()
        self.assertIn('http://localhost:5100', request)
        self.assertIn('/cloud_services/ping', request)
        self.assertNotIn('weatherforecast', request)
        controller = (BACKEND / 'src/CloudServices.Api/Controllers/CloudController.cs').read_text()
        self.assertIn('[Route("cloud_services")]', controller)
        self.assertIn('[HttpGet("ping")]', controller)


if __name__ == '__main__':
    unittest.main()
