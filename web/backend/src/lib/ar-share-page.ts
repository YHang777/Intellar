import { ANDROID_PACKAGE_FOR_VIEWER } from './viewer-constants';

// The shared AR layout page (/a/<token>): the AR snapshot, a top-down plan
// of where every piece sits, and a bill of materials — furniture with size
// and price, floor tiles and wall panels with finish, colour, size, count and
// covered area. Server-rendered: no client data fetch, nothing to break.

export interface ArShareItem {
  label: string;
  kind: 'furniture' | 'floor' | 'wall';
  x: number;
  z: number;
  yaw: number;
  widthM?: number | null;
  depthM?: number | null;
  heightM?: number | null;
  colorHex?: string | null;
  colorName?: string | null;
  finishType?: string | null;
  productId?: string | null;
  price?: number | null;
  imageUrl?: string | null;
}

export interface ArSharePageData {
  token: string;
  name: string;
  items: ArShareItem[];
  hasPreview: boolean;
}

const esc = (s: unknown) =>
  String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]!);

const cm = (m?: number | null) => (m && m > 0 ? `${Math.round(m * 100)}` : null);
const fin = (n: unknown) => typeof n === 'number' && Number.isFinite(n);
const rm = (n: number) => `RM ${n.toLocaleString('en-MY', { maximumFractionDigits: 0 })}`;
const safeHex = (h?: string | null) => (h && /^#[0-9a-fA-F]{6}$/.test(h) ? h : '#c9c3ba');

function sizeText(i: ArShareItem): string {
  if (i.kind === 'floor') {
    const w = cm(i.widthM), d = cm(i.depthM);
    return w && d ? `${w} × ${d} cm` : '—';
  }
  if (i.kind === 'wall') {
    const w = cm(i.widthM), h = cm(i.heightM);
    return w && h ? `${w} × ${h} cm` : '—';
  }
  const w = cm(i.widthM), d = cm(i.depthM), h = cm(i.heightM);
  if (w && d && h) return `${w} × ${d} × ${h} cm`;
  if (w && d) return `${w} × ${d} cm footprint`;
  return '—';
}

const area = (i: ArShareItem) =>
  i.kind === 'floor'
    ? (i.widthM ?? 0) * (i.depthM ?? 0)
    : i.kind === 'wall'
      ? (i.widthM ?? 0) * (i.heightM ?? 0)
      : 0;

interface Group {
  key: string;
  first: ArShareItem;
  count: number;
  area: number;
  numbers: number[];
}

function groupBy(items: { item: ArShareItem; n: number }[], key: (i: ArShareItem) => string): Group[] {
  const map = new Map<string, Group>();
  for (const { item, n } of items) {
    const k = key(item);
    const g = map.get(k);
    if (g) {
      g.count++;
      g.area += area(item);
      g.numbers.push(n);
    } else {
      map.set(k, { key: k, first: item, count: 1, area: area(item), numbers: [n] });
    }
  }
  return [...map.values()];
}

// Top-down plan in metres (x right, z towards the viewer = down). Local
// item frames follow the app's anchors: +X = (cos, −sin), +Z = (sin, cos),
// which is an SVG rotate(−yaw).
function planSvg(items: { item: ArShareItem; n: number }[]): string {
  const shapes: { item: ArShareItem; n: number; w: number; d: number }[] = [];
  for (const e of items) {
    const i = e.item;
    if (!fin(i.x) || !fin(i.z) || !fin(i.yaw)) continue;
    const w = Math.max(0.12, i.widthM ?? 0.5);
    const d = i.kind === 'wall' ? 0.07 : Math.max(0.12, i.depthM ?? (i.kind === 'floor' ? w : 0.5));
    shapes.push({ ...e, w, d });
  }
  if (!shapes.length) return '';
  let minX = Infinity, maxX = -Infinity, minZ = Infinity, maxZ = -Infinity;
  for (const s of shapes) {
    const r = Math.hypot(s.w, s.d) / 2;
    minX = Math.min(minX, s.item.x - r); maxX = Math.max(maxX, s.item.x + r);
    minZ = Math.min(minZ, s.item.z - r); maxZ = Math.max(maxZ, s.item.z + r);
  }
  const pad = 0.4;
  minX -= pad; minZ -= pad; maxX += pad; maxZ += pad;
  const vw = Math.max(1.5, maxX - minX), vh = Math.max(1.2, maxZ - minZ);
  const order = { floor: 0, wall: 1, furniture: 2 } as const;
  shapes.sort((a, b) => order[a.item.kind] - order[b.item.kind]);
  const grid: string[] = [];
  for (let gx = Math.ceil(minX * 2) / 2; gx <= maxX; gx += 0.5) {
    grid.push(`<line x1="${gx}" y1="${minZ}" x2="${gx}" y2="${maxZ}" />`);
  }
  for (let gz = Math.ceil(minZ * 2) / 2; gz <= maxZ; gz += 0.5) {
    grid.push(`<line x1="${minX}" y1="${gz}" x2="${maxX}" y2="${gz}" />`);
  }
  const body = shapes
    .map(({ item, n, w, d }) => {
      const deg = (-item.yaw * 180) / Math.PI;
      const fill = item.kind === 'furniture' ? 'var(--furn)' : safeHex(item.colorHex);
      const cls = item.kind;
      const badge =
        item.kind === 'furniture'
          ? `<g transform="translate(${item.x} ${item.z})"><circle r="0.13" class="badge"/><text y="0.045" class="badge-t">${n}</text></g>`
          : '';
      return `<g transform="translate(${item.x} ${item.z}) rotate(${deg})"><rect class="${cls}" x="${-w / 2}" y="${-d / 2}" width="${w}" height="${d}" rx="${item.kind === 'furniture' ? 0.05 : 0.01}" fill="${fill}"><title>${esc(item.label)}</title></rect></g>${badge}`;
    })
    .join('');
  const meter = `<g transform="translate(${minX + 0.15} ${maxZ - 0.15})"><line x1="0" y1="0" x2="1" y2="0" class="scale"/><line x1="0" y1="-0.06" x2="0" y2="0.06" class="scale"/><line x1="1" y1="-0.06" x2="1" y2="0.06" class="scale"/><text x="0.5" y="-0.09" class="scale-t">1 m</text></g>`;
  return `<svg class="plan" viewBox="${minX} ${minZ} ${vw} ${vh}" preserveAspectRatio="xMidYMid meet" role="img" aria-label="Top-down plan of the layout"><g class="grid">${grid.join('')}</g>${body}${meter}</svg>`;
}

function swatch(hex?: string | null) {
  return `<span class="sw" style="background:${safeHex(hex)}"></span>`;
}

export function renderArSharePage(data: ArSharePageData | null): string {
  const title = data ? data.name : 'Layout not found';
  const head = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>${esc(title)} · AR layout</title>
<meta name="description" content="An AR room layout shared from the Intellar app: furniture, finishes, colours and sizes.">
<meta property="og:title" content="${esc(title)}">
<meta property="og:description" content="See this AR room layout and every piece in it.">
${data?.hasPreview ? `<meta property="og:image" content="/a/${esc(data.token)}/preview.png">` : ''}
<link rel="icon" href="/admin/favicon.png">
<style>
  :root { --bg:#f4f2ee; --card:#ffffff; --text:#1d1b19; --muted:#6b655e; --accent:#2e7d4f; --accent-2:#e9f3ec;
    --border:rgba(0,0,0,.08); --furn:#d9d3ca; --grid:rgba(0,0,0,.06); }
  @media (prefers-color-scheme: dark) { :root { --bg:#151517; --card:#1f1f23; --text:#f2f0ec; --muted:#a39d96;
    --accent:#5cc38a; --accent-2:#1f2f25; --border:rgba(255,255,255,.1); --furn:#4a4640; --grid:rgba(255,255,255,.07); } }
  * { box-sizing:border-box; }
  body { margin:0; background:var(--bg); color:var(--text); font-family:system-ui,-apple-system,"Segoe UI",Roboto,sans-serif; }
  .wrap { max-width:960px; margin:0 auto; padding:max(16px, env(safe-area-inset-top)) 16px 48px; }
  .top { display:flex; align-items:center; gap:12px; padding:12px 14px; background:var(--card); border:1px solid var(--border);
    border-radius:18px; box-shadow:0 6px 24px rgba(0,0,0,.06); position:sticky; top:12px; z-index:2; }
  .top img { width:38px; height:38px; border-radius:10px; }
  .top .t { flex:1; min-width:0; }
  .top h1 { margin:0; font-size:17px; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
  .top p { margin:2px 0 0; font-size:12px; color:var(--muted); }
  .btn { text-decoration:none; font-weight:650; font-size:14px; padding:10px 14px; border-radius:999px;
    background:var(--accent); color:#fff; white-space:nowrap; }
  .grid2 { display:grid; grid-template-columns:1fr; gap:16px; margin-top:16px; }
  @media (min-width:760px) { .grid2 { grid-template-columns:1fr 1fr; } }
  .card { background:var(--card); border:1px solid var(--border); border-radius:18px; padding:16px; box-shadow:0 4px 16px rgba(0,0,0,.04); }
  .card h2 { margin:0 0 12px; font-size:15px; }
  .hero { width:100%; border-radius:12px; display:block; max-height:520px; object-fit:cover; background:#000; }
  .noimg { display:grid; place-items:center; height:240px; border-radius:12px; background:var(--accent-2); color:var(--muted); font-size:14px; }
  .plan { width:100%; height:auto; max-height:520px; background:var(--accent-2); border-radius:12px; }
  .plan .grid line { stroke:var(--grid); stroke-width:.01; }
  .plan rect { stroke:rgba(0,0,0,.35); stroke-width:.012; }
  .plan rect.floor { stroke:rgba(0,0,0,.18); }
  .plan rect.wall { stroke:rgba(0,0,0,.55); stroke-width:.015; }
  .plan .badge { fill:var(--accent); }
  .plan .badge-t { fill:#fff; font-size:.15px; font-weight:700; text-anchor:middle; }
  .plan .scale { stroke:var(--muted); stroke-width:.02; }
  .plan .scale-t { fill:var(--muted); font-size:.12px; text-anchor:middle; }
  .stats { display:flex; flex-wrap:wrap; gap:8px; margin-top:16px; }
  .stat { flex:1 1 140px; background:var(--card); border:1px solid var(--border); border-radius:14px; padding:12px 14px; }
  .stat b { display:block; font-size:20px; }
  .stat span { font-size:12px; color:var(--muted); }
  table { width:100%; border-collapse:collapse; font-size:14px; }
  th { text-align:left; font-size:12px; font-weight:600; color:var(--muted); padding:8px 8px; border-bottom:1px solid var(--border); }
  td { padding:10px 8px; border-bottom:1px solid var(--border); vertical-align:middle; }
  tr:last-child td { border-bottom:none; }
  td.num, th.num { white-space:nowrap; text-align:right; }
  .name { display:flex; align-items:center; gap:10px; }
  .name img { width:40px; height:40px; border-radius:8px; object-fit:cover; background:var(--accent-2); }
  .tag { display:inline-grid; place-items:center; min-width:22px; height:22px; border-radius:999px; background:var(--accent);
    color:#fff; font-size:12px; font-weight:700; padding:0 6px; }
  .nm { font-weight:600; }
  .sub { font-size:12px; color:var(--muted); margin-top:2px; }
  td.sz { white-space:nowrap; }
  td.tags { width:1%; white-space:nowrap; }
  .colour { display:flex; align-items:center; gap:0; white-space:nowrap; }
  .sw { flex:none; display:inline-block; width:18px; height:18px; border-radius:5px; border:1px solid rgba(0,0,0,.2); vertical-align:middle; margin-right:8px; }
  .muted { color:var(--muted); }
  .scroll { overflow-x:auto; }
  .how { margin-top:16px; font-size:14px; line-height:1.55; }
  .how ol { margin:8px 0 0; padding-left:20px; }
  .empty { text-align:center; padding:80px 16px; }
</style>
</head>
<body>`;
  if (!data) {
    return `${head}<div class="wrap"><div class="card empty"><h1>This AR layout was not found</h1>
<p class="muted">The link may be mistyped, or the owner stopped sharing it.</p></div></div></body></html>`;
  }

  const numbered = data.items.map((item, idx) => ({ item, n: idx + 1 }));
  const furniture = numbered.filter((e) => e.item.kind === 'furniture');
  const floors = groupBy(numbered.filter((e) => e.item.kind === 'floor'),
    (i) => `${i.finishType}|${i.colorHex}|${cm(i.widthM)}x${cm(i.depthM)}`);
  const walls = groupBy(numbered.filter((e) => e.item.kind === 'wall'),
    (i) => `${i.finishType}|${i.colorHex}|${cm(i.widthM)}x${cm(i.heightM)}`);
  const furnGroups = groupBy(furniture, (i) => `${i.productId ?? ''}|${i.label}`);
  let furnNo = 0;
  const furnNumber = new Map<number, number>();
  for (const e of furniture) furnNumber.set(e.n, ++furnNo);
  const priced = furniture.filter((e) => fin(e.item.price) && (e.item.price ?? 0) > 0);
  const total = priced.reduce((s, e) => s + (e.item.price ?? 0), 0);
  const floorArea = floors.reduce((s, g) => s + g.area, 0);
  const wallArea = walls.reduce((s, g) => s + g.area, 0);

  const furnRows = furnGroups
    .map((g) => {
      const i = g.first;
      const img = i.imageUrl ? `<img src="${esc(i.imageUrl)}" alt="" loading="lazy">` : '';
      const tags = g.numbers.map((n) => `<span class="tag">${furnNumber.get(n)}</span>`).join(' ');
      const price = fin(i.price) && (i.price ?? 0) > 0 ? rm(i.price!) : '<span class="muted">—</span>';
      const sub = [sizeText(i), i.productId ? 'Marketplace item' : null].filter((t) => t && t !== '—');
      return `<tr><td class="tags">${tags}</td><td><div class="name">${img}<div><div class="nm">${esc(i.label)}</div>${sub.map((t) => `<div class="sub">${esc(t)}</div>`).join('')}</div></div></td><td class="num">${g.count}</td><td class="num">${price}</td></tr>`;
    })
    .join('');
  const finishRows = (groups: Group[]) =>
    groups
      .map((g) => {
        const i = g.first;
        const custom = !i.colorName || i.colorName === 'Custom';
        const hex = i.colorHex && /^#[0-9a-fA-F]{6}$/.test(i.colorHex) ? i.colorHex.toUpperCase() : '';
        return `<tr><td><div class="colour">${swatch(i.colorHex)}<span>${esc(custom ? (hex || 'Custom') : i.colorName)}</span></div></td><td>${esc(i.finishType ?? '—')}</td><td class="sz">${esc(sizeText(i))}</td><td class="num">${g.count}</td><td class="num">${g.area.toFixed(2)} m²</td></tr>`;
      })
      .join('');

  const plan = planSvg(numbered);
  const pieceCount = data.items.length;
  return `${head}
<div class="wrap">
  <header class="top">
    <img src="/admin/favicon.png" alt="">
    <div class="t"><h1>${esc(data.name)}</h1><p>Shared AR layout · ${pieceCount} piece${pieceCount === 1 ? '' : 's'}</p></div>
    <a class="btn" id="openApp" href="intellar://open/a/${esc(data.token)}">Open in app</a>
  </header>

  <div class="stats">
    <div class="stat"><b>${furniture.length}</b><span>Furniture pieces</span></div>
    <div class="stat"><b>${floorArea.toFixed(2)} m²</b><span>Floor finish</span></div>
    <div class="stat"><b>${wallArea.toFixed(2)} m²</b><span>Wall finish</span></div>
    <div class="stat"><b>${priced.length ? rm(total) : '—'}</b><span>Marketplace items total</span></div>
  </div>

  <div class="grid2">
    <section class="card"><h2>AR view</h2>
      ${data.hasPreview ? `<img class="hero" src="/a/${esc(data.token)}/preview.png" alt="AR snapshot of the layout">` : '<div class="noimg">No snapshot was saved with this layout</div>'}
    </section>
    <section class="card"><h2>Layout from above</h2>
      ${plan || '<div class="noimg">No positions recorded</div>'}
    </section>
  </div>

  ${furnRows ? `<section class="card" style="margin-top:16px"><h2>Furniture</h2><div class="scroll"><table>
    <thead><tr><th>#</th><th>Item · size (W × D × H)</th><th class="num">Qty</th><th class="num">Price</th></tr></thead>
    <tbody>${furnRows}</tbody></table></div></section>` : ''}

  ${floors.length ? `<section class="card" style="margin-top:16px"><h2>Floor finishes</h2><div class="scroll"><table>
    <thead><tr><th>Colour</th><th>Finish</th><th>Tile size</th><th class="num">Tiles</th><th class="num">Area</th></tr></thead>
    <tbody>${finishRows(floors)}</tbody></table></div></section>` : ''}

  ${walls.length ? `<section class="card" style="margin-top:16px"><h2>Wall finishes</h2><div class="scroll"><table>
    <thead><tr><th>Colour</th><th>Finish</th><th>Size (W × H)</th><th class="num">Panels</th><th class="num">Area</th></tr></thead>
    <tbody>${finishRows(walls)}</tbody></table></div></section>` : ''}

  <section class="card how"><h2>See it in AR</h2>
    <ol>
      <li>Install the Intellar app on an ARCore phone, then tap <b>Open in app</b>.</li>
      <li>In the room where it was made, the layout snaps back into its saved spot.</li>
      <li>Anywhere else, scan the floor and tap where you want the layout to appear.</li>
    </ol>
  </section>
</div>
<script>
  (function () {
    var a = document.getElementById('openApp');
    if (/Android/i.test(navigator.userAgent)) {
      a.href = 'intent://open/a/${esc(data.token)}#Intent;scheme=intellar;package=${ANDROID_PACKAGE_FOR_VIEWER};end';
    }
  })();
</script>
</body>
</html>`;
}
