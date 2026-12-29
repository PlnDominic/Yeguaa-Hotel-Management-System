// Printable Purchase Order. `order` is a purchase order row with inventory_purchase_order_items; `supplier`, `createdBy`
// and `approvedBy` are names; `itemName(id)` gives item names.
const esc = (v) => String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const money = (n) => `GH₵${(Number(n) || 0).toFixed(2)}`;

export const purchaseOrderHtml = ({ order, supplier, createdBy = '', approvedBy = '', itemName }) => {
  const lines = order?.inventory_purchase_order_items || [];
  const total = lines.reduce((t, l) => t + Math.round(Number(l.quantity) * Number(l.unit_price) * 100) / 100, 0);
  const rows = lines.map((l, i) => `<tr><td>${i + 1}</td><td>${esc(itemName(l.item_id))}</td><td class="r">${esc(l.quantity)}</td><td class="r">${money(l.unit_price)}</td><td class="r">${money(Number(l.quantity) * Number(l.unit_price))}</td><td class="r">${esc(l.received_quantity || 0)}</td></tr>`).join('');
  const ref = String(order?.id || '').slice(0, 8).toUpperCase();
  return `<!doctype html><html><head><meta charset="utf-8"><title>Purchase order ${esc(ref)}</title>
<style>body{font:13px Arial,sans-serif;margin:24px;color:#111}h1{margin:0 0 4px}table{width:100%;border-collapse:collapse;margin-top:12px}
th,td{border:1px solid #bbb;padding:6px 8px;text-align:left}.r{text-align:right}.meta td{border:none;padding:2px 8px 2px 0}.sig{display:flex;gap:24px;margin-top:48px}
.sig div{flex:1;border-top:1px solid #111;padding-top:4px;font-size:12px}</style></head><body>
<h1>Yeguaa Hotel</h1><h2>Purchase Order ${esc(ref)}</h2>
<table class="meta"><tr><td><strong>Date</strong></td><td>${esc(new Date(order.created_at).toLocaleString())}</td><td><strong>Supplier</strong></td><td>${esc(supplier)}</td></tr>
<tr><td><strong>Status</strong></td><td>${esc(order.status)}</td><td><strong>Expected delivery</strong></td><td>${esc(order.expected_delivery_date ? new Date(order.expected_delivery_date).toLocaleDateString() : '-')}</td></tr>
<tr><td><strong>Prepared by</strong></td><td>${esc(createdBy || '-')}</td><td><strong>Approved by</strong></td><td>${esc(approvedBy || (order.approved_at ? '-' : 'Not yet approved'))}</td></tr></table>
<table><thead><tr><th>#</th><th>Item</th><th class="r">Quantity</th><th class="r">Unit price</th><th class="r">Amount</th><th class="r">Received</th></tr></thead><tbody>${rows}</tbody>
<tfoot><tr><th colspan="4" class="r">Total</th><th class="r">${money(total)}</th><th></th></tr></tfoot></table>
${order.notes ? `<p><strong>Notes:</strong> ${esc(order.notes)}</p>` : ''}
<div class="sig"><div>Prepared by: ${esc(createdBy)}</div><div>Approved by: ${esc(approvedBy)}</div><div>Supplier's acknowledgement</div></div>
<script>window.onload=function(){window.print()}</script></body></html>`;
};

export const printPurchaseOrder = (data) => {
  const win = window.open('', '_blank', 'width=800,height=900');
  if (!win) return false;
  win.document.write(purchaseOrderHtml(data));
  win.document.close();
  return true;
};
