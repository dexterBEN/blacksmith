"""Opt-in real Dev Containers CLI + isolated Compose validation, without cloud calls."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest
import uuid
import xml.etree.ElementTree as ET

from test_configuration import APPLICATION, BACKEND, REPO, ComposeFixture, clean_environment


def devcontainer_command():
    explicit = os.environ.get('BLACKSMITH_DEVCONTAINER_CLI')
    if explicit:
        return ['node', explicit] if explicit.endswith('.js') else [explicit]
    executable = shutil.which('devcontainer')
    if executable:
        return [executable]
    candidates = sorted((Path.home() / '.vscode/extensions').glob(
        'ms-vscode-remote.remote-containers-*/dist/spec-node/devContainersSpecCLI.js'))
    return ['node', str(candidates[-1])] if candidates and shutil.which('node') else None


@unittest.skipUnless(os.environ.get('BLACKSMITH_TOOLING_DOCKER_TESTS') == '1',
                     'Opt-in isolated Docker/Dev Containers validation is disabled')
class RuntimeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cli = devcontainer_command()
        if not cls.cli:
            raise unittest.SkipTest('Dev Containers CLI unavailable; provide BLACKSMITH_DEVCONTAINER_CLI.')
        cls.fixture = ComposeFixture()
        cls.addClassCleanup(cls.fixture.cleanup)
        cls.credentials = tempfile.TemporaryDirectory(prefix='blacksmith-adc-fixture-')
        cls.addClassCleanup(cls.credentials.cleanup)
        cls.credential_file = Path(cls.credentials.name) / 'gcp-service-account.json'
        cls.credential_file.write_text('{}')  # Invalid synthetic data; never real ADC.
        cls.credential_file.chmod(0o600)
        cls.project = 'blacksmith_issue85_' + uuid.uuid4().hex
        cls.results = Path(os.environ.get('BLACKSMITH_TOOLING_RESULTS', cls.fixture.root / 'results')).resolve()
        cls.results.mkdir(parents=True, exist_ok=True)
        cls.fixture.values.update(POSTGRES_PORT='0', PGADMIN_PORT='0', NuGetAudit='false')
        cls.fixture.write_env()
        cls.environment = clean_environment()
        cls.environment['BLACKSMITH_DOCKER_NETWORK'] = cls.project + '_default'
        model = cls.fixture.model(project=cls.project)
        if model['volumes']['blacksmith_pgdata']['name'] != cls.project + '_blacksmith_pgdata':
            raise AssertionError('Refusing a non-isolated PostgreSQL volume.')
        cls.addClassCleanup(cls.cleanup_services)
        # Copy tracked/current untracked .NET inputs and setup/configuration. No
        # private .env, existing binaries, ADC or repository metadata are copied.
        tracked = subprocess.run(['git', 'ls-files', '--cached', '--others', '--exclude-standard', '-z', 'backend/src', 'backend/tests'],
                                 cwd=REPO, capture_output=True, text=True, check=True)
        for name in tracked.stdout.split('\0'):
            if name and Path(name).suffix in {'.cs', '.csproj', '.json'}:
                source = REPO / name
                target = cls.fixture.root / source.relative_to(BACKEND)
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(source, target)
        for name in ('BlacksmithBackend.sln', '.config/dotnet-tools.json', 'scripts/install_dependencies.sh',
                     '.devcontainer/devcontainer.json'):
            target = cls.fixture.root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(BACKEND / name, target)
        # Keep real host credentials out of validation. Only the test copy's bind
        # source changes; its target/read-only settings and SDK workflow stay intact.
        config_path = cls.fixture.root / '.devcontainer/devcontainer.json'
        config = json.loads(config_path.read_text())
        config['mounts'] = [entry.replace('${localEnv:HOME}/.config/blacksmith/gcp-service-account.json',
                                          str(cls.credential_file)) for entry in config['mounts']]
        config_path.write_text(json.dumps(config))
        cls.require(cls.fixture.run('up', '-d', '--wait', '--wait-timeout', '60', 'db', 'pgadmin',
                                    project=cls.project, timeout=100), 'Isolated DB services did not become ready.')
        # Start the actual single image-based devcontainer. Delay lifecycle hooks
        # only to preload a copied offline package cache, then run the real hook.
        result = cls.run_cli('up', '--skip-post-create')
        cls.require(result, 'Actual Dev Containers CLI startup failed.')
        cls.sdk = json.loads(result.stdout.splitlines()[-1])['containerId']
        cache = os.environ.get('BLACKSMITH_TOOLING_NUGET_CACHE')
        if cache:
            cls.require(cls.exec_sdk('mkdir', '-p', '/root/.nuget/packages'), 'Cannot create isolated cache.')
            cls.require(subprocess.run(['docker', 'cp', str(Path(cache).resolve()) + '/.',
                                         cls.sdk + ':/root/.nuget/packages'], capture_output=True,
                                        text=True, timeout=120), 'Cannot copy package cache.')
            (cls.fixture.root / 'NuGet.Config').write_text('''<?xml version="1.0" encoding="utf-8"?>
<configuration><packageSources><clear/><add key="offline" value="/root/.nuget/packages"/></packageSources></configuration>
''')
        result = cls.run_cli('run-user-commands', timeout=900)
        (cls.results / 'post-create.log').write_text(result.stdout + result.stderr)
        cls.require(result, 'Actual post-create dependency preparation failed.')

    @classmethod
    def run_cli(cls, command, *args, timeout=120):
        return subprocess.run([*cls.cli, command, '--workspace-folder', str(cls.fixture.root),
                               '--user-data-folder', str(cls.fixture.root / 'devcontainer-data'),
                               '--default-user-env-probe', 'none', *args],
                              cwd=cls.fixture.root, env=cls.environment,
                              capture_output=True, text=True, timeout=timeout)

    @classmethod
    def require(cls, result, message):
        if result.returncode:
            (cls.results / 'last-failure.log').write_text(result.stdout + result.stderr)
            raise AssertionError(message + ' Inspect private synthetic validation logs.')
        return result

    @classmethod
    def exec_sdk(cls, *args, timeout=30):
        return subprocess.run(['docker', 'exec', '-w', '/workspaces/backend', cls.sdk, *args],
                              capture_output=True, text=True, timeout=timeout)

    @classmethod
    def cleanup_services(cls):
        try:
            # Match only the randomly generated workspace label, even if CLI up
            # partially failed before returning its container ID.
            lookup = subprocess.run(['docker', 'ps', '-a', '-q', '--filter',
                                      'label=devcontainer.local_folder=' + str(cls.fixture.root)],
                                     capture_output=True, text=True, timeout=20)
            for identifier in lookup.stdout.split():
                ownership = subprocess.run(['docker', 'exec', identifier, 'chown', '-R',
                                            f'{os.getuid()}:{os.getgid()}', '/workspaces/backend'],
                                           capture_output=True, text=True, timeout=30)
                removal = subprocess.run(['docker', 'rm', '-f', identifier],
                                         capture_output=True, text=True, timeout=30)
                cls.require(removal, 'Cannot remove generated SDK container.')
                cls.require(ownership, 'Cannot return temporary snapshot ownership.')
        finally:
            cls.cleanup_database_project(cls.project)

    @classmethod
    def cleanup_database_project(cls, project):
        if not project.startswith(cls.project):
            raise AssertionError('Refusing to clean a project outside the generated test namespace.')
        cls.require(cls.fixture.run('down', '--remove-orphans', project=project, timeout=60),
                    'Cannot clean generated DB project.')
        volume = project + '_blacksmith_pgdata'
        metadata = subprocess.run(['docker', 'volume', 'inspect', volume], capture_output=True, text=True, timeout=20)
        if metadata.returncode == 0:
            labels = json.loads(metadata.stdout)[0].get('Labels') or {}
            if labels.get('com.docker.compose.project') != project:
                raise AssertionError('Refusing to remove a volume outside the generated project.')
            cls.require(subprocess.run(['docker', 'volume', 'rm', volume], capture_output=True, text=True, timeout=30),
                        'Cannot remove the generated test volume.')

    def test_developer_environment_and_read_only_adc_mount(self):
        result = self.require(self.exec_sdk('env', '-0'), 'Cannot inspect synthetic SDK environment.')
        environment = dict(item.split('=', 1) for item in result.stdout.split('\0') if item)
        for key, value in APPLICATION.items():
            self.assertTrue(environment[key] == value, 'Developer configuration was overridden: ' + key)
        self.assertEqual(environment['ASPNETCORE_URLS'], 'http://0.0.0.0:5100')
        self.require(self.exec_sdk('sh', '-c',
                                  'test "$(id -u)" = 0 && test -f /run/secrets/blacksmith/gcp-service-account.json && test -d /root/.nuget/packages'),
                     'Root/cache/ADC mount contract changed.')
        result = subprocess.run(['docker', 'inspect', '--format', '{{json .Mounts}}', self.sdk],
                                capture_output=True, text=True, timeout=20)
        mounts = json.loads(self.require(result, 'Cannot inspect synthetic mount metadata.').stdout)
        mount = next(m for m in mounts if m['Destination'] == APPLICATION['GOOGLE_APPLICATION_CREDENTIALS'])
        self.assertFalse(mount['RW'])
        self.assertEqual(mount['Source'], str(self.credential_file))

    def test_dependency_installation_is_repeat_safe(self):
        files = ['/var/log/apt/history.log', '/etc/apt/sources.list.d/google-cloud-sdk.list',
                 '/usr/share/keyrings/cloud.google.gpg']
        before = self.require(self.exec_sdk('stat', '-c', '%Y:%s', *files), 'Cannot inspect APT setup metadata.').stdout
        result = self.exec_sdk('bash', 'scripts/install_dependencies.sh', timeout=240)
        (self.results / 'repeat-install.log').write_text(result.stdout + result.stderr)
        self.require(result, 'Repeated setup failed.')
        after = self.require(self.exec_sdk('stat', '-c', '%Y:%s', *files), 'Cannot inspect repeated APT metadata.').stdout
        self.assertTrue(before == after, 'Repeated setup changed APT or its source/key.')
        count = self.require(self.exec_sdk('grep', '-c', '^deb .*packages.cloud.google.com/apt', files[1]),
                             'Cannot inspect managed repository count.').stdout.strip()
        self.assertEqual(count, '1')
        self.require(self.exec_sdk('gcloud', '--version'), 'Installed CLI is not functional.')

    def test_database_ports_are_loopback_and_sdk_has_no_host_publishing(self):
        for service in ('db', 'pgadmin'):
            identifier = self.require(self.fixture.run('ps', '-q', service, project=self.project),
                                      'Cannot locate isolated database service.').stdout.strip()
            result = subprocess.run(['docker', 'inspect', '--format', '{{json .NetworkSettings.Ports}}', identifier],
                                    capture_output=True, text=True, timeout=15)
            bindings = json.loads(self.require(result, 'Cannot inspect isolated bindings.').stdout)
            self.assertTrue(all(b['HostIp'] == '127.0.0.1' for group in bindings.values() if group for b in group))
        result = subprocess.run(['docker', 'inspect', '--format', '{{json .HostConfig.PortBindings}}', self.sdk],
                                capture_output=True, text=True, timeout=15)
        self.assertFalse(json.loads(self.require(result, 'Cannot inspect SDK host publishing.').stdout))

    def test_release_build_noncloud_suites_and_actual_api_connectivity(self):
        for label, args in [
            ('build', ['dotnet', 'build', 'BlacksmithBackend.sln', '--configuration', 'Release', '--no-restore', '--nologo']),
            ('tests', ['dotnet', 'test', 'BlacksmithBackend.sln', '--configuration', 'Release', '--no-build',
                       '--no-restore', '--logger', 'trx', '--results-directory', '/workspaces/backend/test-results']),
        ]:
            result = self.exec_sdk('env', 'BLACKSMITH_TEST_POSTGRES=', *args, timeout=240)
            (self.results / (label + '.log')).write_text(result.stdout + result.stderr)
            self.require(result, 'Isolated .NET ' + label + ' failed.')
        # Compile the actual frontend test hosts after the environment rename,
        # using their launcher's established project-reference/cache conventions.
        for kind in ('design', 'deployment'):
            source = REPO / f'frontend/scripts/fixtures/{kind}-test-backend'
            target = self.fixture.root / f'fixture-{kind}'
            shutil.copytree(source, target, ignore=shutil.ignore_patterns('bin', 'obj'))
            project = target / 'DesignTestBackend.csproj'
            project.write_text(project.read_text().replace('../../../../backend/src/', '../src/')
                               .replace('../../../../backend/tests/', '../tests/'))
            result = self.exec_sdk('dotnet', 'build', f'fixture-{kind}/DesignTestBackend.csproj',
                                   '--configuration', 'Release', '--source', '/root/.nuget/packages',
                                   '-p:NuGetAudit=false', '--nologo', timeout=240)
            (self.results / f'fixture-{kind}.log').write_text(result.stdout + result.stderr)
            self.require(result, 'Frontend ' + kind + ' fixture compilation failed.')
        counts = {}
        ns = {'t': 'http://microsoft.com/schemas/VisualStudio/TeamTest/2010'}
        for trx in (self.fixture.root / 'test-results').glob('*.trx'):
            root = ET.parse(trx).getroot()
            counts[trx.name] = {k: int(v) for k, v in root.find('t:ResultSummary/t:Counters', ns).attrib.items()}
        self.assertEqual(len(counts), 3)
        self.assertTrue(all(v['failed'] == 0 for v in counts.values()))
        (self.results / 'test-counts.json').write_text(json.dumps(counts, indent=2))
        result = subprocess.run(['docker', 'exec', '-d', '-w', '/workspaces/backend', self.sdk,
                                 'sh', '-c', 'ASPNETCORE_ENVIRONMENT=Development exec dotnet src/CloudServices.Api/bin/Release/net8.0/CloudServices.Api.dll > /tmp/issue85-api.log 2>&1'],
                                capture_output=True, text=True, timeout=20)
        self.require(result, 'Cannot launch isolated API.')
        for _ in range(30):
            ping = self.exec_sdk('curl', '--fail', '--silent', 'http://127.0.0.1:5100/cloud_services/ping')
            if ping.returncode == 0:
                break
            time.sleep(0.5)
        self.require(ping, 'API did not start on port 5100.')
        result = self.require(self.exec_sdk('curl', '--fail', '--silent', 'http://127.0.0.1:5100/db/ping'),
                              'Application connection did not reach disposable PostgreSQL.')
        self.assertEqual(json.loads(result.stdout)['status'], 'ok')

    def test_unhealthy_database_startup_fails_within_bound(self):
        project = self.project + '_unhealthy'
        # Generated failure injection is test-only, not another development Compose file.
        override = self.fixture.root / 'unhealthy.json'
        override.write_text(json.dumps({'services': {'db': {'healthcheck': {
            'test': ['CMD', 'false'], 'interval': '1s', 'timeout': '1s', 'retries': 2, 'start_period': '0s'}}}}))
        command = self.fixture.command(project=project) + ['-f', str(override)]
        started = time.monotonic()
        try:
            result = subprocess.run([*command, 'up', '-d', '--wait', '--wait-timeout', '5', 'db', 'pgadmin'],
                                    cwd=self.fixture.root, env=clean_environment(),
                                    capture_output=True, text=True, timeout=20)
            self.assertNotEqual(result.returncode, 0)
            self.assertLess(time.monotonic() - started, 20)
            identifier = self.require(self.fixture.run('ps', '-a', '-q', 'db', project=project),
                                      'Cannot locate unhealthy DB.').stdout.strip()
            health = subprocess.run(['docker', 'inspect', '--format', '{{.State.Health.Status}}', identifier],
                                    capture_output=True, text=True, timeout=15)
            self.assertEqual(self.require(health, 'Cannot inspect test DB health.').stdout.strip(), 'unhealthy')
        finally:
            self.cleanup_database_project(project)


if __name__ == '__main__':
    unittest.main()
