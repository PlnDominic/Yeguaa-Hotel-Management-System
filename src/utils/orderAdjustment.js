// Discount / complimentary maths for an order. `adj` is { mode: 'none' | 'percent' | 'amount' | 'comp', value, reason }.
// Returns { gross, discount, total, isComplimentary, reason, error }. The database enforces the same rules (20261237).
export const ADJUSTMENT_MODES = [
  ['none', 'No discount'],
  ['percent', 'Discount %'],
  ['amount', 'Discount GH₵'],
  ['comp', 'Complimentary'],
];

export const applyAdjustment = (grossRaw, adj) => {
  const gross = Math.round((Number(grossRaw) || 0) * 100) / 100;
  const mode = adj?.mode || 'none';
  const reason = String(adj?.reason || '').trim();
  if (mode === 'none' || gross <= 0) return { gross, discount: 0, total: gross, isComplimentary: false, reason: '', error: '' };
  let discount = 0;
  if (mode === 'comp') discount = gross;
  else if (mode === 'percent') discount = Math.round(gross * (Number(adj.value) || 0)) / 100;
  else discount = Number(adj.value) || 0;
  discount = Math.round(discount * 100) / 100;
  let error = '';
  if (mode === 'percent' && (Number(adj.value) < 0 || Number(adj.value) > 100)) error = 'A percentage must be between 0 and 100.';
  else if (discount < 0) error = 'A discount cannot be negative.';
  else if (discount > gross) error = 'The discount cannot be more than the order total.';
  else if (mode !== 'comp' && discount === 0) return { gross, discount: 0, total: gross, isComplimentary: false, reason: '', error: '' };
  else if (reason.length < 5) error = mode === 'comp' ? 'Give a reason for the complimentary order.' : 'Give a reason for the discount.';
  return { gross, discount, total: Math.round((gross - discount) * 100) / 100, isComplimentary: mode === 'comp', reason, error };
};

// The columns to store on restaurant_orders for a given adjustment.
export const adjustmentColumns = (result) => ({
  total_amount: result.total,
  gross_amount: result.gross,
  discount_amount: result.discount,
  is_complimentary: result.isComplimentary,
  adjustment_reason: result.discount > 0 ? result.reason : null,
});

// Discounts and complimentary value in a list of orders (day-orders rows or restaurant_orders rows); cancelled orders are left out.
export const adjustmentTotals = (orders = []) => {
  const t = { discount: 0, complimentary: 0, discountOrders: 0, complimentaryOrders: 0 };
  for (const o of orders || []) {
    if (!o || o.status === 'cancelled') continue;
    const cents = Math.round((Number(o.discount ?? o.discount_amount) || 0) * 100);
    if (cents <= 0) continue;
    if (o.complimentary ?? o.is_complimentary) { t.complimentary += cents; t.complimentaryOrders += 1; } else { t.discount += cents; t.discountOrders += 1; }
  }
  t.discount /= 100; t.complimentary /= 100;
  return t;
};
