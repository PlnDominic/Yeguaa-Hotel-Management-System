// Printable Goods Received Note. `grn` is a goods_receipts row, `order` the purchase order with its lines,
// `received` the lines of this receipt ({ po_item_id, quantity }) and `itemName(id)` / `supplier` give the names.
const esc = (v) => String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const money = (n) => `GH₵${(Number(n) || 0).toFixed(2)}`;

export const grnHtml = ({ grn, order, received, supplier, itemName }) => {
  const lines = (order?.inventory_purchase_order_items || []).map((l) => {
    const now = received.filter((r) => r.po_item_id === l.id).reduce((t, r) => t + Number(r.quantity), 0);
    if (!now) return '';
    return `<tr><td>${esc(itemName(l.item_id))}</td><td class="r">${l.quantity}</td><td class="r">${now}</td><td class="r">${money(l.unit_price)}</td><td class="r">${money(now * Number(l.unit_price))}</td></tr>`;
  }).join('');
  const total = (order?.inventory_purchase_order_items || []).reduce((t, l) => t + received.filter((r) => r.po_item_id === l.id).reduce((a, r) => a + Number(r.quantity), 0) * Number(l.unit_price), 0);
  return `<!doctype html><html><head><meta charset="utf-8"><title>GRN-${esc(grn.grn_no)}</title>
<style>body{font:13px Arial,sans-serif;margin:24px;color:#111}h1{margin:0 0 4px}table{width:100%;border-collapse:collapse;margin-top:12px}
th,td{border:1px solid #bbb;padding:6px 8px;text-align:left}.r{text-align:right}.meta td{border:none;padding:2px 8px 2px 0}.sig{display:flex;gap:24px;margin-top:48px}
.sig div{flex:1;border-top:1px solid #111;padding-top:4px;font-size:12px}</style></head><body>
<h1>Yeguaa Hotel</h1><h2>Goods Received Note GRN-${esc(grn.grn_no)}</h2>
<table class="meta"><tr><td><strong>Date</strong></td><td>${esc(new Date(grn.received_at).toLocaleString())}</td><td><strong>Supplier</strong></td><td>${esc(supplier)}</td></tr>
<tr><td><strong>Waybill no.</strong></td><td>${esc(grn.waybill_no || '-')}</td><td><strong>Delivery note no.</strong></td><td>${esc(grn.delivery_note_no || '-')}</td></tr>
<tr><td><strong>Delivered by</strong></td><td>${esc(grn.delivered_by || '-')}</td><td><strong>Order</strong></td><td>${esc(String(order?.id || '').slice(0, 8))}</td></tr></table>
<table><thead><tr><th>Item</th><th class="r">Ordered</th><th class="r">Received now</th><th class="r">Unit price</th><th class="r">Value</th></tr></thead><tbody>${lines}</tbody>
<tfoot><tr><th colspan="4" class="r">Total received</th><th class="r">${money(total)}</th></tr></tfoot></table>
${grn.note ? `<p><strong>Note:</strong> ${esc(grn.note)}</p>` : ''}
<div class="sig"><div>Received by: ${esc(grn.received_by_name || '')}</div><div>Store keeper</div><div>Supplier's representative</div></div>
<script>window.onload=function(){window.print()}</script></body></html>`;
};

export const printGrn = (data) => {
  const win = window.open('', '_blank', 'width=800,height=900');
  if (!win) return false;
  win.document.write(grnHtml(data));
  win.document.close();
  return true;
};
