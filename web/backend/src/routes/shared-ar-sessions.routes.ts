import crypto from 'node:crypto';
import { Router, type Request, type Response, type RequestHandler } from 'express';
import { z } from 'zod';
import type { Firestore } from 'firebase-admin/firestore';
import { ApiError, asyncHandler } from '../lib/errors';
import { authenticate } from '../middleware/authenticate';
import { requireUser } from '../middleware/types';
import { fbDb, FieldValue } from '../config/firebase';
import { renderArSharePage, type ArShareItem } from '../lib/ar-share-page';

// Share a saved AR layout as a link. The page (/a/<token>) shows the AR
// snapshot, a top-down plan and every piece with its finish, colour and size;
// the installed app reopens the layout in AR (same room → cloud anchor,
// anywhere else → tap the floor). Owner details never leave Firestore.

export interface SharedArDeps {
  authorize: RequestHandler;
  db: () => Firestore;
  newToken: () => string;
  publicBaseUrl: string;
}

export function defaultSharedArDeps(): SharedArDeps {
  return {
    authorize: authenticate,
    db: fbDb,
    newToken: () => crypto.randomBytes(9).toString('base64url'),
    publicBaseUrl:
      process.env.SHARE_BASE_URL || 'https://interior-design-recommendation.onrender.com',
  };
}

export const SHARED_AR = 'sharedArSessions';
export const SHARED_AR_KEYS = 'sharedArSessionKeys';
const MAX_PREVIEW_BYTES = 500_000;

const tokenSchema = z.string().regex(/^[A-Za-z0-9_-]{8,32}$/);
const num = z.number().finite();
const optNum = num.nullable().optional();
const optText = (max: number) => z.string().max(max).nullable().optional();

const itemSchema = z.object({
  label: z.string().max(200),
  kind: z.enum(['furniture', 'floor', 'wall']),
  x: num,
  z: num,
  yaw: num,
  widthM: optNum,
  depthM: optNum,
  heightM: optNum,
  colorHex: z.string().regex(/^#[0-9a-fA-F]{6}$/).nullable().optional(),
  colorName: optText(60),
  finishType: optText(60),
  productId: optText(128),
  price: optNum,
  imageUrl: z.string().max(2000).regex(/^https:\/\/[^\s"'<>\\]+$/).nullable().optional(),
});

const shareBody = z.object({
  sessionId: z.string().max(128).regex(/^[A-Za-z0-9_-]*$/).optional(),
  name: z.string().max(200),
  items: z.array(itemSchema).max(300),
  // The app's own session JSON so the installed app can rebuild the layout.
  session: z.string().max(800_000),
  preview: z.string().max(Math.ceil((MAX_PREVIEW_BYTES * 4) / 3) + 8).optional(),
});

function previewBuffer(b64: string | undefined): Buffer | null {
  if (!b64) return null;
  const buf = Buffer.from(b64, 'base64');
  const png = buf.length > 8 && buf.readUInt32BE(0) === 0x89504e47;
  const jpg = buf.length > 3 && buf[0] === 0xff && buf[1] === 0xd8;
  return (png || jpg) && buf.length <= MAX_PREVIEW_BYTES ? buf : null;
}

function toBuffer(v: unknown): Buffer | null {
  if (!v) return null;
  if (Buffer.isBuffer(v)) return v;
  if (v instanceof Uint8Array) return Buffer.from(v);
  const maybe = v as { toUint8Array?: () => Uint8Array };
  return typeof maybe.toUint8Array === 'function' ? Buffer.from(maybe.toUint8Array()) : null;
}

export function createSharedArRouter(deps: SharedArDeps): Router {
  const router = Router();

  router.post(
    '/',
    deps.authorize,
    asyncHandler(async (req: Request, res: Response) => {
      const { uid } = requireUser(req);
      const parsed = shareBody.safeParse(req.body ?? {});
      if (!parsed.success) {
        throw new ApiError(400, 'INVALID_SHARE', 'That AR layout could not be shared.');
      }
      const { sessionId, name, items, session, preview } = parsed.data;
      try {
        JSON.parse(session);
      } catch {
        throw new ApiError(400, 'INVALID_SHARE', 'That AR layout could not be shared.');
      }
      const db = deps.db();
      let token: string | null = null;
      const keyRef = sessionId ? db.collection(SHARED_AR_KEYS).doc(`${uid}__${sessionId}`) : null;
      if (keyRef) {
        const key = await keyRef.get();
        const existing = key.exists ? key.data()?.token : null;
        if (typeof existing === 'string' && tokenSchema.safeParse(existing).success) token = existing;
      }
      const fresh = token == null;
      token ??= deps.newToken();
      await db
        .collection(SHARED_AR)
        .doc(token)
        .set(
          {
            ownerUid: uid,
            name,
            items,
            session,
            preview: previewBuffer(preview),
            updatedAt: FieldValue.serverTimestamp(),
            ...(fresh ? { createdAt: FieldValue.serverTimestamp() } : {}),
          },
          { merge: true }
        );
      if (keyRef && fresh) await keyRef.set({ token });
      res.status(fresh ? 201 : 200).json({ token, url: `${deps.publicBaseUrl}/a/${token}` });
    })
  );

  router.get(
    '/:token',
    asyncHandler(async (req: Request, res: Response) => {
      const token = tokenSchema.safeParse(req.params.token);
      if (!token.success) throw new ApiError(404, 'NOT_FOUND', 'This shared AR layout was not found.');
      const snap = await deps.db().collection(SHARED_AR).doc(token.data).get();
      if (!snap.exists) throw new ApiError(404, 'NOT_FOUND', 'This shared AR layout was not found.');
      const data = snap.data() ?? {};
      let session: unknown = null;
      try {
        session = typeof data.session === 'string' ? JSON.parse(data.session) : null;
      } catch {
        session = null;
      }
      res.set('Cache-Control', 'no-cache');
      res.json({ name: data.name ?? 'AR layout', items: data.items ?? [], session });
    })
  );

  return router;
}

export function createSharedArPagesRouter(db: () => Firestore = fbDb): Router {
  const router = Router();

  router.get(
    '/a/:token',
    asyncHandler(async (req: Request, res: Response) => {
      const token = tokenSchema.safeParse(req.params.token);
      const snap = token.success ? await db().collection(SHARED_AR).doc(token.data).get() : null;
      const data = snap?.exists ? snap.data() ?? {} : null;
      res
        .status(data ? 200 : 404)
        .type('html')
        .set('Cache-Control', 'no-cache')
        .send(
          renderArSharePage(
            data && token.success
              ? {
                  token: token.data,
                  name: typeof data.name === 'string' ? data.name : 'AR layout',
                  items: Array.isArray(data.items) ? (data.items as ArShareItem[]) : [],
                  hasPreview: toBuffer(data.preview) != null,
                }
              : null
          )
        );
    })
  );

  router.get(
    '/a/:token/preview.png',
    asyncHandler(async (req: Request, res: Response) => {
      const token = tokenSchema.safeParse(req.params.token);
      const snap = token.success ? await db().collection(SHARED_AR).doc(token.data).get() : null;
      const buf = snap?.exists ? toBuffer(snap.data()?.preview) : null;
      if (!buf) {
        res.status(404).end();
        return;
      }
      res
        .type(buf[0] === 0xff ? 'image/jpeg' : 'image/png')
        .set('Cache-Control', 'public, max-age=300')
        .send(buf);
    })
  );

  return router;
}
