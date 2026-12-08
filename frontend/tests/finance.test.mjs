import assert from 'node:assert/strict'
import {test} from 'node:test'
import {invoiceLabel, outstanding, parseCents, reportCsv, samePeriod, weekEnd} from '../src/financeModel.ts'

test('weekly billing is a seven-day period, including across leap days and months', () => {
  assert.equal(weekEnd('2024-02-26'), '2024-03-03')
  assert.equal(weekEnd('2026-11-25'), '2026-12-01')
  for (const date of ['', '2026-02-29', '0000-01-01', '2026-11-31', '9999-12-31']) assert.equal(weekEnd(date), '')
})

test('a valid preview must match the agency, carrier and dates', () => {
  const selection = {carrier_id: 'carrier', period_start: '2026-11-25', period_end: '2026-12-01'}
  const response = {...selection, agency_id: 'agency'}
  assert.equal(samePeriod(response, selection, 'agency'), true)
  assert.equal(samePeriod(response, selection, 'other'), false)
  assert.equal(samePeriod({...response, carrier_id: 'other'}, selection, 'agency'), false)
  assert.equal(samePeriod({...response, period_end: '2026-12-02'}, selection, 'agency'), false)
})

test('payment amounts keep precision and reject malformed entries', () => {
  assert.equal(parseCents(' 120.50 '), 12050)
  assert.equal(parseCents('0.01'), 1)
  for (const amount of ['0.00', '-5', '1.999', '1e2', '1,000', '']) assert.throws(() => parseCents(amount))
})

test('payments distinguish partial payment and unknown historical balances', () => {
  const issued = {status: 'issued', fee_cents: 12000}
  assert.equal(invoiceLabel({...issued, recorded_payment_cents: 6000}), 'Partially Paid')
  assert.equal(outstanding({...issued, recorded_payment_cents: 6000}), 6000)
  assert.equal(outstanding({...issued, recorded_payment_cents: null}), null)
  assert.equal(outstanding({...issued, status: 'void', recorded_payment_cents: null}), 0)
  assert.equal(invoiceLabel({...issued, status: 'paid', recorded_payment_cents: 12000}), 'Paid')
})

test('CSV preserves large cent values and protects carrier names from spreadsheet formulas', () => {
  const row = {carrier_name: '=X(1)', draft_count: 0, issued_count: 1, paid_count: 0, void_count: 0,
    draft_cents: '0', issued_cents: '900719925474099300', recorded_cents: '0',
    outstanding_cents: '900719925474099300', unknown_balance_count: 0}
  const csv = reportCsv([row])
  assert.match(csv, /"'=X\(1\)"/)
  assert.equal(csv.split('900719925474099300').length, 3)
})
