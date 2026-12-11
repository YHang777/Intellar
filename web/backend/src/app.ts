import path from 'node:path';
import fs from 'node:fs';
import express from 'express';
import cors from 'cors';
import { apiRouter } from './routes/index';
import { createVerifyEmailRouter } from './routes/verify-email.routes';
import { defaultVerifyEmailDeps } from './services/verification-email.service';
import {
  createAccountDeletionRouter,
  createDeletionConfirmRouter,
  defaultAccountDeletionDeps,
} from './routes/account-deletion.routes';
import { createSecurityCodeRouter, defaultSecurityCodeDeps } from './routes/security-code.routes';
import { createNotifyRouter, defaultNotifyRouteDeps } from './routes/notify.routes';
import { createAiChatRouter } from './routes/ai-chat.routes';
import { defaultAiChatDeps } from './services/ai-chat.service';
import { createProductVisionRouter } from './routes/product-vision.routes';
import { defaultProductVisionDeps } from './services/product-vision.service';
import { createRoomMaterialRouter } from './routes/room-material.routes';
import { defaultRoomMaterialDeps } from './services/room-material.service';
import { createTripoRouter } from './routes/tripo.routes';
import { createSharedDesignsRouter, createSharedPagesRouter, defaultSharedDesignsDeps } from './routes/shared-designs.routes';
import { createSharedArRouter, createSharedArPagesRouter, defaultSharedArDeps } from './routes/shared-ar-sessions.routes';
import { createModelsRouter, defaultModelsDeps } from './routes/models.routes';
import { createDesignsRouter, defaultDesignsDeps } from './routes/designs.routes';
import { createProductViewsRouter, defaultProductViewsDeps } from './routes/product-views.routes';
import { defaultTripoDeps } from './services/tripo.service';
import { defaultCheckoutDeps } from './services/checkout.service';
import { errorHandler, notFoundHandler } from './middleware/errorHandler';
import { env } from './config/env';

/** Where the built admin SPA lives (shared by the mounts and the boot log). */
export function resolveAdminStaticDir(): string {
  return env.adminStaticDir || path.resolve(__dirname, '../../frontend/dist');
}

/**
 * Express app assembly for the UNIFIED Intellar web host — one service, one
 * URL (this process owns `interior-design-recommendation.onrender.com`):
 *
 *   /verify-email/*   email verification API + confirm page (the flow the
 *                     mobile app calls; port of the Dart server's routes)
 *   /account/delete/* self-service deletion confirm page (public — the
 *                     email token IS the authentication)
 *   /api/account/*    self-service account deletion API (authenticated)
 *   /api/ai/*         design assistant for the mobile app (authenticated
 *                     proxy onto Gemini — the API key stays server-side)
 *   /api/tripo/*      3D model generation for the mobile app (authenticated
 *                     proxy onto Tripo — same key rule)
 *   /admin            the React admin console (static SPA)
 *   /admin/api/*      admin API (auth, users, stats, IC review)
 *   /api/*            same admin API — kept as an alias for local dev and
 *                     Render health checks
 *   /                 redirects to /admin
 *
 * Middleware order IS the chain:
 *
 *   CORS (locked to FRONTEND_ORIGIN; only matters for split-origin dev)
 *     → JSON body parsing
 *       → /verify-email routes
 *         → /api/ai and /api/tripo routes (authenticate → validate → upstream)
 *           → /api + /admin/api routes (each composed of authenticate →
 *             requireAdmin → validate → handler → services/ persistence)
 *             → SPA static + fallback → 404 → central error handler
 */
export function createApp(): express.Express {
  const app = express();

  app.disable('x-powered-by');
  app.use(
    cors({
      // Exact-match lock: the CORS header is only issued for the configured
      // frontend origin — any other origin gets no ACAO header at all.
      // (Same-origin requests — the deployed SPA talking to /admin/api on its
      // own host — never need CORS headers either way.)
      origin: (origin, callback) => {
        if (origin && origin === env.frontendOrigin) {
          callback(null, origin);
        } else {
          callback(null, false);
        }
      },
      methods: ['GET', 'POST', 'PATCH', 'DELETE', 'OPTIONS'],
      allowedHeaders: ['Content-Type', 'Authorization'],
    })
  );
  // Stripe webhook — MUST mount before express.json so the raw body is
  // available for signature verification (constructEvent needs the bytes
  // exactly as Stripe sent them; a re-serialized JSON object will fail).
  app.post(
    '/api/checkout/webhook',
    express.raw({ type: 'application/json' }),
    async (req, res) => {
      try {
        const deps = defaultCheckoutDeps();
        const signature = req.get('stripe-signature') ?? '';
        await deps.handleWebhook(req.body as Buffer, signature);
        res.json({ received: true });
      } catch (err) {
        // Never leak Stripe error details to the caller; just fail loudly.
        console.error('Stripe webhook failed:', err);
        res.status(400).json({ error: { code: 'WEBHOOK_FAILED', message: 'Webhook handler failed.' } });
      }
    }
  );

  // Camera frames ride as base64 JSON — this one path needs a far larger
  // body cap than the global parser, and must claim the stream first (the
  // second json() sees an already-parsed body and skips).
  app.use('/api/ai/analyze-room-material', express.json({ limit: '16mb' }));

  // A saved design carries its walls and furniture as JSON — larger than the
  // global cap allows for a busy room.
  app.use('/api/designs', express.json({ limit: '2mb' }));
  app.use('/api/shared-designs', express.json({ limit: '1mb' }));
  // AR layouts carry a snapshot image as base64.
  app.use('/api/shared-ar-sessions', express.json({ limit: '2mb' }));

  app.use(express.json({ limit: '128kb' }));

  // Email verification for the mobile app (registration flow).
  app.use('/verify-email', createVerifyEmailRouter(defaultVerifyEmailDeps()));

  // Self-service account deletion — the public email-confirm page plus the
  // authenticated API. Mounted ahead of the admin /api alias so the path is
  // claimed explicitly (same reasoning as /api/ai and /api/tripo). NO timers
  // live here: the deletion sweep starts from index.ts so route tests never
  // hang on an open interval.
  const deletionDeps = defaultAccountDeletionDeps();
  app.use('/account/delete', createDeletionConfirmRouter(deletionDeps));
  app.use('/api/account', createAccountDeletionRouter(deletionDeps));
  app.use('/api/account', createSecurityCodeRouter(defaultSecurityCodeDeps()));

  // Saved room designs: Firebase-authenticated, pinned to the caller's own
  // rows, Supabase reached with the service key (never the app's anon key).
  app.use('/api/designs', createDesignsRouter(defaultDesignsDeps()));
  // Share a design as a link; the viewer page and bundled models are public.
  app.use('/api/shared-designs', createSharedDesignsRouter(defaultSharedDesignsDeps()));
  app.use(createSharedPagesRouter());
  // Share an AR layout as a link (/a/<token>: snapshot, plan, materials list).
  app.use('/api/shared-ar-sessions', createSharedArRouter(defaultSharedArDeps()));
  app.use(createSharedArPagesRouter());
  // Product 3D model uploads (service key; the bucket refuses anon writes).
  app.use('/api/models', createModelsRouter(defaultModelsDeps()));

  // Product views for seller analytics: authenticated, deduped per buyer per
  // day, seller's own views ignored.
  app.use('/api/product-views', createProductViewsRouter(defaultProductViewsDeps()));

  // Notification fan-out + client audit reports for the mobile app.
  app.use('/api', createNotifyRouter(defaultNotifyRouteDeps()));

  // Design assistant for the mobile app. Mounted ahead of the admin /api
  // alias so the path is claimed explicitly, and authenticated: it is a
  // proxy onto a paid model, so it is never left open.
  app.use('/api/ai', createAiChatRouter(defaultAiChatDeps()));

  // Listing-photo analysis — same /api/ai prefix, same reasoning (a paid
  // vision model behind an authenticated, ownership-checked route).
  app.use('/api/ai', createProductVisionRouter(defaultProductVisionDeps()));

  // Room-finish scan for the scanner — same /api/ai prefix and key rule; the
  // camera still arrives as base64 so no key or upload service is in the app.
  app.use('/api/ai', createRoomMaterialRouter(defaultRoomMaterialDeps()));

  // 3D model generation for the mobile app — same reasoning as /api/ai:
  // Tripo is pay-as-you-go, so the relay is authenticated and the key stays
  // here. Also ahead of the admin /api alias for the same path-claim reason.
  app.use('/api/tripo', createTripoRouter(defaultTripoDeps()));

  // Admin API — mounted at the unified path AND the plain /api alias.
  app.use('/api', apiRouter);
  app.use('/admin/api', apiRouter);

  // Root: a human typing the bare URL lands on the admin console.
  app.get('/', (_req, res) => {
    res.redirect('/admin');
  });

  // Admin SPA (built web/frontend → Vite dist). Optional at runtime so the
  // API can run standalone (e.g. local backend-only dev).
  const staticDir = resolveAdminStaticDir();
  const indexHtml = path.join(staticDir, 'index.html');
  if (fs.existsSync(indexHtml)) {
    // Exact /admin first — express.static would otherwise redirect it to
    // /admin/ before serving the shell.
    app.get('/admin', (_req, res) => {
      res.sendFile(indexHtml);
    });
    app.use('/admin', express.static(staticDir, { index: 'index.html' }));
    // SPA fallback: any /admin/… path that is not /admin/api/… and not a real
    // file serves the console shell (future-proof for client-side routes).
    app.get('/admin/*', (req, res, next) => {
      if (req.path.startsWith('/admin/api')) return next();
      res.sendFile(indexHtml);
    });
  } else {
    app.get('/admin', (_req, res) => {
      res
        .status(503)
        .type('text')
        .send(
          'Admin console assets are not built. Run `npm run build` in web/frontend ' +
            '(or build the unified Docker image, which does it for you). ' +
            `Looked for: ${indexHtml}`
        );
    });
  }

  app.use(notFoundHandler);
  app.use(errorHandler);

  return app;
}
