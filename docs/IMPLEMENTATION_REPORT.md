# Workflow repair implementation

Implemented the platform register repair, expanded AI review and transactional broker import, secure employee activation, and the Load Details drawer. See [workflow verification](WORKFLOW_VERIFICATION.md), [AI configuration](AI_RATE_CONFIRMATION.md), [employee configuration](EMPLOYEE_ACCOUNT_MANAGEMENT.md), and [Super Admin repair](SUPER_ADMIN_REPAIR_REPORT.md).

## Files and deployment

- Backend. `cloud_platform.py`, `cloud_admin.py`, `cloud_rate_confirmation.py`, `cloud_load_write.py`.
- Frontend. `Auth.tsx`, `Finance.tsx`, `FinanceSettings.tsx`, `Workspace.tsx`, `Operations.tsx`, `Platform.tsx`, `ops-load-editor.tsx`, and `ops.css` in `frontend/src`.
- Configuration. `.env.example`, `supabase/templates/invite_employee.html`, and `supabase/admin/bootstrap_platform_admin.sql`.
- New migrations. `20261126000100_confirmed_rate_confirmation_import.sql` and `20261126000200_employee_activation.sql`.
- Tests. `tests/test_final_cloud_admin_ai.py`, `tests/test_platform_admin.py`, `tests/test_react_browser.py` and `tests/test_workflow_sql.cjs`.

No hosted migrations or writes were performed. The folder lacks Git metadata, so the file inventory reflects edits made in this workspace.

## Executed verification

TypeScript and Vite build, ESLint, five Node tests, 32 offline scripts, isolated PostgreSQL migration fixtures, and the Chromium workflow regression passed. All 31 smoke checks passed against the running FastAPI instance, including readiness and the updated bundle. Browser workflows use synthetic responses served alongside the compiled production bundle. PostgreSQL uses a disposable local schema with fixtures for the old authorization and writer functions. The hosted project was probed read-only for RPC visibility.

Screenshots use fixture data. [Load Details](workflow-previews/load-details.png) · [AI review](workflow-previews/rate-confirmation-review.png) · [Employee setup](workflow-previews/employee-management.png) · [Platform](workflow-previews/react-platform.png)

## Run locally

~~~powershell
.\START_WINDOWS.bat
~~~

Open `http://127.0.0.1:8000/`. The launcher builds React and loads the private `.env.development`. Configure the server variables in the AI and employee guides before attempting live provider verification.
