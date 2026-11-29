import { useCallback, useEffect, useState, type ReactNode } from 'react';
import { statsApi } from '../api/api';
import { ApiError } from '../api/client';
import type { AdminStats, PlatformRevenue } from '../api/types';
import { RoleBadges, StatusBadge } from '../components/Badge';
import {
  IconAlertTriangle,
  IconBag,
  IconBox,
  IconRefresh,
  IconShield,
  IconStore,
  IconUsers,
  IconXCircle,
} from '../components/icons';

function formatDate(iso: string | null): string {
  if (!iso) return '—';
  const d = new Date(iso);
  return Number.isNaN(d.getTime()) ? '—' : d.toLocaleDateString();
}

interface Kpi {
  key: string;
  label: string;
  value: number;
  hint: string;
  tone: 'accent' | 'success' | 'warning' | 'danger' | 'neutral';
  icon: ReactNode;
  /** When true the tile is visually flagged (attention state). */
  attention?: boolean;
}

function buildKpis(stats: AdminStats): Kpi[] {
  return [
    {
      key: 'customers',
      label: 'Customers',
      value: stats.customers,
      hint: 'Homeowners',
      tone: 'accent',
      icon: <IconUsers size={17} />,
    },
    {
      key: 'suppliers',
      label: 'Suppliers',
      value: stats.suppliers,
      hint: 'Sellers',
      tone: 'success',
      icon: <IconStore size={17} />,
    },
    {
      key: 'pending',
      label: 'Pending approvals',
      value: stats.pendingSuppliers,
      hint: 'Awaiting review',
      tone: 'warning',
      icon: <IconAlertTriangle size={17} />,
      attention: stats.pendingSuppliers > 0,
    },
    {
      key: 'rejected',
      label: 'Rejected suppliers',
      value: stats.rejectedSuppliers,
      hint: 'Blocked',
      tone: 'danger',
      icon: <IconXCircle size={17} />,
    },
    {
      key: 'verificationQueue',
      label: 'IC applications',
      value: stats.pendingVerifications,
      hint: 'In queue',
      tone: 'accent',
      icon: <IconShield size={17} />,
      attention: stats.pendingVerifications > 0,
    },
    {
      key: 'products',
      label: 'Products',
      value: stats.products,
      hint: 'Listings',
      tone: 'neutral',
      icon: <IconBox size={17} />,
    },
    {
      key: 'orders',
      label: 'Orders',
      value: stats.orders,
      hint: 'To date',
      tone: 'neutral',
      icon: <IconBag size={17} />,
    },
  ];
}

const rm = (n: number) =>
  `RM ${n.toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;

const monthLabel = (ym: string) => {
  const [y, m] = ym.split('-').map(Number);
  return new Date(Date.UTC(y, m - 1, 15)).toLocaleDateString(undefined, { month: 'short' });
};

function RevenuePanel({ revenue }: { revenue: PlatformRevenue }) {
  const pct = Math.round(revenue.commissionRate * 10000) / 100;
  const peak = Math.max(...revenue.monthly.map((m) => m.platformRevenue), 0);
  return (
    <section className="panel revenue-panel">
      <div className="panel-header">
        <h2>Platform revenue</h2>
        <span className="panel-note">Current rate {pct}%</span>
      </div>
      <div className="revenue-body">
        <div className="revenue-figures">
          <div>
            <span className="kpi-label">Intellar earned</span>
            <span className="kpi-value revenue-main">{rm(revenue.platformRevenue)}</span>
            <span className="kpi-hint">From {revenue.paidOrders.toLocaleString()} paid order{revenue.paidOrders === 1 ? '' : 's'}</span>
          </div>
          <div>
            <span className="kpi-label">Sales through Intellar</span>
            <span className="kpi-value">{rm(revenue.grossSales)}</span>
            <span className="kpi-hint">Goods value after discounts and before SST.</span>
          </div>
        </div>
        <div className="revenue-chart" role="img" aria-label="Platform revenue over the last six months">
          {revenue.monthly.map((m) => (
            <div className="revenue-col" key={m.month} title={`${monthLabel(m.month)}: ${rm(m.platformRevenue)} from ${rm(m.sales)} sales`}>
              <span className="revenue-amount">{m.platformRevenue > 0 ? rm(m.platformRevenue) : ''}</span>
              <div className="revenue-track">
                <div className="revenue-bar" style={{ height: `${peak > 0 ? Math.max(4, (m.platformRevenue / peak) * 100) : 0}%` }} />
              </div>
              <span className="revenue-month">{monthLabel(m.month)}</span>
            </div>
          ))}
        </div>
      </div>
      <p className="revenue-note">
        Commission accrues on discounted goods at the rate saved at checkout, rounded to the nearest sen. Open a paid order to receive its commission in the software house Stripe test account.
      </p>
    </section>
  );
}

export function OverviewPage() {
  const [stats, setStats] = useState<AdminStats | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);

  const load = useCallback(async () => {
    setLoading(true);
    setError(null);
    try {
      setStats(await statsApi.get());
    } catch (err) {
      setError(err instanceof ApiError ? err.message : 'Failed to load stats.');
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  const kpis = stats ? buildKpis(stats) : [];

  return (
    <div className="page">
      <div className="page-intro">
        <div>
          <h2>Marketplace health</h2>
          <p className="subtitle">Latest snapshot of users, listings and orders.</p>
        </div>
        <button className="btn btn-secondary btn-sm" onClick={() => void load()} disabled={loading}>
          <IconRefresh size={14} />
          {loading ? 'Refreshing…' : 'Refresh'}
        </button>
      </div>

      {error && (
        <div className="alert error-box" role="alert">
          <IconAlertTriangle size={16} />
          <span>
            {error}{' '}
            <button className="link-button" onClick={() => void load()}>
              Retry
            </button>
          </span>
        </div>
      )}

      <div className="kpi-grid">
        {(loading && !stats ? Array.from({ length: 7 }) : kpis).map((entry, i) => {
          const kpi = entry as Kpi | undefined;
          if (!kpi) {
            return (
              <div className="kpi" key={`skel-${i}`} aria-hidden="true">
                <div className="kpi-top">
                  <span className="skel" style={{ width: 34, height: 34, borderRadius: 8 }} />
                </div>
                <span className="skel" style={{ width: '55%' }} />
                <span className="skel" style={{ width: '40%', height: 26 }} />
              </div>
            );
          }
          return (
            <div
              className="kpi"
              key={kpi.key}
              role="group"
              aria-label={`${kpi.label}: ${kpi.value.toLocaleString()}`}
            >
              <div className="kpi-top">
                <span className={`kpi-icon tone-${kpi.tone}`}>{kpi.icon}</span>
                {kpi.attention && (
                  <span className="badge badge-status-pending">Needs review</span>
                )}
              </div>
              <span className="kpi-label">{kpi.label}</span>
              <span className="kpi-value">{kpi.value.toLocaleString()}</span>
              <span className="kpi-hint">{kpi.hint}</span>
            </div>
          );
        })}
      </div>

      {stats?.revenue && <RevenuePanel revenue={stats.revenue} />}

      <section className="panel">
        <div className="panel-header">
          <h2>Newest signups</h2>
          {stats && (
            <span className="panel-note">
              {stats.authOnlyAccounts.toLocaleString()} without profile
              {stats.authOnlyAccounts === 1 ? '' : 's'}
              {(stats.guestAccounts ?? 0) > 0 &&
                ` · ${stats.guestAccounts.toLocaleString()} guest session${stats.guestAccounts === 1 ? '' : 's'}`}
            </span>
          )}
        </div>
        <div className="table-wrap">
          <table className="data-table">
            <thead>
              <tr>
                <th>Name</th>
                <th>Email</th>
                <th>Role</th>
                <th>Status</th>
                <th>Joined</th>
              </tr>
            </thead>
            <tbody>
              {loading && !stats ? (
                Array.from({ length: 5 }, (_, r) => (
                  <tr key={`skel-${r}`} aria-hidden="true">
                    {Array.from({ length: 5 }, (_, c) => (
                      <td key={c}>
                        <span className="skel" style={{ width: c === 1 ? '80%' : '60%' }} />
                      </td>
                    ))}
                  </tr>
                ))
              ) : stats && stats.recentUsers.length > 0 ? (
                stats.recentUsers.map((u) => (
                  <tr key={u.uid}>
                    <td>
                      <div className="cell-primary">
                        <span>{u.name || '—'}</span>
                      </div>
                    </td>
                    <td>
                      <span className="mono">{u.email}</span>
                    </td>
                    <td>
                      <RoleBadges role={u.role} isAdmin={u.isAdmin} />
                    </td>
                    <td>
                      <StatusBadge status={u.verificationStatus} />
                    </td>
                    <td>{formatDate(u.createdAt)}</td>
                  </tr>
                ))
              ) : (
                <tr>
                  <td className="table-state" colSpan={5}>
                    <div className="state-inner">
                      <span className="state-icon">
                        <IconUsers size={28} />
                      </span>
                      <span>No users yet.</span>
                    </div>
                  </td>
                </tr>
              )}
            </tbody>
          </table>
        </div>
      </section>
    </div>
  );
}
