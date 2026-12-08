# Dispatchly React workspace

React is the default hosted workspace at `/`. The previous hosted interface is available at `/legacy/`, and old `/app/` bookmarks redirect to the new paths. Both interfaces use the same FastAPI service and the same authentication, permissions, business rules, and document endpoints. The separate SQLite mode continues to serve its original interface.

## Development

1. Use Node.js 22.12 or later and the existing Python environment and private `.env.development`.
2. Run `.\START_WINDOWS.bat` from the project root or double-click it. The launcher installs frontend dependencies if needed, builds React, and starts FastAPI. Open `http://127.0.0.1:8000/`. Use `START_WINDOWS.bat --local` for the SQLite workspace.
3. For frontend hot reload, keep FastAPI running and start Vite with `npm run dev --prefix frontend`. Open `http://localhost:5173/`. Vite proxies `/api` and `/static` to `http://127.0.0.1:8000`. Set `DISPATCHLY_DEV_BACKEND` for a different development server.
4. Apply any pending hosted migrations to the Development project configured in `.env.development`, in filename order. **Carriers → Mobile App Access** requires `20261125000300_carrier_app_access.sql`, which is part of the [Carrier App migration sequence](CARRIER_ANDROID_INTEGRATION.md#install-the-backend-in-development). The operations summary requires `20261125000600_agency_dashboard.sql`.

Email confirmation and password recovery use the existing Supabase configuration and templates. Access and refresh tokens are held in memory. Refreshing the browser tab retains the requested route and requires sign-in again. Agency switches and failed workspace access checks unmount the protected feature state.

## Build and deployment

Run `npm run build --prefix frontend`. FastAPI serves `frontend/dist/index.html` at the root and at known workspace paths such as `/loads`. Hashed assets are served under `/web-assets/`. The Dockerfile builds the frontend using the lockfile and copies the compiled output into the Python image. Continue to use the existing HTTPS, release and email configuration in [Production launch](PRODUCTION_LAUNCH.md).

For a separate Vercel frontend project, set its root directory to `frontend`. `frontend/vercel.json` sends `/api` and `/static` requests to the deployed FastAPI service before the final `/index.html` rewrite handles React routes. The browser continues to call same-origin `/api/...` endpoints, preserving bearer and workspace headers, uploads, and downloads. Local Vite development continues to proxy these paths to `DISPATCHLY_DEV_BACKEND` (default `http://127.0.0.1:8000`).

Use `/legacy/` for rollback during staging and acceptance testing. A missing React build returns a service-unavailable message with that backup location so an incomplete install is visible. No frontend route intercepts `/api/`, including the Android contract `/api/carrier/v1/`. Deploy the dashboard migration before promoting the React workspace. No private keys are required by the React build.

## Verification

```powershell
npm run typecheck --prefix frontend
npm run lint --prefix frontend
npm test --prefix frontend
npm run build --prefix frontend
.\.venv\Scripts\python.exe -B tests/run_final_offline.py
.\.venv\Scripts\python.exe -B tests/test_react_browser.py
```

The optional browser test requires Playwright with Chromium, or `CHROMIUM_PATH` pointing to a local Chromium executable. Set `TMS_REACT_PREVIEW_DIR` to write screenshots using synthetic data. Browser tests serve the built application through FastAPI and substitute fixture responses for hosted services. In Development, run `supabase/tests/react_dashboard_rollback.sql` with two disposable confirmed accounts to verify full database counts and dispatcher scope.

See the [feature-parity matrix](REACT_FEATURE_PARITY.md) before rollout. The hosted lists retain their existing server caps. Sorting, filtering, and client pagination affect only the returned records. Dashboard counts use the new aggregate, and financial figures use the existing period report.

## Operations totals setup

In the SQL Editor for the Supabase project configured in `.env.development`, check for the dashboard function.

~~~sql
select to_regprocedure('public.dispatchly_agency_dashboard(uuid)');
~~~

If the result is null, apply [the agency dashboard migration](../supabase/migrations/20261125000600_agency_dashboard.sql) using your normal tracked migration process. If the function already exists and the REST API still cannot find it, run `notify pgrst, 'reload schema';` in the SQL Editor. Then select **Retry operations totals** on the dashboard.
