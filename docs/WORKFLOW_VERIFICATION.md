# Workflow verification

| Workflow | Finding and fix | Evidence and status |
| --- | --- | --- |
| Account and agency onboarding | Existing Supabase confirmation, access check, agency application and platform approval remain the authority. | **VERIFIED WORKING** in API and browser fixtures. Live email and membership remain unverified. |
| Platform gate and register | Configured REST API lacks agency search. The exact missing-function response enables the independently authorized unfiltered register in `cloud_platform.py`. | **VERIFIED WORKING** in API fixtures. Hosted filters **BLOCKED BY ENVIRONMENT** until the existing migration or schema-cache repair. |
| Operations totals | Configured REST API lacks the dashboard RPC. Existing setup message and retry remain available. | **BLOCKED BY ENVIRONMENT** until installed or exposed to REST. |
| Rate confirmation | Groq vision is the default provider in `cloud_rate_confirmation.py`. FastAPI renders PDF pages and validates returned JSON. | **VERIFIED WORKING** against live Groq on a synthetic PDF, plus mocked scanned PDF and validation tests. Customer documents were outside this verification. |
| Broker creation | New transactional RPC uses existing agency writer permissions, duplicate checks and rollback. | **VERIFIED WORKING** in isolated PostgreSQL and Chromium API fixtures. Hosted migration pending. |
| Employee setup | Existing invites extended with email activation, authority limits and atomic assignment. | **VERIFIED WORKING** in the local SQL fixture, mocked API and Chromium activation. **REQUIRES LIVE VERIFICATION** for email and first sign-in. |
| Load details and dispatch | Right-side drawer separates route, parties, assignments, financial terms and status actions. Existing status API validates transitions. | **VERIFIED WORKING** in Chromium and offline API regression. |
| Carrier, broker, fleet, driver | Existing write and assignment APIs remain authoritative. Directory navigation and association use existing IDs. | **VERIFIED WORKING** in offline API tests. |
| Billing and reports | Existing eligibility, numbering, server PDF, payment arithmetic, void and reporting rules remain authoritative. | **VERIFIED WORKING** in offline API and browser fixtures. |
| Private POD | Existing validation, recovery, integrity checks and private downloads retained. | **VERIFIED WORKING** in offline API and browser fixtures. Live Vault and migration history need privileged verification. |
| Android | Versioned carrier endpoints were exercised by the existing offline tests. | **VERIFIED WORKING** for mocked API contracts. Native app and older mobile clients require separate verification. |

## Role boundaries

| Role | Agency scope |
| --- | --- |
| Owner | Operations and finance, invitations, existing team edits, and employee setup including Managers. |
| Manager | Operations and finance, employee directory and setup for Dispatchers, Accountants and Viewers. Existing owner-only mutations retain their restrictions. |
| Dispatcher | Operational access within carrier assignments. No staff provisioning. |
| Accountant | Authorized operational reads, finance and reporting. No staff provisioning. |
| Viewer | Basic workspace and account settings. |
| Platform Administrator | Platform functions authorized by the separate database allowlist. Agency access still requires membership. |
| Carrier | Versioned mobile contract and agency/carrier grants. Carrier grants do not confer platform administration. |
