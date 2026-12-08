"""Dispatchly TMS B2.3 — FastAPI draft invoice tests, no live Supabase writes.

Run from project root: python tests/test_task_b2_cloud_invoices.py
"""
from __future__ import annotations

import json
import os
import sys
from pathlib import Path
from unittest.mock import patch

import httpx
from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import auth_client
import cloud_invoice_write

AGENCY = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
OTHER = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
CARRIER = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
INVOICE = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd'
START = '2026-11-16'
END = '2026-11-22'

role = {'name': 'owner'}
upstream = {'error': None, 'fee_type': 'percentage'}
calls = []


async def authorized_agency(request, allowed_roles):
    assert allowed_roles == {'owner', 'manager', 'accountant'}
    if request.headers.get('authorization') != 'Bearer test-token':
        raise HTTPException(401, 'Missing valid session')
    if request.headers.get('x-agency-id') != AGENCY:
        raise HTTPException(403, 'Wrong agency')
    if role['name'] not in allowed_roles:
        raise HTTPException(403, 'Role not allowed')
    return {'agency': {'id': AGENCY, 'role': role['name']}}


def handle_supabase(req: httpx.Request) -> httpx.Response:
    calls.append(req)
    assert req.method == 'POST'
    assert req.url.path == '/rest/v1/rpc/dispatchly_create_draft_invoice'
    assert req.headers['Authorization'] == 'Bearer test-token'
    assert req.headers['apikey'] == 'test-publishable'
    data = json.loads(req.content)
    assert data == {
        'p_agency_id': AGENCY,
        'p_carrier_id': CARRIER,
        'p_period_start': START,
        'p_period_end': END,
    }

    if upstream['error'] == 'overlap':
        return httpx.Response(400, json={
            'code': 'P0001',
            'message': 'An active invoice already overlaps this billing period',
        })
    if upstream['error'] == 'forbidden':
        return httpx.Response(403, json={'code':'42501', 'message': 'No permission'})
    if upstream['error'] == 'network':
        raise httpx.ConnectError('QA network error', request=req)
    if upstream['error'] == 'malformed':
        return httpx.Response(200, json={'status': 'issued'})
    fee_type = upstream['fee_type']
    return httpx.Response(200, json={
        'id': INVOICE,
        'agency_id': AGENCY,
        'carrier_id': CARRIER,
        'period_start': START,
        'period_end': END,
        'fee_type': fee_type,
        'total_gross_cents': 300000 if fee_type == 'percentage' else 0,
        'fee_cents': 18000 if fee_type == 'percentage' else 30000,
        'line_count': 1,
        'status': 'draft',
    })


_real_client = httpx.AsyncClient


def mock_async_client(*args, **kwargs):
    return _real_client(*args, transport=httpx.MockTransport(handle_supabase), **kwargs)


app = FastAPI()
app.include_router(cloud_invoice_write.router)
headers = {'Authorization': 'Bearer test-token', 'X-Agency-ID': AGENCY}
body = {'carrier_id': CARRIER, 'period_start': START, 'period_end': END}
endpoint = '/api/cloud/invoices'

with (
    patch.dict(os.environ, {'DISPATCHLY_AUTH_MODE': 'supabase'}),
    patch.object(auth_client, 'authorized_agency', side_effect=authorized_agency),
    patch.object(auth_client, 'supabase_settings', return_value=('https://example.supabase.co','test-publishable')),
    patch.object(httpx, 'AsyncClient', side_effect=mock_async_client),
    TestClient(app) as client,
):
    result = client.post(endpoint, headers=headers, json=body)
    assert result.status_code == 201, result.text
    assert result.json()['status'] == 'draft'
    assert result.json()['fee_cents'] == 18000
    assert result.json()['id'] == INVOICE
    print('PASS: Owner creates percentage draft through authorized RPC')

    upstream['fee_type'] = 'flat'
    result = client.post(endpoint, headers=headers, json=body)
    assert result.status_code == 201 and result.json()['fee_cents'] == 30000, result.text
    print('PASS: Carrier-selected flat weekly fee response')
    upstream['fee_type'] = 'percentage'

    for allowed_role in ('manager', 'accountant'):
        role['name'] = allowed_role
        result = client.post(endpoint, headers=headers, json=body)
        assert result.status_code == 201, result.text
    print('PASS: Manager and accountant can create drafts')

    role['name'] = 'dispatcher'
    before = len(calls)
    result = client.post(endpoint, headers=headers, json=body)
    assert result.status_code == 403 and len(calls) == before, result.text
    print('PASS: Dispatcher cannot create draft')
    role['name'] = 'owner'

    result = client.post(endpoint, headers={**headers,'X-Agency-ID':OTHER}, json=body)
    assert result.status_code == 403 and len(calls) == before, result.text
    print('PASS: Cross-agency request stopped before RPC')

    result = client.post(endpoint, headers={'X-Agency-ID':AGENCY}, json=body)
    assert result.status_code == 401 and len(calls) == before, result.text
    print('PASS: Missing JWT denied')

    result = client.post(endpoint, headers=headers, json={**body, 'fee_cents': 1})
    assert result.status_code == 422 and len(calls) == before, result.text
    print('PASS: Browser cannot supply or override fee amount')

    result = client.post(endpoint, headers=headers, json={**body, 'period_end':'2026-11-23'})
    assert result.status_code == 422 and len(calls) == before, result.text
    print('PASS: Non-seven-day billing window denied')

    upstream['error'] = 'overlap'
    result = client.post(endpoint, headers=headers, json=body)
    assert result.status_code == 409 and 'overlaps' in result.text, result.text
    print('PASS: PostgreSQL overlapping invoice conflict mapped to HTTP 409')

    upstream['error'] = 'forbidden'
    result = client.post(endpoint, headers=headers, json=body)
    assert result.status_code == 403, result.text
    print('PASS: Database-level authorization denied')

    upstream['error'] = 'network'
    result = client.post(endpoint, headers=headers, json=body)
    assert result.status_code == 503 and 'refresh' in result.text, result.text
    print('PASS: Uncertain network result does not advise blind retry')

    upstream['error'] = 'malformed'
    result = client.post(endpoint, headers=headers, json=body)
    assert result.status_code == 503, result.text
    print('PASS: Invalid upstream invoice response rejected')
    upstream['error'] = None

    with patch.dict(os.environ, {'DISPATCHLY_AUTH_MODE': 'local'}):
        before = len(calls)
        result = client.post(endpoint, headers=headers, json=body)
        assert result.status_code == 404 and len(calls) == before, result.text
    print('PASS: SQLite mode remains isolated')

print('ALL B2 CLOUD INVOICE API MOCK TESTS PASSED')
