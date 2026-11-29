import { jsPDF } from 'jspdf';

export type Cell = string | number | null | undefined;
type Rgb = [number, number, number];

const INK: Rgb = [26, 26, 46];
const ACCENT: Rgb = [46, 125, 50];
const ACCENT_SOFT: Rgb = [232, 243, 234];
const MUTED: Rgb = [107, 114, 128];
const LINE: Rgb = [229, 231, 235];
const ZEBRA: Rgb = [248, 249, 250];
const BASE = ((import.meta as { env?: { BASE_URL?: string } }).env?.BASE_URL || '/').replace(/\/?$/, '/');

let fontCache: Promise<{ regular: string; bold: string } | null> | null = null;
const imageCache = new Map<string, Promise<string | null>>();

function toBase64(buf: ArrayBuffer): string {
  let s = '';
  const bytes = new Uint8Array(buf);
  for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(s);
}

function loadFonts() {
  fontCache ??= (async () => {
    try {
      const [r, b] = await Promise.all(
        ['Poppins-Regular.ttf', 'Poppins-Bold.ttf'].map((f) => fetch(BASE + 'fonts/' + f).then((x) => (x.ok ? x.arrayBuffer() : Promise.reject())))
      );
      return { regular: toBase64(r), bold: toBase64(b) };
    } catch {
      return null;
    }
  })();
  return fontCache;
}

export function thumbUrl(url: string): string {
  return url.includes('res.cloudinary.com') && url.includes('/upload/')
    ? url.replace('/upload/', '/upload/f_jpg,w_160,h_160,c_fill,q_75/')
    : url;
}

export async function imageDataUrl(src: string | Blob | null | undefined, max = 160): Promise<string | null> {
  if (!src) return null;
  const key = typeof src === 'string' ? src : '';
  const run = async () => {
    try {
      const blob = typeof src === 'string' ? await (await fetch(thumbUrl(src), { mode: 'cors' })).blob() : src;
      const url = URL.createObjectURL(blob);
      try {
        const img = await new Promise<HTMLImageElement>((resolve, reject) => {
          const i = new Image();
          i.onload = () => resolve(i);
          i.onerror = reject;
          i.src = url;
        });
        const scale = Math.min(1, max / Math.max(img.width, img.height));
        const c = document.createElement('canvas');
        c.width = Math.max(1, Math.round(img.width * scale));
        c.height = Math.max(1, Math.round(img.height * scale));
        const ctx = c.getContext('2d');
        if (!ctx) return null;
        ctx.fillStyle = '#fff';
        ctx.fillRect(0, 0, c.width, c.height);
        ctx.drawImage(img, 0, 0, c.width, c.height);
        return c.toDataURL('image/jpeg', 0.82);
      } finally {
        URL.revokeObjectURL(url);
      }
    } catch {
      return null;
    }
  };
  if (!key) return run();
  if (!imageCache.has(key)) imageCache.set(key, run());
  return imageCache.get(key)!;
}

export interface TableOpts {
  headers: string[];
  rows: Cell[][];
  weights?: number[];
  right?: number[];
  images?: (string | null)[];
  bold?: number[];
  sub?: (string | null)[];
}

export class Pdf {
  readonly doc: jsPDF;
  readonly W: number;
  readonly H: number;
  readonly M = 36;
  y = 0;
  private hasFont = false;
  private logo: string | null = null;

  private constructor(landscape: boolean) {
    this.doc = new jsPDF({ unit: 'pt', format: 'a4', orientation: landscape ? 'landscape' : 'portrait' });
    this.W = this.doc.internal.pageSize.getWidth();
    this.H = this.doc.internal.pageSize.getHeight();
  }

  static async create(landscape = false): Promise<Pdf> {
    const p = new Pdf(landscape);
    const fonts = await loadFonts();
    if (fonts) {
      p.doc.addFileToVFS('Poppins-Regular.ttf', fonts.regular);
      p.doc.addFont('Poppins-Regular.ttf', 'Poppins', 'normal');
      p.doc.addFileToVFS('Poppins-Bold.ttf', fonts.bold);
      p.doc.addFont('Poppins-Bold.ttf', 'Poppins', 'bold');
      p.hasFont = true;
    }
    p.logo = await imageDataUrl(BASE + 'brand-logo.png', 120);
    p.topBar();
    p.y = p.M + 6;
    return p;
  }

  get contentW() {
    return this.W - this.M * 2;
  }

  t(v: Cell): string {
    const s = v === null || v === undefined ? '' : String(v);
    return this.hasFont ? s : s.replace(/[–—−]/g, '-').replace(/[^\x20-\x7E\n]/g, '');
  }

  font(size: number, bold = false, color: Rgb = INK) {
    this.doc.setFont(this.hasFont ? 'Poppins' : 'helvetica', bold ? 'bold' : 'normal');
    this.doc.setFontSize(size);
    this.doc.setTextColor(...color);
  }

  private topBar() {
    this.doc.setFillColor(...ACCENT);
    this.doc.rect(0, 0, this.W, 6, 'F');
  }

  ensure(h: number, onNewPage?: () => void) {
    if (this.y + h > this.H - this.M - 24) {
      this.doc.addPage();
      this.topBar();
      this.y = this.M + 6;
      onNewPage?.();
    }
  }

  header(title: string, subtitle = '', meta: [string, string][] = []) {
    const { doc, M } = this;
    let x = M;
    if (this.logo) {
      doc.addImage(this.logo, 'JPEG', M, this.y, 42, 42);
      x += 54;
    }
    this.font(8, true, ACCENT);
    doc.text('INTELLAR', x, this.y + 8, { charSpace: 2 });
    this.font(7.5, false, MUTED);
    doc.text('AI & AR Interior Design', x, this.y + 18);
    this.font(19, true);
    doc.text(this.t(title), x, this.y + 40);
    if (subtitle) {
      this.font(9, false, MUTED);
      doc.text(this.t(subtitle), x, this.y + 54);
    }
    if (meta.length) {
      const w = 170;
      const h = 12 + meta.length * 13;
      const bx = this.W - M - w;
      doc.setFillColor(...ZEBRA);
      doc.setDrawColor(...LINE);
      doc.roundedRect(bx, this.y, w, h, 6, 6, 'FD');
      meta.forEach(([k, v], i) => {
        const yy = this.y + 16 + i * 13;
        this.font(7.5, true);
        doc.text(this.t(v), bx + w - 10, yy, { align: 'right' });
        const vw = doc.getTextWidth(this.t(v));
        this.font(7.5, false, MUTED);
        doc.text(this.t(k), bx + w - 16 - vw, yy, { align: 'right' });
      });
    }
    this.y += 70;
    doc.setDrawColor(...LINE);
    doc.line(M, this.y, this.W - M, this.y);
    this.y += 16;
  }

  stats(items: [string, string][]) {
    const gap = 8;
    const w = (this.contentW - gap * (items.length - 1)) / items.length;
    this.ensure(48);
    items.forEach(([k, v], i) => {
      const x = this.M + i * (w + gap);
      this.doc.setFillColor(...(i === 0 ? ACCENT_SOFT : ZEBRA));
      this.doc.roundedRect(x, this.y, w, 42, 6, 6, 'F');
      this.font(7.5, false, MUTED);
      this.doc.text(this.t(k), x + 10, this.y + 15);
      this.font(12, true, i === 0 ? ACCENT : INK);
      this.doc.text(this.t(v), x + 10, this.y + 32);
    });
    this.y += 54;
  }

  cards(items: [string, string[]][]) {
    const gap = 10;
    const w = (this.contentW - gap * (items.length - 1)) / items.length;
    const lines = items.map(([, l]) => l.filter((x) => x && x.trim()));
    const h = 26 + Math.max(...lines.map((l) => l.length)) * 12;
    this.ensure(h + 8);
    items.forEach(([k], i) => {
      const x = this.M + i * (w + gap);
      this.doc.setDrawColor(...LINE);
      this.doc.roundedRect(x, this.y, w, h, 6, 6, 'S');
      this.font(7, true, ACCENT);
      this.doc.text(this.t(k).toUpperCase(), x + 10, this.y + 14, { charSpace: 0.8 });
      lines[i].forEach((l, j) => {
        this.font(j === 0 ? 9.5 : 8, j === 0, j === 0 ? INK : MUTED);
        this.doc.text(this.doc.splitTextToSize(this.t(l), w - 20)[0] ?? '', x + 10, this.y + 28 + j * 12);
      });
    });
    this.y += h + 12;
  }

  section(title: string) {
    this.ensure(30);
    this.y += 6;
    this.doc.setFillColor(...ACCENT);
    this.doc.rect(this.M, this.y, 3, 12, 'F');
    this.font(11, true);
    this.doc.text(this.t(title), this.M + 9, this.y + 10);
    this.y += 20;
  }

  table(o: TableOpts) {
    const { doc, M } = this;
    const img = o.images ? 40 : 0;
    const weights = o.weights ?? o.headers.map(() => 1);
    const total = weights.reduce((a, b) => a + b, 0);
    const widths = weights.map((w) => ((this.contentW - img - 8) * w) / total);
    const right = new Set(o.right ?? []);
    const bold = new Set(o.bold ?? [0]);
    const head = () => {
      doc.setFillColor(...INK);
      doc.roundedRect(M, this.y, this.contentW, 20, 4, 4, 'F');
      this.font(7, true, [255, 255, 255]);
      let x = M + 4 + img;
      o.headers.forEach((h, i) => {
        const tx = right.has(i) ? x + widths[i] - 4 : x + 4;
        doc.text(this.t(h).toUpperCase(), tx, this.y + 13, { align: right.has(i) ? 'right' : 'left' });
        x += widths[i];
      });
      this.y += 24;
    };
    this.ensure(50);
    head();
    o.rows.forEach((row, r) => {
      this.font(8.5);
      const cells = row.map((c, i) => doc.splitTextToSize(this.t(c), widths[i] - 8) as string[]);
      const subLines = o.sub?.[r] ? (doc.splitTextToSize(this.t(o.sub[r]), widths[0] - 8) as string[]).slice(0, 2) : [];
      const textH = Math.max(...cells.map((c) => c.length), 1) * 11 + subLines.length * 9;
      const h = Math.max(textH + 10, img ? 40 : 0);
      this.ensure(h, head);
      if (r % 2 === 1) {
        doc.setFillColor(...ZEBRA);
        doc.rect(M, this.y - 2, this.contentW, h, 'F');
      }
      if (img) {
        const src = o.images?.[r];
        doc.setDrawColor(...LINE);
        doc.setFillColor(...ZEBRA);
        doc.roundedRect(M + 4, this.y + 1, 32, 32, 4, 4, 'FD');
        if (src) doc.addImage(src, 'JPEG', M + 5, this.y + 2, 30, 30);
      }
      let x = M + 4 + img;
      const top = this.y + (img ? Math.max(0, (h - textH) / 2) : 4) + 8;
      cells.forEach((lines, i) => {
        this.font(8.5, bold.has(i));
        const tx = right.has(i) ? x + widths[i] - 4 : x + 4;
        doc.text(lines, tx, top, { align: right.has(i) ? 'right' : 'left', lineHeightFactor: 1.3 });
        if (i === 0 && subLines.length) {
          this.font(7, false, MUTED);
          doc.text(subLines, x + 4, top + lines.length * 11, { lineHeightFactor: 1.25 });
        }
        x += widths[i];
      });
      this.y += h;
      doc.setDrawColor(...LINE);
      doc.line(M, this.y - 2, M + this.contentW, this.y - 2);
    });
    this.y += 8;
  }

  totals(lines: [string, string][], grand?: [string, string]) {
    const w = 220;
    const x = this.W - this.M - w;
    const h = 14 + lines.length * 15 + (grand ? 32 : 0);
    this.ensure(h + 10);
    this.doc.setDrawColor(...LINE);
    this.doc.roundedRect(x, this.y, w, h, 6, 6, 'S');
    lines.forEach(([k, v], i) => {
      const yy = this.y + 18 + i * 15;
      this.font(9, false, MUTED);
      this.doc.text(this.t(k), x + 10, yy);
      this.font(9);
      this.doc.text(this.t(v), x + w - 10, yy, { align: 'right' });
    });
    if (grand) {
      const gy = this.y + 10 + lines.length * 15;
      this.doc.setFillColor(...ACCENT);
      this.doc.roundedRect(x + 8, gy, w - 16, 24, 5, 5, 'F');
      this.font(10, true, [255, 255, 255]);
      this.doc.text(this.t(grand[0]), x + 16, gy + 16);
      this.font(12, true, [255, 255, 255]);
      this.doc.text(this.t(grand[1]), x + w - 16, gy + 16, { align: 'right' });
    }
    this.y += h + 12;
  }

  note(text: string) {
    this.font(8, false, MUTED);
    const lines = this.doc.splitTextToSize(this.t(text), this.contentW - 20) as string[];
    const h = lines.length * 11 + 14;
    this.ensure(h + 6);
    this.doc.setFillColor(...ZEBRA);
    this.doc.roundedRect(this.M, this.y, this.contentW, h, 5, 5, 'F');
    this.doc.text(lines, this.M + 10, this.y + 15, { lineHeightFactor: 1.3 });
    this.y += h + 10;
  }

  image(dataUrl: string, label: string, w: number, h: number) {
    this.ensure(h + 26);
    this.font(8, true, ACCENT);
    this.doc.text(this.t(label).toUpperCase(), this.M, this.y + 8);
    this.doc.setDrawColor(...LINE);
    this.doc.roundedRect(this.M, this.y + 14, w + 8, h + 8, 6, 6, 'S');
    this.doc.addImage(dataUrl, 'JPEG', this.M + 4, this.y + 18, w, h);
    this.y += h + 34;
  }

  finish(footer: string): jsPDF {
    const n = this.doc.getNumberOfPages();
    for (let i = 1; i <= n; i++) {
      this.doc.setPage(i);
      this.doc.setDrawColor(...LINE);
      this.doc.line(this.M, this.H - this.M + 4, this.W - this.M, this.H - this.M + 4);
      this.font(7.5, false, MUTED);
      this.doc.text(this.t(footer), this.M, this.H - this.M + 16);
      this.doc.text(`Page ${i} of ${n}`, this.W - this.M, this.H - this.M + 16, { align: 'right' });
    }
    return this.doc;
  }
}

export const stamp = () => {
  const d = new Date();
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};

export function saveBlob(blob: Blob, name: string) {
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = name;
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 10000);
}

export function csvText(header: string[], rows: Cell[][]): string {
  const esc = (v: Cell) => {
    let s = String(v ?? '');
    if (typeof v === 'string' && /^\s*[=+@-]|^[\t\r\n]/.test(s)) s = "'" + s;
    return '"' + s.replace(/"/g, '""') + '"';
  };
  return '﻿' + [header, ...rows].map((r) => r.map(esc).join(',')).join('\r\n');
}

export const myr = (n: number) =>
  `RM ${n.toLocaleString('en-MY', { minimumFractionDigits: Number.isInteger(n) ? 0 : 2, maximumFractionDigits: 2 })}`;
