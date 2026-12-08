import type {Session} from './api'
import FinanceBilling from './FinanceBilling'
import FinanceReports from './FinanceReports'
import {FinanceSettings, FinanceTeam} from './FinanceSettings'
import type {FinanceScope} from './FinanceUI'
import './finance.css'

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
