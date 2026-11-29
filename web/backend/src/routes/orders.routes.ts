import { fbDb } from '../config/firebase';
import { toOrderDetail } from '../services/orders.service';
import { Router, type Request, type Response } from 'express';
import { z } from 'zod';
import { asyncHandler } from '../lib/errors';
import { requireAdmin } from '../middleware/requireAdmin';
import { validateBody, validateParams, validateQuery } from '../middleware/validate';
import type { OrdersDeps } from '../services/orders.service';

const orderIdParams = z.object({
  id: z
    .string()
    .min(1)
    .max(128)
    .regex(/^[A-Za-z0-9_-]+$/, 'Not a valid order id.'),
});

const listQuery = z.object({
  status: z
    .enum(['pending', 'confirmed', 'waitingCollection', 'collected', 'cancelled'])
    .optional(),
  q: z.string().max(200).optional(),
  limit: z.coerce.number().int().min(1).max(200).default(50),
  offset: z.coerce.number().int().min(0).default(0),
});

const statusBody = z.object({
  status: z.enum(['pending', 'confirmed', 'waitingCollection', 'collected', 'cancelled']),
});

export function createOrdersRouter(deps: OrdersDeps): Router {
  const router = Router();

  router.use(deps.authorize, requireAdmin);

  router.get(
    '/',
    validateQuery(listQuery),
    asyncHandler(async (req: Request, res: Response) => {
      const q = listQuery.parse(req.query);
      res.json(
        await deps.list({
          status: q.status,
          q: q.q,
          limit: q.limit,
          offset: q.offset,
        })
      );
    })
  );

  router.get(
    '/:id',
    validateParams(orderIdParams),
    asyncHandler(async (req: Request, res: Response) => {
      const { id } = req.params as { id: string };
      res.json({ order: await deps.get(id) });
    })
  );

  const exportBody = z.discriminatedUnion('scope', [
    z.object({scope:z.literal('all')}),
    z.object({scope:z.literal('selected'), ids:z.array(orderIdParams.shape.id).min(1)}),
  ]);
  router.post('/export', validateBody(exportBody), asyncHandler(async (req, res) => {
    const input = exportBody.parse(req.body);
    const orders = input.scope === 'all'
      ? (await fbDb().collection('orders').get()).docs.map(doc => toOrderDetail(doc.id, doc.data()))
      : await Promise.all([...new Set(input.ids)].map(id => deps.get(id)));
    res.json({orders: orders.sort((a,b)=>(b.createdAt || '').localeCompare(a.createdAt || ''))});
  }));

  router.post('/:id/commission', validateParams(orderIdParams), asyncHandler(async (req:Request,res:Response) => {
    const {id} = orderIdParams.parse(req.params);
    const {receiveCommission} = await import('../services/checkout.service');
    await receiveCommission(id);
    res.json({order:await deps.get(id)});
  }));

  const selection = z.object({ids:z.array(orderIdParams.shape.id).min(1).max(200)});
  const withdrawal = selection.extend({cardToken:z.string().regex(/^tok_[a-zA-Z0-9_]+$/)});
  router.post('/commission-payout/preview', validateBody(selection), asyncHandler(async (req:Request,res:Response) => {
    const {previewCommissionPayout} = await import('../services/commission-payout.service');
    res.json(await previewCommissionPayout(selection.parse(req.body).ids));
  }));
  router.post('/commission-payout/receive', validateBody(withdrawal), asyncHandler(async (req:Request,res:Response) => {
    const {payCommissionToCard} = await import('../services/commission-payout.service');
    const {ids,cardToken} = withdrawal.parse(req.body);
    res.json(await payCommissionToCard(ids,cardToken));
  }));

  router.patch(
    '/:id',
    validateParams(orderIdParams),
    validateBody(statusBody),
    asyncHandler(async (req: Request, res: Response) => {
      const { id } = req.params as { id: string };
      const { status } = statusBody.parse(req.body ?? {});
      res.json({ order: await deps.setStatus(id, status) });
    })
  );

  return router;
}
