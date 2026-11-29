import test from 'node:test';
import assert from 'node:assert/strict';
import type { Firestore } from 'firebase-admin/firestore';
import { commissionItem, getCommissionWallet, summarize, withdrawCommission } from './commission-wallet.service';

type Doc = Record<string, unknown>;

function fakeDb(seed: Record<string, Doc>) {
  const docs = new Map(Object.entries(seed));
  const snap = (path: string) => ({
    id: path.split('/')[1],
    exists: docs.has(path),
    data: () => (docs.has(path) ? { ...docs.get(path) } : undefined),
  });
  const ref = (path: string) => ({ path, get: async () => snap(path) });
  const coll = (name: string) => ({
    doc: (id: string) => ref(`${name}/${id}`),
    get: async () => ({
      docs: [...docs.keys()].filter((k) => k.startsWith(name + '/')).map(snap),
    }),
  });
  const db = {
    collection: coll,
    runTransaction: async (fn: (tx: unknown) => Promise<void>) => {
      const writes: Array<() => void> = [];
      await fn({
        getAll: async (...refs: Array<{ path: string }>) => refs.map((r) => snap(r.path)),
        get: async (q: { get: () => Promise<unknown> }) => q.get(),
        set: (r: { path: string }, d: Doc) => writes.push(() => docs.set(r.path, d)),
        update: (r: { path: string }, d: Doc) =>
          writes.push(() => docs.set(r.path, { ...docs.get(r.path), ...d })),
      });
      writes.forEach((w) => w());
    },
  };
  return { db: db as unknown as Firestore, docs };
}

const paid = (status: string, extra: Doc = {}): Doc => ({
  paymentStatus: 'paid', status, subtotal: 100, discount: 0, createdAt: '2026-11-01', ...extra,
});

test('commission is pending until collected and skips unpaid or cancelled orders', () => {
  assert.equal(commissionItem('a', paid('confirmed'))?.state, 'pending');
  assert.equal(commissionItem('a', paid('collected'))?.state, 'available');
  assert.equal(commissionItem('a', paid('collected'))?.amount, 3);
  assert.equal(commissionItem('a', paid('collected', { platformFee: 4 }))?.amount, 4);
  assert.equal(commissionItem('a', paid('cancelled')), null);
  assert.equal(commissionItem('a', { ...paid('collected'), paymentStatus: 'unpaid' }), null);
});

test('summary adds to the sen', () => {
  const items = [0.1, 0.2].map((v, i) => commissionItem(String(i), paid('collected', { platformFee: v }))!);
  assert.equal(summarize(items).available, 0.3);
});

test('withdrawing deducts from available and is kept in history', async () => {
  const { db, docs } = fakeDb({
    'orders/o1': paid('collected', { platformFee: 5 }),
    'orders/o2': paid('collected', { platformFee: 2.5 }),
    'orders/o3': paid('confirmed', { platformFee: 9 }),
  });
  const card = { brand: 'Visa', last4: '5556' };
  const w = await withdrawCommission({ requestId: 'req00001', orderIds: ['o1'], cardToken: 'tok_x', adminUid: 'adm' }, card, db);
  assert.equal(w.amount, 5);
  assert.equal(w.availableBefore, 7.5);
  assert.equal(w.availableAfter, 2.5);
  const wallet = await getCommissionWallet(db);
  assert.deepEqual([wallet.available, wallet.withdrawn, wallet.pending, wallet.earned], [2.5, 5, 9, 16.5]);
  assert.equal(wallet.withdrawals.length, 1);

  const again = await withdrawCommission({ requestId: 'req00001', orderIds: ['o1'], cardToken: 'tok_x', adminUid: 'adm' }, card, db);
  assert.equal(again.id, 'req00001');
  await assert.rejects(
    withdrawCommission({ requestId: 'req00002', orderIds: ['o1'], cardToken: 'tok_x', adminUid: 'adm' }, card, db),
    /COMMISSION_NOT_AVAILABLE|collected orders/
  );
  await assert.rejects(
    withdrawCommission({ requestId: 'req00003', orderIds: ['o3'], cardToken: 'tok_x', adminUid: 'adm' }, card, db),
    /collected orders/
  );
  const all = await withdrawCommission({ requestId: 'req00004', orderIds: 'all', cardToken: 'tok_x', adminUid: 'adm' }, card, db);
  assert.deepEqual(all.orderIds, ['o2']);
  assert.equal(docs.get('orders/o2')?.commissionWithdrawalId, 'req00004');
});
