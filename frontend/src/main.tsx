import { createRoot } from 'react-dom/client'
import { BrowserRouter } from 'react-router-dom'
import { AuthProvider } from './Auth'
import { App } from './Workspace'
import '@fontsource-variable/inter'
import './theme.css'

createRoot(document.getElementById('root')!).render(
  <BrowserRouter>
    <AuthProvider><App /></AuthProvider>
  </BrowserRouter>,
)
