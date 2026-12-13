"""Platform governance uses a distinct, database-verified administrator allowlist."""
import json
from datetime import datetime, timezone
from typing import Literal
from uuid import UUID
from fastapi import APIRouter, Request, HTTPException
from fastapi.responses import JSONResponse
from pydantic import Field, model_validator
from cloud_admin import Strict, rpc

router = APIRouter(prefix='/api/cloud/platform', tags=['Platform administration'])

class Change(Strict):
    revision: int = Field(ge=0, le=2147483646, strict=True)
    action: Literal['approve','reject','suspend','resume','activate_subscription','set_trial','cancel_subscription']
    reason: str = Field(min_length=5, max_length=500)
    plan: str | None = Field(default=None, min_length=1, max_length=80)
    monthly_cents: int | None = Field(default=None, ge=0, le=100000000, strict=True)
    access_until: datetime | None = None

    @model_validator(mode='after')
    def validate_change(self):
        if len(self.reason.strip()) < 5:
            raise ValueError('Provide a reason')
        if self.action in ('activate_subscription','set_trial'):
            if not self.plan or not self.plan.strip() or self.monthly_cents is None or self.access_until is None or self.access_until.tzinfo is None or self.access_until <= datetime.now(timezone.utc):
                raise ValueError('Plan, amount and future time-zone-aware expiry required')
            if self.action == 'set_trial' and self.monthly_cents != 0:
                raise ValueError('Trial must be free')
        elif any(x is not None for x in (self.plan,self.monthly_cents,self.access_until)):
            raise ValueError('Unexpected subscription fields')
        return self

@router.get('/context')
async def context(request: Request):
    return await rpc(request,'dispatchly_platform_context',{},include_identity=True)

@router.get('/agencies')
async def agencies(request: Request, after: UUID | None = None):
    return await rpc(request,'dispatchly_platform_list',{'p_after':str(after) if after else None})


class AgencySearch(Strict):
    query: str | None = Field(default=None, max_length=254)
    review_status: Literal['pending', 'approved', 'rejected'] | None = None
    after: UUID | None = None


@router.post('/agency-search')
async def search_agencies(request: Request, body: AgencySearch):
    query = (body.query or '').strip() or None
    after = str(body.after) if body.after else None
    try:
        return await rpc(request, 'dispatchly_platform_search_agencies', {
            'p_search': query, 'p_review': body.review_status, 'p_after': after,
        })
    except HTTPException as error:
        if (error.status_code != 503 or error.detail != {'code': 'platform_agency_search_setup_incomplete'}
                or query is not None or body.review_status is not None):
            raise
        # The existing listing RPC performs the same independent platform authorization.
        legacy = await rpc(request, 'dispatchly_platform_list', {'p_after': after})
        result = json.loads(legacy.body)
        rows = result.get('rows')
        if not isinstance(rows, list) or (len(rows) == 50 and not isinstance(rows[-1].get('id'), str)):
            raise HTTPException(503, 'Unexpected platform register response')
        result['next_cursor'] = rows[-1]['id'] if len(rows) == 50 else None
        return JSONResponse(result, headers={'Cache-Control': 'no-store, private'})


@router.get('/agencies/{agency_id}/history')
async def history(request: Request, agency_id: UUID):
    return await rpc(request,'dispatchly_platform_history',{'p_agency_id':str(agency_id)})

@router.post('/agencies/{agency_id}/change')
async def change(request: Request, agency_id: UUID, body: Change):
    return await rpc(request,'dispatchly_platform_change',{
        'p_agency_id':str(agency_id),'p_revision':body.revision,'p_action':body.action,
        'p_reason':body.reason.strip(),'p_plan':body.plan.strip() if body.plan else None,
        'p_monthly_cents':body.monthly_cents,'p_access_until':body.access_until.isoformat() if body.access_until else None})

class Plan(Strict):
    id: UUID | None = None
    revision: int | None = Field(default=None, ge=0, le=2147483646, strict=True)
    name: str = Field(min_length=1,max_length=80)
    monthly_cents: int = Field(ge=0,le=100000000,strict=True)
    enabled: bool = Field(strict=True)

    @model_validator(mode='after')
    def validate_plan(self):
        if not self.name.strip() or (self.id is None) != (self.revision is None):
            raise ValueError('Plan identity and revision must agree')
        return self

from datetime import date
class Receipt(Strict):
    reference: str = Field(min_length=1,max_length=120)
    amount_cents: int = Field(ge=1,le=100000000,strict=True)
    received_date: date

    @model_validator(mode='after')
    def validate_receipt(self):
        if not self.reference.strip() or self.received_date > datetime.now(timezone.utc).date():
            raise ValueError('Reference and non-future receipt date required')
        return self

@router.get('/plans')
async def plans(request:Request):
    return await rpc(request,'dispatchly_platform_plans',{})

@router.post('/plans')
async def save_plan(body:Plan,request:Request):
    return await rpc(request,'dispatchly_platform_save_plan',{'p_id':str(body.id) if body.id else None,'p_revision':body.revision,'p_name':body.name.strip(),'p_monthly_cents':body.monthly_cents,'p_enabled':body.enabled})

@router.post('/agencies/{agency_id}/receipts')
async def record_receipt(agency_id:UUID,body:Receipt,request:Request):
    return await rpc(request,'dispatchly_platform_record_receipt',{'p_agency_id':str(agency_id),'p_reference':body.reference.strip(),'p_amount_cents':body.amount_cents,'p_received_date':body.received_date.isoformat()})
