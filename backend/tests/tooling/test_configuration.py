"""Standard-library checks; never read the development .env or credential files."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


BACKEND = Path(__file__).resolve().parents[2]
REPO = BACKEND.parent
PASSWORD = 'synthetic;only "quoted" with space'
REQUIRED = {
    'POSTGRES_USER': 'tooling_test',
    'POSTGRES_PASSWORD': PASSWORD,
    'POSTGRES_DB': 'tooling_test',
    'PGADMIN_DEFAULT_EMAIL': 'tooling@example.test',
    'PGADMIN_DEFAULT_PASSWORD': 'synthetic_pgadmin_only',
}
APPLICATION = {
    'BLACKSMITH_DB_CONNECTION_STRING': 'Host=db;Database=tooling_test;Username=tooling_test;Password="synthetic;only ""quoted"" with space"',
    'BLACKSMITH_DEPLOYMENT_ENABLED': 'true',
    'BLACKSMITH_DEPLOYMENT_APPROVED_PROJECTS_0': 'synthetic-project-only',
    'BLACKSMITH_DEPLOYMENT_APPROVED_PROJECTS_1': 'second-synthetic-project',
    'GOOGLE_APPLICATION_CREDENTIALS': '/run/secrets/blacksmith/gcp-service-account.json',
}


def clean_environment():
    return {k: v for k, v in os.environ.items() if not k.upper().startswith(
        ('COMPOSE_', 'POSTGRES_', 'PGADMIN_', 'CONNECTIONSTRINGS', 'BLACKSMITH',
         'GOOGLE_', 'CLOUDSDK_', 'SSH_AUTH_SOCK'))}


class ComposeFixture:
    def __init__(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='blacksmith-config-test-')
        self.root = Path(self.temporary.name)
        shutil.copyfile(BACKEND / 'docker-compose.yml', self.root / 'docker-compose.yml')
        self.values = {**REQUIRED, **APPLICATION, 'ASPNETCORE_URLS': 'http://0.0.0.0:5100'}
        self.write_env()

    def write_env(self):
        # Docker --env-file reads literal unquoted lines; do not quote as shell data.
        (self.root / '.env').write_text(''.join(f'{k}={v}\n' for k, v in self.values.items()))
        (self.root / '.env').chmod(0o600)

    def command(self, *args, project=None):
        command = ['docker', 'compose', '--project-directory', str(self.root),
                   '-f', str(self.root / 'docker-compose.yml')]
        if project:
            command += ['-p', project]
        return command + list(args)

    def run(self, *args, project=None, timeout=20, env=None):
        return subprocess.run(self.command(*args, project=project), cwd=self.root,
                              env=clean_environment() if env is None else env,
                              capture_output=True, text=True, timeout=timeout)

    def model(self, **kwargs):
        result = self.run('config', '--format', 'json', **kwargs)
        if result.returncode:
            raise AssertionError('Synthetic Compose configuration failed.')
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
        # Relocate only OS paths in the test copy. No production test switches,
        # real APT writes, network access or privileged test processes are needed.
        source = (BACKEND / 'scripts/install_dependencies.sh').read_text()
        source = source.replace('/etc/apt', str(self.root / 'etc/apt'))
        source = source.replace('/usr/share/keyrings', str(self.root / 'keyrings'))
        self.script.write_text(source)
        self.sources = self.root / 'etc/apt/sources.list.d'
        self.sources.mkdir(parents=True)
        self.log = self.root / 'calls.jsonl'
        self.env = clean_environment()
        self.env.update(PATH=str(self.root), CALLS=str(self.log), STUB_ROOT=str(self.root))
        for key in list(self.env):
            if key.startswith('STUB_FAIL_') or key in ('STUB_UID', 'STUB_MISSING_PREREQUISITE'):
                self.env.pop(key)
        for binary in ('dirname', 'mktemp', 'rm', 'install', 'grep'):
            (self.root / binary).symlink_to(shutil.which(binary))
        self.stub = self.root / 'stub.py'
        self.stub.write_text('''#!/usr/bin/python3
import json, os, pathlib, sys
name = pathlib.Path(sys.argv[0]).name
args = sys.argv[1:]
root = pathlib.Path(os.environ['STUB_ROOT'])
with open(os.environ['CALLS'], 'a') as f:
    f.write(json.dumps([name, args, os.getcwd()]) + '\\n')
failure = os.environ.get('STUB_FAIL_' + name.upper().replace('-', '_'))
if failure:
    sys.exit(int(failure))
if name == 'id':
    print(os.environ.get('STUB_UID', '0'))
elif name == 'dpkg-query':
    if args[-1] == os.environ.get('STUB_MISSING_PREREQUISITE'):
        sys.exit(1)
    print('install ok installed')
elif name in ('curl', 'gpg'):
    pathlib.Path(args[args.index('--output') + 1]).write_text('synthetic-public-key')
elif name == 'apt-get' and 'google-cloud-cli' in args:
    (root / 'gcloud').symlink_to(root / 'stub.py')
elif name == 'dotnet':
    key = 'STUB_FAIL_TOOL' if args == ['tool', 'restore'] else 'STUB_FAIL_SOLUTION'
    sys.exit(int(os.environ.get(key, '0')))
''')
        self.stub.chmod(0o700)
        for binary in ('dotnet', 'id', 'dpkg-query', 'curl', 'gpg', 'apt-get'):
            (self.root / binary).symlink_to(self.stub)

    def installed_gcloud(self):
        (self.root / 'gcloud').symlink_to(self.stub)

    def run_script(self, *args):
        return subprocess.run(['/bin/bash', str(self.script), *args], cwd='/tmp',
                              env=self.env, capture_output=True, text=True, timeout=10)

    def calls(self, binary=None):
        calls = [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []
        return [c for c in calls if binary is None or c[0] == binary]

    def test_help_and_invalid_arguments_do_nothing(self):
        self.assertEqual(self.run_script('--help').returncode, 0)
        self.assertEqual(self.run_script('--unexpected').returncode, 2)
        self.assertFalse(self.calls())

    def test_missing_sdk_fails_before_apt(self):
        (self.root / 'dotnet').unlink()
        result = self.run_script()
        self.assertEqual(result.returncode, 1)
        self.assertIn('.NET SDK 8 is required', result.stderr)
        self.assertFalse(self.calls())

    def test_existing_cli_is_verified_without_apt(self):
        self.installed_gcloud()
        self.assertEqual(self.run_script().returncode, 0)
        self.assertEqual([c[1] for c in self.calls('gcloud')], [['--version'], ['--quiet', 'storage', '--help']])
        self.assertFalse(self.calls('apt-get'))
        self.assertEqual([c[1:] for c in self.calls('dotnet')],
                         [[['tool', 'restore'], str(self.root)], [['restore', 'BlacksmithBackend.sln'], str(self.root)]])

    def test_installs_once_noninteractively_and_deduplicates_owned_source(self):
        canonical = self.sources / 'google-cloud-sdk.list'
        line = 'deb https://packages.cloud.google.com/apt cloud-sdk main\n'
        canonical.write_text(line * 2)
        self.assertEqual(self.run_script().returncode, 0)
        self.assertEqual(canonical.read_text().count('https://packages.cloud.google.com/apt'), 1)
        self.assertEqual(self.run_script().returncode, 0)
        apt = self.calls('apt-get')
        self.assertEqual([c[1] for c in apt], [['update'], ['install', '-y', '--no-install-recommends', 'google-cloud-cli']])
        self.assertEqual(len(self.calls('curl')), 1)
        self.assertEqual(len(self.calls('gpg')), 1)

    def test_only_missing_prerequisites_are_installed(self):
        self.env['STUB_MISSING_PREREQUISITE'] = 'gnupg'
        self.assertEqual(self.run_script().returncode, 0)
        packages = [c[1] for c in self.calls('apt-get') if c[1][0] == 'install']
        self.assertEqual(packages, [['install', '-y', '--no-install-recommends', 'gnupg'],
                                    ['install', '-y', '--no-install-recommends', 'google-cloud-cli']])

    def test_nonroot_missing_cli_fails_without_installing(self):
        self.env['STUB_UID'] = '1000'
        self.assertEqual(self.run_script().returncode, 1)
        self.assertFalse(self.calls('apt-get'))

    def test_operator_managed_repo_is_preserved(self):
        other = self.sources / 'operator.sources'
        other.write_text('Types: deb\nURIs: https://packages.cloud.google.com/apt\nSuites: cloud-sdk\n')
        before = other.read_bytes()
        self.assertEqual(self.run_script().returncode, 1)
        self.assertTrue(other.read_bytes() == before)
        self.assertFalse(self.calls('apt-get'))

    def test_custom_canonical_file_is_preserved(self):
        canonical = self.sources / 'google-cloud-sdk.list'
        canonical.write_text('deb https://example.test/apt stable main\n')
        before = canonical.read_bytes()
        self.assertEqual(self.run_script().returncode, 1)
        self.assertTrue(canonical.read_bytes() == before)

    def test_install_download_and_verification_failures_propagate(self):
        for binary, exit_code in [('curl', 22), ('gpg', 7), ('apt-get', 100), ('gcloud', 3)]:
            with self.subTest(binary=binary):
                self.env['STUB_FAIL_' + binary.upper().replace('-', '_')] = str(exit_code)
                if binary == 'gcloud':
                    self.installed_gcloud()
                self.assertNotEqual(self.run_script().returncode, 0)
                self.assertFalse(self.calls('dotnet'))
                self.env.pop('STUB_FAIL_' + binary.upper().replace('-', '_'))

    def test_dotnet_failures_stop_setup(self):
        self.installed_gcloud()
        self.env['STUB_FAIL_TOOL'] = '17'
        self.assertEqual(self.run_script().returncode, 17)
        self.assertEqual(len(self.calls('dotnet')), 1)
        self.env.pop('STUB_FAIL_TOOL')
        self.env['STUB_FAIL_SOLUTION'] = '23'
        self.assertEqual(self.run_script().returncode, 23)


@unittest.skipUnless(shutil.which('docker'), 'Docker Compose CLI is unavailable')
class ComposeTests(unittest.TestCase):
    def setUp(self):
        self.fixture = ComposeFixture()
        self.addCleanup(self.fixture.cleanup)

    def test_only_database_services_and_historical_identity(self):
        model = self.fixture.model()
        self.assertEqual(set(model['services']), {'db', 'pgadmin'})
        self.assertEqual(model['name'], 'backend')
        self.assertEqual(model['volumes']['blacksmith_pgdata']['name'], 'backend_blacksmith_pgdata')
        self.assertEqual(model['networks']['default']['name'], 'backend_default')
        for name, port in [('db', '5432'), ('pgadmin', '8081')]:
            binding = model['services'][name]['ports'][0]
            self.assertEqual((binding['host_ip'], binding['published']), ('127.0.0.1', port))
            self.assertNotIn('profiles', model['services'][name])

    def test_explicit_project_and_port_overrides(self):
        self.fixture.values.update(POSTGRES_BIND_ADDRESS='0.0.0.0', POSTGRES_PORT='15432', PGADMIN_PORT='18081')
        self.fixture.write_env()
        model = self.fixture.model(project='blacksmith_synthetic')
        self.assertEqual(model['volumes']['blacksmith_pgdata']['name'], 'blacksmith_synthetic_blacksmith_pgdata')
        self.assertEqual(model['networks']['default']['name'], 'blacksmith_synthetic_default')
        port = model['services']['db']['ports'][0]
        self.assertEqual((port['host_ip'], port['published']), ('0.0.0.0', '15432'))
        self.assertEqual(model['services']['pgadmin']['ports'][0]['published'], '18081')

    def test_missing_or_empty_database_settings_fail_without_values(self):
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
                    self.assertNotIn(PASSWORD, result.stdout + result.stderr)

    def test_literal_dollar_password_requires_explicit_compose_input(self):
        self.fixture.values['POSTGRES_PASSWORD'] = 'synthetic$literal'
        self.fixture.write_env()
        # Docker reads raw .env lines. Compose interpolates dollars in that file;
        # the documented host override supplies the literal value when necessary.
        env = clean_environment()
        env['COMPOSE_DISABLE_ENV_FILE'] = '1'
        env.update({key: self.fixture.values[key] for key in REQUIRED})
        password = self.fixture.model(env=env)['services']['db']['environment']['POSTGRES_PASSWORD']
        self.assertTrue(password == 'synthetic$$literal')  # reusable-model escaping

    def test_bounded_healthcheck(self):
        services = self.fixture.model()['services']
        health = services['db']['healthcheck']
        self.assertEqual((health['interval'], health['timeout'], health['retries']), ('2s', '3s', 20))
        self.assertEqual(services['pgadmin']['depends_on']['db']['condition'], 'service_healthy')


class RepositoryContractTests(unittest.TestCase):
    def test_single_image_devcontainer_preserves_environment_and_frontend_contract(self):
        configs = list((BACKEND / '.devcontainer').rglob('devcontainer.json'))
        self.assertEqual(configs, [BACKEND / '.devcontainer/devcontainer.json'])
        self.assertEqual(list(BACKEND.rglob('*compose*.yml')), [BACKEND / 'docker-compose.yml'])
        config = json.loads(configs[0].read_text())
        self.assertEqual(config['image'], 'mcr.microsoft.com/dotnet/sdk:8.0')
        self.assertEqual(config['remoteUser'], 'root')
        self.assertEqual(config['workspaceFolder'], '/workspaces/backend')
        self.assertEqual(config['postCreateCommand'], 'bash scripts/install_dependencies.sh')
        self.assertEqual(config['shutdownAction'], 'stopContainer')
        self.assertEqual(config['forwardPorts'], [5100])
        self.assertIn('--env-file', config['runArgs'])
        self.assertIn('${localWorkspaceFolder}/.env', config['runArgs'])
        self.assertIn('--network=${localEnv:BLACKSMITH_DOCKER_NETWORK:backend_default}', config['runArgs'])
        self.assertNotIn('containerEnv', config)
        self.assertEqual(config['mounts'], ['type=bind,source=${localEnv:HOME}/.config/blacksmith/gcp-service-account.json,target=/run/secrets/blacksmith/gcp-service-account.json,readonly'])
        self.assertNotIn('dockerComposeFile', config)
        fixture = (REPO / 'frontend/scripts/fixtures/start-design-test-backend.py').read_text()
        self.assertIn("'--source', '/root/.nuget/packages'", fixture)

    def test_http_profiles_and_existing_ping_endpoint(self):
        settings = json.loads((BACKEND / 'src/CloudServices.Api/Properties/launchSettings.json').read_text(encoding='utf-8-sig'))
        self.assertEqual(settings['profiles']['http']['applicationUrl'], 'http://localhost:5100')
        self.assertEqual(settings['profiles']['https']['applicationUrl'], 'https://localhost:7147;http://localhost:5100')
        self.assertEqual(settings['iisSettings']['iisExpress']['applicationUrl'], 'http://localhost:5100')
        request = (BACKEND / 'src/CloudServices.Api/CloudServices.Api.http').read_text()
        self.assertIn('/cloud_services/ping', request)
        self.assertNotIn('weatherforecast', request)

    def test_existing_helpers_keep_service_workspace_and_database_contracts(self):
        migration = BACKEND / 'scripts/migrations.sh'
        for name in ('migrations.sh', 'test-postgresql.sh', 'install_dependencies.sh'):
            subprocess.run(['bash', '-n', str(BACKEND / 'scripts' / name)], check=True)
        for option in ('--help', '--dry-run'):
            result = subprocess.run(['bash', str(migration), option], cwd=BACKEND, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0)
        source = migration.read_text()
        for contract in ('COMPOSE_SERVICE:-db', 'DOTNET_WORKDIR:-/workspaces/backend', 'ORIGINAL_DB="blacksmith_db"'):
            self.assertIn(contract, source)


if __name__ == '__main__':
    unittest.main()
