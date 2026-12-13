import { HOTEL_NAME, HOTEL_LOCATION, HOTEL_LOGO } from '../lib/hotelBrand';

// Print and PDF for the accounting pages. Both read what is on screen (KPI tiles, statements, trial balance, tables), so every
// tab can be exported without its own export code. Interactive columns (buttons, empty headings) are left out.
const text = (el) => (el?.textContent || '').replace(/\s+/g, ' ').trim();

export function collectBlocks(root) {
  const blocks = [];
  if (!root) return blocks;
  root.querySelectorAll('.am-kpis, .am-stmt, .am-grid').forEach((el) => {
    if (el.classList.contains('am-kpis')) {
      blocks.push({ type: 'kpis', items: [...el.querySelectorAll('.am-kpi')].map((k) => ({ label: text(k.querySelector('.am-kpi-label')), value: text(k.querySelector('.am-kpi-value')), note: text(k.querySelector('.am-kpi-note')) })) });
    } else if (el.classList.contains('am-tb')) {
      const rows = [];
      el.querySelectorAll('.am-stmt-h, .am-tb-row:not(.is-colhead), .am-tb-grand').forEach((r) => {
        if (r.classList.contains('am-stmt-h')) rows.push({ cells: [text(r), '', ''], style: 'heading' });
        else {
          const c = [...r.children].map(text);
          rows.push({ cells: c, style: r.classList.contains('am-tb-grand') ? 'grand' : r.classList.contains('is-total') ? 'total' : '' });
        }
      });
      blocks.push({ type: 'table', title: text(el.querySelector('.am-stmt-head h3')), caption: text(el.querySelector('.am-stmt-head span')), head: ['Account', 'Debit', 'Credit'], rows, numeric: [1, 2] });
    } else if (el.classList.contains('am-stmt')) {
      const rows = [];
      el.querySelectorAll('.am-stmt-h, .am-stmt-row, .am-stmt-grand').forEach((r) => {
        if (r.classList.contains('am-stmt-h')) rows.push({ cells: [text(r), ''], style: 'heading' });
        else {
          const c = [...r.children].map(text);
          rows.push({ cells: c, style: r.classList.contains('am-stmt-grand') ? 'grand' : r.classList.contains('is-total') ? 'total' : r.classList.contains('is-sub') ? 'sub' : '' });
        }
      });
      blocks.push({ type: 'table', title: text(el.querySelector('.am-stmt-head h3')), caption: text(el.querySelector('.am-stmt-head span')), head: ['', 'Amount'], rows, numeric: [1] });
    } else {
      const heads = [...el.querySelectorAll('thead th')].map(text);
      const keep = heads.map((h, i) => (h ? i : -1)).filter((i) => i >= 0);
      const rows = [...el.querySelectorAll('tbody tr')].filter((tr) => !tr.querySelector('.am-grid-empty'))
        .map((tr) => ({ cells: keep.map((i) => text(tr.children[i])), style: tr.classList.contains('is-total') ? 'total' : '' }));
      blocks.push({ type: 'table', title: '', head: keep.map((i) => heads[i]), rows, numeric: keep.map((i, k) => (el.querySelector(`thead th:nth-child(${i + 1})`)?.classList.contains('num') ? k : -1)).filter((k) => k >= 0) });
    }
  });
  return blocks;
}

const esc = (v) => String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const stamp = () => new Date().toLocaleString('en-GB');

export function printHtml({ title, subtitle, blocks }) {
  const body = blocks.map((b) => {
    if (b.type === 'kpis') return `<div class="kpis">${b.items.map((k) => `<div><span>${esc(k.label)}</span><b>${esc(k.value)}</b><i>${esc(k.note)}</i></div>`).join('')}</div>`;
    const num = new Set(b.numeric);
    return `${b.title ? `<h3>${esc(b.title)}${b.caption ? `<small>${esc(b.caption)}</small>` : ''}</h3>` : ''}<table><thead><tr>${b.head.map((h, i) => `<th class="${num.has(i) ? 'n' : ''}">${esc(h)}</th>`).join('')}</tr></thead><tbody>`
      + b.rows.map((r) => `<tr class="${r.style}">${r.cells.map((c, i) => `<td class="${num.has(i) ? 'n' : ''}">${esc(c)}</td>`).join('')}</tr>`).join('') + '</tbody></table>';
  }).join('');
  return `<!doctype html><html><head><meta charset="utf-8"><title>${esc(title)}</title><style>
@page{size:A4;margin:14mm 12mm}
*{box-sizing:border-box}body{font:12px Arial,Helvetica,sans-serif;color:#111;margin:0}
.head{display:flex;justify-content:space-between;align-items:center;border-bottom:2px solid #FA243C;padding-bottom:8px;margin-bottom:12px}
.head img{height:48px}.head h1{margin:0;font-size:20px}.head p{margin:2px 0 0;color:#555}
.kpis{display:flex;gap:10px;margin:8px 0 12px}.kpis div{flex:1;border:1px solid #ddd;border-radius:8px;padding:8px 10px}
.kpis span{display:block;font-size:10px;text-transform:uppercase;letter-spacing:.05em;color:#666}.kpis b{display:block;font-size:17px;margin-top:2px}.kpis i{font-size:10px;color:#666;font-style:normal}
h3{margin:14px 0 4px;font-size:14px;display:flex;justify-content:space-between;align-items:baseline}h3 small{font-weight:400;color:#666;font-size:11px}
table{width:100%;border-collapse:collapse;margin-bottom:10px;page-break-inside:auto}tr{page-break-inside:avoid}
th{font-size:10px;text-transform:uppercase;letter-spacing:.05em;color:#555;text-align:left;border-bottom:1px solid #999;padding:5px 6px}
td{padding:4px 6px;border-bottom:1px solid #eee}.n{text-align:right;font-variant-numeric:tabular-nums;white-space:nowrap}
tr.heading td{font-size:10px;text-transform:uppercase;letter-spacing:.06em;color:#555;font-weight:700;border-bottom:0;padding-top:10px}
tr.total td{font-weight:700;border-top:1px solid #333}tr.sub td{font-weight:700;color:#FA243C}tr.grand td{font-weight:700;font-size:13px;background:#f2f2f2;border-top:2px solid #111}
.foot{margin-top:14px;color:#888;font-size:10px}
</style></head><body>
<div class="head"><div><h1>${esc(HOTEL_NAME)}</h1><p>${esc(HOTEL_LOCATION)}${HOTEL_LOCATION ? ' · ' : ''}${esc(title)}${subtitle ? ` · ${esc(subtitle)}` : ''}</p></div><img src="${window.location.origin}${HOTEL_LOGO}" alt=""></div>
${body}<div class="foot">Generated ${esc(stamp())}</div>
<script>window.onload=function(){setTimeout(function(){window.print()},300)}</script></body></html>`;
}

export function printBlocks(opts) {
  const win = window.open('', '_blank', 'width=900,height=1000');
  if (!win) return false;
  win.document.write(printHtml(opts));
  win.document.close();
  return true;
}

const loadLogo = async () => {
  try {
    const blob = await (await fetch(HOTEL_LOGO)).blob();
    return await new Promise((resolve, reject) => { const r = new FileReader(); r.onload = () => resolve(r.result); r.onerror = reject; r.readAsDataURL(blob); });
  } catch { return null; }
};
// The PDF's built-in font has no cedi sign, so amounts are written as GHS in the PDF.
const pdfText = (v) => String(v ?? '').replace(/GH₵/g, 'GHS ');

export async function downloadPdf({ title, subtitle, blocks, filename }) {
  const [{ jsPDF }, { default: autoTable }] = await Promise.all([import('jspdf'), import('jspdf-autotable')]);
  const wide = blocks.some((b) => b.type === 'table' && b.head.length > 6);
  const doc = new jsPDF({ orientation: wide ? 'landscape' : 'portrait', unit: 'pt', format: 'a4' });
  const W = doc.internal.pageSize.getWidth();
  const M = 36;
  const logo = await loadLogo();
  const header = () => {
    doc.setFont('helvetica', 'bold'); doc.setFontSize(16); doc.setTextColor(17);
    doc.text(HOTEL_NAME, M, 42);
    doc.setFont('helvetica', 'normal'); doc.setFontSize(10); doc.setTextColor(90);
    doc.text(pdfText([HOTEL_LOCATION, title, subtitle].filter(Boolean).join(' · ')), M, 58);
    if (logo) { try { doc.addImage(logo, 'JPEG', W - M - 44, 22, 44, 44); } catch { /* logo is optional */ } }
    doc.setDrawColor(250, 36, 60); doc.setLineWidth(1.5); doc.line(M, 72, W - M, 72);
  };
  header();
  let y = 88;
  blocks.forEach((b) => {
    if (b.type === 'kpis') {
      const w = (W - 2 * M - (b.items.length - 1) * 8) / Math.max(b.items.length, 1);
      b.items.forEach((k, i) => {
        const x = M + i * (w + 8);
        doc.setDrawColor(210); doc.setLineWidth(0.5); doc.roundedRect(x, y, w, 46, 5, 5);
        doc.setFontSize(7.5); doc.setTextColor(110); doc.text(pdfText(k.label).toUpperCase(), x + 8, y + 13);
        doc.setFontSize(13); doc.setFont('helvetica', 'bold'); doc.setTextColor(17); doc.text(pdfText(k.value), x + 8, y + 29);
        doc.setFont('helvetica', 'normal'); doc.setFontSize(7.5); doc.setTextColor(110); if (k.note) doc.text(pdfText(k.note), x + 8, y + 40);
      });
      y += 58;
      return;
    }
    if (b.title) {
      doc.setFont('helvetica', 'bold'); doc.setFontSize(12); doc.setTextColor(17); doc.text(pdfText(b.title), M, y + 4);
      if (b.caption) { doc.setFont('helvetica', 'normal'); doc.setFontSize(9); doc.setTextColor(110); doc.text(pdfText(b.caption), W - M, y + 4, { align: 'right' }); }
      y += 12;
    }
    const columnStyles = Object.fromEntries((b.numeric || []).map((i) => [i, { halign: 'right' }]));
    autoTable(doc, {
      startY: y, margin: { left: M, right: M, top: 84 },
      head: [b.head.map(pdfText)], body: b.rows.map((r) => r.cells.map(pdfText)),
      theme: 'plain', styles: { fontSize: 8.5, cellPadding: { top: 3, bottom: 3, left: 4, right: 4 }, textColor: 20, lineColor: [235, 235, 235], lineWidth: { bottom: 0.4 } },
      headStyles: { fontSize: 7.5, textColor: 100, fontStyle: 'bold', lineColor: [150, 150, 150], lineWidth: { bottom: 0.8 } },
      columnStyles,
      didParseCell: (d) => {
        if (d.section === 'head' && (b.numeric || []).includes(d.column.index)) d.cell.styles.halign = 'right';
        if (d.section !== 'body') return;
        const style = b.rows[d.row.index]?.style;
        if (style === 'heading') { d.cell.styles.fontStyle = 'bold'; d.cell.styles.fontSize = 7.5; d.cell.styles.textColor = 100; d.cell.styles.lineWidth = 0; }
        if (style === 'total') { d.cell.styles.fontStyle = 'bold'; }
        if (style === 'sub') { d.cell.styles.fontStyle = 'bold'; d.cell.styles.textColor = [250, 36, 60]; }
        if (style === 'grand') { d.cell.styles.fontStyle = 'bold'; d.cell.styles.fillColor = [242, 242, 242]; d.cell.styles.fontSize = 10; }
      },
      didDrawPage: (d) => { if (d.pageNumber > 1) header(); },
    });
    y = doc.lastAutoTable.finalY + 18;
  });
  const pages = doc.getNumberOfPages();
  for (let i = 1; i <= pages; i += 1) {
    doc.setPage(i); doc.setFont('helvetica', 'normal'); doc.setFontSize(8); doc.setTextColor(130);
    const H = doc.internal.pageSize.getHeight();
    doc.text(`Generated ${stamp()}`, M, H - 20);
    doc.text(`Page ${i} of ${pages}`, W - M, H - 20, { align: 'right' });
  }
  doc.save(filename || `${title.replace(/[^\w]+/g, '-').toLowerCase()}.pdf`);
}

// Excel-friendly CSV (UTF-8 with BOM). Money cells become plain numbers so Excel can add them up.
const csvCell = (v) => { const t = String(v ?? ''); return /[",\n]/.test(t) ? `"${t.replace(/"/g, '""')}"` : t; };
const plainNumber = (v) => {
  const t = String(v ?? '').trim();
  if (!/^[-(]?\s*(GH₵|₵)?\s*[\d,]+(\.\d+)?\s*\)?%?$/.test(t)) return t;
  const neg = /^[-(]/.test(t);
  const n = t.replace(/[^\d.]/g, '');
  return n ? `${neg ? '-' : ''}${n}` : t;
};
export function downloadCsv({ title, subtitle, blocks, filename }) {
  const lines = [[HOTEL_NAME], [`${HOTEL_LOCATION} - ${title}${subtitle ? ` (${subtitle})` : ''}`], [`Generated ${stamp()}`], []];
  blocks.forEach((b) => {
    if (b.type === 'kpis') {
      b.items.forEach((k) => lines.push([k.label, plainNumber(k.value), k.note]));
    } else {
      if (b.title) lines.push([b.title, b.caption || '']);
      if (b.head?.some(Boolean)) lines.push(b.head);
      b.rows.forEach((r) => lines.push(r.cells.map((c, i) => (b.numeric?.includes(i) ? plainNumber(c) : c))));
    }
    lines.push([]);
  });
  const csv = '\uFEFF' + lines.map((l) => l.map(csvCell).join(',')).join('\r\n');
  const url = URL.createObjectURL(new Blob([csv], { type: 'text/csv;charset=utf-8' }));
  const a = document.createElement('a');
  a.href = url;
  a.download = filename || `${String(title).toLowerCase().replace(/[^a-z0-9]+/g, '-')}.csv`;
  document.body.appendChild(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}
