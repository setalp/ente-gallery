#!/usr/bin/env python3
"""Validate the retained gallery source graph without building an APK."""
from pathlib import Path
import json
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
errors = []

def require(condition, message):
    if not condition:
        errors.append(message)

mobile = ROOT / 'mobile'
workspace = (mobile / 'pubspec.yaml').read_text().split('workspace:', 1)[1].split('\ndev_dependencies:', 1)[0]
members = re.findall(r'^  - (.+)$', workspace, re.M)
require('apps/photos' in members, 'Gallery missing from Flutter workspace')
require(not any(p.startswith('apps/') and not p.startswith('apps/photos') for p in members), 'Unrelated app in Flutter workspace')
package_dirs = {}
for member in members + ['apps/photos/rust_builder']:
    directory = mobile / member
    pubspec = directory / 'pubspec.yaml'
    require(pubspec.is_file(), 'Missing Flutter member: ' + member)
    if not pubspec.is_file():
        continue
    source = pubspec.read_text()
    name = re.search(r'^name: (\S+)', source, re.M).group(1)
    package_dirs[name] = directory
    for relative in re.findall(r'^    path: (.+)$', source, re.M):
        require((directory / relative / 'pubspec.yaml').is_file(), f'Missing path dependency in {member}: {relative}')

# Check both source and retained tests. Generated FRB/localization code is
# validated by its generators and the analyzer after a clean checkout.
for directory in package_dirs.values():
    for folder in ['lib', 'test', 'integration_test']:
        for file in (directory / folder).rglob('*.dart'):
            if '/src/rust/' in str(file) or '/lib/l10n/generated/' in str(file):
                continue
            source = file.read_text()
            for package, relative in re.findall(r'''(?:import|export)\s+["']package:([^/]+)/([^"']+)''', source):
                if package not in package_dirs:
                    continue
                target = package_dirs[package] / 'lib' / relative
                if relative.startswith('src/rust/') or package == 'ente_frb':
                    continue
                require(target.is_file(), f'{file.relative_to(ROOT)} refers to missing {package}/{relative}')

# Cargo itself validates workspace and dependency paths; --no-deps avoids
# compiling crates or downloading models.
result = subprocess.run(['cargo', 'metadata', '--offline', '--locked', '--no-deps', '--format-version', '1'], cwd=ROOT / 'rust', capture_output=True, text=True)
require(result.returncode == 0, result.stderr.strip())
if result.returncode == 0:
    data = json.loads(result.stdout)
    names = {p['name'] for p in data['packages']}
    require({'ente-photos-frb', 'codegen', 'ente-ml', 'ente-assets'} <= names, 'Required Rust packages missing')
    require(not any(name in names for name in ['ente-cli', 'ente-ensu', 'ente-auth-frb', 'ente-locker-frb', 'ente-photos-napi', 'ente-test-support']), 'Unrelated Rust app/binding retained')

require((ROOT / 'rust/crates/ml/tests/fixtures/assets.json').is_file(), 'Missing ML fixtures manifest')
require((ROOT / 'LICENSE').is_file(), 'Missing upstream license')

# Local organization must never regain account, remote collection or transport
# dependencies when another gallery helper is reused.
organization_files = [
    mobile / 'apps/photos/lib/ui/viewer/file_details/favorite_widget.dart',
    mobile / 'apps/photos/lib/db/local_organization_db.dart',
    * (mobile / 'apps/photos/lib/services/local_organization').glob('*.dart'),
    * (mobile / 'apps/photos/lib/services/device_folders').glob('*.dart'),
    * (mobile / 'apps/photos/lib/ui/favorites').glob('*.dart'),
    * (mobile / 'apps/photos/lib/ui/device_folders').glob('*.dart'),
]
for file in organization_files:
    for dependency in ['core/configuration.dart', 'collections_service.dart',
                       'remote_sync_service.dart', 'package:dio/', 'core/network/',
                       '/gateways/']:
        require(dependency not in file.read_text(), f'{file.relative_to(ROOT)} imports cloud helper {dependency}')
for source in ['services/update_service.dart', 'module/upload/service/file_uploader.dart',
               'services/account/user_service.dart']:
    require(not (mobile / 'apps/photos/lib' / source).exists(), 'Cloud feature returned: ' + source)

plugins = mobile / 'apps/photos/.flutter-plugins-dependencies'
if plugins.is_file():
    data = json.loads(plugins.read_text())
    names = {p['name'] for group in data['plugins'].values() for p in group}
    require(not any('firebase' in n or 'sentry' in n for n in names), 'Telemetry SDK returned to Photos plugin graph')

if errors:
    print('\n'.join(errors), file=sys.stderr)
    sys.exit(1)
print(f'Gallery source graph verified: {len(members)} Flutter workspace members, required Rust crates and local imports')
