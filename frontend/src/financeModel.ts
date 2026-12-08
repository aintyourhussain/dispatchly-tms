export type BillingSelection = {
  carrier_id: string
  period_start: string
  period_end: string
}

export type InvoiceStatus = 'draft' | 'issued' | 'paid' | 'void'
export type Invoice = BillingSelection & {
  id: string
  agency_id?: string
  invoice_number: string | null
  status: InvoiceStatus
  total_gross_cents: number
  fee_cents: number
  recorded_payment_cents: number | null
  issued_date: string | null
}

export type ReportRow = {
  carrier_name: string
  draft_count: number
  issued_count: number
  paid_count: number
  void_count: number
  draft_cents: string
  issued_cents: string
  recorded_cents: string
  outstanding_cents: string
  unknown_balance_count: number
}

export function weekEnd(start: string) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(start) || start.startsWith('0000')) return ''
  const date = new Date(`${start}T00:00:00Z`)
  if (!Number.isFinite(date.valueOf()) || date.toISOString().slice(0, 10) !== start) return ''
  date.setUTCDate(date.getUTCDate() + 6)
  return /^\d{4}-/.test(date.toISOString()) ? date.toISOString().slice(0, 10) : ''
}

export function parseCents(input: string) {
  const match = /^(\d{1,12})(?:\.(\d{1,2}))?$/.exec(input.trim())
  if (!match) throw new Error('Enter a positive amount with up to two decimal places.')
  const cents = Number(match[1]) * 100 + Number((match[2] ?? '').padEnd(2, '0'))
  if (!Number.isSafeInteger(cents) || cents <= 0) throw new Error('Enter an amount greater than zero.')
  return cents
}

export function invoiceLabel(invoice: Invoice) {
  if (invoice.status === 'issued' && invoice.recorded_payment_cents != null &&
      invoice.recorded_payment_cents > 0 && invoice.recorded_payment_cents < invoice.fee_cents) return 'Partially Paid'
  return {draft: 'Draft', issued: 'Issued', paid: 'Paid', void: 'Void'}[invoice.status]
}

export function outstanding(invoice: Invoice) {
  if (invoice.status === 'void') return 0
  if (invoice.status === 'draft' || invoice.recorded_payment_cents == null ||
      !Number.isSafeInteger(invoice.fee_cents) || !Number.isSafeInteger(invoice.recorded_payment_cents)) return null
  return invoice.fee_cents - invoice.recorded_payment_cents
}

export function samePeriod(value: BillingSelection & {agency_id?: string}, expected: BillingSelection, agency: string) {
  return value.agency_id === agency && value.carrier_id === expected.carrier_id &&
    value.period_start === expected.period_start && value.period_end === expected.period_end
}

const reportFields = ['carrier_name', 'draft_count', 'issued_count', 'paid_count', 'void_count', 'draft_cents',
  'issued_cents', 'recorded_cents', 'outstanding_cents', 'unknown_balance_count'] as const

function csvCell(value: string | number) {
  const text = String(value)
  // A carrier name can begin with a spreadsheet formula trigger.
  const safe = /^[\s]*[=+@\-\t\r]/.test(text) ? `'${text}` : text
  return `"${safe.replaceAll('"', '""')}"`
}

export function reportCsv(rows: ReportRow[]) {
  return [reportFields.join(','), ...rows.map(row => reportFields.map(field => csvCell(row[field])).join(','))].join('\r\n')
}
