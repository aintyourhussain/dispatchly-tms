"""Agency onboarding, owner settings and finance reporting via user JWT RPCs."""
from datetime import date
import json
import logging
import os
import re
from typing import Literal
from urllib.parse import urlsplit
from uuid import UUID
import httpx
from supabase_http import supabase_client
from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field, ConfigDict
import auth_client
from cloud_load_write import require_cloud_mode

router = APIRouter(prefix='/api/cloud', tags=['Agency administration and reports'])
logger = logging.getLogger(__name__)
ROLES = Literal['manager','dispatcher','accountant','viewer']
class Strict(BaseModel):
    model_config = ConfigDict(extra='forbid')
class Name(Strict):
    name: str = Field(min_length=2,max_length=120)
class Invite(Strict):
    email: str = Field(min_length=3,max_length=254)
    role: ROLES
class Accept(Strict):
    code: str = Field(pattern=r'^[0-9a-f]{64}$')
class Member(Strict):
    role: ROLES
    status: Literal['active','inactive']
class Assignment(Strict):
    carrier_id: UUID
    assigned: bool


class Employee(Strict):
    email: str = Field(min_length=3, max_length=254)
    name: str = Field(min_length=2, max_length=120)
    role: ROLES
    carrier_ids: list[UUID] = Field(default_factory=list, max_length=100)


def employee_auth_settings():
    key = os.getenv('DISPATCHLY_SUPABASE_AUTH_ADMIN_KEY', '').strip()
    redirect = os.getenv('DISPATCHLY_EMPLOYEE_SETUP_URL', '').strip()
    try:
        parsed = urlsplit(redirect)
        allowed = parsed.scheme == 'https' or (
            parsed.scheme == 'http' and parsed.hostname in {'localhost', '127.0.0.1', '::1'}
            and os.getenv('DISPATCHLY_ENV') == 'development'
        )
        if (not key or not allowed or not parsed.hostname or parsed.username or parsed.password
                or parsed.path not in ('', '/') or parsed.query or parsed.fragment):
            raise ValueError()
        url, public = auth_client.supabase_settings()
        if key == public:
            raise ValueError()
    except ValueError:
        raise HTTPException(503, {'code': 'employee_setup_incomplete'}) from None
    return url, key, redirect

async def rpc(request: Request, name: str, payload: dict, roles=None, *, include_identity=False):
    require_cloud_mode()
    scheme, _, token = request.headers.get('authorization','').partition(' ')
    if scheme.lower()!='bearer' or not token.strip() or len(token)>8192:
        raise HTTPException(401,'Valid session required')
    if roles is not None:
        ctx=await auth_client.authorized_agency(request,roles)
        payload={**payload,'p_agency_id':str(UUID(ctx['agency']['id']))}
    else:
        # Onboarding must work for a verified user with no membership yet.
        user=await auth_client._supabase_get('/auth/v1/user',token)
        if not isinstance(user,dict) or not user.get('id') or user.get('is_anonymous'):
            raise HTTPException(401,'Valid session required')
    url,key=auth_client.supabase_settings()
    try:
        async with supabase_client(20) as client:
            res=await client.post(f'{url}/rest/v1/rpc/{name}',headers={'apikey':key,'Authorization':f'Bearer {token}','Cache-Control':'no-store'},json=payload)
    except httpx.RequestError:
        if include_identity:
            logger.warning("request_id=%s workspace RPC connection failed", getattr(request.state, 'request_id', '-'))
            raise HTTPException(503, {'code': 'workspace_database_unavailable'}) from None
        raise HTTPException(503,'Operation result unavailable; refresh before retrying') from None
    try: data=res.json()
    except ValueError: data=None
    if res.status_code!=200:
        code=data.get('code') if isinstance(data,dict) else None
        if name == 'dispatchly_platform_context' and code in ('PGRST202', '42883'):
            # Fail closed. Never fall back to pre-platform membership checks.
            raise HTTPException(503, 'Workspace setup incomplete. Contact the platform administrator.')
        if include_identity and (res.status_code >= 500 or code in {'42P01', '42703', 'PGRST106'}):
            logger.warning("request_id=%s workspace RPC upstream_status=%d",
                           getattr(request.state, 'request_id', '-'), res.status_code)
            raise HTTPException(503, {'code': 'workspace_database_unavailable'})
        if name == 'dispatchly_platform_search_agencies' and code in ('PGRST202', '42883'):
            raise HTTPException(503, {'code': 'platform_agency_search_setup_incomplete'})
        if name == 'dispatchly_agency_dashboard' and code == 'PGRST202':
            raise HTTPException(503, {'code': 'agency_dashboard_setup_incomplete'})
        if name in {'dispatchly_employee_directory', 'dispatchly_prepare_employee'} and code == 'PGRST202':
            raise HTTPException(503, {'code': 'employee_setup_incomplete'})
        status=401 if res.status_code==401 else 403 if code=='42501' or res.status_code==403 else 404 if code=='P0002' else 409 if code in ('P0001','23505') else 422 if code=='22023' else 503
        # Do not expose upstream schema or sensitive details.
        messages={401:'Session expired',403:'Permission denied or email not confirmed',404:'Record or invitation unavailable',409:'Operation conflicts with existing membership or records',422:'Invalid input',503:'Operation unavailable; refresh before retrying'}
        raise HTTPException(status,messages[status])
    if not isinstance(data,dict): raise HTTPException(503,'Unexpected operation response')
    if include_identity:
        data = {**data, 'user_id': user['id'], 'email': user.get('email')}
    return JSONResponse(data,headers={'Cache-Control':'no-store, private','X-Content-Type-Options':'nosniff'})

@router.post('/onboarding/agency')
async def create_agency(body:Name,request:Request):
    return await rpc(request,'dispatchly_create_agency',{'p_name':body.name})
@router.post('/onboarding/accept')
async def accept_invite(body:Accept,request:Request):
    return await rpc(request,'dispatchly_accept_team_invite',{'p_code':body.code})
@router.get('/settings/team')
async def team(request:Request):
    return await rpc(request,'dispatchly_team_settings',{}, {'owner'})


@router.get('/settings/employees')
async def employee_directory(request: Request):
    try:
        return await rpc(request, 'dispatchly_employee_directory', {}, {'owner','manager'})
    except HTTPException as error:
        if error.detail != {'code': 'employee_setup_incomplete'}:
            raise
        return await rpc(request, 'dispatchly_team_settings', {}, {'owner'})


@router.post('/settings/employees', status_code=202)
async def provision_employee(body: Employee, request: Request):
    require_cloud_mode()
    context = await auth_client.authorized_agency(request, {'owner','manager'})
    if context['agency']['role'] == 'manager' and body.role == 'manager':
        raise HTTPException(403, 'Managers cannot create other managers')
    email = body.email.strip().lower()
    name = body.name.strip()
    if not re.fullmatch(r'[^@\s]+@[^@\s]+\.[^@\s]+', email) or len(name) < 2:
        raise HTTPException(422, 'Enter a valid employee name and email')
    if body.role != 'dispatcher' and body.carrier_ids:
        raise HTTPException(422, 'Carrier assignments require a dispatcher role')
    url, key, redirect = employee_auth_settings()
    invitation = await rpc(request, 'dispatchly_prepare_employee', {
        'p_email': email, 'p_name': name, 'p_role': body.role,
        'p_carrier_ids': sorted({str(carrier) for carrier in body.carrier_ids}),
    }, {'owner','manager'})
    result = json.loads(invitation.body)
    code = result.get('code')
    if not isinstance(code, str) or not re.fullmatch(r'[0-9a-f]{64}', code):
        raise HTTPException(503, 'Could not confirm the agency invitation')
    headers = {'apikey': key}
    if not key.startswith('sb_secret_'):
        headers['Authorization'] = 'Bearer ' + key
    try:
        async with httpx.AsyncClient(timeout=10, follow_redirects=False) as client:
            await client.post(url + '/auth/v1/invite', params={'redirect_to': redirect}, headers=headers,
                              json={'email': email, 'data': {'full_name': name, 'dispatchly_employee_code': code}})
    except httpx.RequestError:
        # Keep the verified-email invitation usable after ambiguous delivery failures.
        pass
    # Never disclose whether the address already had an Auth identity.
    return JSONResponse({'code': code}, status_code=202, headers={'Cache-Control': 'no-store, private'})
@router.post('/settings/invites')
async def invite(body:Invite,request:Request):
    return await rpc(request,'dispatchly_create_team_invite',{'p_email':body.email,'p_role':body.role},{'owner'})
@router.post('/settings/invites/{invite_id}/revoke')
async def revoke(invite_id:UUID,request:Request):
    return await rpc(request,'dispatchly_revoke_team_invite',{'p_invite_id':str(invite_id)},{'owner'})
@router.patch('/settings/members/{user_id}')
async def member(user_id:UUID,body:Member,request:Request):
    return await rpc(request,'dispatchly_update_team_member',{'p_user_id':str(user_id),'p_role':body.role,'p_status':body.status},{'owner'})
@router.put('/settings/members/{user_id}/carrier')
async def assignment(user_id:UUID,body:Assignment,request:Request):
    return await rpc(request,'dispatchly_set_dispatcher_carrier',{'p_user_id':str(user_id),'p_carrier_id':str(body.carrier_id),'p_assigned':body.assigned},{'owner'})
@router.patch('/settings/agency')
async def rename(body:Name,request:Request):
    return await rpc(request,'dispatchly_rename_agency',{'p_name':body.name},{'owner'})
@router.get('/dashboard')
async def dashboard(request: Request):
    return await rpc(request, 'dispatchly_agency_dashboard', {}, {'owner','manager','dispatcher','accountant'})


@router.get('/reports/billing')
async def report(request:Request,start:date,end:date):
    if end<start or (end-start).days>365: raise HTTPException(422,'Choose up to 366 days')
    return await rpc(request,'dispatchly_billing_report',{'p_start':start.isoformat(),'p_end':end.isoformat()},{'owner','manager','accountant'})


@router.get('/reports/operations')
async def operations_report(request: Request, start: date, end: date, carrier_id: UUID | None = None):
    if end < start or (end - start).days > 365:
        raise HTTPException(422, 'Choose up to 366 days')
    return await rpc(request, 'dispatchly_operations_report', {
        'p_start': start.isoformat(),
        'p_end': end.isoformat(),
        'p_carrier_id': str(carrier_id) if carrier_id else None,
    }, {'owner', 'manager', 'accountant'})
