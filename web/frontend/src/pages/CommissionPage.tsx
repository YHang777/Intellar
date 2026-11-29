import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { loadStripe } from '@stripe/stripe-js/pure';
import type { Stripe, StripeCardElement } from '@stripe/stripe-js';
import { commissionApi } from '../api/api';
import { ApiError } from '../api/client';
import type { CommissionItem, CommissionState, CommissionWallet } from '../api/types';
import { DataTable, type Column } from '../components/DataTable';
import { Modal } from '../components/Modal';
import { downloadCsv, downloadPdfTable } from '../lib/records';
import { useToast } from '../state/ToastContext';

const rm = (v: number) => `RM ${v.toLocaleString('en-MY', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
const when = (iso: string) => (iso ? new Date(iso).toLocaleString('en-MY') : '-');
const STATE_LABEL: Record<CommissionState, string> = {
  pending: 'Pending (not collected yet)',
  available: 'Available',
  withdrawn: 'Withdrawn',
};

function describe(err: unknown, fallback: string) {
  return err instanceof ApiError ? err.message : err instanceof Error ? err.message : fallback;
}

export function CommissionPage() {
  const { push } = useToast();
  const [wallet, setWallet] = useState<CommissionWallet | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const [filter, setFilter] = useState<CommissionState | 'all'>('all');
  const [checked, setChecked] = useState<Set<string>>(new Set());
  const [withdrawing, setWithdrawing] = useState<string[] | 'all' | null>(null);

  const load = useCallback(async () => {
    setLoading(true);
    setError(null);
    try {
      setWallet(await commissionApi.wallet());
    } catch (e) {
      setError(describe(e, 'Could not load commission.'));
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  const rows = useMemo(
    () => (wallet?.items ?? []).filter((i) => filter === 'all' || i.state === filter),
    [wallet, filter]
  );
  const pickedAmount = useMemo(
    () =>
      (wallet?.items ?? [])
        .filter((i) => checked.has(i.orderId))
        .reduce((a, i) => a + Math.round(i.amount * 100), 0) / 100,
    [wallet, checked]
  );

  const columns: Column<CommissionItem>[] = [
    {
      key: 'pick',
      header: '',
      width: '36px',
      render: (r) => (
        <input
          type="checkbox"
          aria-label={`Select ${r.orderNumber}`}
          disabled={r.state !== 'available'}
          checked={checked.has(r.orderId)}
          onChange={(e) => {
            const on = e.target.checked;
            setChecked((old) => {
              const next = new Set(old);
              if (on) next.add(r.orderId);
              else next.delete(r.orderId);
              return next;
            });
          }}
        />
      ),
    },
    { key: 'order', header: 'Order', render: (r) => <span className="mono">{r.orderNumber}</span>, sortValue: (r) => r.orderNumber },
    { key: 'placed', header: 'Placed', render: (r) => when(r.placedAt), sortValue: (r) => r.placedAt },
    { key: 'status', header: 'Order status', render: (r) => r.orderStatus },
    {
      key: 'calc',
      header: 'How it is calculated',
      render: (r) => `${rm(r.goods)} x ${Number((r.rate * 100).toFixed(2))}%`,
    },
    { key: 'amount', header: 'Commission', align: 'right', render: (r) => <strong>{rm(r.amount)}</strong>, sortValue: (r) => r.amount },
    { key: 'state', header: 'State', render: (r) => STATE_LABEL[r.state] },
  ];

  function exportRecords(format: 'csv' | 'pdf') {
    if (!wallet) return;
    const picked = checked.size ? wallet.items.filter((i) => checked.has(i.orderId)) : rows;
    const header = ['Order', 'Placed', 'Order status', 'Goods (RM)', 'Rate', 'Commission (RM)', 'State', 'Withdrawal'];
    const data = picked.map((i) => [
      i.orderNumber,
      when(i.placedAt),
      i.orderStatus,
      i.goods.toFixed(2),
      `${Number((i.rate * 100).toFixed(2))}%`,
      i.amount.toFixed(2),
      STATE_LABEL[i.state],
      i.withdrawalId ?? '',
    ]);
    const summary = [
      `Earned ${rm(wallet.earned)}  |  Pending ${rm(wallet.pending)}  |  Available ${rm(wallet.available)}  |  Withdrawn ${rm(wallet.withdrawn)}`,
    ];
    if (format === 'csv') downloadCsv('commission', header, data);
    else downloadPdfTable('commission', 'Software house commission', header, data, [3, 4, 2.5, 2.5, 1.5, 2.5, 3.5, 3], summary);
  }

  function exportWithdrawals(format: 'csv' | 'pdf') {
    if (!wallet?.withdrawals.length) return;
    const header = ['Withdrawal', 'Date', 'Amount (RM)', 'Card', 'Available before (RM)', 'Available after (RM)', 'Orders', 'Status'];
    const data = wallet.withdrawals.map((w) => [
      w.id,
      when(w.createdAt),
      w.amount.toFixed(2),
      `${w.cardBrand} ending ${w.cardLast4}`,
      w.availableBefore.toFixed(2),
      w.availableAfter.toFixed(2),
      w.orderNumbers.join(' '),
      w.status === 'paid_test' ? 'Paid (Stripe test)' : w.status,
    ]);
    if (format === 'csv') downloadCsv('commission-withdrawals', header, data);
    else downloadPdfTable('commission-withdrawals', 'Commission withdrawals', header, data, [3, 3.5, 2, 3, 2.5, 2.5, 5, 2.5]);
  }

  return (
    <div className="page">
      {error && (
        <div className="panel" role="alert" style={{ padding: 12, marginBottom: 12, color: '#b42318' }}>
          {error}{' '}
          <button className="btn btn-ghost btn-sm" onClick={() => void load()}>
            Retry
          </button>
        </div>
      )}
      <div className="kpi-grid">
        {[
          ['Earned', wallet?.earned, 'Every paid order that was not cancelled'],
          ['Pending', wallet?.pending, 'Paid, waiting for the buyer to collect'],
          ['Available', wallet?.available, 'Collected orders you can withdraw now'],
          ['Withdrawn', wallet?.withdrawn, 'Already paid out to a card'],
        ].map(([label, value, hint]) => (
          <div className="kpi" key={String(label)}>
            <span className="kpi-label">{label}</span>
            <span className="kpi-value">{value === undefined ? '...' : rm(Number(value))}</span>
            <span className="kpi-hint">{hint}</span>
          </div>
        ))}
      </div>

      <p className="page-intro" style={{ margin: '12px 0' }}>
        Commission = (order subtotal - discount) x the commission rate saved on that order. Tax is not commission.
        It becomes available once the buyer collects the order, so a refund can never take back money that was already withdrawn.
      </p>

      <div className="toolbar">
        <div className="filter-group" role="group" aria-label="Filter by state">
          <span className="filter-label">State</span>
          <div className="chip-group">
            {(['all', 'available', 'pending', 'withdrawn'] as const).map((f) => (
              <button key={f} className="chip" aria-pressed={filter === f} onClick={() => setFilter(f)}>
                {f === 'all' ? 'All' : STATE_LABEL[f].split(' (')[0]}
              </button>
            ))}
          </div>
        </div>
        <button className="btn btn-primary" disabled={!checked.size} onClick={() => setWithdrawing([...checked])}>
          Withdraw selected{checked.size ? ` (${rm(pickedAmount)})` : ''}
        </button>
        <button className="btn btn-secondary" disabled={!wallet || wallet.available <= 0} onClick={() => setWithdrawing('all')}>
          Withdraw all available
        </button>
        <button className="btn btn-secondary" disabled={!wallet} onClick={() => exportRecords('csv')}>
          Export CSV
        </button>
        <button className="btn btn-secondary" disabled={!wallet} onClick={() => exportRecords('pdf')}>
          Export PDF
        </button>
      </div>

      <section className="panel">
        <DataTable columns={columns} rows={rows} rowKey={(r) => r.orderId} loading={loading} error={null} emptyMessage="No commission yet." />
      </section>

      <section className="panel" style={{ marginTop: 20 }}>
        <div className="panel-header">
          <h2>Withdrawal history</h2>
          <div>
            <button className="btn btn-secondary btn-sm" disabled={!wallet?.withdrawals.length} onClick={() => exportWithdrawals('csv')}>
              CSV
            </button>{' '}
            <button className="btn btn-secondary btn-sm" disabled={!wallet?.withdrawals.length} onClick={() => exportWithdrawals('pdf')}>
              PDF
            </button>
          </div>
        </div>
        <DataTable
          columns={[
            { key: 'date', header: 'Date', render: (w) => when(w.createdAt) },
            { key: 'amount', header: 'Withdrawn', align: 'right', render: (w) => <strong>-{rm(w.amount)}</strong> },
            { key: 'balance', header: 'Available', render: (w) => `${rm(w.availableBefore)} -> ${rm(w.availableAfter)}` },
            { key: 'card', header: 'Card', render: (w) => `${w.cardBrand} ending ${w.cardLast4}` },
            { key: 'orders', header: 'Orders', render: (w) => w.orderNumbers.join(', ') },
            { key: 'status', header: 'Status', render: (w) => (w.status === 'paid_test' ? 'Paid (Stripe test)' : w.status) },
          ]}
          rows={wallet?.withdrawals ?? []}
          rowKey={(w) => w.id}
          loading={loading}
          error={null}
          emptyMessage="No withdrawals yet."
        />
      </section>

      {withdrawing && wallet && (
        <WithdrawModal
          wallet={wallet}
          orderIds={withdrawing}
          amount={withdrawing === 'all' ? wallet.available : pickedAmount}
          onClose={() => setWithdrawing(null)}
          onDone={(next, amount) => {
            setWithdrawing(null);
            setChecked(new Set());
            setWallet(next);
            push('success', `${rm(amount)} withdrawn. Available is now ${rm(next.available)}.`);
          }}
        />
      )}
    </div>
  );
}

function WithdrawModal({
  wallet,
  orderIds,
  amount,
  onClose,
  onDone,
}: {
  wallet: CommissionWallet;
  orderIds: string[] | 'all';
  amount: number;
  onClose: () => void;
  onDone: (wallet: CommissionWallet, amount: number) => void;
}) {
  const host = useRef<HTMLDivElement>(null);
  const stripe = useRef<Stripe | null>(null);
  const card = useRef<StripeCardElement | null>(null);
  const requestId = useRef(`w${Date.now().toString(36)}${Math.random().toString(36).slice(2, 10)}`);
  const [ready, setReady] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  useEffect(() => {
    let active = true;
    (async () => {
      try {
        if (!wallet.publishableKey.startsWith('pk_test_')) throw new Error('Set the Stripe test keys on the server first.');
        const sdk = await loadStripe(wallet.publishableKey);
        if (!active) return;
        if (!sdk || !host.current) throw new Error('Could not load the secure Stripe card field.');
        stripe.current = sdk;
        const field = sdk.elements().create('card', { hidePostalCode: true });
        card.current = field;
        field.on('change', (e) => {
          setReady(e.complete);
          setError(e.error?.message || '');
        });
        field.mount(host.current);
      } catch (e) {
        if (active) setError(describe(e, 'Could not load the card field.'));
      }
    })();
    return () => {
      active = false;
      card.current?.destroy();
      card.current = null;
    };
  }, [wallet.publishableKey]);

  async function submit() {
    if (!stripe.current || !card.current || busy) return;
    setBusy(true);
    setError('');
    try {
      const result = await stripe.current.createToken(card.current, { currency: 'myr' });
      if (!result.token) throw new Error(result.error?.message || 'Check the card details.');
      const res = await commissionApi.withdraw(requestId.current, orderIds, result.token.id);
      onDone(res.wallet, res.withdrawal.amount);
    } catch (e) {
      setError(describe(e, 'Could not withdraw.'));
      setBusy(false);
    }
  }

  const after = Math.round((wallet.available - amount) * 100) / 100;
  return (
    <Modal title="Withdraw commission" onClose={() => { if (!busy) onClose(); }}>
      <table style={{ width: '100%', marginBottom: 12 }}>
        <tbody>
          <tr><td>Available now</td><td style={{ textAlign: 'right' }}>{rm(wallet.available)}</td></tr>
          <tr><td>Withdraw</td><td style={{ textAlign: 'right' }}>-{rm(amount)}</td></tr>
          <tr><td><strong>Available after</strong></td><td style={{ textAlign: 'right' }}><strong>{rm(after)}</strong></td></tr>
        </tbody>
      </table>
      <label>Debit card to receive the money</label>
      <div ref={host} style={{ padding: '14px 10px', margin: '8px 0', border: '1px solid #cbd5df', borderRadius: 6 }} />
      <p style={{ fontSize: 12, opacity: 0.75 }}>
        Stripe test mode. Test debit card: 4000 0566 5566 5556, any future date, any CVC. The card number goes straight to Stripe; Intellar only keeps the brand and last 4 digits.
      </p>
      {error && <p role="alert" style={{ color: '#b42318' }}>{error}</p>}
      <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
        <button className="btn btn-ghost" disabled={busy} onClick={onClose}>Cancel</button>
        <button className="btn btn-primary" disabled={!ready || busy || amount <= 0} onClick={() => void submit()}>
          {busy ? 'Withdrawing...' : `Withdraw ${rm(amount)}`}
        </button>
      </div>
    </Modal>
  );
}
