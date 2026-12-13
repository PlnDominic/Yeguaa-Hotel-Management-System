import supabase, { clearSessionReadCache } from '../supabaseClient';
import { clearOfflineData } from '../offline';

export const notifyBillingChanged = async () => {
  clearSessionReadCache();
  await clearOfflineData();
  window.dispatchEvent(new Event('billing-updated'));
};

export const saveStayInvoice = async (invoice, items, id = null, { settled = false } = {}) => {
  const lines = items.map(item => ({
      name: item.name,
      price: Number(item.price),
      date: item.date,
      source: item.source || (item.isServiceRequest ? 'service' : 'invoice'),
      source_id: item.source_id || (item.isServiceRequest ? String(item.id) : null),
  }));
  // A settled invoice (administrators only) is edited by its own server function; the settlement and ledger stay as they were.
  const { data, error } = settled
    ? await supabase.rpc('admin_edit_settled_invoice', { p_id: id, p_invoice: invoice, p_items: lines })
    : await supabase.rpc('save_stay_invoice', { p_invoice: invoice, p_items: lines, p_id: id });
  if (error) throw error;
  const saved = Array.isArray(data) && data.length === 1 ? data[0] : data;
  if (!saved?.id) throw new Error('Invoice was not saved');
  await notifyBillingChanged();
  return saved;
};
