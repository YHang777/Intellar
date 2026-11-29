import { useState } from 'react';
import { AuthProvider, useAuth } from './state/AuthContext';
import { ToastProvider } from './state/ToastContext';
import { Layout, type PageKey } from './components/Layout';
import { LoginPage } from './pages/LoginPage';
import { OverviewPage } from './pages/OverviewPage';
import { UsersPage } from './pages/UsersPage';
import { VerificationPage } from './pages/VerificationPage';
import { ProductFlagsPage } from './pages/ProductFlagsPage';
import { ProductsPage } from './pages/ProductsPage';
import { OrdersPage } from './pages/OrdersPage';
import { CommissionPage } from './pages/CommissionPage';
import { SettingsPage } from './pages/SettingsPage';
import { AuditLogPage } from './pages/AuditLogPage';

function Shell() {
  const { user, ready } = useAuth();
  const [page, setPage] = useState<PageKey>('overview');
  // Global search — lives in the topbar (Layout) and filters the users
  // table (UsersPage), so it persists while switching directory pages.
  const [query, setQuery] = useState('');

  if (!ready) {
    return (
      <div className="boot-screen">
        <span className="spinner" />
        Loading admin console…
      </div>
    );
  }
  if (!user) return <LoginPage />;

  return (
    <Layout current={page} onNavigate={setPage} query={query} onQueryChange={setQuery}>
      {page === 'overview' && <OverviewPage />}
      {page === 'users' && <UsersPage key="users" role="all" showRoleChips query={query} onQueryChange={setQuery} />}
      {page === 'suppliers' && <UsersPage key="suppliers" role="supplier" query={query} onQueryChange={setQuery} />}
      {page === 'verification' && <VerificationPage query={query} />}
      {page === 'product-flags' && <ProductFlagsPage query={query} />}
      {page === 'products' && <ProductsPage query={query} />}
      {page === 'orders' && <OrdersPage query={query} />}
      {page === 'commission' && <CommissionPage />}
      {page === 'audit' && <AuditLogPage />}
      {page === 'settings' && <SettingsPage />}
    </Layout>
  );
}

export default function App() {
  return (
    <ToastProvider>
      <AuthProvider>
        <Shell />
      </AuthProvider>
    </ToastProvider>
  );
}
