import JSZip from 'jszip';
import type { AdminOrderDetail, AdminProductDetail, VerificationApplication } from '../api/types';
import { csvText, imageDataUrl, myr, Pdf, saveBlob, stamp, type Cell } from './pdfKit';

export type { Cell };

export function downloadCsv(base: string, header: string[], rows: Cell[][]) {
  saveBlob(new Blob([csvText(header, rows)], { type: 'text/csv;charset=utf-8' }), `${base}-${stamp()}.csv`);
}

export async function downloadPdfTable(
  base: string,
  title: string,
  header: string[],
  rows: Cell[][],
  weights: number[],
  summary: string[] = []
) {
  const pdf = await Pdf.create(true);
  pdf.header(title, summary[0] ?? '', [['Records', String(rows.length)], ['Exported', stamp()]]);
  pdf.table({ headers: header, rows, weights });
  pdf.finish(`${title}  |  Intellar admin`).save(`${base}-${stamp()}.pdf`);
}

const date = (iso?: string | null) => (iso ? new Date(iso).toLocaleString('en-MY') : '-');
const method = (m: string) =>
  m === 'fpx' ? 'FPX Online Banking' : m === 'card' ? 'Credit / Debit Card' : m === 'card_fpx' ? 'Card / FPX' : m === 'ewallet' ? 'E-Wallet' : m || '-';
const ORDER_STATUS: Record<string, string> = {
  pending: 'Pending', confirmed: 'Confirmed', waitingCollection: 'Waiting for collection', collected: 'Collected', cancelled: 'Cancelled',
};
const PAYMENT_STATUS: Record<string, string> = { unpaid: 'Awaiting payment', paid: 'Paid', failed: 'Payment failed', refunded: 'Refunded' };
const orderStatus = (s: string) => ORDER_STATUS[s] ?? s;
const paymentStatus = (s: string) => PAYMENT_STATUS[s] ?? s;
const refundOf = (o: AdminOrderDetail) =>
  Math.min(o.total, Math.max(0, o.refundAmount ?? (o.paymentStatus === 'refunded' ? o.total : 0)));

// ── Orders / transactions ──

export function transactionCsv(orders: AdminOrderDetail[]) {
  const header = ['Order', 'Placed', 'Status', 'Payment', 'Paid at', 'Method', 'Stripe ref', 'Customer', 'Email', 'Phone',
    'Product ID', 'Product', 'Qty', 'Unit price (RM)', 'Line total (RM)', 'Order subtotal (RM)', 'Discount (RM)', 'Tax (RM)',
    'Order total (RM)', 'Commission (RM)', 'Refund (RM)'];
  const rows: Cell[][] = orders.flatMap((o) =>
    o.items.map((i) => [o.orderNumber || o.orderId, date(o.createdAt), orderStatus(o.status), paymentStatus(o.paymentStatus), date(o.paidAt), method(o.paymentMethod),
      o.paymentIntentId, o.customerName, o.customerEmail, o.customerPhone, i.productId, i.name, i.quantity, i.unitPrice.toFixed(2),
      (i.unitPrice * i.quantity).toFixed(2), o.subtotal.toFixed(2), o.discount.toFixed(2), o.tax.toFixed(2), o.total.toFixed(2),
      o.platformFee?.toFixed(2) ?? '', refundOf(o) ? refundOf(o).toFixed(2) : ''])
  );
  return { header, rows };
}

async function itemImages(orders: AdminOrderDetail[]) {
  const urls = [...new Set(orders.flatMap((o) => o.items.map((i) => i.image)).filter(Boolean))];
  const pairs = await Promise.all(urls.map(async (u) => [u, await imageDataUrl(u)] as const));
  return new Map(pairs);
}

export async function transactionPdf(orders: AdminOrderDetail[], title: string) {
  const pdf = await Pdf.create();
  const images = await itemImages(orders);
  const sum = (f: (o: AdminOrderDetail) => number) => orders.reduce((a, o) => a + Math.round(f(o) * 100), 0) / 100;
  pdf.header(title, 'Orders, payments and commission', [['Records', String(orders.length)], ['Exported', stamp()]]);
  const settled = (o: AdminOrderDetail) => o.paymentStatus === 'paid' || o.paymentStatus === 'refunded';
  pdf.stats([
    ['Received (net)', myr(sum((o) => (settled(o) ? o.total - refundOf(o) : 0)))],
    ['Awaiting payment', myr(sum((o) => (settled(o) ? 0 : o.total)))],
    ['Refunded', myr(sum(refundOf))],
    ['Commission earned', myr(sum((o) => (o.paymentStatus === 'paid' && !refundOf(o) ? o.platformFee ?? 0 : 0)))],
  ]);
  for (const o of orders) {
    pdf.ensure(110);
    pdf.section(`${o.orderNumber || o.orderId}   ${myr(o.total)}`);
    pdf.font(8, false, [107, 114, 128]);
    pdf.doc.text(pdf.t(`${date(o.createdAt)}  |  ${o.customerName || '-'} (${o.customerEmail || o.customerId})  |  ${orderStatus(o.status)}  |  ${paymentStatus(o.paymentStatus)}  |  ${method(o.paymentMethod)}`), pdf.M, pdf.y);
    pdf.y += 10;
    pdf.table({
      headers: ['Product', 'Qty', 'Unit price', 'Amount'],
      weights: [6, 1, 2, 2],
      right: [1, 2, 3],
      images: o.items.map((i) => images.get(i.image) ?? null),
      rows: o.items.map((i) => [i.name, i.quantity, myr(i.unitPrice), myr(i.unitPrice * i.quantity)]),
    });
    pdf.font(7.5, false, [107, 114, 128]);
    pdf.doc.text(pdf.t(`Subtotal ${myr(o.subtotal)}${o.discount ? `   Discount -${myr(o.discount)}` : ''}   Tax ${myr(o.tax)}${o.platformFee != null ? `   Commission ${myr(o.platformFee)}` : ''}${refundOf(o) ? `   Refunded ${myr(refundOf(o))}` : ''}${o.paymentIntentId ? `   Ref ${o.paymentIntentId}` : ''}`), pdf.W - pdf.M, pdf.y, { align: 'right' });
    pdf.y += 14;
  }
  pdf.finish(`${title}  |  Intellar admin`).save(`transactions-${stamp()}.pdf`);
}

export async function invoicePdf(order: AdminOrderDetail): Promise<Blob> {
  const pdf = await Pdf.create();
  const images = await itemImages([order]);
  const paid = order.paymentStatus === 'paid';
  pdf.header('Order Invoice', paid && order.paidAt ? `Paid on ${date(order.paidAt)}` : paymentStatus(order.paymentStatus), [
    ['Invoice', `INV-${order.orderNumber || order.orderId}`],
    ['Placed', date(order.createdAt).split(',')[0]],
  ]);
  pdf.cards([
    ['Received by', ['Intellar Marketplace', 'Collected on behalf of the sellers']],
    ['Billed to', [order.customerName || '-', order.customerPhone, order.customerEmail]],
    ['Payment', [method(order.paymentMethod), order.paymentIntentId ? `Ref ${order.paymentIntentId}` : '', `Status: ${orderStatus(order.status)}`]],
  ]);
  pdf.section('Items');
  pdf.table({
    headers: ['Product', 'Qty', 'Unit price', 'Amount'],
    weights: [6, 1, 2, 2],
    right: [1, 2, 3],
    images: order.items.map((i) => images.get(i.image) ?? null),
    rows: order.items.map((i) => [i.name, i.quantity, myr(i.unitPrice), myr(i.unitPrice * i.quantity)]),
    sub: order.items.map((i) => `Product ID ${i.productId}`),
  });
  pdf.totals(
    [
      ['Subtotal', myr(order.subtotal)],
      ...(order.discount ? ([['Discount', `-${myr(order.discount)}`]] as [string, string][]) : []),
      ['Tax (SST)', myr(order.tax)],
      ...(order.platformFee != null ? ([['Of which Intellar commission', myr(order.platformFee)]] as [string, string][]) : []),
    ],
    [paid ? 'Total paid' : 'Total', myr(order.total)]
  );
  pdf.note('Self-collection order. Items are collected from each seller\'s pickup address. Commission is the platform fee on the goods value and is not charged on top of the total.');
  return pdf.finish(`INV-${order.orderNumber || order.orderId}  |  Intellar admin`).output('blob');
}

export async function downloadInvoices(orders: AdminOrderDetail[]) {
  if (orders.length === 1) {
    saveBlob(await invoicePdf(orders[0]), `INV-${orders[0].orderNumber || orders[0].orderId}.pdf`);
    return;
  }
  const zip = new JSZip();
  for (const o of orders) zip.file(`INV-${o.orderNumber || o.orderId}.pdf`, await invoicePdf(o));
  const { header, rows } = transactionCsv(orders);
  zip.file('summary.csv', csvText(header, rows));
  saveBlob(await zip.generateAsync({ type: 'blob' }), `invoices-${stamp()}.zip`);
}

// ── Products ──

export function productCsv(products: AdminProductDetail[]) {
  const header = ['Product ID', 'Name', 'Category', 'Style', 'Price (RM)', 'Original price (RM)', 'Stock', 'Status', 'Eco-friendly',
    'Rating', 'Reviews', '3D model', 'Photo flagged', 'Seller', 'Seller phone', 'Seller email', 'Seller verification', 'Listed',
    'Image', 'Description'];
  const rows: Cell[][] = products.map((p) => [p.productId, p.name, p.category, p.designStyle, p.price.toFixed(2),
    p.originalPrice?.toFixed(2) ?? '', p.stock, p.isActive ? 'Active' : 'Hidden', p.isEcoFriendly ? 'Yes' : 'No',
    p.rating.toFixed(1), p.ratingCount, p.ar3dStatus || '-', p.visionFlagged ? 'Yes' : 'No', p.supplierName, p.supplierPhone,
    p.supplierEmail, p.supplierVerificationStatus, date(p.createdAt), p.image, p.description]);
  return { header, rows };
}

export async function productPdf(products: AdminProductDetail[]) {
  const pdf = await Pdf.create(true);
  const imgs = await Promise.all(products.map((p) => imageDataUrl(p.image)));
  const value = products.reduce((a, p) => a + p.price * Math.max(0, p.stock), 0);
  pdf.header('Product Catalogue', 'Marketplace listings', [['Products', String(products.length)], ['Exported', stamp()]]);
  pdf.stats([
    ['Stock value', myr(value)],
    ['Products', String(products.length)],
    ['Active', String(products.filter((p) => p.isActive).length)],
    ['Sellers', String(new Set(products.map((p) => p.supplierId)).size)],
  ]);
  pdf.section('Listings');
  pdf.table({
    headers: ['Product', 'Category', 'Seller', 'Price', 'Stock', 'Rating', '3D', 'Status'],
    weights: [6, 3, 3.4, 2, 1.3, 1.6, 1.4, 1.6],
    right: [3, 4],
    images: imgs,
    rows: products.map((p) => [p.name, `${p.category}${p.designStyle ? ` / ${p.designStyle}` : ''}`,
      `${p.supplierName}${p.supplierVerificationStatus === 'verified' ? ' (verified)' : ''}`, myr(p.price), p.stock,
      p.ratingCount ? `${p.rating.toFixed(1)} (${p.ratingCount})` : 'New', p.ar3dStatus === 'ready' ? 'Yes' : '-',
      p.isActive ? 'Active' : 'Hidden']),
    sub: products.map((p) => p.description.slice(0, 110)),
  });
  pdf.finish('Product catalogue  |  Intellar admin').save(`product-catalogue-${stamp()}.pdf`);
}

// ── Verification applications ──

export function verificationCsv(apps: VerificationApplication[]) {
  const header = ['Seller UID', 'Business', 'Email', 'Status', 'Submitted', 'Reviewed', 'Reviewed by', 'Review note', 'Documents'];
  const rows: Cell[][] = apps.map((a) => [a.uid, a.businessName, a.email, a.status, date(a.submittedAt), date(a.reviewedAt),
    a.reviewedBy ?? '', a.reviewNote ?? '', a.documents.map((d) => `${d.kind}:${d.fileName}`).join(' | ')]);
  return { header, rows };
}

const KIND: Record<string, string> = { ic_front: 'IC front', ic_back: 'IC back', supporting: 'Supporting document' };

export async function verificationDossier(
  app: VerificationApplication,
  files: Map<string, Blob | null>
): Promise<Blob> {
  const pdf = await Pdf.create();
  pdf.header('Seller Verification', app.businessName || app.email, [
    ['Status', app.status],
    ['Submitted', date(app.submittedAt).split(',')[0]],
  ]);
  pdf.cards([
    ['Seller', [app.businessName || '-', app.email, `UID ${app.uid}`]],
    ['Review', [app.status, app.reviewedAt ? `Reviewed ${date(app.reviewedAt)}` : 'Not reviewed yet', app.reviewNote ? `Note: ${app.reviewNote}` : '']],
  ]);
  pdf.section('Submitted documents');
  pdf.table({
    headers: ['Document', 'File', 'Size', 'Uploaded', 'Included'],
    weights: [3, 5, 2, 3, 2],
    right: [2],
    rows: app.documents.map((d) => [KIND[d.kind] ?? d.kind, d.fileName, `${Math.round(d.sizeBytes / 1024)} KB`, date(d.uploadedAt),
      files.get(d.id) ? 'Yes' : 'Missing']),
  });
  for (const d of app.documents) {
    const blob = files.get(d.id);
    if (!blob || !blob.type.startsWith('image/')) continue;
    const url = await imageDataUrl(blob, 1400);
    if (!url) continue;
    const dims = await new Promise<[number, number]>((res) => {
      const i = new Image();
      i.onload = () => res([i.width, i.height]);
      i.onerror = () => res([4, 3]);
      i.src = url;
    });
    const w = Math.min(pdf.contentW - 8, 420);
    const h = Math.min(320, (w * dims[1]) / dims[0]);
    pdf.image(url, KIND[d.kind] ?? d.fileName, (h * dims[0]) / dims[1], h);
  }
  pdf.note('Confidential: contains identity documents. Store securely and share only for verification or legal purposes.');
  return pdf.finish(`Verification  |  ${app.businessName || app.uid}  |  confidential`).output('blob');
}

const safe = (s: string) => s.replace(/[^\w.-]+/g, '_').slice(0, 60) || 'seller';

const MIME_EXT: Record<string, string> = { 'image/jpeg': 'jpg', 'image/png': 'png', 'image/webp': 'webp', 'image/heic': 'heic', 'application/pdf': 'pdf' };

// Long upload names lose their extension to the length cap; keep (or infer)
// it so the saved file still opens.
export function docFileName(kind: string, fileName: string, mime: string): string {
  const m = /\.([A-Za-z0-9]{2,5})$/.exec(fileName);
  const ext = (m?.[1] ?? MIME_EXT[mime.split(';')[0].trim().toLowerCase()] ?? '').toLowerCase();
  const stem = safe(m ? fileName.slice(0, -m[0].length) : fileName).replace(/[._]+$/, '').slice(0, 50);
  return `${kind}-${stem}${ext ? `.${ext}` : ''}`;
}

export async function downloadVerificationBundle(
  apps: VerificationApplication[],
  fetchFile: (uid: string, docId: string) => Promise<Blob>,
  opts: { includeFiles: boolean }
) {
  const zip = new JSZip();
  for (const app of apps) {
    const files = new Map<string, Blob | null>();
    for (const d of app.documents) {
      try {
        files.set(d.id, await fetchFile(app.uid, d.id));
      } catch {
        files.set(d.id, null);
      }
    }
    const folder = apps.length === 1 ? zip : zip.folder(safe(app.businessName || app.uid))!;
    folder.file(`verification-${safe(app.businessName || app.uid)}.pdf`, await verificationDossier(app, files));
    if (opts.includeFiles) {
      for (const d of app.documents) {
        const b = files.get(d.id);
        if (b) folder.file(docFileName(d.kind, d.fileName, b.type), b);
      }
    }
  }
  const { header, rows } = verificationCsv(apps);
  zip.file('summary.csv', csvText(header, rows));
  saveBlob(await zip.generateAsync({ type: 'blob' }), `verification-${apps.length === 1 ? safe(apps[0].businessName || apps[0].uid) : apps.length + '-sellers'}-${stamp()}.zip`);
}
