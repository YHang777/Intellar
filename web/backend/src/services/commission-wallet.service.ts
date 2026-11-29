import Stripe from 'stripe';
import type { Firestore } from 'firebase-admin/firestore';
import { fbDb } from '../config/firebase';
import { env } from '../config/env';
import { ApiError } from '../lib/errors';
import { DEFAULT_COMMISSION_RATE } from './settings.service';

export type CommissionState = 'pending' | 'available' | 'withdrawn';

export interface CommissionItem {
  orderId: string;
  orderNumber: string;
  placedAt: string;
  orderStatus: string;
  goods: number;
  rate: number;
  amount: number;
  state: CommissionState;
  withdrawalId: string | null;
}

export interface CommissionWithdrawal {
  id: string;
  amount: number;
  orderIds: string[];
  orderNumbers: string[];
  cardBrand: string;
  cardLast4: string;
  availableBefore: number;
  availableAfter: number;
  status: string;
  transferIds: string[];
  createdAt: string;
  createdBy: string;
}

export interface CommissionWallet {
  earned: number;
  pending: number;
  available: number;
  withdrawn: number;
  items: CommissionItem[];
  withdrawals: CommissionWithdrawal[];
}

const sen = (rm: number) => Math.round(rm * 100);
const rm = (s: number) => s / 100;

function num(v: unknown): number {
  return typeof v === 'number' && Number.isFinite(v) ? v : 0;
}

function str(v: unknown): string {
  return typeof v === 'string' ? v : '';
}

function iso(v: unknown): string {
  if (v && typeof (v as { toDate?: unknown }).toDate === 'function') {
    return (v as { toDate: () => Date }).toDate().toISOString();
  }
  return typeof v === 'string' ? v : '';
}

export function commissionItem(id: string, o: Record<string, unknown>): CommissionItem | null {
  if (o.paymentStatus !== 'paid' || o.status === 'cancelled') return null;
  const goods = Math.max(0, num(o.subtotal) - num(o.discount));
  const rate = typeof o.commissionRate === 'number' ? o.commissionRate : DEFAULT_COMMISSION_RATE;
  const amount =
    typeof o.platformFee === 'number' ? o.platformFee : Math.round(goods * rate * 100) / 100;
  if (amount <= 0) return null;
  const withdrawalId = str(o.commissionWithdrawalId) || null;
  return {
    orderId: id,
    orderNumber: str(o.orderNumber) || id,
    placedAt: iso(o.createdAt),
    orderStatus: str(o.status),
    goods,
    rate,
    amount,
    state: withdrawalId ? 'withdrawn' : o.status === 'collected' ? 'available' : 'pending',
    withdrawalId,
  };
}

export function summarize(items: CommissionItem[]) {
  const total = (s: CommissionState | null) =>
    rm(items.filter((i) => s === null || i.state === s).reduce((a, i) => a + sen(i.amount), 0));
  return {
    earned: total(null),
    pending: total('pending'),
    available: total('available'),
    withdrawn: total('withdrawn'),
  };
}

function toWithdrawal(id: string, d: Record<string, unknown>): CommissionWithdrawal {
  const list = (v: unknown) => (Array.isArray(v) ? v.map(String) : []);
  return {
    id,
    amount: num(d.amount),
    orderIds: list(d.orderIds),
    orderNumbers: list(d.orderNumbers),
    cardBrand: str(d.cardBrand),
    cardLast4: str(d.cardLast4),
    availableBefore: num(d.availableBefore),
    availableAfter: num(d.availableAfter),
    status: str(d.status),
    transferIds: list(d.transferIds),
    createdAt: iso(d.createdAt),
    createdBy: str(d.createdBy),
  };
}

export async function getCommissionWallet(db: Firestore = fbDb()): Promise<CommissionWallet> {
  const [orders, withdrawals] = await Promise.all([
    db.collection('orders').get(),
    db.collection('commission_withdrawals').get(),
  ]);
  const items = orders.docs
    .map((d) => commissionItem(d.id, d.data()))
    .filter((i): i is CommissionItem => i !== null)
    .sort((a, b) => b.placedAt.localeCompare(a.placedAt));
  return {
    ...summarize(items),
    items,
    withdrawals: withdrawals.docs
      .map((d) => toWithdrawal(d.id, d.data()))
      .sort((a, b) => b.createdAt.localeCompare(a.createdAt)),
  };
}

export interface WithdrawInput {
  requestId: string;
  orderIds: string[] | 'all';
  cardToken: string;
  adminUid: string;
}

export interface CardCheck {
  brand: string;
  last4: string;
}

export async function checkTestDebitCard(token: string, client?: Stripe): Promise<CardCheck> {
  if (!env.stripeSecretKey.startsWith('sk_test_')) {
    throw new ApiError(503, 'STRIPE_TEST_REQUIRED', 'Set the Stripe test keys on the server first.');
  }
  const stripe = client ?? new Stripe(env.stripeSecretKey);
  const t = await stripe.tokens.retrieve(token);
  if (t.livemode || !t.card) {
    throw new ApiError(400, 'TEST_CARD_REQUIRED', 'Enter a Stripe test card.');
  }
  if (t.card.funding !== 'debit') {
    throw new ApiError(400, 'DEBIT_CARD_REQUIRED', 'Use a debit card. Try the test card 4000 0566 5566 5556.');
  }
  return { brand: t.card.brand, last4: t.card.last4 };
}

export async function withdrawCommission(
  input: WithdrawInput,
  card: CardCheck,
  db: Firestore = fbDb()
): Promise<CommissionWithdrawal> {
  const ref = db.collection('commission_withdrawals').doc(input.requestId);
  const prior = await ref.get();
  if (prior.exists) return toWithdrawal(prior.id, prior.data() as Record<string, unknown>);

  const all = await db.collection('orders').get();
  const items = all.docs
    .map((d) => commissionItem(d.id, d.data()))
    .filter((i): i is CommissionItem => i !== null);
  const wanted =
    input.orderIds === 'all'
      ? items.filter((i) => i.state === 'available').map((i) => i.orderId)
      : [...new Set(input.orderIds)];
  if (!wanted.length) {
    throw new ApiError(409, 'NOTHING_TO_WITHDRAW', 'There is no available commission to withdraw.');
  }

  await db.runTransaction(async (tx) => {
    const refs = wanted.map((id) => db.collection('orders').doc(id));
    const snaps = await tx.getAll(...refs);
    const picked: CommissionItem[] = [];
    for (const s of snaps) {
      const item = s.exists ? commissionItem(s.id, s.data() as Record<string, unknown>) : null;
      if (!item || item.state !== 'available') {
        throw new ApiError(
          409,
          'COMMISSION_NOT_AVAILABLE',
          'Only commission from collected orders that was not withdrawn yet can be withdrawn. Refresh and try again.'
        );
      }
      picked.push(item);
    }
    const fresh = await tx.get(db.collection('orders'));
    const availableBefore = summarize(
      fresh.docs
        .map((d) => commissionItem(d.id, d.data()))
        .filter((i): i is CommissionItem => i !== null)
    ).available;
    const amount = rm(picked.reduce((a, i) => a + sen(i.amount), 0));
    const now = new Date().toISOString();
    tx.set(ref, {
      amount,
      orderIds: picked.map((i) => i.orderId),
      orderNumbers: picked.map((i) => i.orderNumber),
      cardBrand: card.brand,
      cardLast4: card.last4,
      availableBefore,
      availableAfter: rm(sen(availableBefore) - sen(amount)),
      status: 'paid_test',
      transferIds: [],
      createdAt: now,
      createdBy: input.adminUid,
    });
    for (const r of refs) {
      tx.update(r, { commissionWithdrawalId: input.requestId, commissionWithdrawnAt: now });
    }
  });

  const saved = await ref.get();
  return toWithdrawal(saved.id, saved.data() as Record<string, unknown>);
}
