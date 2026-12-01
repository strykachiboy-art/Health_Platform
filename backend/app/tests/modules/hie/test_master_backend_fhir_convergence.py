"""Current fail-closed FHIR contract, not the superseded donor expectations."""
import json
from datetime import date
from types import SimpleNamespace
from unittest.mock import Mock

import pytest

from app.modules.hie.providers import registry
from app.modules.hie.providers.exceptions import HIEFailClosedError
from app.modules.hie.providers.fhir_r4_provider import FHIRR4Provider, PROVIDER_NAME
from app.modules.hie.providers.fhir_export import patient_to_fhir, build_fhir_collection_bundle

HOST = 'fhir.partnerhealth.org'
URL = 'https://' + HOST + '/fhir'
ISSUER = 'https://synthetic.example.invalid/fhir/tenant/1'
ID_SYSTEM = 'urn:synthetic:patient'
ID_VALUE = 'P-1'
IDENTIFIER = ID_SYSTEM + '|' + ID_VALUE


def reply(data):
    return SimpleNamespace(status_code=200, body=json.dumps(data).encode('utf-8'))


def provider(transport, token='synthetic-only'):
    return FHIRR4Provider(URL, allowed_hosts=(HOST,), transport=transport, bearer_token=token)


def responses(**changes):
    capability = {'resourceType': 'CapabilityStatement', 'fhirVersion': '4.0.1',
                  'rest': [{'mode': 'server', 'resource': [{'type': 'Patient', 'interaction': [{'code': 'search-type'}]}]}]}
    patient = {'resourceType': 'Patient', 'id': 'P1', 'identifier': [{'system': ID_SYSTEM, 'value': ID_VALUE}]}
    bundle = {'resourceType': 'Bundle', 'type': 'searchset', 'total': 1, 'entry': [{'resource': patient}]}
    bundle.update(changes)
    transport = Mock()
    transport.request.side_effect = [reply(capability), reply(bundle)]
    return transport


def test_registered_once_in_app_and_export_routes_present(app):
    assert app.testing and registry.is_provider_registered(PROVIDER_NAME)
    rules = list(app.url_map.iter_rules())
    for path in ('/api/v1/hie/fhir/export/patient/<int:patient_id>',
                 '/api/v1/hie/fhir/export/patient/<int:patient_id>/<section>'):
        matching = [rule for rule in rules if str(rule) == path and 'GET' in rule.methods]
        assert len(matching) == 1
    with app.app_context():
        instance = registry.get_provider(PROVIDER_NAME, endpoint=URL)
        assert isinstance(instance, FHIRR4Provider)
        assert instance._bearer_token is None


def test_credential_required_before_transport():
    transport = Mock()
    with pytest.raises(HIEFailClosedError):
        provider(transport, None).query_patient(IDENTIFIER)
    transport.request.assert_not_called()


@pytest.mark.parametrize('identifier', ['P-1', '', 'urn:synthetic:patient|', 'urn:synthetic:patient|P-1|extra'])
def test_unqualified_identifier_denied_before_transport(identifier):
    transport = Mock()
    with pytest.raises(HIEFailClosedError):
        provider(transport).query_patient(identifier)
    transport.request.assert_not_called()


def test_unsupported_filter_is_not_silently_substituted():
    transport = Mock()
    with pytest.raises(HIEFailClosedError):
        provider(transport).query_clinical_data(IDENTIFIER, {'resource_type': 'Invoice'})
    with pytest.raises(HIEFailClosedError):
        provider(transport).query_clinical_data(IDENTIFIER, {'params': {'patient': 'OTHER'}})
    transport.request.assert_not_called()


def test_qualified_read_requires_discovery_and_exact_patient_match():
    transport = responses()
    result = provider(transport).query_patient(IDENTIFIER)
    assert result['external_reference'] == 'P1' and len(result['records']) == 1
    calls = transport.request.call_args_list
    assert len(calls) == 2 and calls[0].kwargs['path'] == 'metadata'
    assert calls[1].kwargs['path'] == 'Patient'
    assert calls[1].kwargs['params']['identifier'] == IDENTIFIER


@pytest.mark.parametrize('change', [
    {'total': 2},
    {'link': [{'relation': 'next', 'url': 'https://unapproved.invalid/page'}]},
    {'entry': [{'resource': {'resourceType': 'Patient', 'id': 'P1', 'identifier': [{'system': ID_SYSTEM, 'value': 'OTHER'}]}}]},
])
def test_partial_or_wrong_identity_denied(change):
    transport = responses(**change)
    with pytest.raises(HIEFailClosedError):
        provider(transport).query_patient(IDENTIFIER)
    assert transport.request.call_count == 2


@pytest.mark.parametrize('method', ['submit_patient', 'submit_clinical_data', 'submit_clinical_document'])
def test_fhir_write_stays_denied(method):
    transport = Mock()
    with pytest.raises(HIEFailClosedError):
        getattr(provider(transport), method)({'synthetic': True})
    transport.request.assert_not_called()


def test_export_is_minimum_necessary_and_issuer_scoped():
    patient = SimpleNamespace(id=3, first_name='Synthetic', last_name='Patient', gender='female',
        date_of_birth=date(1990, 1, 1), is_active=True, patient_number='LOCAL-3',
        phone='synthetic-phone', email='synthetic-email', address='synthetic-address',
        emirates_id='synthetic-id', umrn='synthetic-umrn')
    resource = patient_to_fhir(patient, issuer=ISSUER)
    assert resource['identifier'] == [
        {'system': ISSUER + '/identifier/patient', 'value': '3'},
        {'system': ISSUER + '/identifier/patient-number', 'value': 'LOCAL-3'},
    ]
    assert not {'telecom', 'address'} & set(resource)
    assert not any(v in json.dumps(resource) for v in ('synthetic-phone', 'synthetic-email', 'synthetic-address', 'synthetic-id', 'synthetic-umrn'))
    bundle = build_fhir_collection_bundle([resource], issuer=ISSUER)
    assert bundle['type'] == 'collection' and 'total' not in bundle
    with pytest.raises(ValueError):
        build_fhir_collection_bundle([resource, resource], issuer=ISSUER)
