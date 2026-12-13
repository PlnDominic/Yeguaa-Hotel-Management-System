import { format } from 'date-fns';
import autoTable from 'jspdf-autotable';
import { HOTEL_NAME, HOTEL_LOCATION, addReportLogo } from '../lib/hotelBrand';

// Board-level report: drawing helpers, the data the report needs, and every section.
// Pages are white with a red rule, light KPI tiles and plain tables, like the rest of the app.

export const C = { primary: [250, 36, 60], dark: [29, 29, 31], grey: [110, 110, 115], line: [226, 226, 230], light: [245, 245, 247], good: [30, 150, 70] };
export const GHS = (v) => `GHS ${Number(v || 0).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
const num = (v) => Number(v) || 0;
const sum = (rows, f) => rows.reduce((t, r) => t + num(f(r)), 0);
const pct = (a, b) => (b > 0 ? `${((a / b) * 100).toFixed(1)}%` : '-');
const count = (n) => Number(n || 0).toLocaleString();
const plural = (n, one, many) => `${count(n)} ${Number(n) === 1 ? one : many}`;
const by = (rows, key) => rows.reduce((o, r) => { const k = key(r) || 'Unspecified'; (o[k] = o[k] || []).push(r); return o; }, {});
const inHouse = (r) => /^checked[\s_-]?in$/i.test(r.status || '');
const is = (v, w) => new RegExp(`^${w}$`, 'i').test(v || '');
const accountTypes = [['asset', 'Assets'], ['liability', 'Liabilities'], ['equity', 'Equity'], ['revenue', 'Revenue'], ['cogs', 'Cost of sales'], ['expense', 'Expenses']];

// Draw wrapped lines justified to `width` (the last line stays left-aligned, as in a printed paragraph).
const justified = (doc, lines, x, y, width) => {
  const lineH = doc.getLineHeight() / doc.internal.scaleFactor;
  lines.forEach((ln, i) => {
    const last = i === lines.length - 1;
    if (last || !/\s/.test(ln.trim())) doc.text(ln, x, y + i * lineH);
    else doc.text(ln.trim(), x, y + i * lineH, { align: 'justify', maxWidth: width });
  });
};

// ---------- drawing helpers ----------
export const sectionHead = (doc, margin, no, title) => {
  const w = doc.internal.pageSize.width;
  doc.setFont('helvetica', 'normal'); doc.setFontSize(9); doc.setTextColor(...C.grey);
  doc.text(`${HOTEL_NAME.toUpperCase()}  |  SECTION ${no}`, margin, margin);
  doc.setFont('helvetica', 'bold'); doc.setFontSize(22); doc.setTextColor(...C.dark);
  doc.text(title, margin, margin + 11);
  doc.setDrawColor(...C.primary); doc.setLineWidth(0.8);
  doc.line(margin, margin + 16, w - margin, margin + 16);
  return margin + 26;
};

// Start a new page when fewer than `need` mm remain.
const room = (doc, margin, y, need) => {
  if (y > doc.internal.pageSize.height - 22 - need) { doc.addPage(); return margin; }
  return y;
};

export const kpiTiles = (doc, margin, y, items) => {
  y = room(doc, margin, y, 34);
  const w = doc.internal.pageSize.width;
  const gap = 4;
  const tw = (w - margin * 2 - gap * (items.length - 1)) / items.length;
  items.forEach(([label, value, tone], i) => {
    const x = margin + i * (tw + gap);
    doc.setFillColor(...C.light); doc.roundedRect(x, y, tw, 24, 3, 3, 'F');
    doc.setFont('helvetica', 'normal'); doc.setFontSize(7.5); doc.setTextColor(...C.grey);
    doc.text(String(label).toUpperCase(), x + 4, y + 8, { maxWidth: tw - 8 });
    doc.setFont('helvetica', 'bold'); doc.setFontSize(String(value).length > 12 ? 11 : 14);
    doc.setTextColor(...(tone === 'bad' ? C.primary : tone === 'good' ? C.good : C.dark));
    doc.text(String(value), x + 4, y + 18, { maxWidth: tw - 8 });
  });
  return y + 34;
};

export const heading = (doc, margin, y, text) => {
  y = room(doc, margin, y, 30);
  doc.setFont('helvetica', 'bold'); doc.setFontSize(12); doc.setTextColor(...C.dark);
  doc.text(text, margin, y);
  return y + 4;
};

// Plain table. `bold` is a set of row indexes (or 'last') to emphasise, `numeric` columns are right-aligned (all but the first by default).
export const plainTable = (doc, margin, y, head, body, opts = {}) => {
  const { bold = [], numeric, compact: tight } = opts;
  const rightCols = numeric || head.map((_, i) => i).filter((i) => i > 0);
  const boldRows = bold === 'last' ? [body.length - 1] : bold;
  if (!body.length) body = [[...head.map((_, i) => (i === 0 ? 'Nothing recorded in this period.' : ''))]];
  autoTable(doc, {
    startY: y, head: [head], body, theme: 'plain',
    styles: { fontSize: tight ? 9 : 9.5, cellPadding: tight ? { top: 1.3, bottom: 1.3, left: 2, right: 2 } : { top: 2, bottom: 2, left: 2, right: 2 }, textColor: C.dark, lineColor: C.line, lineWidth: { bottom: 0.2 } },
    headStyles: { fontSize: 8, fontStyle: 'bold', textColor: C.grey, lineWidth: { bottom: 0.5 }, lineColor: C.dark },
    columnStyles: rightCols.reduce((o, i) => ({ ...o, [i]: { halign: 'right' } }), {}),
    didParseCell: (d) => {
      if (d.section === 'head' && rightCols.includes(d.column.index)) d.cell.styles.halign = 'right';
      if (d.section === 'body' && boldRows.includes(d.row.index)) { d.cell.styles.fontStyle = 'bold'; d.cell.styles.fillColor = C.light; }
    },
    margin: { left: margin, right: margin, bottom: 22 }
  });
  return doc.lastAutoTable.finalY + 9;
};

export const bullets = (doc, margin, y, items) => {
  doc.setFont('helvetica', 'normal'); doc.setFontSize(10.5); doc.setTextColor(...C.dark);
  items.forEach((t) => {
    y = room(doc, margin, y, 14);
    const lines = doc.splitTextToSize(t, doc.internal.pageSize.width - margin * 2 - 8);
    doc.setFillColor(...C.primary); doc.circle(margin + 1.5, y - 1.2, 0.9, 'F');
    justified(doc, lines, margin + 6, y, doc.internal.pageSize.width - margin * 2 - 8);
    y += lines.length * 5.5 + 2;
  });
  return y + 4;
};

export const paragraph = (doc, margin, y, text) => {
  doc.setFont('helvetica', 'normal'); doc.setFontSize(10.5); doc.setTextColor(...C.dark);
  const lines = doc.splitTextToSize(text, doc.internal.pageSize.width - margin * 2);
  y = room(doc, margin, y, lines.length * 5.5 + 4);
  justified(doc, lines, margin, y, doc.internal.pageSize.width - margin * 2);
  return y + lines.length * 5.5 + 3;
};

export const coverPage = (doc, logo, periodText, preparedBy, opts = {}) => {
  const { titles = ['Board of Directors', 'Executive Report'], note = 'CONFIDENTIAL - FOR BOARD MEMBERS ONLY' } = opts;
  const w = doc.internal.pageSize.width; const h = doc.internal.pageSize.height;
  doc.setFillColor(...C.primary); doc.rect(0, 0, w, 6, 'F');
  if (logo) { try { addReportLogo(doc, logo, w / 2 - 60, 40, 120, 48); } catch (e) { /* logo is optional */ } }
  doc.setTextColor(...C.dark); doc.setFont('helvetica', 'bold'); doc.setFontSize(30);
  doc.text(titles[0], w / 2, 130, { align: 'center' });
  doc.text(titles[1], w / 2, 144, { align: 'center' });
  doc.setDrawColor(...C.primary); doc.setLineWidth(1.2); doc.line(w / 2 - 18, 154, w / 2 + 18, 154);
  doc.setFont('helvetica', 'normal'); doc.setFontSize(13); doc.setTextColor(...C.grey);
  doc.text(HOTEL_NAME, w / 2, 168, { align: 'center' });
  doc.text(HOTEL_LOCATION, w / 2, 176, { align: 'center' });
  doc.setFontSize(12); doc.setTextColor(...C.dark);
  doc.text(periodText, w / 2, 198, { align: 'center' });
  doc.setFontSize(11); doc.setTextColor(...C.grey);
  doc.text(`Prepared by ${preparedBy}  -  ${format(new Date(), 'd MMMM yyyy, HH:mm')}`, w / 2, 207, { align: 'center' });
  doc.setFontSize(9);
  doc.text(note, w / 2, h - 24, { align: 'center' });
};

export const addFooters = (doc, label = 'Board Report', dateText = null) => {
  const total = doc.internal.getNumberOfPages();
  const w = doc.internal.pageSize.width; const h = doc.internal.pageSize.height;
  for (let i = 2; i <= total; i += 1) {
    doc.setPage(i);
    doc.setDrawColor(...C.line); doc.setLineWidth(0.3); doc.line(20, h - 16, w - 20, h - 16);
    doc.setTextColor(...C.grey); doc.setFontSize(8.5); doc.setFont('helvetica', 'normal');
    doc.text(`${HOTEL_NAME} - ${label}`, 20, h - 9);
    doc.text(dateText || format(new Date(), 'MMMM yyyy'), w / 2, h - 9, { align: 'center' });
    doc.text(`Page ${i - 1} of ${total - 1}`, w - 20, h - 9, { align: 'right' });
  }
};

// ---------- data ----------
const rows = async (q) => { try { const { data, error } = await q; return error ? [] : (data || []); } catch (e) { return []; } };
const one = async (q) => { try { const { data, error } = await q; return error ? null : data; } catch (e) { return null; } };

/** Everything the report reads, fetched live when the report is generated. Each source is optional: a table the user cannot read is left empty. */
export async function fetchBoardData(supabase, startDate, endDate) {
  const from = format(startDate, 'yyyy-MM-dd'); const to = format(endDate, 'yyyy-MM-dd');
  const a = startDate.toISOString(); const b = endDate.toISOString();
  const range = (t) => supabase.from(t).select('*').gte('created_at', a).lte('created_at', b);
  const [ledger, overShort, tb, bs, periods, rooms, reservations, guests, invoices, invoiceItems, tasks, services, orders, orderItems, inventory, inventoryTx,
    staff, schedules, pool, supermarket, tickets, housekeeping, supplierInvoices, payrollRuns, leaves, expenses, flags, deptStock, accounts, bankAccounts,
    approvals, cashUpVoids, paymentDeletions, budgets] = await Promise.all([
    one(supabase.rpc('revenue_report', { p_from: from, p_to: to })),
    one(supabase.rpc('over_short_report', { p_from: from, p_to: to })),
    rows(supabase.rpc('gl_trial_balance', { p_from: from, p_to: to })),
    rows(supabase.rpc('gl_balances_as_of', { p_to: to })),
    rows(supabase.from('gl_periods').select('*').order('month', { ascending: false }).limit(12)),
    rows(supabase.from('rooms').select('*')),
    rows(range('reservations')),
    rows(range('guests')),
    rows(range('invoices')),
    rows(range('invoice_items')),
    rows(range('tasks')),
    rows(range('service_requests')),
    rows(range('restaurant_orders')),
    rows(supabase.from('restaurant_order_items').select('quantity, total_price, status, created_at, restaurant_menu_items(name)').gte('created_at', a).lte('created_at', b)),
    rows(supabase.from('inventory_items').select('*')).then((r) => r.filter((i) => i.is_active !== false)),
    rows(range('inventory_transactions')),
    rows(supabase.from('staff').select('*')),
    rows(supabase.from('staff_schedules').select('*').gte('shift_date', from).lte('shift_date', to)),
    rows(range('pool_visits')),
    rows(range('supermarket_sales')),
    rows(supabase.from('maintenance_tickets').select('*')),
    rows(range('housekeeping_log')),
    rows(supabase.from('supplier_invoices').select('*')),
    rows(supabase.from('payroll_runs').select('*').order('month', { ascending: false }).limit(6)),
    rows(supabase.from('staff_leaves').select('*').gte('start_date', from).lte('start_date', to)),
    rows(supabase.from('expenses').select('*').gte('expense_date', from).lte('expense_date', to)),
    rows(supabase.from('red_flags').select('*')),
    rows(supabase.from('department_stock').select('*')),
    rows(supabase.from('gl_accounts').select('id, code, name, type')),
    rows(supabase.from('bank_accounts').select('*')),
    rows(supabase.from('approval_requests').select('*').gte('requested_at', a).lte('requested_at', b)),
    rows(supabase.from('cash_up_voids').select('*').gte('created_at', a).lte('created_at', b)),
    rows(supabase.from('payment_deletions').select('*').gte('created_at', a).lte('created_at', b)),
    rows(supabase.from('expense_budgets').select('*').gte('month', `${to.slice(0, 7)}-01`).lte('month', to))
  ]);
  return { from, to, ledger, overShort, tb, bs, periods, rooms, reservations, guests, invoices, invoiceItems, tasks, services, orders, orderItems, inventory, inventoryTx,
    staff, schedules, pool, supermarket, tickets, housekeeping, supplierInvoices, payrollRuns, leaves, expenses, flags, deptStock, accounts, bankAccounts, approvals, cashUpVoids, paymentDeletions, budgets };
}

// ---------- charts (drawn natively, no images) ----------
const PALETTE = [[250, 36, 60], [29, 29, 31], [255, 159, 10], [52, 199, 89], [10, 132, 255], [175, 82, 222], [142, 142, 147], [90, 200, 250]];
const short = (t, n) => { const x = String(t ?? ''); return x.length > n ? `${x.slice(0, n - 1)}...` : x; };
const compact = (v) => { const n = Math.abs(v); const sign = v < 0 ? '-' : ''; if (n >= 1e6) return `${sign}${(n / 1e6).toFixed(1)}m`; if (n >= 1e3) return `${sign}${(n / 1e3).toFixed(n >= 1e4 ? 0 : 1)}k`; return `${sign}${Math.round(n)}`; };

const chartTitle = (doc, x, y, title) => {
  doc.setFont('helvetica', 'bold'); doc.setFontSize(10); doc.setTextColor(...C.dark);
  doc.text(title, x, y);
};
const empty = (doc, x, y, w, h) => {
  doc.setFillColor(...C.light); doc.roundedRect(x, y, w, h, 3, 3, 'F');
  doc.setFont('helvetica', 'normal'); doc.setFontSize(9); doc.setTextColor(...C.grey);
  doc.text('No data for this period', x + w / 2, y + h / 2, { align: 'center' });
};

/** Vertical bar chart. items: [{ label, value, color? }]. Negative values hang below the axis in red. */
export const barChart = (doc, x, y, w, h, title, items, fmt = compact) => {
  chartTitle(doc, x, y, title);
  const top = y + 6; const ch = h - 6 - 12; // room for labels
  const data = items.filter((i) => i && Number.isFinite(i.value));
  if (!data.length || data.every((i) => !i.value)) return empty(doc, x, top, w, h - 6);
  const max = Math.max(...data.map((i) => i.value), 0); const min = Math.min(...data.map((i) => i.value), 0);
  const span = (max - min) || 1; const zero = top + (max / span) * ch;
  doc.setDrawColor(...C.line); doc.setLineWidth(0.2);
  [0, 0.5, 1].forEach((f) => doc.line(x, top + f * ch, x + w, top + f * ch));
  const bw = Math.min(14, (w / data.length) * 0.6); const step = w / data.length;
  data.forEach((it, i) => {
    const bx = x + step * i + (step - bw) / 2;
    const bh = (Math.abs(it.value) / span) * ch;
    doc.setFillColor(...(it.value < 0 ? C.primary : it.color || PALETTE[i % PALETTE.length]));
    if (it.value >= 0) doc.roundedRect(bx, zero - bh, bw, Math.max(bh, 0.4), 0.8, 0.8, 'F'); else doc.roundedRect(bx, zero, bw, Math.max(bh, 0.4), 0.8, 0.8, 'F');
    doc.setFont('helvetica', 'bold'); doc.setFontSize(7); doc.setTextColor(...C.dark);
    doc.text(fmt(it.value), bx + bw / 2, it.value >= 0 ? zero - bh - 1.2 : zero + bh + 3, { align: 'center' });
    doc.setFont('helvetica', 'normal'); doc.setFontSize(7); doc.setTextColor(...C.grey);
    doc.text(short(it.label, Math.max(7, Math.floor(step / 1.35))), bx + bw / 2, top + ch + 5, { align: 'center' });
  });
  return null;
};

/** Horizontal bars: good for long labels such as item names. */
export const hBarChart = (doc, x, y, w, h, title, items, fmt = compact) => {
  chartTitle(doc, x, y, title);
  const data = items.filter((i) => i.value > 0).slice(0, 8);
  if (!data.length) return empty(doc, x, y + 6, w, h - 6);
  const max = Math.max(...data.map((i) => i.value)); const rowH = Math.min(8, (h - 8) / data.length); const lab = w * 0.38;
  data.forEach((it, i) => {
    const ry = y + 8 + i * rowH;
    doc.setFont('helvetica', 'normal'); doc.setFontSize(7.5); doc.setTextColor(...C.dark);
    doc.text(short(it.label, 22), x, ry + rowH * 0.6);
    const bw = ((w - lab - 18) * it.value) / max;
    doc.setFillColor(...PALETTE[i % PALETTE.length]); doc.roundedRect(x + lab, ry + 0.8, Math.max(bw, 0.6), rowH * 0.6, 0.8, 0.8, 'F');
    doc.setFont('helvetica', 'bold'); doc.setFontSize(7); doc.text(fmt(it.value), x + lab + bw + 1.5, ry + rowH * 0.6);
  });
  return null;
};

/** Pie chart with a legend. slices: [{ label, value }]. */
export const pieChart = (doc, x, y, w, h, title, slices, fmt = compact) => {
  chartTitle(doc, x, y, title);
  const data = slices.filter((s) => s.value > 0);
  const total = data.reduce((t, s) => t + s.value, 0);
  if (!total) return empty(doc, x, y + 6, w, h - 6);
  const r = Math.min(h - 10, w * 0.4) / 2; const cx = x + r + 1; const cy = y + 8 + r;
  let a0 = -Math.PI / 2;
  if (data.length === 1) { doc.setFillColor(...(data[0].color || PALETTE[0])); doc.circle(cx, cy, r, 'F'); }
  else data.forEach((s, i) => {
    const sweep = (s.value / total) * Math.PI * 2;
    const steps = Math.max(2, Math.ceil(sweep / 0.12));
    const pts = [[cx, cy]];
    for (let k = 0; k <= steps; k += 1) pts.push([cx + r * Math.cos(a0 + (sweep * k) / steps), cy + r * Math.sin(a0 + (sweep * k) / steps)]);
    const rel = pts.slice(1).map((p, k) => [p[0] - pts[k][0], p[1] - pts[k][1]]);
    doc.setFillColor(...(s.color || PALETTE[i % PALETTE.length])); doc.setDrawColor(255, 255, 255); doc.setLineWidth(0.4);
    doc.lines(rel, pts[0][0], pts[0][1], [1, 1], 'FD', true);
    a0 += sweep;
  });
  const lx = cx + r + 6;
  data.slice(0, 8).forEach((s, i) => {
    const ly = y + 11 + i * 6.2;
    doc.setFillColor(...(s.color || PALETTE[i % PALETTE.length])); doc.roundedRect(lx, ly - 2.6, 3, 3, 0.6, 0.6, 'F');
    doc.setFont('helvetica', 'normal'); doc.setFontSize(7.5); doc.setTextColor(...C.dark);
    doc.text(`${short(s.label, x + w - lx > 52 ? 12 : 20)}  ${((s.value / total) * 100).toFixed(0)}%`, lx + 5, ly);
    if (x + w - lx > 52) { doc.setTextColor(...C.grey); doc.text(fmt(s.value), x + w, ly, { align: 'right' }); }
  });
  return null;
};

/** Line chart. series: [{ name, values, color }], labels: x labels (first, middle and last are drawn). */
export const lineChart = (doc, x, y, w, h, title, labels, series, fmt = compact) => {
  chartTitle(doc, x, y, title);
  const top = y + 6; const ch = h - 6 - 10;
  const all = series.flatMap((s) => s.values);
  if (!labels.length || !all.some((v) => v)) return empty(doc, x, top, w, h - 6);
  const rawMax = Math.max(...all, 1); const integerAxis = rawMax <= 4 && all.every((v) => Number.isInteger(v));
  const max = integerAxis ? Math.ceil(rawMax) : rawMax; const left = 12; const pw = w - left;
  doc.setDrawColor(...C.line); doc.setLineWidth(0.2); doc.setFont('helvetica', 'normal'); doc.setFontSize(6.5); doc.setTextColor(...C.grey);
  (integerAxis ? Array.from({ length: max + 1 }, (_, k) => k / max) : [0, 0.5, 1]).forEach((f) => { const gy = top + ch - f * ch; doc.line(x + left, gy, x + w, gy); doc.text(fmt(max * f), x + left - 1.5, gy + 1, { align: 'right' }); });
  const px = (i) => x + left + (labels.length === 1 ? pw / 2 : (pw * i) / (labels.length - 1));
  const py = (v) => top + ch - (v / max) * ch;
  series.forEach((s, si) => {
    const col = s.color || PALETTE[si % PALETTE.length];
    doc.setDrawColor(...col); doc.setLineWidth(0.7);
    for (let i = 1; i < s.values.length; i += 1) doc.line(px(i - 1), py(s.values[i - 1]), px(i), py(s.values[i]));
    if (s.values.length <= 31) { doc.setFillColor(...col); s.values.forEach((v, i) => doc.circle(px(i), py(v), s.values.length === 1 ? 1.4 : 0.7, 'F')); }
  });
  [...new Set([0, Math.floor((labels.length - 1) / 2), labels.length - 1])].forEach((i, k, arr) => { doc.setFontSize(6.5); doc.setTextColor(...C.grey); doc.text(String(labels[i]), px(i), top + ch + 5, { align: arr.length > 1 && k === 0 ? 'left' : arr.length > 1 && k === arr.length - 1 ? 'right' : 'center' }); });
  if (series.length > 1) series.forEach((s, si) => { const lx = x + left + si * 34; doc.setFillColor(...(s.color || PALETTE[si % PALETTE.length])); doc.rect(lx, top + ch + 7, 3, 1.6, 'F'); doc.setTextColor(...C.dark); doc.text(s.name, lx + 4.5, top + ch + 8.4); });
  return null;
};

const CH = 62; // chart block height
/** Draw one or two charts side by side. Each entry is (x, y, w, h) => void. */
export const chartRow = (doc, margin, y, ...fns) => {
  y = room(doc, margin, y, CH + 8);
  const total = doc.internal.pageSize.width - margin * 2; const gap = 8;
  const w = (total - gap * (fns.length - 1)) / fns.length;
  fns.forEach((fn, i) => fn(margin + i * (w + gap), y, w, CH));
  return y + CH + 8;
};

// ---------- data helpers ----------
const days = (from, to) => { const out = []; const d = new Date(`${from}T00:00:00`); const e = new Date(`${to}T00:00:00`); while (d <= e && out.length < 400) { out.push(format(d, 'yyyy-MM-dd')); d.setDate(d.getDate() + 1); } return out; };
const dailyTotals = (rows, field, valueOf, dayList) => { const m = Object.fromEntries(dayList.map((k) => [k, 0])); rows.forEach((r) => { const k = String(r[field] || '').slice(0, 10); if (k in m) m[k] += num(valueOf(r)); }); return dayList.map((k) => m[k]); };
const rank = (obj, f = (v) => v.length) => Object.entries(obj).map(([label, v]) => ({ label, value: f(v) })).sort((a, b) => b.value - a.value);

// ---------- sections ----------
const trialByType = (tb) => accountTypes.map(([type, label]) => {
  const list = (tb || []).filter((r) => r.type === type && (num(r.debit) || num(r.credit)));
  const side = type === 'asset' || type === 'cogs' || type === 'expense' ? 'debit' : 'credit';
  const other = side === 'debit' ? 'credit' : 'debit';
  return { type, label, list, side, total: sum(list, (r) => num(r[side]) - num(r[other])) };
});

export function renderBoardSections(doc, margin, d) {
  const sections = [];
  const add = (title, fn) => sections.push([title, fn]);
  const L = d.ledger;
  const groups = trialByType(d.tb);
  const T = (t) => groups.find((g) => g.type === t)?.total || 0;
  const revenue = T('revenue'); const cogs = T('cogs'); const expenses = T('expense');
  const grossProfit = revenue - cogs; const netProfit = grossProfit - expenses;
  const roomsTotal = d.rooms.length;
  const rs = L?.rooms || {};
  const occ = rs.occupancy_pct != null ? `${rs.occupancy_pct}%` : pct(d.rooms.filter((r) => is(r.status, 'occupied')).length, roomsTotal);
  const invoiceTotal = sum(d.invoices, (i) => i.amount);
  const invoicePaid = sum(d.invoices.filter((i) => is(i.status, 'paid')), (i) => i.amount);
  const orderRevenue = sum(d.orders, (o) => o.total_amount);
  const dayList = days(d.from, d.to);
  const dayLabels = dayList.map((k) => format(new Date(`${k}T00:00:00`), 'd MMM'));
  const deps = (L?.departments || []).map((x) => ({ label: x.name, value: num(x.net) }));
  const METHOD = { cash: 'Cash', mobile_money: 'Mobile money', card: 'Card', bank: 'Bank', room_charge: 'Room charge' };
  const receipts = Object.entries(L?.receipts_by_method || {}).map(([k, v]) => ({ label: METHOD[k] || k, value: num(v) }));
  const topDept = [...deps].sort((a, b) => b.value - a.value)[0];
  const topMethod = [...receipts].sort((a, b) => b.value - a.value)[0];
  const money0 = (v) => GHS(v).replace('.00', '');

  // 1 Overview
  add('Executive overview', (y) => {
    y = kpiTiles(doc, margin, y, [['Net revenue', GHS(L ? L.net_revenue : revenue)], ['Net profit', GHS(netProfit), netProfit < 0 ? 'bad' : 'good'], ['Occupancy', occ], ['Cash over / (short)', GHS(L?.cash_over_short), num(L?.cash_over_short) < 0 ? 'bad' : undefined]]);
    y = heading(doc, margin, y, 'The period in brief');
    y = paragraph(doc, margin, y + 4, `Between ${d.from} and ${d.to}, ${HOTEL_NAME} recorded net revenue of ${GHS(L ? L.net_revenue : revenue)}, or ${GHS(L?.gross_revenue)} once taxes and levies are included. ` +
      `${topDept ? `${topDept.label} was the largest earner at ${pct(topDept.value, num(L?.net_revenue))} of the total. ` : ''}` +
      `The ledger shows gross profit of ${GHS(grossProfit)} (${pct(grossProfit, revenue)} of revenue) and a ${netProfit < 0 ? 'loss' : 'net profit'} of ${GHS(Math.abs(netProfit))} (${pct(netProfit, revenue)}).`);
    y = paragraph(doc, margin, y, `Rooms ran at ${occ} occupancy${rs.adr != null ? `, an average daily rate of ${GHS(rs.adr)} and RevPAR of ${GHS(rs.revpar)}` : ''}. ` +
      `${d.guests.length} new guest records and ${d.reservations.length} reservations were created, and the kitchen and bars took ${d.orders.length} orders worth ${GHS(orderRevenue)}. ` +
      `${topMethod ? `Guests paid mostly by ${topMethod.label.toLowerCase()} (${pct(topMethod.value, sum(receipts, (r) => r.value))} of receipts).` : ''}`);
    y = chartRow(doc, margin, y, (x, yy, w, h) => pieChart(doc, x, yy, w, h, 'Net revenue by department', deps, money0),
      (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Revenue, costs and profit', [{ label: 'Revenue', value: revenue }, { label: 'Cost of sales', value: cogs }, { label: 'Expenses', value: expenses }, { label: netProfit < 0 ? 'Net loss' : 'Net profit', value: netProfit }]));
    y = heading(doc, margin, y, 'What follows');
    return bullets(doc, margin, y + 2, ['Matters for the board: the items the system found that need a decision or follow-up',
      'Financial performance and the detailed accounts: profit and loss, balance sheet, trial balance, cash, payables and month close',
      'Each department in turn: rooms, restaurant and bar, pool and supermarket, housekeeping and maintenance, inventory, HR and payroll, guest services',
      'Controls and risk, then notes on how every figure is produced']);
  });

  // Matters for the board: everything in the data that needs a decision or follow-up
  add('Matters for the board', (y) => {
    const items = [];
    const push = (level, area, text) => items.push({ level, area, text });
    const openFlags = d.flags.filter((f) => f.status === 'open');
    const highFlags = openFlags.filter((f) => f.severity === 'high');
    const tbDiff = Math.abs(sum(d.tb, (r) => r.debit) - sum(d.tb, (r) => r.credit));
    const lowStock = d.inventory.filter((i) => num(i.current_stock) <= num(i.minimum_stock));
    const unpaid = d.supplierInvoices.filter((s) => !s.paid_at && s.status !== 'rejected');
    const urgent = d.tickets.filter((t) => (is(t.status, 'open') || is(t.status, 'in progress')) && (is(t.priority, 'urgent') || is(t.priority, 'high')));
    const pendingApprovals = d.approvals.filter((a) => a.status === 'pending');
    const openMonths = d.periods.filter((p) => is(p.status, 'open'));
    if (tbDiff > 0.01) push('High', 'Accounting', `The trial balance is out of balance by ${GHS(tbDiff)}. The accountant should find and correct the cause before these figures are relied on.`);
    if (netProfit < 0) push('High', 'Finance', `The period ended with a net loss of ${GHS(Math.abs(netProfit))}. Expenses were ${pct(expenses, revenue)} of revenue.`);
    if (num(L?.cash_over_short) < 0) push('High', 'Cash control', `Cash counts were short by ${GHS(Math.abs(num(L.cash_over_short)))} overall. Repeat shortages by the same person should be reviewed.`);
    if (highFlags.length) push('High', 'Controls', `${plural(highFlags.length, 'high-severity red flag is', 'high-severity red flags are')} still open (${highFlags.slice(0, 3).map((f) => String(f.rule).replace(/_/g, ' ')).join(', ')}).`);
    if (urgent.length) push('High', 'Maintenance', `${plural(urgent.length, 'high or urgent maintenance ticket is', 'high or urgent maintenance tickets are')} unresolved and may affect room availability.`);
    if (unpaid.length) push('Medium', 'Payables', `${plural(unpaid.length, 'supplier invoice', 'supplier invoices')} worth ${GHS(sum(unpaid, (s) => s.total))} remain unpaid.`);
    if (lowStock.length) push('Medium', 'Inventory', `${plural(lowStock.length, 'item is', 'items are')} at or below the minimum stock level (${lowStock.slice(0, 4).map((i) => i.name).join(', ')}${lowStock.length > 4 ? ', ...' : ''}).`);
    if (pendingApprovals.length) push('Medium', 'Approvals', `${plural(pendingApprovals.length, 'request is', 'requests are')} waiting for a second person to approve.`);
    if (openMonths.length) push('Medium', 'Accounting', `${plural(openMonths.length, 'month is', 'months are')} not yet closed (${openMonths.slice(0, 3).map((p) => String(p.month).slice(0, 7)).join(', ')}).`);
    if (rs.occupancy_pct != null && num(rs.occupancy_pct) < 40) push('Medium', 'Rooms', `Occupancy of ${rs.occupancy_pct}% is below 40%. Pricing and promotion should be reviewed.`);
    if (d.payrollRuns[0] && is(d.payrollRuns[0].status, 'draft')) push('Low', 'Payroll', `The ${String(d.payrollRuns[0].month).slice(0, 7)} payroll is still a draft awaiting approval.`);
    if (d.cashUpVoids.length) push('Low', 'Cash control', `${plural(d.cashUpVoids.length, 'cash-up was', 'cash-ups were')} voided by an administrator in the period.`);
    if (d.paymentDeletions.length) push('Low', 'Payments', `${plural(d.paymentDeletions.length, 'duplicate payment was', 'duplicate payments were')} deleted by an administrator in the period.`);
    const order = { High: 0, Medium: 1, Low: 2 };
    items.sort((a, b2) => order[a.level] - order[b2.level]);
    const nHigh = items.filter((i) => i.level === 'High').length;
    y = paragraph(doc, margin, y, items.length
      ? `The system found ${plural(items.length, 'matter', 'matters')} for the board's attention${nHigh ? `, ${nHigh} of them high priority` : ''}. They are listed below in order of priority. Each comes straight from the figures in this report.`
      : 'The system found nothing that needs the board\'s attention in this period: the books balance, no red flags are open and no payables, stock or maintenance items are overdue.');
    y = chartRow(doc, margin, y, (x, yy, w, h) => pieChart(doc, x, yy, w, h, 'Matters by priority', ['High', 'Medium', 'Low'].map((k, n) => ({ label: k, value: items.filter((i) => i.level === k).length, color: [PALETTE[0], PALETTE[2], PALETTE[6]][n] })), (v) => String(Math.round(v))),
      (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Matters by area', rank(by(items, (i) => i.area)), (v) => String(Math.round(v))));
    return plainTable(doc, margin, y, ['Priority', 'Area', 'What needs attention'], items.map((i) => [i.level, i.area, i.text]), { numeric: [] });
  });

  // 2 Financial performance
  add('Financial performance', (y) => {
    y = paragraph(doc, margin, y, `Guests paid ${GHS(L?.gross_revenue)} in total, of which ${GHS(L?.tax_total)} (${pct(num(L?.tax_total), num(L?.gross_revenue))}) is tax and levies owed to the authorities rather than hotel income. ` +
      `Net revenue of ${GHS(L?.net_revenue)} is what the hotel earned. ${invoiceTotal > 0 ? `Of the invoices raised in the period, ${pct(invoicePaid, invoiceTotal)} by value have been paid.` : ''}`);
    y = chartRow(doc, margin, y, (x, yy, w, h) => lineChart(doc, x, yy, w, h, 'Invoices raised per day (GHS)', dayLabels, [{ name: 'Invoices', values: dailyTotals(d.invoices, 'created_at', (i) => i.amount, dayList) }]),
      (x, yy, w, h) => pieChart(doc, x, yy, w, h, 'Receipts by payment method', receipts, money0));
    y = chartRow(doc, margin, y, (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Taxes and levies collected', (L?.taxes || []).map((t) => ({ label: t.name, value: num(t.amount) }))),
      (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Net revenue by department', deps));
    y = heading(doc, margin, y, 'Taxes and levies collected');
    y = plainTable(doc, margin, y + 2, ['Tax or levy', 'Collected'], [...(L?.taxes || []).map((t) => [t.name, GHS(t.amount)]), ['Total', GHS(L?.tax_total)]], { bold: 'last' });
    y = heading(doc, margin, y, 'Department by payment method');
    return plainTable(doc, margin, y + 2, ['Department', 'Method', 'Amount'], (L?.receipts_matrix || []).map((m) => [m.department, METHOD[m.method] || m.method, GHS(m.amount)]), { numeric: [2] });
  });

  // 3 P&L
  add('Profit and loss', (y) => {
    y = paragraph(doc, margin, y, `Revenue of ${GHS(revenue)} less cost of sales of ${GHS(cogs)} leaves gross profit of ${GHS(grossProfit)}, a margin of ${pct(grossProfit, revenue)}. ` +
      `Running costs of ${GHS(expenses)} (${pct(expenses, revenue)} of revenue) bring the result to a ${netProfit < 0 ? 'net loss' : 'net profit'} of ${GHS(Math.abs(netProfit))}. ` +
      `${(() => { const ex = groups.find((g) => g.type === 'expense').list.map((r) => ({ n: r.name, v: num(r.debit) - num(r.credit) })).sort((a, b) => b.v - a.v)[0]; return ex ? `The largest expense was ${ex.n} at ${GHS(ex.v)}.` : ''; })()}`);
    const exList = groups.find((g) => g.type === 'expense').list.map((r) => ({ label: r.name, value: num(r.debit) - num(r.credit) })).sort((a, b) => b.value - a.value);
    y = chartRow(doc, margin, y, (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Profit and loss summary', [{ label: 'Revenue', value: revenue }, { label: 'Gross profit', value: grossProfit }, { label: 'Expenses', value: expenses }, { label: 'Net', value: netProfit }]),
      (x, yy, w, h) => pieChart(doc, x, yy, w, h, 'Where the expense money went', exList, money0));
    const body = []; const bold = [];
    [['revenue', 'Revenue'], ['cogs', 'Cost of sales']].forEach(([t, label]) => {
      const g = groups.find((x) => x.type === t);
      body.push([label.toUpperCase(), '']); bold.push(body.length - 1);
      g.list.forEach((r) => body.push([`${r.code}  ${r.name}`, GHS(num(r[g.side]) - num(r[g.side === 'debit' ? 'credit' : 'debit']))]));
      body.push([`Total ${label.toLowerCase()}`, GHS(g.total)]); bold.push(body.length - 1);
      if (t === 'cogs') { body.push(['Gross profit', GHS(grossProfit)]); bold.push(body.length - 1); }
    });
    const ex = groups.find((x) => x.type === 'expense');
    body.push(['EXPENSES', '']); bold.push(body.length - 1);
    ex.list.forEach((r) => body.push([`${r.code}  ${r.name}`, GHS(num(r.debit) - num(r.credit))]));
    body.push(['Total expenses', GHS(expenses)]); bold.push(body.length - 1);
    body.push(['Net profit', GHS(netProfit)]); bold.push(body.length - 1);
    return plainTable(doc, margin, y, ['Account', 'Amount'], body, { bold });
  });

  // 4 Balance sheet
  add('Balance sheet', (y) => {
    const bsg = trialByType(d.bs);
    const B = (t) => bsg.find((g) => g.type === t)?.total || 0;
    const earnings = B('revenue') - B('cogs') - B('expense');
    const assets = B('asset'); const liabilities = B('liability'); const equity = B('equity') + earnings;
    const ok = Math.abs(assets - liabilities - equity) < 0.01;
    y = paragraph(doc, margin, y, `At ${d.to} the hotel held assets of ${GHS(assets)}. It owed ${GHS(liabilities)} (${pct(liabilities, assets)} of assets) and the owners' stake, including earnings to date of ${GHS(earnings)}, stands at ${GHS(equity)}. ` +
      `${ok ? 'Assets equal liabilities plus equity, so the books balance.' : 'Assets do not equal liabilities plus equity: the accountant should review this before the report is relied on.'}`);
    y = chartRow(doc, margin, y, (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Assets, liabilities and equity', [{ label: 'Assets', value: assets }, { label: 'Liabilities', value: liabilities }, { label: 'Equity', value: equity }]),
      (x, yy, w, h) => pieChart(doc, x, yy, w, h, 'Composition of assets', bsg.find((g) => g.type === 'asset').list.map((r) => ({ label: r.name, value: num(r.debit) - num(r.credit) })), money0));
    const body = []; const bold = [];
    [['asset', 'Assets'], ['liability', 'Liabilities'], ['equity', 'Equity']].forEach(([t, label]) => {
      const g = bsg.find((x) => x.type === t);
      body.push([`${label.toUpperCase()}  (as at ${d.to})`, '']); bold.push(body.length - 1);
      g.list.forEach((r) => body.push([`${r.code}  ${r.name}`, GHS(num(r[g.side]) - num(r[g.side === 'debit' ? 'credit' : 'debit']))]));
      if (t === 'equity') body.push(['Earnings to date', GHS(earnings)]);
      body.push([`Total ${label.toLowerCase()}`, GHS(t === 'equity' ? equity : g.total)]); bold.push(body.length - 1);
    });
    return plainTable(doc, margin, y, ['Account', 'Balance'], body, { bold });
  });

  // 5 Trial balance
  add('Trial balance', (y) => {
    const body = []; const bold = []; let dr = 0; let cr = 0;
    groups.forEach((g) => {
      if (!g.list.length) return;
      body.push([g.label.toUpperCase(), '', '']); bold.push(body.length - 1);
      g.list.forEach((r) => { dr += num(r.debit); cr += num(r.credit); body.push([`${r.code}  ${r.name}`, num(r.debit) ? GHS(r.debit) : '', num(r.credit) ? GHS(r.credit) : '']); });
    });
    const ok = Math.abs(dr - cr) < 0.01;
    body.push([ok ? 'Totals (balanced)' : 'Totals (OUT OF BALANCE)', GHS(dr), GHS(cr)]); bold.push(body.length - 1);
    y = paragraph(doc, margin, y, `The trial balance lists every ledger account with activity between ${d.from} and ${d.to}. Total debits are ${GHS(dr)} and total credits ${GHS(cr)}: ${ok ? 'they agree, which is the basic proof that every journal was posted in balance.' : `they differ by ${GHS(Math.abs(dr - cr))}, which needs investigating.`}`);
    y = chartRow(doc, margin, y, (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Debits and credits', [{ label: 'Debits', value: dr, color: PALETTE[1] }, { label: 'Credits', value: cr, color: PALETTE[0] }]),
      (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Balance by account type', groups.map((g) => ({ label: g.label, value: g.total }))));
    return plainTable(doc, margin, y, ['Account', 'Debit', 'Credit'], body, { bold, compact: true });
  });

  // 6 Cash, expenses, payables
  add('Cash, expenses and payables', (y) => {
    const os = d.overShort || { rows: [] };
    const approved = d.expenses.filter((e) => e.status === 'approved');
    const unpaid = d.supplierInvoices.filter((s) => !s.paid_at && s.status !== 'rejected');
    y = paragraph(doc, margin, y, `Cash-ups differed from expected by ${GHS(os.cash_up_total)} in total, bar end-of-day declarations by ${GHS(os.bar_close_total)} and stock counts by ${GHS(os.stock_total)}. ` +
      `${d.expenses.length} expense claim${d.expenses.length === 1 ? ' was' : 's were'} lodged (${GHS(sum(d.expenses, (e) => e.amount))}); ${approved.length} ${approved.length === 1 ? 'was' : 'were'} approved for ${GHS(sum(approved, (e) => e.amount))}. ` +
      `${unpaid.length} supplier invoice${unpaid.length === 1 ? '' : 's'} worth ${GHS(sum(unpaid, (s) => s.total))} remain unpaid.`);
    const acct = Object.fromEntries(d.accounts.map((a) => [a.id, a.name]));
    y = chartRow(doc, margin, y, (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Cash, bar and stock differences', [{ label: 'Cash-ups', value: num(os.cash_up_total) }, { label: 'Bar EOD', value: num(os.bar_close_total) }, { label: 'Stock', value: num(os.stock_total) }]),
      (x, yy, w, h) => pieChart(doc, x, yy, w, h, 'Approved expenses by account', rank(by(approved, (e) => acct[e.account_id]), (v) => sum(v, (e) => e.amount)), money0));
    const budgetRows = d.budgets.map((b2) => { const a = d.accounts.find((x) => x.id === b2.account_id); const actual = a ? num((d.tb.find((r) => r.code === a.code) || {}).debit) - num((d.tb.find((r) => r.code === a.code) || {}).credit) : 0; return { name: a ? `${a.code}  ${a.name}` : 'Account', budget: num(b2.amount), actual }; });
    if (budgetRows.length) {
      y = paragraph(doc, margin, y, `Against this month's expense budgets of ${GHS(sum(budgetRows, (r) => r.budget))}, actual spending is ${GHS(sum(budgetRows, (r) => r.actual))} (${pct(sum(budgetRows, (r) => r.actual), sum(budgetRows, (r) => r.budget))} used).`);
      y = chartRow(doc, margin, y, (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Budget against actual (GHS)', budgetRows.slice(0, 6).flatMap((r) => [{ label: `${short(r.name.slice(6), 8)} B`, value: r.budget, color: PALETTE[6] }, { label: `${short(r.name.slice(6), 8)} A`, value: r.actual, color: r.actual > r.budget ? PALETTE[0] : PALETTE[3] }])),
        (x, yy, w, h) => lineChart(doc, x, yy, w, h, 'Expense claims per day (GHS)', dayLabels, [{ name: 'Claims', values: dailyTotals(d.expenses, 'expense_date', (e) => e.amount, dayList) }]));
      y = heading(doc, margin, y, 'Expense budgets');
      y = plainTable(doc, margin, y + 2, ['Account', 'Budget', 'Actual', 'Variance'], budgetRows.map((r) => [r.name, GHS(r.budget), GHS(r.actual), GHS(r.budget - r.actual)]), { numeric: [1, 2, 3] });
    }
    y = heading(doc, margin, y, 'Differences found');
    y = plainTable(doc, margin, y + 2, ['Date', 'Source', 'Person', 'Expected', 'Counted', 'Difference'],
      (os.rows || []).slice(0, 40).map((r) => [r.business_date, ({ cash_up: 'Cash-up', bar_close: 'Bar End of Day', stock_count: 'Stock count' })[r.source] || r.source, r.person_name, GHS(r.expected), GHS(r.counted), GHS(r.difference)]), { numeric: [3, 4, 5] });
    y = heading(doc, margin, y, 'Expenses by status');
    y = plainTable(doc, margin, y + 2, ['Status', 'Count', 'Amount'], Object.entries(by(d.expenses, (e) => e.status)).map(([k, v]) => [k, count(v.length), GHS(sum(v, (e) => e.amount))]));
    y = heading(doc, margin, y, 'Supplier invoices (payables)');
    y = plainTable(doc, margin, y + 2, ['Status', 'Invoices', 'Amount'], [...Object.entries(by(d.supplierInvoices, (s) => s.status)).map(([k, v]) => [k, count(v.length), GHS(sum(v, (s) => s.total))]), ['Unpaid in total', count(unpaid.length), GHS(sum(unpaid, (s) => s.total))]], { bold: 'last' });
    y = heading(doc, margin, y, 'Month close');
    return plainTable(doc, margin, y + 2, ['Month', 'Status', 'Closed'], d.periods.map((p) => [String(p.month).slice(0, 7), p.status, p.closed_at ? format(new Date(p.closed_at), 'd MMM yyyy') : '-']), { numeric: [] });
  });

  // 7 Rooms
  add('Rooms and front office', (y) => {
    const st = rank(by(d.rooms, (r) => r.status));
    const rv = rank(by(d.reservations, (r) => r.status));
    y = paragraph(doc, margin, y, `Occupancy for the period was ${occ}: ${count(rs.room_nights_sold)} of ${count(rs.room_nights_available)} available room nights were sold at an average daily rate of ${rs.adr == null ? '-' : GHS(rs.adr)}, ` +
      `giving RevPAR of ${rs.revpar == null ? '-' : GHS(rs.revpar)} and room revenue of ${GHS(rs.rooms_net_revenue)}. The hotel has ${count(roomsTotal)} room${roomsTotal === 1 ? '' : 's'}; ${st.map((s) => `${s.value} ${String(s.label).toLowerCase()}`).join(', ') || 'none recorded'} right now. ` +
      `${d.reservations.length} reservations were created in the period${rv.length ? ` (${rv.map((s) => `${s.value} ${String(s.label).toLowerCase()}`).join(', ')})` : ''}.`);
    y = chartRow(doc, margin, y, (x, yy, w, h) => pieChart(doc, x, yy, w, h, 'Rooms by status today', st),
      (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Reservations by status', rv));
    y = chartRow(doc, margin, y, (x, yy, w, h) => lineChart(doc, x, yy, w, h, 'Reservations created per day', dayLabels, [{ name: 'Reservations', values: dailyTotals(d.reservations, 'created_at', () => 1, dayList) }], (v) => String(Math.round(v))),
      (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Rooms by housekeeping status', rank(by(d.rooms, (r) => r.housekeeping_status))));
    y = heading(doc, margin, y, 'Room types');
    y = plainTable(doc, margin, y + 2, ['Room type', 'Rooms', 'Standard rate'], Object.entries(by(d.rooms, (r) => r.type)).map(([k, v]) => [k, count(v.length), GHS(v[0]?.price)]));
    y = heading(doc, margin, y, 'Reservations created in the period');
    return plainTable(doc, margin, y + 2, ['Status', 'Reservations', 'Value'], [...Object.entries(by(d.reservations, (r) => r.status)).map(([k, v]) => [k, count(v.length), GHS(sum(v, (r) => r.room_price))]), ['Total', count(d.reservations.length), GHS(sum(d.reservations, (r) => r.room_price))]], { bold: 'last' });
  });

  // 8 Restaurant & bar
  add('Restaurant and bar', (y) => {
    const ot = by(d.orders, (o) => o.order_type);
    const best = rank(ot, (v) => sum(v, (o) => o.total_amount))[0];
    const items = by(d.orderItems.filter((i) => !is(i.status, 'cancelled')), (i) => i.restaurant_menu_items?.name);
    const topItems = rank(items, (v) => sum(v, (i) => i.total_price));
    y = paragraph(doc, margin, y, `The restaurant and bars took ${count(d.orders.length)} orders worth ${GHS(orderRevenue)}, an average of ${GHS(d.orders.length ? orderRevenue / d.orders.length : 0)} per order. ` +
      `${best ? `${best.label} was the strongest order type with ${GHS(best.value)} (${pct(best.value, orderRevenue)}). ` : ''}${topItems[0] ? `The best-selling item by value was ${topItems[0].label} at ${GHS(topItems[0].value)}.` : ''}`);
    y = chartRow(doc, margin, y, (x, yy, w, h) => pieChart(doc, x, yy, w, h, 'Sales by order type', rank(ot, (v) => sum(v, (o) => o.total_amount)), money0),
      (x, yy, w, h) => hBarChart(doc, x, yy, w, h, 'Best-selling items (GHS)', topItems));
    y = chartRow(doc, margin, y, (x, yy, w, h) => lineChart(doc, x, yy, w, h, 'Restaurant and bar sales per day (GHS)', dayLabels, [{ name: 'Sales', values: dailyTotals(d.orders, 'created_at', (o) => o.total_amount, dayList) }]),
      (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Orders by status', rank(by(d.orders, (o) => o.status))));
    y = heading(doc, margin, y, 'Orders by type');
    y = plainTable(doc, margin, y + 2, ['Order type', 'Orders', 'Sales', 'Share'], [...Object.entries(ot).map(([k, v]) => [k, count(v.length), GHS(sum(v, (o) => o.total_amount)), pct(sum(v, (o) => o.total_amount), orderRevenue)]), ['Total', count(d.orders.length), GHS(orderRevenue), d.orders.length ? '100.0%' : '-']], { bold: 'last' });
    y = heading(doc, margin, y, 'Best-selling items');
    return plainTable(doc, margin, y + 2, ['Item', 'Quantity', 'Sales'], topItems.slice(0, 15).map((t) => [t.label, count(sum(items[t.label], (i) => i.quantity)), GHS(t.value)]));
  });

  // 9 Other outlets
  add('Other outlets: pool and supermarket', (y) => {
    const poolTotal = sum(d.pool, (p) => p.amount); const smTotal = sum(d.supermarket, (s) => s.total_amount);
    y = paragraph(doc, margin, y, `The pool took ${GHS(poolTotal)} from ${plural(d.pool.length, 'visit', 'visits')} (${GHS(d.pool.length ? poolTotal / d.pool.length : 0)} per visit). The supermarket made ${count(d.supermarket.length)} sales worth ${GHS(smTotal)}, ` +
      `an average basket of ${GHS(d.supermarket.length ? smTotal / d.supermarket.length : 0)}. Together the two outlets contributed ${GHS(poolTotal + smTotal)}.`);
    y = chartRow(doc, margin, y, (x, yy, w, h) => pieChart(doc, x, yy, w, h, 'Pool takings by pass type', rank(by(d.pool, (p) => p.pass_type), (v) => sum(v, (p) => p.amount)), money0),
      (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Outlet takings', [{ label: 'Pool', value: poolTotal }, { label: 'Supermarket', value: smTotal }]));
    y = chartRow(doc, margin, y, (x, yy, w, h) => lineChart(doc, x, yy, w, h, 'Pool and supermarket per day (GHS)', dayLabels, [{ name: 'Pool', values: dailyTotals(d.pool, 'created_at', (p) => p.amount, dayList) }, { name: 'Supermarket', values: dailyTotals(d.supermarket, 'created_at', (s) => s.total_amount, dayList) }]),
      (x, yy, w, h) => pieChart(doc, x, yy, w, h, 'Supermarket by payment method', rank(by(d.supermarket, (s) => s.payment_method), (v) => sum(v, (s) => s.total_amount)), money0));
    y = heading(doc, margin, y, 'Pool by pass type');
    y = plainTable(doc, margin, y + 2, ['Pass type', 'Visits', 'Takings'], Object.entries(by(d.pool, (p) => p.pass_type)).map(([k, v]) => [k, count(v.length), GHS(sum(v, (p) => p.amount))]));
    y = heading(doc, margin, y, 'Supermarket by payment method');
    return plainTable(doc, margin, y + 2, ['Method', 'Receipts', 'Sales'], Object.entries(by(d.supermarket, (s) => s.payment_method)).map(([k, v]) => [k, count(v.length), GHS(sum(v, (s) => s.total_amount))]));
  });

  // 10 Housekeeping & maintenance
  add('Housekeeping, maintenance and tasks', (y) => {
    const open = d.tickets.filter((t) => is(t.status, 'open') || is(t.status, 'in progress'));
    const urgent = open.filter((t) => is(t.priority, 'urgent') || is(t.priority, 'high'));
    const doneT = d.tasks.filter((t) => is(t.status, 'completed'));
    y = paragraph(doc, margin, y, `${open.length} maintenance ticket${open.length === 1 ? ' is' : 's are'} open, ${urgent.length} of them high or urgent priority. Housekeeping changed room status ${count(d.housekeeping.length)} times in the period. ` +
      `${d.tasks.length ? `${plural(d.tasks.length, 'task was', 'tasks were')} assigned and ${pct(doneT.length, d.tasks.length)} are completed.` : 'No tasks were assigned in the period.'}`);
    y = chartRow(doc, margin, y, (x, yy, w, h) => pieChart(doc, x, yy, w, h, 'Maintenance tickets by status', rank(by(d.tickets, (t) => t.status))),
      (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Open tickets by priority', rank(by(open, (t) => t.priority))));
    y = chartRow(doc, margin, y, (x, yy, w, h) => lineChart(doc, x, yy, w, h, 'Room status changes per day', dayLabels, [{ name: 'Changes', values: dailyTotals(d.housekeeping, 'created_at', () => 1, dayList) }], (v) => String(Math.round(v))),
      (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Tasks by status', rank(by(d.tasks, (t) => t.status))));
    const resolved = d.tickets.filter((t) => t.resolved_at && t.created_at);
    const hrs = (t) => (new Date(t.resolved_at) - new Date(t.created_at)) / 3600000;
    if (resolved.length) {
      y = paragraph(doc, margin, y, `${plural(resolved.length, 'ticket has', 'tickets have')} been resolved, taking ${(sum(resolved, hrs) / resolved.length).toFixed(1)} hours on average from report to fix.`);
      y = chartRow(doc, margin, y, (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Average hours to resolve, by priority', rank(by(resolved, (t) => t.priority), (v) => sum(v, hrs) / v.length), (v) => v.toFixed(1)),
        (x, yy, w, h) => hBarChart(doc, x, yy, w, h, 'Rooms with most tickets', rank(by(d.tickets, (t) => `Room ${t.room_id}`)), (v) => String(Math.round(v))));
    }
    y = heading(doc, margin, y, 'Maintenance tickets by status');
    y = plainTable(doc, margin, y + 2, ['Status', 'Tickets'], Object.entries(by(d.tickets, (t) => t.status)).map(([k, v]) => [k, count(v.length)]));
    y = heading(doc, margin, y, 'Tasks by status');
    return plainTable(doc, margin, y + 2, ['Status', 'Tasks'], Object.entries(by(d.tasks, (t) => t.status)).map(([k, v]) => [k, count(v.length)]));
  });

  // 11 Inventory
  add('Inventory and procurement', (y) => {
    const value = sum(d.inventory, (i) => num(i.current_stock) * num(i.unit_cost));
    const low = d.inventory.filter((i) => num(i.current_stock) <= num(i.minimum_stock));
    const cats = rank(by(d.inventory, (i) => i.category), (v) => sum(v, (i) => num(i.current_stock) * num(i.unit_cost)));
    y = paragraph(doc, margin, y, `Stock on hand is valued at ${GHS(value)} across ${plural(d.inventory.length, 'item', 'items')}${cats[0] ? `, with ${cats[0].label} the largest category at ${GHS(cats[0].value)}` : ''}. ` +
      `${low.length} item${low.length === 1 ? ' is' : 's are'} at or below the minimum level and should be reordered. ${count(d.inventoryTx.length)} stock movements were recorded in the period.`);
    y = chartRow(doc, margin, y, (x, yy, w, h) => pieChart(doc, x, yy, w, h, 'Stock value by category', cats, money0),
      (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Stock held by department (units)', rank(by(d.deptStock, (s) => s.department_name), (v) => sum(v, (s) => s.current_stock))));
    const topValue = d.inventory.map((i) => ({ label: i.name, value: num(i.current_stock) * num(i.unit_cost) })).sort((a, b2) => b2.value - a.value);
    y = chartRow(doc, margin, y, (x, yy, w, h) => hBarChart(doc, x, yy, w, h, 'Highest-value stock items (GHS)', topValue, money0),
      (x, yy, w, h) => pieChart(doc, x, yy, w, h, 'Stock movements by type', rank(by(d.inventoryTx, (t) => t.transaction_type)), (v) => String(Math.round(v))));
    y = heading(doc, margin, y, 'Items needing reorder');
    y = plainTable(doc, margin, y + 2, ['Item', 'In stock', 'Minimum'], low.slice(0, 30).map((i) => [i.name, count(i.current_stock), count(i.minimum_stock)]));
    y = heading(doc, margin, y, 'Stock value by category');
    return plainTable(doc, margin, y + 2, ['Category', 'Items', 'Value'], Object.entries(by(d.inventory, (i) => i.category)).map(([k, v]) => [k, count(v.length), GHS(sum(v, (i) => num(i.current_stock) * num(i.unit_cost)))]));
  });

  // 12 HR
  add('Human resources and payroll', (y) => {
    const active = d.staff.filter((s) => is(s.status, 'active'));
    const depts = by(d.staff, (s) => s.department);
    const runs = [...d.payrollRuns].reverse();
    const last = d.payrollRuns[0];
    const hired = d.staff.filter((s) => String(s.hire_date || '').slice(0, 10) >= d.from && String(s.hire_date || '').slice(0, 10) <= d.to);
    const leaveDays = sum(d.leaves, (l) => l.days_count);
    const approvedLeave = d.leaves.filter((l) => is(l.status, 'approved'));
    const biggest = rank(by(active, (s) => s.department))[0];
    const employerCost = last ? num(last.total_gross) + num(last.total_ssnit_employer) : 0;
    y = paragraph(doc, margin, y, `The hotel employs ${plural(active.length, 'active staff member', 'active staff members')} across ${plural(Object.keys(depts).length, 'department', 'departments')}, ` +
      `${roomsTotal ? `which is ${(active.length / roomsTotal).toFixed(2)} staff per room` : 'with no rooms on record to compare against'}. ` +
      `${biggest ? `${biggest.label} is the largest team with ${biggest.value} (${pct(biggest.value, active.length)} of the workforce). ` : ''}` +
      `${hired.length ? `${plural(hired.length, 'person joined', 'people joined')} during the period.` : 'Nobody joined during the period.'}`);
    y = paragraph(doc, margin, y, last
      ? `The latest payroll run, for ${String(last.month).slice(0, 7)} (${last.status}), cost ${GHS(last.total_gross)} gross. Of that, ${GHS(last.total_paye)} is PAYE tax and ${GHS(last.total_ssnit_employee)} is the employees' SSNIT contribution, leaving ${GHS(last.total_net)} as take-home pay. ` +
        `With the employer's SSNIT contribution of ${GHS(last.total_ssnit_employer)} the full cost of employment is ${GHS(employerCost)}${num(L?.net_revenue) ? `, equal to ${pct(employerCost, num(L.net_revenue))} of the period's net revenue` : ''}.`
      : 'No payroll run has been recorded yet.');
    y = paragraph(doc, margin, y, `${plural(d.schedules.length, 'shift was', 'shifts were')} scheduled in the period. ${plural(d.leaves.length, 'leave request was', 'leave requests were')} lodged for ${plural(leaveDays, 'day', 'days')}, ${approvedLeave.length} of them approved.`);
    y = chartRow(doc, margin, y, (x, yy, w, h) => pieChart(doc, x, yy, w, h, 'Active staff by department', rank(by(active, (s) => s.department)), (v) => String(Math.round(v))),
      (x, yy, w, h) => pieChart(doc, x, yy, w, h, 'Where the payroll money goes (latest run)', last ? [{ label: 'Take-home pay', value: num(last.total_net) }, { label: 'PAYE tax', value: num(last.total_paye) }, { label: 'SSNIT employee', value: num(last.total_ssnit_employee) }] : [], money0));
    y = chartRow(doc, margin, y, (x, yy, w, h) => lineChart(doc, x, yy, w, h, 'Payroll cost by month (GHS)', runs.map((r) => String(r.month).slice(0, 7)), [{ name: 'Gross', values: runs.map((r) => num(r.total_gross)) }, { name: 'Net', values: runs.map((r) => num(r.total_net)) }]),
      (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Leave days by type', rank(by(d.leaves, (l) => l.leave_type), (v) => sum(v, (l) => l.days_count)), (v) => String(Math.round(v))));
    y = chartRow(doc, margin, y, (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Shifts scheduled per day', dayList.length <= 31 ? dayList.map((k, i) => ({ label: dayLabels[i].replace(' Dec', ''), value: dailyTotals(d.schedules, 'shift_date', () => 1, dayList)[i] })) : [], (v) => String(Math.round(v))),
      (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Headcount: active and on record', Object.entries(depts).map(([k, v]) => ({ label: k, value: v.filter((s) => is(s.status, 'active')).length })), (v) => String(Math.round(v))));
    y = heading(doc, margin, y, 'Headcount by department');
    y = plainTable(doc, margin, y + 2, ['Department', 'Active', 'Total on record'], [...Object.entries(depts).map(([k, v]) => [k, count(v.filter((s) => is(s.status, 'active')).length), count(v.length)]), ['Total', count(active.length), count(d.staff.length)]], { bold: 'last' });
    y = heading(doc, margin, y, 'Payroll runs');
    y = plainTable(doc, margin, y + 2, ['Month', 'Status', 'Gross', 'PAYE', 'SSNIT (employee)', 'SSNIT (employer)', 'Net'], d.payrollRuns.map((r) => [String(r.month).slice(0, 7), r.status, GHS(r.total_gross), GHS(r.total_paye), GHS(r.total_ssnit_employee), GHS(r.total_ssnit_employer), GHS(r.total_net)]), { numeric: [2, 3, 4, 5, 6] });
    y = heading(doc, margin, y, 'Leave in the period');
    y = plainTable(doc, margin, y + 2, ['Leave type', 'Requests', 'Days', 'Approved'], [...Object.entries(by(d.leaves, (l) => l.leave_type)).map(([k, v]) => [k, count(v.length), count(sum(v, (l) => l.days_count)), count(v.filter((l) => is(l.status, 'approved')).length)]), ...(d.leaves.length ? [['Total', count(d.leaves.length), count(leaveDays), count(approvedLeave.length)]] : [])], { bold: d.leaves.length ? 'last' : [] });
    y = heading(doc, margin, y, 'New joiners in the period');
    return plainTable(doc, margin, y + 2, ['Name', 'Position', 'Department', 'Joined'], hired.slice(0, 25).map((s) => [`${s.first_name || ''} ${s.last_name || ''}`.trim() || s.name, s.position, s.department, String(s.hire_date).slice(0, 10)]), { numeric: [] });
  });

  // 13 Guests
  add('Guest experience', (y) => {
    const doneS = d.services.filter((s) => is(s.status, 'completed'));
    const openS = d.services.length - doneS.length;
    const inRange = (v) => { const k = String(v || '').slice(0, 10); return k >= d.from && k <= d.to; };
    const arrivals = d.reservations.filter((r) => inRange(r.check_in_date));
    const departures = d.reservations.filter((r) => inRange(r.check_out_date));
    const stays = d.reservations.filter((r) => r.check_in_date && r.check_out_date).map((r) => Math.max(1, Math.round((new Date(r.check_out_date) - new Date(r.check_in_date)) / 86400000)));
    const avgStay = stays.length ? sum(stays, (n) => n) / stays.length : 0;
    const cancelled = d.reservations.filter((r) => is(r.status, 'cancelled') || is(r.status, 'no show') || is(r.status, 'no-show'));
    const types = rank(by(d.services, (s) => s.service_type || s.type || s.category));
    const roomDemand = rank(by(d.reservations, (r) => r.room_type));
    y = paragraph(doc, margin, y, `${plural(d.guests.length, 'new guest record was', 'new guest records were')} created and ${plural(d.reservations.length, 'reservation was', 'reservations were')} made in the period. ` +
      `${plural(arrivals.length, 'arrival is', 'arrivals are')} due and ${plural(departures.length, 'departure is', 'departures are')} due in the period${stays.length ? `; the average stay is ${avgStay.toFixed(1)} night${avgStay === 1 ? '' : 's'}` : ''}. ` +
      `${cancelled.length ? `${plural(cancelled.length, 'booking was', 'bookings were')} cancelled or no-shows (${pct(cancelled.length, d.reservations.length)}). ` : ''}${roomDemand[0] ? `${roomDemand[0].label} rooms were the most requested.` : ''}`);
    y = paragraph(doc, margin, y, d.services.length
      ? `Guests made ${plural(d.services.length, 'service request', 'service requests')}; ${pct(doneS.length, d.services.length)} are complete and ${openS} ${openS === 1 ? 'is' : 'are'} still open${types[0] ? `. ${types[0].label} was the most common request type` : ''}. Open requests should be cleared promptly because they are the clearest signal of how guests experience the stay.`
      : 'No guest service requests were logged in the period.');
    y = chartRow(doc, margin, y, (x, yy, w, h) => pieChart(doc, x, yy, w, h, 'Bookings by room type', roomDemand, (v) => String(Math.round(v))),
      (x, yy, w, h) => pieChart(doc, x, yy, w, h, 'Service requests by status', rank(by(d.services, (s) => s.status)), (v) => String(Math.round(v))));
    y = chartRow(doc, margin, y, (x, yy, w, h) => lineChart(doc, x, yy, w, h, 'New guests per day', dayLabels, [{ name: 'Guests', values: dailyTotals(d.guests, 'created_at', () => 1, dayList) }], (v) => String(Math.round(v))),
      (x, yy, w, h) => lineChart(doc, x, yy, w, h, 'Arrivals and departures per day', dayLabels, [{ name: 'Arrivals', values: dailyTotals(arrivals, 'check_in_date', () => 1, dayList) }, { name: 'Departures', values: dailyTotals(departures, 'check_out_date', () => 1, dayList) }], (v) => String(Math.round(v))));
    y = chartRow(doc, margin, y, (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Service requests by type', types, (v) => String(Math.round(v))),
      (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Reservations by status', rank(by(d.reservations, (r) => r.status)), (v) => String(Math.round(v))));
    y = heading(doc, margin, y, 'Stays in the period');
    y = plainTable(doc, margin, y + 2, ['Measure', 'Value'], [['New guest records', count(d.guests.length)], ['Reservations created', count(d.reservations.length)], ['Arrivals due', count(arrivals.length)], ['Departures due', count(departures.length)], ['Average length of stay', stays.length ? `${avgStay.toFixed(1)} nights` : '-'], ['Cancelled or no-show', count(cancelled.length)]]);
    y = heading(doc, margin, y, 'Service requests by status');
    y = plainTable(doc, margin, y + 2, ['Status', 'Requests', 'Share'], Object.entries(by(d.services, (s) => s.status)).map(([k, v]) => [k, count(v.length), pct(v.length, d.services.length)]));
    y = heading(doc, margin, y, 'Service requests by type');
    return plainTable(doc, margin, y + 2, ['Type', 'Requests', 'Completed'], types.map((t) => [t.label, count(t.value), count(d.services.filter((s) => (s.service_type || s.type || s.category) === t.label && is(s.status, 'completed')).length)]));
  });

  // 14 Controls
  add('Controls and risk', (y) => {
    const open = d.flags.filter((f) => f.status === 'open');
    const high = open.filter((f) => f.severity === 'high');
    const atRisk = sum(open, (f) => f.amount);
    const decided = d.approvals.filter((a) => a.status !== 'pending');
    y = paragraph(doc, margin, y, `The system's automatic checks have raised ${plural(d.flags.length, 'red flag', 'red flags')} in total; ${open.length} ${open.length === 1 ? 'is' : 'are'} still open, ${high.length} of high severity, with ${GHS(atRisk)} of value attached to the open ones. ` +
      `Cash differences for the period total ${GHS(L?.cash_over_short)}. Open flags should be reviewed and resolved or explained by the responsible manager.`);
    y = paragraph(doc, margin, y, `Sensitive actions need a second person: ${plural(d.approvals.length, 'approval request was', 'approval requests were')} made in the period, ${decided.filter((a) => a.status === 'approved').length} approved, ${decided.filter((a) => a.status === 'rejected').length} rejected and ${d.approvals.length - decided.length} still pending. ` +
      `Administrators voided ${plural(d.cashUpVoids.length, 'cash-up', 'cash-ups')} and deleted ${plural(d.paymentDeletions.length, 'duplicate payment', 'duplicate payments')}; each is recorded permanently with a reason.`);
    y = chartRow(doc, margin, y, (x, yy, w, h) => pieChart(doc, x, yy, w, h, 'Open flags by severity', ['high', 'medium', 'low'].map((k, n) => ({ label: k, value: open.filter((f) => f.severity === k).length, color: [PALETTE[0], PALETTE[2], PALETTE[6]][n] })), (v) => String(Math.round(v))),
      (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Flags by rule', rank(by(d.flags, (f) => String(f.rule).replace(/_/g, ' '))), (v) => String(Math.round(v))));
    y = chartRow(doc, margin, y, (x, yy, w, h) => lineChart(doc, x, yy, w, h, 'Red flags detected per day', dayLabels, [{ name: 'Flags', values: dailyTotals(d.flags, 'detected_at', () => 1, dayList) }], (v) => String(Math.round(v))),
      (x, yy, w, h) => pieChart(doc, x, yy, w, h, 'Approval requests by kind', rank(by(d.approvals, (a) => a.kind)), (v) => String(Math.round(v))));
    y = heading(doc, margin, y, 'Open red flags');
    y = plainTable(doc, margin, y + 2, ['Detected', 'Rule', 'Severity', 'Summary', 'Amount'], open.slice(0, 25).map((f) => [format(new Date(f.detected_at), 'd MMM'), String(f.rule).replace(/_/g, ' '), f.severity, f.summary, f.amount == null ? '' : GHS(f.amount)]), { numeric: [4] });
    y = heading(doc, margin, y, 'Approval requests');
    y = plainTable(doc, margin, y + 2, ['Kind', 'Requests', 'Approved', 'Rejected', 'Pending', 'Value'], Object.entries(by(d.approvals, (a) => a.kind)).map(([k, v]) => [k, count(v.length), count(v.filter((a) => a.status === 'approved').length), count(v.filter((a) => a.status === 'rejected').length), count(v.filter((a) => a.status === 'pending').length), GHS(sum(v, (a) => a.amount))]), { numeric: [1, 2, 3, 4, 5] });
    y = heading(doc, margin, y, 'Administrator corrections');
    return plainTable(doc, margin, y + 2, ['Action', 'Count'], [['Cash-ups voided', count(d.cashUpVoids.length)], ['Duplicate payments deleted', count(d.paymentDeletions.length)]]);
  });

  // 15 Notes
  add('Notes and definitions', (y) => bullets(doc, margin, y, [
    'Figures are read live from the system when this report is generated. A section that shows nothing means nothing was recorded for the period, or the person generating the report cannot see that data.',
    'Revenue, taxes, receipts, occupancy, ADR and RevPAR come from the same ledger-backed report as the Accounting page. Prices are tax-inclusive; levies are shown separately.',
    'Profit and loss, balance sheet and trial balance are taken from the general ledger. The balance sheet is as at the last day of the period.',
    'Occupancy = room nights sold / room nights available. ADR = room revenue / room nights sold. RevPAR = room revenue / room nights available. Room nights are counted from guest check-outs.',
    'Matters for the board are generated from the data: an out-of-balance ledger, a net loss, cash shortages, open high-severity flags, unresolved urgent tickets (high priority); unpaid supplier invoices, low stock, pending approvals, unclosed months, occupancy under 40% (medium); draft payroll and administrator corrections (low).',
    'Daily charts group records by the day they were created. Pie charts show the share of each category; bar charts compare totals; line charts show the trend through the period.',
    'Amounts are in Ghana cedis (shown as GHS in this PDF). The accounting day closes at 12:00 AM Africa/Accra.']));

  sections.forEach(([title, fn], i) => {
    doc.addPage();
    const y = sectionHead(doc, margin, i + 1, title);
    fn(y);
  });
}
