
-- Dispatchly TMS
-- Legacy SQLite compatibility and billing safeguards
-- Apply only after the two initial PostgreSQL migrations.

BEGIN;

-- Preserve existing invoice business dates.
ALTER TABLE public.invoices
ADD COLUMN IF NOT EXISTS issued_date DATE;

ALTER TABLE public.invoices
ADD COLUMN IF NOT EXISTS paid_date DATE;

-- Support controlled invoice voiding/reissuing.
ALTER TABLE public.invoice_lines
ADD COLUMN IF NOT EXISTS voided_at TIMESTAMPTZ;

-- A load can appear in only one active invoice.
-- Voided lines remain in history but no longer
-- prevent a corrected invoice from being created.
CREATE UNIQUE INDEX IF NOT EXISTS
    ux_invoice_lines_active_load
ON public.invoice_lines (load_id)
WHERE load_id IS NOT NULL
  AND voided_at IS NULL;

COMMIT;
