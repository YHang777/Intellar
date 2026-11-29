import { jsPDF } from 'jspdf';

export type Cell = string | number | null | undefined;

const stamp = () => new Date().toISOString().slice(0, 10);

function save(blob: Blob, name: string) {
  const url = URL.createObjectURL(blob);
  const link = document.createElement('a');
  link.href = url;
  link.download = name;
  link.click();
  setTimeout(() => URL.revokeObjectURL(url), 10000);
}

export function downloadCsv(base: string, header: string[], rows: Cell[][]) {
  const escape = (v: Cell) => {
    let s = String(v ?? '');
    if (typeof v === 'string' && /^\s*[=+@-]|^[\t\r\n]/.test(s)) s = "'" + s;
    return '"' + s.replace(/"/g, '""') + '"';
  };
  const csv = [header, ...rows].map((r) => r.map(escape).join(',')).join('\r\n');
  save(new Blob(['﻿', csv], { type: 'text/csv;charset=utf-8' }), `${base}-${stamp()}.csv`);
}

const ascii = (v: Cell) =>
  String(v ?? '')
    .replace(/[–—−]/g, '-')
    .replace(/[^\x20-\x7E]/g, '');

export function downloadPdfTable(
  base: string,
  title: string,
  header: string[],
  rows: Cell[][],
  weights: number[],
  summary: string[] = []
) {
  const pdf = new jsPDF({ orientation: 'landscape', unit: 'mm', format: 'a4' });
  const left = 10;
  const width = 277;
  const total = weights.reduce((a, b) => a + b, 0);
  const widths = weights.map((w) => (w / total) * width);
  let y = 14;
  const head = () => {
    pdf.setFont('helvetica', 'bold');
    pdf.setFontSize(8);
    pdf.setFillColor(235, 239, 243);
    pdf.rect(left, y - 4, width, 6, 'F');
    let x = left;
    header.forEach((h, i) => {
      pdf.text(ascii(h), x + 1, y);
      x += widths[i];
    });
    y += 5;
    pdf.setFont('helvetica', 'normal');
  };
  pdf.setFont('helvetica', 'bold');
  pdf.setFontSize(14);
  pdf.text(ascii(title), left, y);
  y += 6;
  pdf.setFont('helvetica', 'normal');
  pdf.setFontSize(9);
  pdf.text(`Intellar - exported ${new Date().toLocaleString()} - ${rows.length} record(s)`, left, y);
  y += 5;
  for (const line of summary) {
    pdf.text(ascii(line), left, y);
    y += 5;
  }
  y += 3;
  head();
  pdf.setFontSize(7.5);
  for (const row of rows) {
    const cells = row.map((c, i) => pdf.splitTextToSize(ascii(c), widths[i] - 2) as string[]);
    const h = Math.max(...cells.map((c) => c.length)) * 3.4 + 1.6;
    if (y + h > 200) {
      pdf.addPage();
      y = 14;
      head();
      pdf.setFontSize(7.5);
    }
    let x = left;
    cells.forEach((c, i) => {
      pdf.text(c, x + 1, y);
      x += widths[i];
    });
    y += h;
    pdf.setDrawColor(225, 229, 234);
    pdf.line(left, y - 3, left + width, y - 3);
  }
  pdf.save(`${base}-${stamp()}.pdf`);
}
