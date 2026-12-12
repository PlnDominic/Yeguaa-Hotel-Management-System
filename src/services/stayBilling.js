import supabase, { clearSessionReadCache } from '../supabaseClient';
import { clearOfflineData } from '../offline';

export const notifyBillingChanged = async () => {
  clearSessionReadCache();
  await clearOfflineData();
  window.dispatchEvent(new Event('billing-updated'));
};

export const saveStayInvoice = async (invoice, items, id = null) => {
  const { data, error } = await supabase.rpc('save_stay_invoice', {
    p_invoice: invoice,
    p_items: items.map(item => ({
      name: item.name,
      price: Number(item.price),
      date: item.date,
      source: item.source || (item.isServiceRequest ? 'service' : 'invoice'),
      source_id: item.source_id || (item.isServiceRequest ? String(item.id) : null),
    })),
    p_id: id,
  });
  if (error) throw error;
  const saved = Array.isArray(data) && data.length === 1 ? data[0] : data;
  if (!saved?.id) throw new Error('Invoice was not saved');
  await notifyBillingChanged();
  return saved;
};
