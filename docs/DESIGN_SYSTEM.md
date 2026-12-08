# Dispatchly Arctic

Dispatchly Arctic is the visual system for the hosted agency and platform workspaces. Use the CSS custom properties in `frontend/src/theme.css` and the primitives in `frontend/src/ArcticUI.tsx` when extending the React UI.

## Color

| Use | Token | Value |
| --- | --- | --- |
| Canvas, panel, inset panel | `--canvas`, `--surface`, `--surface-alt` | `#F5F7FA`, `#FFFFFF`, `#F8FAFC` |
| Primary, hover, active | `--accent`, `--hover`, `--active` | `#2563EB`, `#1D4ED8`, `#1E40AF` |
| Selected surface and border | `--selected`, `--blue-border` | `#EFF6FF`, `#BFDBFE` |
| Primary and secondary text | `--ink`, `--muted` | `#0F172A`, `#586980` |
| Subtle visual accents | `--subtle` | `#94A3B8` |
| Border and control outline | `--border`, `--border-strong` | `#E2E8F0`, `#CBD5E1` |
| Success text and surface | `--success`, `--success-bg` | `#15803D`, `#F0FDF4` |
| Warning text and surface | `--warning`, `--warning-bg` | `#A14B08`, `#FFFBEB` |
| Danger text and surface | `--danger`, `--danger-bg` | `#B91C1C`, `#FEF2F2` |

Use blue for the primary action, current location, focus rings, and information. Pair every semantic status color with its plain-language label. Use the secondary text token for readable captions.

## Type and spacing

Use Inter Variable, with a 14px body, 25–32px responsive page title, 18px section heading, 15px supporting heading, and 12–13px labels. Use tabular numerals in tables, financial amounts, activity counts, and account balances. Overview metrics scale from 22–31px.

Use spacing tokens at 4, 8, 12, 16, 20, 24, 32, and 40px. Standard controls have an 8px radius, cards 10px, and dialogs 14px. Keep borders light and reserve elevation for layered UI such as dialogs, drawers, menus, and toasts.

## Components

| Pattern | Standard |
| --- | --- |
| Page header | `PageHeader` lays out the title, context, and actions with wrapping. |
| Actions and fields | Use native buttons and controls with shared styles. Use one primary action per section and explicit labels for dates, search, and selects. |
| Tables and filters | Use semantic headers, status badges, and an internal `.table-wrap`. Operational tables share sorting, empty states and pagination. Filters above registers preserve the active selection in view. |
| Status and feedback | Use `StatusBadge`, `EmptyState`, the loading skeleton, and inline `.feedback` alerts. `SuccessToast` announces successful writes and can be dismissed. Keep validation messages next to the relevant form. |
| Overlay | `Modal` uses a native dialog with an accessible name, keyboard cancellation, a busy lock, and focus restoration. The detail drawer is a side-aligned presentation of this same component. |
| Navigation and menus | Use sidebar links with a current-page indicator. Use native disclosure for the account menu and pressed state on authentication view selectors. Keep confirmation actions explicit and preserve audit reasons. |
| Activity | Show timestamps and event labels alongside the state change. Platform agency activity and POD history have chronological record layouts. |

## Financial presentation

Use USD formatting from the existing API layer and preserve cent precision. Label carrier freight, agency fees, outstanding balances, and platform subscription receipts separately. Reports use billing-period end for invoices and delivery date for freight. The balance charts use the returned values and show exact amounts alongside bars. The agency overview meter shows recorded payments as a share of known invoice balances. Unknown historical balances stay out of that denominator. The platform recurring revenue figure is labeled as an estimate from the existing aggregate. Operational tables and the invoice register show the current returned list, which may be capped by the backend.

## Responsive and accessible behavior

The desktop sidebar is 240px, narrows to 216px below 1100px, and collapses to 68px when requested. At 790px and below it becomes a menu, with agency switching also available in the top bar. Metric grids reflow at 900px and schedule blocks stack on smaller screens. Form labels and actions wrap while table overflow stays inside the scrollable region.

Use text labels on status indicators, visible keyboard focus, native form validation, descriptive labels for icon-only controls, and live feedback for asynchronous results. The shell provides a skip link. Dialogs restore focus to the opener when it is still present. Transitions use about 150ms and respect reduced-motion settings.
