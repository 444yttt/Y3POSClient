"""Scoped MusicKit diagnostics must never mutate Apple or disclose raw records."""
import importlib.util
import copy
import json
from pathlib import Path
import unittest
from unittest.mock import Mock

spec = importlib.util.spec_from_file_location(
    'bereal_music_access', Path(__file__).parents[1] / 'scripts/bereal-music-access.py')
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)


def registration(identifier=probe.TARGET, platform='UNIVERSAL', reference='PRIVATE_ROOT_ID'):
    return {'id': reference, 'attributes': {'identifier': identifier, 'platform': platform}}


class MusicAccessTest(unittest.TestCase):
    def api(self, registrations=None, capabilities=None):
        delegate = Mock()
        delegate.request.side_effect = [{'data': registrations if registrations is not None else [registration()]},
                                        {'data': capabilities or []}]
        return probe.ScopedReadOnlyAPI(delegate), delegate

    def test_all_mutation_methods_and_get_bodies_are_rejected(self):
        api, delegate = self.api()
        for method in ('POST', 'PATCH', 'DELETE', 'PUT', 'get'):
            with self.assertRaises(RuntimeError):
                api.request(method, '/v1/bundleIds?filter%5Bidentifier%5D=' + probe.TARGET)
        with self.assertRaises(RuntimeError):
            api.request('GET', '/v1/bundleIds', {})
        delegate.request.assert_not_called()

    def test_exact_filter_and_one_registration_bound_capability_path(self):
        api, delegate = self.api(capabilities=[{'id': 'PRIVATE_CAP', 'attributes': {
            'capabilityType': 'MUSIC_KIT', 'enabled': True,
            'settings': [{'key': 'PRIVATE_SETTING', 'options': [{'enabled': True, 'key': 'PRIVATE_OPTION'}]}]}}])
        result = probe.inspect_music_access(api)
        self.assertEqual(result['exact_registration_count'], 1)
        self.assertTrue(result['music_kit_capability_present'])
        self.assertEqual(result['music_kit_records'], [{'reported_enabled': True, 'settings_enabled_values': [True]}])
        self.assertFalse(result['apple_resources_created_or_modified'])
        self.assertEqual(len(delegate.request.call_args_list), 2)
        self.assertTrue(all(call.args[0] == 'GET' for call in delegate.request.call_args_list))
        self.assertIn('filter%5Bidentifier%5D=com.ayato.bereal493', delegate.request.call_args_list[0].args[1])
        self.assertEqual(delegate.request.call_args_list[1].args[1], '/v1/bundleIds/PRIVATE_ROOT_ID/bundleIdCapabilities')
        serialized = json.dumps(result)
        for value in ('PRIVATE_ROOT_ID', 'PRIVATE_CAP', 'PRIVATE_SETTING', 'PRIVATE_OPTION'):
            self.assertNotIn(value, serialized)

    def test_prefix_and_unrelated_results_cannot_expand_capability_scope(self):
        api, delegate = self.api(registrations=[registration(probe.TARGET + '.Widgets'),
                                               registration('private.unrelated'), registration()])
        result = probe.inspect_music_access(api)
        self.assertEqual(result['exact_registration_count'], 1)
        self.assertEqual(delegate.request.call_count, 2)
        self.assertNotIn('private.unrelated', json.dumps(result))

    def test_missing_ambiguous_or_wrong_platform_registration_stops_before_capabilities(self):
        for registrations in ([], [registration(), registration()], [registration(platform='MAC_OS')]):
            api, delegate = self.api(registrations=registrations)
            result = probe.inspect_music_access(api)
            self.assertFalse(result['capability_read_allowed'])
            self.assertIsNone(result['music_kit_capability_present'])
            self.assertEqual(delegate.request.call_count, 1)

    def test_absent_music_record_is_configuration_observation_not_runtime_claim(self):
        api, _ = self.api(capabilities=[{'id': 'HIDDEN', 'attributes': {'capabilityType': 'PUSH_NOTIFICATIONS',
                                                                      'settings': 'PRIVATE_ACCOUNT_TEXT'}}])
        result = probe.inspect_music_access(api)
        self.assertFalse(result['music_kit_capability_present'])
        self.assertEqual(result['music_kit_capability_record_count'], 0)
        self.assertFalse(result['music_kit_runtime_service_status_independently_verified'])
        self.assertNotIn('PRIVATE_ACCOUNT_TEXT', json.dumps(result))

    def test_raw_apple_failure_is_reduced_to_status(self):
        api, delegate = self.api()
        delegate.request.side_effect = RuntimeError('Private resource PRIVATE_SECRET failed (HTTP 403). Raw account text')
        result = probe.inspect_music_access(api)
        self.assertEqual(result['registration_failure'], {'http_status': 403, 'apple_error_codes': []})
        serialized = json.dumps(result)
        self.assertNotIn('PRIVATE_SECRET', serialized)
        self.assertNotIn('Raw account text', serialized)

    def test_capability_request_matches_fastlane_default_without_limit_query(self):
        api, delegate = self.api()
        probe.inspect_music_access(api)
        method, path = delegate.request.call_args_list[1].args
        self.assertEqual(method, 'GET')
        self.assertEqual(path, '/v1/bundleIds/PRIVATE_ROOT_ID/bundleIdCapabilities')
        self.assertNotIn('?', path)

    def test_only_existing_helper_error_code_allowlist_is_published(self):
        failure = probe.public_failure(RuntimeError(
            'Private input PRIVATE_SECRET (HTTP 400). Apple error codes: '
            'PARAMETER_ERROR, PRIVATE_SECRET, ENTITY_ERROR.ATTRIBUTE.INVALID.'))
        self.assertEqual(failure, {'http_status': 400, 'apple_error_codes': [
            'ENTITY_ERROR.ATTRIBUTE.INVALID', 'PARAMETER_ERROR']})
        self.assertNotIn('PRIVATE_SECRET', json.dumps(failure))

    def test_oversized_capability_page_is_rejected_without_publishing_records(self):
        api, delegate = self.api(capabilities=[{'id': 'HIDDEN', 'attributes': {
            'capabilityType': 'MUSIC_KIT'}}] * 201)
        result = probe.inspect_music_access(api)
        self.assertFalse(result['capability_read_allowed'])
        self.assertIsNone(result['music_kit_capability_present'])
        self.assertNotIn('HIDDEN', json.dumps(result))

    def test_scope_and_cross_origin_pagination_escape_fail_before_delegate(self):
        api, delegate = self.api()
        for path in ('https://evil.example/v1/bundleIds?filter%5Bidentifier%5D=' + probe.TARGET,
                     '/v1/certificates', '/v1/bundleIds?filter%5Bidentifier%5D=private.other',
                     '/v1/bundleIds/OTHER/bundleIdCapabilities'):
            with self.assertRaises(RuntimeError):
                api.request('GET', path)
        delegate.request.assert_not_called()
        api, delegate = self.api()
        delegate.request.side_effect = [{'data': [], 'links': {'next': 'https://evil.example/v1/bundleIds'}}]
        result = probe.inspect_music_access(api)
        self.assertFalse(result['registration_read_allowed'])
        self.assertEqual(delegate.request.call_count, 1)

    def test_branch_guard_excludes_main_and_other_repositories(self):
        probe.validate_ci_scope({'GITHUB_REPOSITORY': probe.REPOSITORY, 'GITHUB_REF': probe.REF})
        for environment in ({}, {'GITHUB_REPOSITORY': probe.REPOSITORY, 'GITHUB_REF': 'refs/heads/main'},
                            {'GITHUB_REPOSITORY': 'private/other', 'GITHUB_REF': probe.REF}):
            with self.assertRaises(RuntimeError):
                probe.validate_ci_scope(environment)


def music_capability():
    return {'type': 'bundleIdCapabilities', 'id': 'PRIVATE_MUSIC_ID',
            'attributes': {'capabilityType': 'MUSIC_KIT', 'settings': []}}


class MusicActivationTest(unittest.TestCase):
    def delegate(self, initial=None, created=None, after=None):
        delegate = Mock()
        delegate.request.side_effect = [
            {'data': [registration()]}, {'data': initial or []},
            {'data': created if created is not None else music_capability()},
            {'data': after if after is not None else [music_capability()]}]
        return delegate

    def test_missing_service_is_created_once_with_exact_root_schema_and_readback(self):
        other = {'id': 'PRIVATE_OTHER', 'attributes': {'capabilityType': 'IN_APP_PURCHASE'}}
        delegate = self.delegate(initial=[other], after=[other, music_capability()])
        result = probe.enable_music_kit(delegate)
        self.assertEqual([call.args[0] for call in delegate.request.call_args_list], ['GET', 'GET', 'POST', 'GET'])
        post = delegate.request.call_args_list[2]
        self.assertEqual(post.args[1], '/v1/bundleIdCapabilities')
        self.assertEqual(post.args[2], {'data': {'type': 'bundleIdCapabilities',
            'attributes': {'capabilityType': 'MUSIC_KIT', 'settings': []},
            'relationships': {'bundleId': {'data': {'type': 'bundleIds', 'id': 'PRIVATE_ROOT_ID'}}}}})
        self.assertEqual(result['activation_status'], 'created_and_verified')
        self.assertTrue(result['configuration_readback_verified'])
        self.assertTrue(result['apple_resources_created_or_modified'])
        self.assertTrue(result['other_capability_record_count_unchanged'])
        self.assertFalse(result['runtime_music_request_tested'])
        serialized = json.dumps(result)
        for secret in ('PRIVATE_ROOT_ID', 'PRIVATE_MUSIC_ID', 'PRIVATE_OTHER'):
            self.assertNotIn(secret, serialized)

    def test_existing_service_is_noop_with_no_post(self):
        delegate = self.delegate(initial=[music_capability()])
        result = probe.enable_music_kit(delegate)
        self.assertEqual(result['activation_status'], 'already_present_no_write')
        self.assertFalse(result['activation_attempted'])
        self.assertFalse(result['apple_resources_created_or_modified'])
        self.assertTrue(result['configuration_readback_verified'])
        self.assertEqual(delegate.request.call_count, 2)
        self.assertTrue(all(call.args[0] == 'GET' for call in delegate.request.call_args_list))

    def test_failed_or_ambiguous_preflight_cannot_post(self):
        scenarios = [[RuntimeError('Private (HTTP 403)')],
                     [{'data': [registration(), registration()]}],
                     [{'data': [registration()]}, RuntimeError('Private (HTTP 400)')]]
        for responses in scenarios:
            delegate = Mock()
            delegate.request.side_effect = responses
            result = probe.enable_music_kit(delegate)
            self.assertEqual(result['activation_status'], 'preflight_failed_no_write')
            self.assertFalse(result['activation_attempted'])
            self.assertTrue(all(call.args[0] == 'GET' for call in delegate.request.call_args_list))

    def test_duplicate_or_explicitly_disabled_existing_records_are_not_verified(self):
        disabled = music_capability()
        disabled['attributes']['enabled'] = False
        for capabilities in ([disabled], [music_capability(), music_capability()]):
            delegate = self.delegate(initial=capabilities)
            result = probe.enable_music_kit(delegate)
            self.assertEqual(result['activation_status'], 'present_but_not_verified_no_write')
            self.assertFalse(result['activation_attempted'])
            self.assertFalse(result['configuration_readback_verified'])
            self.assertEqual(delegate.request.call_count, 2)

    def test_writer_rejects_other_methods_routes_and_schemas_before_delegate(self):
        delegate = Mock()
        writer = probe.SingleMusicKitCreateAPI(delegate, 'PRIVATE_ROOT_ID')
        valid = writer.body()
        altered = []
        for key, value in [('capabilityType', 'PUSH_NOTIFICATIONS'), ('settings', [{'enabled': True}])]:
            body = copy.deepcopy(valid)
            body['data']['attributes'][key] = value
            altered.append(body)
        foreign = copy.deepcopy(valid)
        foreign['data']['relationships']['bundleId']['data']['id'] = 'PRIVATE_FOREIGN_ID'
        altered.append(foreign)
        for body in altered:
            with self.assertRaises(RuntimeError):
                writer.request('POST', '/v1/bundleIdCapabilities', body)
        for method, path in [('PATCH', '/v1/bundleIdCapabilities'), ('DELETE', '/v1/bundleIdCapabilities'),
                             ('POST', '/v1/certificates'), ('POST', 'https://evil.example/v1/bundleIdCapabilities')]:
            with self.assertRaises(RuntimeError):
                writer.request(method, path, valid)
        delegate.request.assert_not_called()

    def test_writer_never_retries_a_post_even_after_failure(self):
        delegate = Mock()
        delegate.request.side_effect = RuntimeError('private request failed (HTTP 500)')
        writer = probe.SingleMusicKitCreateAPI(delegate, 'PRIVATE_ROOT_ID')
        with self.assertRaises(RuntimeError):
            writer.create_once()
        with self.assertRaises(RuntimeError):
            writer.create_once()
        self.assertEqual(delegate.request.call_count, 1)

    def test_post_failure_keeps_result_unconfirmed_and_stops_without_readback(self):
        delegate = Mock()
        delegate.request.side_effect = [{'data': [registration()]}, {'data': []},
                                        RuntimeError('PRIVATE_DETAIL (HTTP 403). Apple error codes: FORBIDDEN_ERROR.')]
        result = probe.enable_music_kit(delegate)
        self.assertEqual(result['activation_status'], 'creation_failed_or_unconfirmed')
        self.assertIsNone(result['apple_resources_created_or_modified'])
        self.assertFalse(result['configuration_readback_verified'])
        self.assertEqual(result['creation_failure'], {'http_status': 403, 'apple_error_codes': ['FORBIDDEN_ERROR']})
        self.assertNotIn('PRIVATE_DETAIL', json.dumps(result))
        self.assertEqual(delegate.request.call_count, 3)

    def test_unexpected_create_response_never_claims_success(self):
        wrong = music_capability()
        wrong['attributes']['capabilityType'] = 'APP_GROUPS'
        delegate = self.delegate(created=wrong)
        result = probe.enable_music_kit(delegate)
        self.assertEqual(result['activation_status'], 'unexpected_creation_response')
        self.assertFalse(result['music_kit_created'])
        self.assertFalse(result['configuration_readback_verified'])
        self.assertIsNone(result['apple_resources_created_or_modified'])
        self.assertEqual(delegate.request.call_count, 3)

    def test_foreign_creation_relationship_is_rejected_without_leaking_identity(self):
        wrong = music_capability()
        wrong['relationships'] = {'bundleId': {'data': {'type': 'bundleIds', 'id': 'PRIVATE_FOREIGN_ID'}}}
        result = probe.enable_music_kit(self.delegate(created=wrong))
        self.assertEqual(result['activation_status'], 'unexpected_creation_response')
        self.assertFalse(result['configuration_readback_verified'])
        self.assertNotIn('PRIVATE_FOREIGN_ID', json.dumps(result))

    def test_failed_or_missing_readback_records_creation_without_verification(self):
        delegate = Mock()
        delegate.request.side_effect = [{'data': [registration()]}, {'data': []},
                                        {'data': music_capability()}, RuntimeError('Private (HTTP 500)')]
        result = probe.enable_music_kit(delegate)
        self.assertEqual(result['activation_status'], 'created_readback_failed')
        self.assertTrue(result['music_kit_created'])
        self.assertFalse(result['configuration_readback_verified'])
        self.assertEqual(delegate.request.call_count, 4)
        delegate = self.delegate(after=[])
        result = probe.enable_music_kit(delegate)
        self.assertEqual(result['activation_status'], 'created_readback_not_verified')
        self.assertFalse(result['configuration_readback_verified'])
        self.assertEqual(delegate.request.call_count, 4)


if __name__ == '__main__':
    unittest.main()
