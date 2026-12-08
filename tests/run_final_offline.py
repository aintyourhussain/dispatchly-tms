"""Run explicitly selected offline suites with a clean environment and temporary data."""
import os, sys, subprocess, tempfile
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
TESTS=['test_database.py','test_schema_baseline.py','test_cities.py','test_workflow.py','test_task6_auth.py','test_task6c_cloud.py','test_task6c3_carriers.py','test_task6c3d_brokers.py','test_task6c3e_loads.py','test_task6c3ec_assignments.py','test_task6c3ec_fleet.py','test_task6c3ed_workflow.py','test_task6c3ee_pod.py','test_task6c3ee_e5_attestation_helper.py','test_task6c3ee_e5_download_integrity.py','test_task6c3ee_e5c_recovery.py','test_task_b2_cloud_invoices.py','test_task_b3_cloud_invoice_preview.py','test_task_b5_cloud_invoice_pdf.py','test_task_b56_b6_invoice_lifecycle.py','test_final_cloud_admin_ai.py','test_carrier_delete.py','test_platform_admin.py','test_task_b4_cloud_billing_ui.js','test_task_b6_invoice_actions.js','test_final_cloud_ui.js']
TESTS.append('test_cloud_password_recovery.js')
TESTS.extend(['test_carrier_app_auth.py', 'test_carrier_app_reads.py',
              'test_carrier_app_pod.py', 'test_cloud_carrier_access.js'])
if '--browser' in sys.argv: TESTS.append('test_final_browser.py')
env={k:v for k,v in os.environ.items() if not k.startswith(('SUPABASE_','DISPATCHLY_','OPENAI_','E5C3_','E5D_'))}
env.update(DISPATCHLY_AUTH_MODE='local',PYTHONDONTWRITEBYTECODE='1',PYTHONIOENCODING='utf-8')
failed=[]
with tempfile.TemporaryDirectory() as temp:
    env['DISPATCHLY_DATA_DIR']=temp
    subprocess.run([sys.executable,'-c','import app'],cwd=ROOT,env=env,check=True,capture_output=True)
    for name in TESTS:
        executable='node' if name.endswith('.js') else sys.executable
        try:
            r=subprocess.run([executable,str(ROOT/'tests'/name)],cwd=ROOT,env=env,capture_output=True,text=True,timeout=120,encoding='utf-8',errors='replace')
            print(('PASS' if r.returncode==0 else 'FAIL')+' '+name,flush=True)
            if r.returncode: failed.append(name); print(r.stdout[-4000:],r.stderr[-4000:],flush=True)
        except (OSError,subprocess.TimeoutExpired) as e: failed.append(name);print('FAIL '+name+': '+str(e),flush=True)
print(f'{len(TESTS)-len(failed)}/{len(TESTS)} offline test scripts passed; no live provider requests intended.')
raise SystemExit(bool(failed))
