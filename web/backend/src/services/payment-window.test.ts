import test from 'node:test';
import assert from 'node:assert/strict';
import type Stripe from 'stripe';
import { env } from '../config/env';
import { checkPayoutAmount, payCommissionToCard } from './commission-payout.service';
import { receiveCommission } from './checkout.service';
import type { Firestore } from 'firebase-admin/firestore';
import { expireUnpaidOrders, PAYMENT_WINDOW_MS } from './checkout.service';

type Doc = Record<string, unknown>;

class FakeDb {
  readonly docs = new Map<string, Doc>();
  seed(path: string, doc: Doc) {
    this.docs.set(path, doc);
  }
  private ref(key: string, id: string) {
    return {
      id,
      path: key,
      update: async (fields: Doc) => { this.docs.set(key,{...this.docs.get(key),...fields}); },
      get: async () => ({
        exists: this.docs.has(key),
        get: (field:string) => this.docs.get(key)?.[field],
        id,
        data: () => (this.docs.has(key) ? { ...this.docs.get(key) } : undefined),
      }),
    };
  }
  collection(path: string) {
    return {
      doc: (id: string) => this.ref(`${path}/${id}`, id),
      where: (field: string, _op: string, value: unknown) => ({
        get: async () => ({
          docs: [...this.docs.entries()]
            .filter(([k, v]) => k.startsWith(`${path}/`) && v[field] === value)
            .map(([k, v]) => {
              const id = k.slice(path.length + 1);
              return { id, ref: this.ref(k, id), data: () => ({ ...v }) };
            }),
        }),
      }),
    };
  }
  runTransaction<T>(fn: (txn: unknown) => Promise<T>): Promise<T> {
    const txn = {
      getAll: (...refs:{get:()=>Promise<unknown>}[])=>this.getAll(...refs),
      set: (ref:{path:string},fields:Doc)=>this.docs.set(ref.path,{...fields}),
      get: async (ref: { path: string }) => ({
        exists: this.docs.has(ref.path),
        data: () => (this.docs.has(ref.path) ? { ...this.docs.get(ref.path) } : undefined),
      }),
      update: async (ref: { path: string }, data: Doc) => {
        this.docs.set(ref.path, { ...(this.docs.get(ref.path) ?? {}), ...data });
      },
      delete: async (ref: { path: string }) => {
        this.docs.delete(ref.path);
      },
    };
    return fn(txn);
  }
  async getAll(...refs: {get: () => Promise<unknown>}[]) {return Promise.all(refs.map(r => r.get()));}
  stock(id: string) {
    return Number(this.docs.get(`products/${id}`)?.stock);
  }
  asFirestore() {
    return this as unknown as Firestore;
  }
}

const NOW = Date.parse('2026-11-19T10:00:00Z');
const minutesAgo = (m: number) => new Date(NOW - m * 60 * 1000).toISOString();

function seed(db: FakeDb, id: string, ageMin: number, extra: Doc = {}) {
  db.seed(`orders/${id}`, {
    status: 'pending',
    paymentStatus: 'unpaid',
    customerId: 'buyer',
    createdAt: minutesAgo(ageMin),
    items: [{ productId: 'p1', quantity: 2 }],
    ...extra,
  });
}

test('the payment window is 15 minutes', () => {
  assert.equal(PAYMENT_WINDOW_MS, 15 * 60 * 1000);
});

test('an unpaid checkout older than 15 minutes is cancelled and its stock returned', async () => {
  const db = new FakeDb();
  db.seed('products/p1', { stock: 3 });
  seed(db, 'fresh', 10, { paymentIntentId: 'pi_fresh' });
  seed(db, 'expired', 16, { paymentIntentId: 'pi_old' });
  const cancelled: string[] = [];

  const r = await expireUnpaidOrders(db.asFirestore(), {
    now: () => NOW,
    intentState: async () => ({ state: 'failed', paymentMethod: '' }),
    cancelIntent: async (id) => {
      cancelled.push(id);
    },
  });

  assert.equal(r.released, 1);
  assert.ok(db.docs.has('orders/fresh'), 'still inside the window');
  assert.ok(!db.docs.has('orders/expired'));
  assert.equal(db.stock('p1'), 5, 'both reserved units are back');
  assert.deepEqual(cancelled, ['pi_old'], 'the Stripe payment is cancelled too');
});

test('a payment still processing is left alone until an hour has passed', async () => {
  const db = new FakeDb();
  db.seed('products/p1', { stock: 3 });
  seed(db, 'bank-step', 30, { paymentIntentId: 'pi_proc' });
  const r = await expireUnpaidOrders(db.asFirestore(), {
    now: () => NOW,
    intentState: async () => ({ state: 'pending', paymentMethod: '' }),
    cancelIntent: async () => undefined,
  });
  assert.equal(r.released, 0);
  assert.ok(db.docs.has('orders/bank-step'));
  assert.equal(db.stock('p1'), 3);
});

test('a processing payment Stripe refuses to cancel keeps its reservation', async () => {
  const db = new FakeDb();
  db.seed('products/p1', { stock: 3 });
  seed(db, 'stuck', 90, { paymentIntentId: 'pi_stuck' });
  const r = await expireUnpaidOrders(db.asFirestore(), {
    now: () => NOW,
    intentState: async () => ({ state: 'pending', paymentMethod: '' }),
    cancelIntent: async () => {
      throw new Error('cannot cancel a processing intent');
    },
  });
  assert.equal(r.released, 0);
  assert.ok(db.docs.has('orders/stuck'));
});

test('paid and already-cancelled orders are never touched', async () => {
  const db = new FakeDb();
  db.seed('products/p1', { stock: 3 });
  seed(db, 'paid', 60, { paymentStatus: 'paid' });
  seed(db, 'cancelled', 60, { status: 'cancelled' });
  const r = await expireUnpaidOrders(db.asFirestore(), {
    now: () => NOW,
    intentState: async () => ({ state: 'failed', paymentMethod: '' }),
    cancelIntent: async () => undefined,
  });
  assert.equal(r.released, 0);
  assert.equal(db.stock('p1'), 3);
});

test('a confirmed payment credits the frozen fee exactly once', async () => {
  const db = new FakeDb();
  seed(db, 'small', 30, { paymentIntentId: 'pi_small', platformFee: 0.27, items: [] });
  const deps = { now: () => NOW, intentState: async () => ({ state: 'paid' as const, paymentMethod: 'card' }) };
  assert.equal((await expireUnpaidOrders(db.asFirestore(), deps)).paid, 1);
  assert.equal((await expireUnpaidOrders(db.asFirestore(), deps)).paid, 0);
  assert.equal(db.docs.get('orders/small')?.developerCredit, 0.27);
});

test('receiving a commission transfers its sen amount from the original test charge once', async () => {
  const db = new FakeDb();
  seed(db,'claim',20,{paymentStatus:'paid',paymentIntentId:'pi_original',platformFee:0.27});
  const key = env.stripeSecretKey;
  env.stripeSecretKey = 'sk_test_fixture';
  let calls = 0;
  const client = {
    paymentIntents:{retrieve:async (id:string) => {
      assert.equal(id,'pi_original');return {livemode:false,status:'succeeded',currency:'myr',latest_charge:'ch_original'};
    }},
    transfers:{list:async()=>({data:[]}),create:async (params:Record<string,unknown>,opts:{idempotencyKey:string})=>{
      calls++;
      assert.equal(params.amount,27);
      assert.equal(params.source_transaction,'ch_original');
      assert.equal(opts.idempotencyKey,'commission_claim');
      return {...params,id:'tr_test_1',livemode:false};
    }},
  } as unknown as Stripe;
  try {
    assert.equal(await receiveCommission('claim',db.asFirestore(),client,'acct_house'),'tr_test_1');
    assert.equal(await receiveCommission('claim',db.asFirestore(),client,'acct_changed'),'tr_test_1');
    assert.equal(calls,1);
    assert.equal(db.docs.get('orders/claim')?.commissionDestination,'acct_house');
    await assert.rejects(receiveCommission('missing',db.asFirestore(),client,'acct_house'));
    env.stripeSecretKey = 'sk_live_fixture';
    await assert.rejects(receiveCommission('claim',db.asFirestore(),client,'acct_house'));
  } finally {env.stripeSecretKey = key;}
});

test('eligible test debit card receives a combined payout and retries reuse the payout ID', async () => {
  assert.throws(()=>checkPayoutAmount(199));
  assert.doesNotThrow(()=>checkPayoutAmount(200));
  const db = new FakeDb();
  for(const id of ['small1','small2']) {
    seed(db,id,30,{paymentStatus:'paid',paymentIntentId:'pi_'+id,platformFee:1.15,commissionTransferId:'tr_'+id,commissionDestination:'acct_house'});
  }
  const previous = [env.stripeSecretKey,env.stripePublishableKey,process.env.STRIPE_COMMISSION_ACCOUNT];
  env.stripeSecretKey='sk_test_fixture';env.stripePublishableKey='pk_test_fixture';process.env.STRIPE_COMMISSION_ACCOUNT='acct_house';
  const card={object:'card',id:'card_test',currency:'myr',fingerprint:'test',funding:'debit',exp_month:1,exp_year:2030,available_payout_methods:['instant']};
  let payout: Record<string,unknown> | undefined;
  let calls=0;
  const client={
    tokens:{retrieve:async()=>({livemode:false,card})},
    accounts:{listExternalAccounts:async function*(){yield card;}},
    payouts:{create:async(p:Record<string,unknown>,opts:{stripeAccount:string;idempotencyKey:string})=>{
      calls++;
      assert.equal(p.amount,230);assert.equal(p.method,'instant');assert.equal(p.currency,'myr');
      assert.equal(p.destination,'card_test');assert.equal(opts.stripeAccount,'acct_house');
      payout={...p,id:'po_demo',status:'pending'};return payout;
    },retrieve:async()=>payout},
  } as unknown as Stripe;
  try {
    const ids=['small1','small2'];
    assert.deepEqual(await payCommissionToCard(ids,'tok_demo',db.asFirestore(),client),{id:'po_demo',status:'pending'});
    assert.equal(db.docs.get('orders/small2')?.commissionPayoutId,'po_demo');
    await payCommissionToCard([...ids].reverse(),'tok_new',db.asFirestore(),client);
    assert.equal(calls,1);
    await assert.rejects(payCommissionToCard(['small1'],'tok_new',db.asFirestore(),client));
  } finally {
    env.stripeSecretKey=previous[0]!;env.stripePublishableKey=previous[1]!;
    if (previous[2] === undefined) delete process.env.STRIPE_COMMISSION_ACCOUNT; else process.env.STRIPE_COMMISSION_ACCOUNT=previous[2];
  }
});
