#!/usr/bin/env python3
"""Inspect only the authorized BeReal App ID's MusicKit service via GET."""
import datetime as dt
import importlib.util
import json
import os
from pathlib import Path
import re
import tempfile
import urllib.parse

TARGET = 'com.ayato.bereal493'
REPOSITORY = '444yttt/Y3POSClient'
REF = 'refs/heads/codex/bereal-music-access-20261202'
ORIGIN = 'https://api.appstoreconnect.apple.com'
OUTPUT = Path('bereal-music-public/music-access.json')
SAFE_HELPER_CODES = frozenset((
    'FORBIDDEN_ERROR', 'NOT_AUTHORIZED', 'UNAUTHORIZED_ERROR', 'ENTITY_ERROR',
    'ENTITY_NOT_FOUND', 'PARAMETER_ERROR', 'STATE_ERROR', 'UNEXPECTED_ERROR',
    'RATE_LIMIT_EXCEEDED', 'CONFLICT_ERROR', 'ENTITY_ERROR.ATTRIBUTE.INVALID',
    'ENTITY_ERROR.RELATIONSHIP.INVALID'))


class ScopedReadOnlyAPI:
    """Enforce method, origin, exact registration filter and capability scope."""
    def __init__(self, delegate):
        self.delegate = delegate
        self.capability_path = None

    def allow_capabilities_for(self, resource_id):
        if not isinstance(resource_id, str) or not re.fullmatch(r'[A-Za-z0-9_-]{1,128}', resource_id):
            raise RuntimeError('Invalid scoped registration reference')
        self.capability_path = '/v1/bundleIds/' + resource_id + '/bundleIdCapabilities'

    def request(self, method, path, body=None):
        if method != 'GET' or body is not None:
            raise RuntimeError('Apple mutations are disabled')
        url = urllib.parse.urlsplit(path)
        if url.scheme or url.netloc:
            if (url.scheme != 'https' or url.netloc != 'api.appstoreconnect.apple.com'
                    or url.username or url.password):
                raise RuntimeError('Unapproved Apple API origin')
        if url.fragment:
            raise RuntimeError('Unapproved Apple API fragment')
        if url.path == '/v1/bundleIds':
            query = urllib.parse.parse_qs(url.query, keep_blank_values=True)
            if query.get('filter[identifier]') != [TARGET]:
                raise RuntimeError('Unapproved bundle query scope')
            if set(query) - {'filter[identifier]', 'fields[bundleIds]', 'limit', 'cursor'}:
                raise RuntimeError('Unapproved bundle query fields')
        elif not self.capability_path or url.path != self.capability_path:
            raise RuntimeError('Unapproved Apple API resource')
        return self.delegate.request('GET', path)

    def collection(self, path, filters=None):
        if path == self.capability_path:
            if filters:
                raise RuntimeError('Unapproved capability query fields')
            # Match Fastlane 2.241.0's default get_capabilities request after
            # the initial GET with a generic limit=200 returned HTTP 400.
            next_url = path
        else:
            next_url = path + '?' + urllib.parse.urlencode({'limit': '200', **(filters or {})})
        result, seen = [], set()
        while next_url:
            if not isinstance(next_url, str) or next_url in seen or len(seen) >= 100:
                raise RuntimeError('Invalid collection pagination')
            seen.add(next_url)
            response = self.request('GET', next_url)
            if not isinstance(response, dict) or not isinstance(response.get('data'), list):
                raise RuntimeError('Invalid collection response')
            if len(response['data']) > 200 or len(result) + len(response['data']) > 20000:
                raise RuntimeError('Collection response exceeded diagnostic bounds')
            if not all(isinstance(item, dict) for item in response['data']):
                raise RuntimeError('Invalid collection member')
            result.extend(response['data'])
            next_url = response.get('links', {}).get('next')
        return result


def public_failure(exc):
    # Publish only a status and fixed codes; errors may contain private inputs.
    message = str(exc)
    match = re.search(r'\(HTTP ([1-5][0-9]{2})\)', message)
    # The existing helper already strips raw Apple descriptions and emits only
    # its fixed error-code allowlist. Recheck that allowlist before publication.
    suffix = message.partition('Apple error codes: ')[2]
    codes = sorted({code for code in re.findall(r'\b[A-Z][A-Z0-9_]*(?:\.[A-Z0-9_]+)*\b', suffix)
                    if code in SAFE_HELPER_CODES})
    return {'http_status': int(match.group(1)) if match else None, 'apple_error_codes': codes}


def explicit_setting_booleans(value, depth=0):
    if depth > 6:
        return set()
    values = set()
    if isinstance(value, dict):
        if type(value.get('enabled')) is bool:
            values.add(value['enabled'])
        for child in value.values():
            if isinstance(child, (dict, list)):
                values.update(explicit_setting_booleans(child, depth + 1))
    elif isinstance(value, list):
        for child in value[:256]:
            values.update(explicit_setting_booleans(child, depth + 1))
    return values


def inspect_music_access(api):
    result = {'schema_version': 1, 'mode': 'scoped_music_access_get_only',
              'target_bundle_identifier': TARGET,
              'apple_resources_created_or_modified': False,
              'apple_certificate_or_signing_private_key_decoded': False,
              'signed_ipa_created': False, 'runtime_music_request_tested': False,
              'registration_read_allowed': False, 'capability_read_allowed': False,
              'music_kit_capability_present': None,
              'music_kit_runtime_service_status_independently_verified': False}
    try:
        registrations = api.collection('/v1/bundleIds', {
            'filter[identifier]': TARGET, 'fields[bundleIds]': 'identifier,platform'})
    except Exception as exc:
        result['registration_failure'] = public_failure(exc)
        return result
    result['registration_read_allowed'] = True
    exact = [item for item in registrations
             if item.get('attributes', {}).get('identifier') == TARGET]
    compatible = [item for item in exact
                  if item.get('attributes', {}).get('platform') in ('IOS', 'UNIVERSAL')]
    result['exact_registration_count'] = len(exact)
    result['compatible_registration_count'] = len(compatible)
    if len(exact) != 1 or len(compatible) != 1:
        result['inspection_status'] = 'registration_missing_ambiguous_or_incompatible'
        return result
    platform = compatible[0]['attributes']['platform']
    result['registration_platform'] = platform
    try:
        api.allow_capabilities_for(compatible[0].get('id'))
        capabilities = api.collection(api.capability_path)
    except Exception as exc:
        result['capability_failure'] = public_failure(exc)
        return result
    result['capability_read_allowed'] = True
    music = [item for item in capabilities
             if item.get('attributes', {}).get('capabilityType') == 'MUSIC_KIT']
    result['capability_record_count'] = len(capabilities)
    result['music_kit_capability_record_count'] = len(music)
    result['music_kit_capability_present'] = bool(music)
    result['music_kit_records'] = [
        {'reported_enabled': item.get('attributes', {}).get('enabled')
         if type(item.get('attributes', {}).get('enabled')) is bool else None,
         'settings_enabled_values': sorted(explicit_setting_booleans(item.get('attributes', {}).get('settings')))}
        for item in music]
    result['inspection_status'] = 'music_kit_record_present' if music else 'music_kit_record_not_listed'
    result['interpretation'] = ('MUSIC_KIT is an App Service identifier in pinned Fastlane 2.241.0. '
                                'This records API configuration evidence; actual MusicKit token/catalog access was not tested.')
    return result


def load_profile_helper():
    spec = importlib.util.spec_from_file_location(
        'existing_profile_helper', Path(__file__).with_name('prepare-ci-profile.py'))
    helper = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(helper)
    return helper


def validate_ci_scope(environment):
    if environment.get('GITHUB_REPOSITORY') != REPOSITORY or environment.get('GITHUB_REF') != REF:
        raise RuntimeError('Only the authorized diagnostic branch may initialize API credentials')


def main():
    validate_ci_scope(os.environ)
    try:
        helper = load_profile_helper()
        with tempfile.TemporaryDirectory(prefix='bereal-music-api-') as directory:
            key_path = Path(directory) / 'api-key.p8'
            descriptor = os.open(key_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(descriptor, 'w') as stream:
                stream.write(os.environ['ASC_PRIVATE_KEY'].replace('\\n', '\n').strip() + '\n')
            token = helper.make_jwt(os.environ['ASC_KEY_ID'], os.environ['ASC_ISSUER_ID'], key_path)
            result = inspect_music_access(ScopedReadOnlyAPI(helper.AppleAPI(token)))
    except Exception as exc:
        result = {'schema_version': 1, 'mode': 'scoped_music_access_get_only',
                  'target_bundle_identifier': TARGET, 'initialization_failed': True,
                  'failure': public_failure(exc), 'apple_resources_created_or_modified': False,
                  'apple_certificate_or_signing_private_key_decoded': False,
                  'signed_ipa_created': False, 'runtime_music_request_tested': False}
    result['recorded_at'] = dt.datetime.now(dt.timezone.utc).isoformat().replace('+00:00', 'Z')
    OUTPUT.parent.mkdir(exist_ok=True)
    OUTPUT.write_text(json.dumps(result, indent=2) + '\n')
    print('GET-only scoped MusicKit configuration diagnostic saved; no Apple resources were modified.')
    return 0 if result.get('capability_read_allowed') else 1


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except RuntimeError:
        print('Refused to initialize credentials outside the authorized diagnostic CI scope.')
        raise SystemExit(1)
