import { createHash } from 'node:crypto';
import Stripe from 'stripe';
import { fbDb } from '../config/firebase';
import { env } from '../config/env';
import { ApiError } from '../lib/errors';
import { receiveCommission } from './checkout.service';

function settings() {
  const destination = process.env.STRIPE_COMMISSION_ACCOUNT?.trim();
  if (!destination || !/^acct_[A-Za-z0-9]+$/.test(destination) ||
      !env.stripeSecretKey.startsWith('sk_test_') || !env.stripePublishableKey.startsWith('pk_test_')) {
    throw new ApiError(503,'PAYOUT_CONFIGURATION','Configure the test Stripe keys and software house connected account on the server.');
  }
  return {destination, publishableKey:env.stripePublishableKey};
}

export function checkPayoutAmount(amount: number) {
  if (!Number.isSafeInteger(amount) || amount < 200 || amount > 999900) {
    throw new ApiError(409,'PAYOUT_AMOUNT','Select commissions totalling RM 2.00 to RM 9,999.00 for an instant debit-card payout.');
  }
}

async function quote(input: string[], db = fbDb()) {
  const config = settings();
  const ids = [...new Set(input)].sort();
  const key = createHash('sha256').update(JSON.stringify(ids)).digest('hex');
  const refs = ids.map(id => db.collection('orders').doc(id));
  const docs = await db.getAll(...refs);
  let amount = 0;
  for (const doc of docs) {
    const order = doc.data();
    if (!order || order.paymentStatus !== 'paid' || order.status === 'cancelled' || order.commissionRefunding ||
        !order.paymentIntentId || typeof order.platformFee !== 'number' || order.platformFee <= 0 ||
        (order.commissionDestination && order.commissionDestination !== config.destination) ||
        (order.commissionPayoutBatch && order.commissionPayoutBatch !== key)) {
      throw new ApiError(409,'PAYOUT_ORDER','Every selected order must have a paid, available commission.');
    }
    amount += Math.round(order.platformFee * 100);
  }
  checkPayoutAmount(amount);
  return {...config, amount, ids, key, refs};
}

export async function previewCommissionPayout(ids: string[]) {
  const {amount,publishableKey} = await quote(ids);
  return {amount,publishableKey};
}

async function recordPayout(batchId: string, payout: Stripe.Payout, account: string, db = fbDb()) {
  const ref = db.collection('commission_payouts').doc(batchId);
  await db.runTransaction(async tx => {
    const job = (await tx.get(ref)).data();
    if (!job || job.account !== account || job.amount !== payout.amount ||
        String(job.attempt) !== payout.metadata?.attempt || (job.payoutId && job.payoutId !== payout.id)) return;
    if (job.payoutId === payout.id && job.status === payout.status) return;
    // The response from payouts.create can arrive after a newer webhook.
    if (job.status === 'failed' || job.status === 'canceled' ||
        (job.status === 'paid' && ['pending','in_transit'].includes(payout.status)) ||
        (job.status === 'in_transit' && payout.status === 'pending')) return;
    const retry = payout.status === 'failed' || payout.status === 'canceled';
    tx.update(ref,{payoutId:payout.id,status:payout.status});
    for (const id of job.ids as string[]) {
      tx.update(db.collection('orders').doc(id),{commissionPayoutBatch:retry ? null : batchId,
        commissionPayoutId:payout.id,commissionPayoutStatus:payout.status});
    }
  });
}

export async function syncCommissionPayout(account: string | undefined, payout: Stripe.Payout) {
  const key = payout.metadata?.commissionBatch;
  if (payout.livemode || !account || !key || !/^[0-9a-f]{64}$/.test(key)) return;
  const stripe = new Stripe(env.stripeSecretKey);
  const current = await stripe.payouts.retrieve(payout.id,{stripeAccount:account});
  await recordPayout(key,current,account);
}

export async function payCommissionToCard(ids: string[], cardToken: string, db = fbDb(), stripe = new Stripe(env.stripeSecretKey)) {
  const {destination,amount,refs,key,ids:orderIds} = await quote(ids,db);
  const jobRef = db.collection('commission_payouts').doc(key);
  const prior = (await jobRef.get()).data();
  if (prior?.payoutId && !['failed','canceled'].includes(prior.status)) {
    const existing = await stripe.payouts.retrieve(prior.payoutId,{stripeAccount:destination});
    await recordPayout(key,existing,destination,db);
    return {id:existing.id,status:existing.status};
  }

  const token = await stripe.tokens.retrieve(cardToken);
  if (token.livemode || !token.card || token.card.funding !== 'debit' || !token.card.fingerprint) {
    throw new ApiError(400,'DEBIT_CARD_REQUIRED','Enter an eligible test debit card.');
  }
  const fingerprint = token.card.fingerprint;
  let card: Stripe.Card | undefined;
  for await (const ext of stripe.accounts.listExternalAccounts(destination,{object:'card',limit:100})) {
    if (ext.object === 'card' && ext.currency === 'myr' && ext.fingerprint === fingerprint &&
        ext.exp_year === token.card.exp_year && ext.exp_month === token.card.exp_month) {
      card = ext;
      break;
    }
  }
  if (!card) {
    const ext = await stripe.accounts.createExternalAccount(destination,{external_account:cardToken},
      {idempotencyKey:'commission_card_'+token.id});
    if (ext.object === 'card') card = ext;
  }
  if (!card?.available_payout_methods?.includes('instant')) {
    throw new ApiError(409,'CARD_INELIGIBLE','Stripe does not support instant payouts to this debit card.');
  }
  const cardId = card.id;
  for (const id of orderIds) await receiveCommission(id,db,stripe,destination);
  const attempt = await db.runTransaction(async tx => {
    const job = (await tx.get(jobRef)).data();
    if (job && !['failed','canceled','declined'].includes(job.status)) {
      if (job.cardId !== cardId) throw new ApiError(409,'PAYOUT_PENDING','Re-enter the original receiving card to resume this payout.');
      return Number(job.attempt);
    }
    const orders = await tx.getAll(...refs);
    if (orders.some(o => o.get('paymentStatus') !== 'paid' || o.get('status') === 'cancelled' || o.get('commissionRefunding') ||
        o.get('commissionPayoutBatch') || !o.get('commissionTransferId'))) {
      throw new ApiError(409,'PAYOUT_UNAVAILABLE','A selected commission changed. Refresh your selections.');
    }
    const next = Number(job?.attempt || 0) + 1;
    tx.set(jobRef,{ids:orderIds,account:destination,amount,cardId,attempt:next,status:'submitting',
      startedAt:Math.floor(Date.now()/1000),payoutId:null});
    for (const ref of refs) tx.update(ref,{commissionPayoutBatch:key,commissionPayoutStatus:'submitting'});
    return next;
  });
  const job = (await jobRef.get()).data()!;
  const options = {stripeAccount:destination};
  let payout: Stripe.Payout | undefined;
  if (job.payoutId) payout = await stripe.payouts.retrieve(job.payoutId,options);
  if (!payout && Date.now()/1000 - job.startedAt >= 23*3600) {
    for await (const p of stripe.payouts.list({created:{gte:job.startedAt-60},limit:100},options)) {
      if (p.metadata?.commissionBatch === key && p.metadata?.attempt === String(attempt)) {payout=p;break;}
    }
  }
  try {
    payout ??= await stripe.payouts.create({amount,currency:'myr',method:'instant',destination:cardId,
      metadata:{commissionBatch:key,attempt:String(attempt)}},
      {...options,idempotencyKey:'commission_payout_'+key+'_'+attempt});
  } catch (e) {
    if (e instanceof Stripe.errors.StripeInvalidRequestError && e.statusCode === 400) {
      await db.runTransaction(async tx => {
        const current = (await tx.get(jobRef)).data();
        if (current?.attempt !== attempt || current.status !== 'submitting') return;
        tx.update(jobRef,{status:'declined'});
        for (const ref of refs) tx.update(ref,{commissionPayoutBatch:null,commissionPayoutStatus:'declined'});
      });
      throw new ApiError(409,'PAYOUT_DECLINED','Stripe declined the payout. Check the receiving card, instant-available test balance and payout eligibility. The commission remains credited to the connected account.');
    }
    throw e;
  }
  await recordPayout(key,payout,destination,db);
  return {id:payout.id,status:payout.status};
}
