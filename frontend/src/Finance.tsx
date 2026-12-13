import { lazy } from 'react'
import type {Session} from './api'
import type {FinanceScope} from './FinanceUI'

const FinanceBilling = lazy(() => import('./FinanceBilling'))
const FinanceReports = lazy(() => import('./FinanceReports'))
const FinanceSettings = lazy(() => import('./FinanceSettings').then(module => ({ default: module.FinanceSettings })))
const FinanceTeam = lazy(() => import('./FinanceSettings').then(module => ({ default: module.FinanceTeam })))

const financeRoles = new Set(['owner', 'manager', 'accountant'])

export default function Finance({page, scope, session, refresh}: {
  page: string; scope: FinanceScope; session: Session; refresh: () => Promise<void>
}) {
  // Local draft, invitation and payment state is replaced on every agency or user change.
  const key = JSON.stringify([scope.userId, scope.agency, scope.role])
  if (page === 'settings') return <FinanceSettings key={key} session={session} scope={scope} refresh={refresh}/>
  if (page === 'team' && ['owner', 'manager'].includes(scope.role)) return <FinanceTeam key={key} scope={scope}/>
  if (page === 'billing' && financeRoles.has(scope.role)) return <FinanceBilling key={key} scope={scope}/>
  if (page === 'reports' && financeRoles.has(scope.role)) return <FinanceReports key={key} scope={scope}/>
  return <p className="error" role="alert">You don’t have access to this page in the selected agency.</p>
}
