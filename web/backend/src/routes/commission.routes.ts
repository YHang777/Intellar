import { Router } from 'express';
import { z } from 'zod';
import { authenticate } from '../middleware/authenticate';
import { requireAdmin } from '../middleware/requireAdmin';
import { validateBody } from '../middleware/validate';
import { asyncHandler } from '../lib/errors';
import { env } from '../config/env';
import { auditQuietly } from '../services/audit.service';
import {
  checkTestDebitCard,
  getCommissionWallet,
  withdrawCommission,
} from '../services/commission-wallet.service';

const withdrawBody = z.object({
  requestId: z.string().regex(/^[A-Za-z0-9_-]{8,64}$/),
  orderIds: z.union([z.literal('all'), z.array(z.string().regex(/^[A-Za-z0-9_-]{1,128}$/)).min(1).max(500)]),
  cardToken: z.string().regex(/^tok_[A-Za-z0-9_]+$/),
});

export const commissionRouter = Router();
commissionRouter.use(authenticate, requireAdmin);

commissionRouter.get(
  '/',
  asyncHandler(async (_req, res) => {
    res.json({ ...(await getCommissionWallet()), publishableKey: env.stripePublishableKey });
  })
);

commissionRouter.post(
  '/withdrawals',
  validateBody(withdrawBody),
  asyncHandler(async (req, res) => {
    const body = withdrawBody.parse(req.body);
    const card = await checkTestDebitCard(body.cardToken);
    const withdrawal = await withdrawCommission(
      { ...body, adminUid: req.user?.uid ?? '' },
      card
    );
    auditQuietly({
      actorId: req.user?.uid ?? '',
      action: 'commission.withdrawn',
      targetType: 'commission_withdrawal',
      targetId: withdrawal.id,
      details: { amount: withdrawal.amount, orders: withdrawal.orderIds.length },
    });
    res.json({
      withdrawal,
      wallet: { ...(await getCommissionWallet()), publishableKey: env.stripePublishableKey },
    });
  })
);
