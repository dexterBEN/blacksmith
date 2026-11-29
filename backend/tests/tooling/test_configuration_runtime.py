"""Opt-in Docker checks. Always use generated projects, synthetic secrets and new volumes.

BLACKSMITH_TOOLING_DOCKER_TESTS=1 enables these tests. Optionally provide a COPY of
the NuGet package cache via BLACKSMITH_TOOLING_NUGET_CACHE for offline validation.
No existing application database, container, .env or ADC file is used.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import time
import unittest
import uuid
import xml.etree.ElementTree as ET

from test_configuration import BACKEND, REPO, ComposeFixture, REQUIRED, clean_environment


@unittest.skipUnless(os.environ.get('BLACKSMITH_TOOLING_DOCKER_TESTS') == '1',
                     'Opt-in isolated Docker validation is disabled')
class RuntimeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.fixture = ComposeFixture()
        cls.addClassCleanup(cls.fixture.cleanup)
        cls.project = 'blacksmith_issue85_' + uuid.uuid4().hex
        cls.results = Path(os.environ.get('BLACKSMITH_TOOLING_RESULTS',
                                          cls.fixture.root / 'results')).resolve()
        cls.results.mkdir(parents=True, exist_ok=True)
        # Random host ports avoid interfering with any existing developer services.
        cls.fixture.values.update(POSTGRES_PORT='0', PGADMIN_PORT='0')
        cls.fixture.write_env()
        model = cls.fixture.model(project=cls.project)
        if model['volumes']['blacksmith_pgdata']['name'] != cls.project + '_blacksmith_pgdata':
            raise AssertionError('Refusing to use a non-isolated Docker volume.')
        cls.addClassCleanup(cls.stop_project)
        cls.require(cls.fixture.run('up', '-d', '--wait', '--wait-timeout', '60',
                                    'db', 'pgadmin', 'sdk', project=cls.project, timeout=100),
                    'Isolated services did not become ready.')

    @classmethod
    def require(cls, result, message):
        if result.returncode:
            # Outputs only describe synthetic services, but keep resolved values private.
            (cls.results / 'last-failure.log').write_text(result.stdout + result.stderr)
            raise AssertionError(message + ' Inspect the private test results directory.')
        return result

    @classmethod
    def stop_project(cls):
        try:
            identifier = cls.fixture.run('ps', '-q', 'sdk', project=cls.project).stdout.strip()
            if identifier:
                # The SDK deliberately stays root for frontend cache compatibility.
                # Return only this generated bind tree to the host user before removal.
                cls.require(cls.fixture.run('exec', '-T', 'sdk', 'chown', '-R',
                                             f'{os.getuid()}:{os.getgid()}', '/workspaces/backend',
                                             project=cls.project, timeout=30),
                            'Cannot restore ownership of the temporary snapshot.')
        finally:
            result = cls.fixture.run('down', '--volumes', '--remove-orphans',
                                     project=cls.project, timeout=60)
            if result.returncode:
                raise AssertionError('Could not clean up the generated test project: ' + cls.project)

    def exec_sdk(self, *args, timeout=20):
        return self.fixture.run('exec', '-T', 'sdk', *args, project=self.project, timeout=timeout)

    def test_actual_environment_and_local_cloud_boundary(self):
        # Inspect in memory only; never print the environment array.
        result = self.require(self.exec_sdk('sh', '-c', 'env -0'), 'Cannot inspect test SDK environment.')
        environment = dict(item.split('=', 1) for item in result.stdout.split('\0') if item)
        self.assertTrue(environment['ConnectionStrings__BlacksmithDb'] == REQUIRED['ConnectionStrings__BlacksmithDb'])
        self.assertEqual(environment['BlacksmithDeployment__Enabled'], 'false')
        self.assertEqual(environment['GOOGLE_APPLICATION_CREDENTIALS'], '')
        self.assertEqual(environment['ASPNETCORE_URLS'], 'http://0.0.0.0:5100')
        self.require(self.exec_sdk('sh', '-c',
                                  '! command -v gcloud >/dev/null && test ! -e /run/secrets/blacksmith/gcp-service-account.json && test "$(id -u)" = 0'),
                     'Default SDK unexpectedly depends on cloud credentials or changed users.')

    def test_actual_loopback_bindings_and_no_published_api(self):
        for service in ('db', 'pgadmin', 'sdk'):
            identifier = self.require(self.fixture.run('ps', '-q', service, project=self.project),
                                      'Cannot locate isolated service.').stdout.strip()
            result = subprocess.run(['docker', 'inspect', '--format', '{{json .HostConfig.PortBindings}}', identifier],
                                    capture_output=True, text=True, timeout=15)
            bindings = json.loads(self.require(result, 'Cannot inspect synthetic port bindings.').stdout)
            if service == 'sdk':
                self.assertFalse(bindings)
            else:
                self.assertTrue(bindings)
                self.assertTrue(all(binding['HostIp'] == '127.0.0.1'
                                    for group in bindings.values() for binding in group))

    def test_cloud_mount_and_missing_file_behavior(self):
        adc = self.fixture.root / 'synthetic-not-an-adc.json'
        adc.write_text('{}')  # Invalid fixture, never an actual credential.
        self.fixture.values.update(BLACKSMITH_ADC_FILE=str(adc), BlacksmithDeployment__Enabled='false')
        self.fixture.write_env()
        cloud_name = self.project + '_cloud_probe'
        try:
            self.require(self.fixture.run('run', '-d', '--no-deps', '--name', cloud_name,
                                          'sdk', 'sleep', 'infinity', cloud=True,
                                          project=self.project, timeout=30), 'Cannot create synthetic cloud probe.')
            result = subprocess.run(['docker', 'inspect', '--format', '{{json .Mounts}}', cloud_name],
                                    capture_output=True, text=True, timeout=15)
            mounts = json.loads(self.require(result, 'Cannot inspect synthetic cloud mount.').stdout)
            mount = next(m for m in mounts if m['Destination'].startswith('/run/secrets/'))
            self.assertFalse(mount['RW'])
            result = subprocess.run(['docker', 'exec', cloud_name, 'sh', '-c',
                                     'test "$BlacksmithDeployment__Enabled" = false && test "$GOOGLE_APPLICATION_CREDENTIALS" = /run/secrets/blacksmith/gcp-service-account.json'],
                                    capture_output=True, text=True, timeout=15)
            self.require(result, 'Cloud opt-in enabled deployment unexpectedly.')
        finally:
            subprocess.run(['docker', 'rm', '-f', cloud_name], capture_output=True, timeout=30)
        missing = self.fixture.root / 'missing-adc.json'
        self.fixture.values['BLACKSMITH_ADC_FILE'] = str(missing)
        self.fixture.write_env()
        result = self.fixture.run('run', '--rm', '--no-deps', 'sdk', 'true',
                                   cloud=True, project=self.project, timeout=30)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(missing.exists())
        self.fixture.values.pop('BLACKSMITH_ADC_FILE')
        self.fixture.values['BlacksmithDeployment__Enabled'] = 'true'
        self.fixture.write_env()

    def test_unhealthy_database_fails_within_wait_bound(self):
        project = self.project + '_unhealthy'
        override = self.fixture.root / 'unhealthy.json'
        override.write_text(json.dumps({'services': {'db': {'healthcheck': {
            'test': ['CMD', 'false'], 'interval': '1s', 'timeout': '1s',
            'retries': 2, 'start_period': '0s'}}}}))
        command = self.fixture.command(project=project)
        command += ['-f', str(override)]
        started = time.monotonic()
        try:
            result = subprocess.run([*command, 'up', '-d', '--wait', '--wait-timeout', '5', 'sdk'],
                                    cwd=self.fixture.root, env=clean_environment(),
                                    capture_output=True, text=True, timeout=20)
            self.assertNotEqual(result.returncode, 0)
            self.assertLess(time.monotonic() - started, 20)
            self.assertIn('unhealthy', result.stderr.lower())
            identifier = self.require(self.fixture.run('ps', '-a', '-q', 'db', project=project),
                                      'Cannot locate unhealthy test database.').stdout.strip()
            health = subprocess.run(['docker', 'inspect', '--format', '{{.State.Health.Status}}', identifier],
                                    capture_output=True, text=True, timeout=15)
            self.assertEqual(self.require(health, 'Cannot inspect synthetic DB health.').stdout.strip(), 'unhealthy')
        finally:
            cleanup = subprocess.run([*command, 'down', '--volumes', '--remove-orphans'],
                                      cwd=self.fixture.root, env=clean_environment(),
                                      capture_output=True, text=True, timeout=60)
            self.require(cleanup, 'Cannot clean up generated unhealthy project.')

    def test_restore_build_noncloud_suites_and_api_database_ping(self):
        # Copy only tracked .NET inputs, never caches, private config or old binaries.
        tracked = subprocess.run(['git', 'ls-files', '-z', 'backend/src', 'backend/tests'],
                                 cwd=REPO, capture_output=True, text=True, check=True)
        for name in tracked.stdout.split('\0'):
            if name and Path(name).suffix in {'.cs', '.csproj', '.json'}:
                source = REPO / name
                target = self.fixture.root / source.relative_to(BACKEND)
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(source, target)
        for name in ('BlacksmithBackend.sln', '.config/dotnet-tools.json', 'scripts/install_dependencies.sh'):
            target = self.fixture.root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(BACKEND / name, target)
        cache = os.environ.get('BLACKSMITH_TOOLING_NUGET_CACHE')
        if cache:
            # Copy a supplied package cache INTO the fresh SDK, never mount it writable.
            identifier = self.require(self.fixture.run('ps', '-q', 'sdk', project=self.project),
                                      'Cannot locate isolated SDK.').stdout.strip()
            self.require(self.exec_sdk('mkdir', '-p', '/root/.nuget/packages'), 'Cannot create test cache.')
            self.require(subprocess.run(['docker', 'cp', str(Path(cache).resolve()) + '/.',
                                         identifier + ':/root/.nuget/packages'], capture_output=True,
                                        text=True, timeout=120), 'Cannot copy offline test cache.')
            (self.fixture.root / 'NuGet.Config').write_text('''<?xml version="1.0" encoding="utf-8"?>
<configuration><packageSources><clear/><add key="offline" value="/root/.nuget/packages"/></packageSources></configuration>
''')
        for label, arguments in [
            ('restore', ['bash', 'scripts/install_dependencies.sh']),
            ('build', ['dotnet', 'build', 'BlacksmithBackend.sln', '--configuration', 'Release', '--no-restore', '--nologo']),
            ('tests', ['dotnet', 'test', 'BlacksmithBackend.sln', '--configuration', 'Release', '--no-build',
                       '--no-restore', '--logger', 'trx', '--results-directory', '/workspaces/backend/test-results']),
        ]:
            result = self.exec_sdk('env', 'BLACKSMITH_TEST_POSTGRES=', 'NuGetAudit=false', *arguments, timeout=240)
            (self.results / (label + '.log')).write_text(result.stdout + result.stderr)
            self.require(result, 'Isolated .NET ' + label + ' failed.')
        counts = {}
        ns = {'t': 'http://microsoft.com/schemas/VisualStudio/TeamTest/2010'}
        for trx in (self.fixture.root / 'test-results').glob('*.trx'):
            root = ET.parse(trx).getroot()
            counters = root.find('t:ResultSummary/t:Counters', ns).attrib
            counts[trx.name] = {k: int(v) for k, v in counters.items()}
        self.assertEqual(len(counts), 3)
        self.assertTrue(all(v['failed'] == 0 for v in counts.values()))
        (self.results / 'test-counts.json').write_text(json.dumps(counts, indent=2))
        # No migrations: /db/ping only queries the time in the new empty DB.
        self.require(self.fixture.run('exec', '-T', '-d', 'sdk', 'sh', '-c',
                                      'exec dotnet src/CloudServices.Api/bin/Release/net8.0/CloudServices.Api.dll > /tmp/issue85-api.log 2>&1',
                                      project=self.project), 'Cannot launch isolated API.')
        for attempt in range(30):
            ping = self.exec_sdk('curl', '--fail', '--silent', 'http://127.0.0.1:5100/cloud_services/ping')
            if ping.returncode == 0:
                break
            time.sleep(0.5)
        self.require(ping, 'Isolated API did not listen on 5100.')
        response = self.require(self.exec_sdk('curl', '--fail', '--silent', 'http://127.0.0.1:5100/db/ping'),
                                'Application connection did not reach the isolated DB.')
        self.assertEqual(json.loads(response.stdout)['status'], 'ok')


if __name__ == '__main__':
    unittest.main()
