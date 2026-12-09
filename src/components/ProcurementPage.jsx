import React, { useState } from 'react';
import DashboardLayout from './DashboardLayout';
import supabase from '../supabaseClient';
import { Field, Grid, Notice, Tabs, fmtTime, money, names, today, useAction, useFinanceStyles, useLoad } from './finance/shared';

const ProcurementPage = () => {
  const s = useFinanceStyles();
  const [tab, setTab] = useState('orders');
  const { busy, message, setMessage, run } = useAction();
  const [who] = useLoad(names, []);

  const [suppliers, reloadSuppliers] = useLoad(async () => (await supabase.from('inventory_suppliers').select('id, name').order('name')).data || [], []);
  const [items] = useLoad(async () => (await supabase.from('inventory_items').select('id, name, unit_of_measure, unit_cost, current_stock').order('name')).data || [], []);
  const [orders, reloadOrders] = useLoad(async () => (await supabase.from('inventory_purchase_orders').select('*, inventory_purchase_order_items(*)').order('created_at', { ascending: false }).limit(60)).data || [], []);
  const [invoices, reloadInvoices] = useLoad(async () => (await supabase.from('supplier_invoices').select('*').order('created_at', { ascending: false }).limit(60)).data || [], []);
  const [counts, reloadCounts] = useLoad(async () => (await supabase.from('stock_counts').select('*').order('counted_at', { ascending: false }).limit(50)).data || [], []);

  const supplierName = (id) => (suppliers || []).find((x) => x.id === id)?.name || '';
  const itemName = (id) => (items || []).find((x) => x.id === id)?.name || '';

  // --- new order ---
  const [po, setPo] = useState({ supplier_id: '', lines: [{ item_id: '', quantity: '', unit_price: '' }] });
  const [newSupplier, setNewSupplier] = useState('');
  const setLine = (i, patch) => setPo({ ...po, lines: po.lines.map((l, k) => (k === i ? { ...l, ...patch } : l)) });
  const createOrder = (e) => {
    e.preventDefault();
    const lines = po.lines.filter((l) => l.item_id && Number(l.quantity) > 0);
    if (!lines.length) return setMessage({ ok: false, text: 'Add at least one item.' });
    run(async () => {
      const { data: order, error } = await supabase.from('inventory_purchase_orders').insert({ supplier_id: po.supplier_id, status: 'pending', created_by: s.user?.id }).select().single();
      if (error) throw error;
      const { error: lineError } = await supabase.from('inventory_purchase_order_items').insert(lines.map((l) => ({ purchase_order_id: order.id, item_id: l.item_id, quantity: Number(l.quantity), unit_price: Number(l.unit_price) || 0, total_price: Number(l.quantity) * (Number(l.unit_price) || 0) })));
      if (lineError) throw lineError;
      return { data: order };
    }, 'Order created. A manager other than you must approve it before goods can be received.').then((r) => { if (r) { setPo({ supplier_id: po.supplier_id, lines: [{ item_id: '', quantity: '', unit_price: '' }] }); reloadOrders(); } });
  };

  // --- receive goods ---
  const [receiving, setReceiving] = useState(null);   // { order, qty: {lineId: n} }
  const receive = () => {
    const picked = Object.entries(receiving.qty).filter(([, q]) => Number(q) > 0).map(([id, q]) => ({ po_item_id: id, quantity: Number(q) }));
    run(() => supabase.rpc('receive_goods', { p_po: receiving.order.id, p_items: picked, p_note: null }), 'Goods received. Stock has been updated.').then((r) => { if (r) { setReceiving(null); reloadOrders(); } });
  };

  // --- invoices ---
  const [inv, setInv] = useState({ supplier_id: '', po_id: '', invoice_no: '', invoice_date: today(), lines: [] });
  const [invResult, setInvResult] = useState(null);
  const pickOrder = (id) => {
    const order = (orders || []).find((o) => o.id === id);
    setInv({ ...inv, po_id: id, supplier_id: order?.supplier_id || inv.supplier_id,
      lines: (order?.inventory_purchase_order_items || []).map((l) => ({ po_item_id: l.id, description: itemName(l.item_id), quantity: String(l.received_quantity || 0), unit_price: String(l.unit_price) })) });
  };
  const setInvLine = (i, patch) => setInv({ ...inv, lines: inv.lines.map((l, k) => (k === i ? { ...l, ...patch } : l)) });
  const submitInvoice = (e) => {
    e.preventDefault();
    const lines = inv.lines.filter((l) => Number(l.quantity) > 0).map((l) => ({ po_item_id: l.po_item_id || null, description: l.description, quantity: Number(l.quantity), unit_price: Number(l.unit_price) }));
    run(() => supabase.rpc('submit_supplier_invoice', { p_supplier: inv.supplier_id, p_po: inv.po_id || null, p_invoice_no: inv.invoice_no, p_invoice_date: inv.invoice_date, p_items: lines }))
      .then((r) => { if (r?.data) { setInvResult(r.data); setInv({ ...inv, invoice_no: '', lines: [] , po_id: '' }); reloadInvoices(); } });
  };
  const decideInvoice = (invoice, reject) => {
    const note = window.prompt(reject ? 'Why is this invoice rejected?' : invoice.status === 'flagged' ? 'Why is this mismatched invoice accepted? (required)' : 'Note (optional)', '');
    if (note === null) return;
    run(() => supabase.rpc('approve_supplier_invoice', { p_invoice: invoice.id, p_note: note || null, p_reject: reject }), reject ? 'Invoice rejected.' : 'Invoice approved and posted to payables.').then(reloadInvoices);
  };
  const payInvoice = (invoice) => {
    const method = window.prompt('Pay by: cash, mobile_money or bank', 'bank');
    if (!method) return;
    const reference = method === 'cash' ? null : window.prompt('Payment reference (required for momo / bank)');
    run(() => supabase.rpc('pay_supplier_invoice', { p_invoice: invoice.id, p_method: method.trim(), p_reference: reference }), 'Payment recorded.').then(reloadInvoices);
  };

  // --- stock count ---
  const [sc, setSc] = useState({ item_id: '', counted: '', note: '' });
  const doCount = (e) => {
    e.preventDefault();
    run(() => supabase.rpc('record_stock_count', { p_item: sc.item_id, p_counted: Number(sc.counted), p_note: sc.note || null }),
      (r) => (Number(r.data?.difference) === 0 ? 'Count matches the books.' : `Difference of ${r.data?.difference} against ${r.data?.expected} expected. Management has been told.`))
      .then(() => { setSc({ ...sc, counted: '', note: '' }); reloadCounts(); });
  };

  return (
    <DashboardLayout activeLink="Procurement" title="Procurement">
      <div className="space-y-4 p-4 md:p-6">
        <Tabs s={s} value={tab} onChange={(t) => { setTab(t); setMessage(null); }} tabs={[['orders', 'Purchase orders'], ['invoices', 'Supplier invoices'], ['counts', 'Stock counts']]} />
        <Notice message={message} />

        {tab === 'orders' && (
          <>
            <form onSubmit={createOrder} className={`space-y-3 rounded-xl border p-4 ${s.card}`}>
              <strong>New purchase order</strong>
              <div className="flex flex-wrap items-end gap-3">
                <Field s={s} label="Supplier"><select className={s.input} value={po.supplier_id} onChange={(e) => setPo({ ...po, supplier_id: e.target.value })} required><option value="">Choose…</option>{(suppliers || []).map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}</select></Field>
                {s.isManager && (
                  <span className="flex items-end gap-2">
                    <Field s={s} label="New supplier"><input className={s.input} value={newSupplier} onChange={(e) => setNewSupplier(e.target.value)} /></Field>
                    <button type="button" className={s.ghost} disabled={!newSupplier.trim()} onClick={() => run(() => supabase.from('inventory_suppliers').insert({ name: newSupplier.trim() }), 'Supplier added.').then(() => { setNewSupplier(''); reloadSuppliers(); })}>Add</button>
                  </span>
                )}
              </div>
              {po.lines.map((l, i) => (
                <div key={i} className="grid grid-cols-6 gap-2">
                  <select className={`${s.input} col-span-3`} value={l.item_id} onChange={(e) => setLine(i, { item_id: e.target.value, unit_price: l.unit_price || String((items || []).find((x) => x.id === e.target.value)?.unit_cost || '') })}><option value="">Item…</option>{(items || []).map((x) => <option key={x.id} value={x.id}>{x.name} ({x.unit_of_measure})</option>)}</select>
                  <input className={s.input} type="number" min="0" step="0.01" placeholder="Qty" value={l.quantity} onChange={(e) => setLine(i, { quantity: e.target.value })} />
                  <input className={`${s.input} col-span-2`} type="number" min="0" step="0.01" placeholder="Unit price (GH₵)" value={l.unit_price} onChange={(e) => setLine(i, { unit_price: e.target.value })} />
                </div>
              ))}
              <div className="flex gap-2">
                <button type="button" className={s.ghost} onClick={() => setPo({ ...po, lines: [...po.lines, { item_id: '', quantity: '', unit_price: '' }] })}>Add line</button>
                <button type="submit" className={s.primary} disabled={busy}>Create order</button>
              </div>
            </form>

            <Grid s={s} head={['Created', 'Supplier', 'Lines', 'Total', 'Status', 'By', '']}
              rows={(orders || []).map((o) => {
                const lines = o.inventory_purchase_order_items || [];
                const total = lines.reduce((t, l) => t + Number(l.quantity) * Number(l.unit_price), 0);
                return [fmtTime(o.created_at), supplierName(o.supplier_id), lines.map((l) => `${itemName(l.item_id)} ${l.received_quantity || 0}/${l.quantity}`).join(', '), money(total), o.status, who?.[o.created_by] || '',
                  <span key={o.id} className="flex gap-2">
                    {['draft', 'pending'].includes(o.status) && s.isManager && <button type="button" className={s.ghost} disabled={busy} onClick={() => run(() => supabase.rpc('approve_purchase_order', { p_po: o.id }), 'Order approved.').then(reloadOrders)}>Approve</button>}
                    {['approved', 'ordered'].includes(o.status) && <button type="button" className={s.ghost} onClick={() => setReceiving({ order: o, qty: {} })}>Receive</button>}
                  </span>];
              })} />

            {receiving && (
              <div className={`space-y-3 rounded-xl border p-4 ${s.card}`}>
                <strong>Receive goods: {supplierName(receiving.order.supplier_id)}</strong>
                <p className={`text-sm ${s.muted}`}>Count what actually arrived. You can only receive up to what was ordered.</p>
                {receiving.order.inventory_purchase_order_items.map((l) => (
                  <div key={l.id} className="grid grid-cols-4 items-center gap-2 text-sm">
                    <span className="col-span-2">{itemName(l.item_id)}</span>
                    <span className={s.muted}>{l.received_quantity || 0} of {l.quantity} received</span>
                    <input className={s.input} type="number" min="0" step="0.01" placeholder="Arrived now" value={receiving.qty[l.id] || ''} onChange={(e) => setReceiving({ ...receiving, qty: { ...receiving.qty, [l.id]: e.target.value } })} />
                  </div>
                ))}
                <div className="flex gap-2"><button type="button" className={s.primary} disabled={busy} onClick={receive}>Confirm receipt</button><button type="button" className={s.ghost} onClick={() => setReceiving(null)}>Cancel</button></div>
              </div>
            )}
          </>
        )}

        {tab === 'invoices' && (
          <>
            {s.isFinance && (
              <form onSubmit={submitInvoice} className={`space-y-3 rounded-xl border p-4 ${s.card}`}>
                <strong>Enter a supplier invoice</strong>
                <p className={`text-sm ${s.muted}`}>Choose the order it belongs to. Quantities start at what was received; change prices to match the invoice. Anything that does not match the order or the goods received is flagged.</p>
                <div className="grid gap-3 md:grid-cols-4">
                  <Field s={s} label="Purchase order"><select className={s.input} value={inv.po_id} onChange={(e) => pickOrder(e.target.value)}><option value="">None (flagged)…</option>{(orders || []).filter((o) => ['ordered', 'received', 'approved'].includes(o.status)).map((o) => <option key={o.id} value={o.id}>{supplierName(o.supplier_id)} · {new Date(o.created_at).toLocaleDateString()}</option>)}</select></Field>
                  <Field s={s} label="Supplier"><select className={s.input} value={inv.supplier_id} onChange={(e) => setInv({ ...inv, supplier_id: e.target.value })} required><option value="">Choose…</option>{(suppliers || []).map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}</select></Field>
                  <Field s={s} label="Invoice number"><input className={s.input} value={inv.invoice_no} onChange={(e) => setInv({ ...inv, invoice_no: e.target.value })} required /></Field>
                  <Field s={s} label="Invoice date"><input type="date" className={s.input} value={inv.invoice_date} onChange={(e) => setInv({ ...inv, invoice_date: e.target.value })} /></Field>
                </div>
                {inv.lines.map((l, i) => (
                  <div key={i} className="grid grid-cols-6 gap-2">
                    <input className={`${s.input} col-span-3`} value={l.description} onChange={(e) => setInvLine(i, { description: e.target.value })} />
                    <input className={s.input} type="number" min="0" step="0.01" value={l.quantity} onChange={(e) => setInvLine(i, { quantity: e.target.value })} />
                    <input className={`${s.input} col-span-2`} type="number" min="0" step="0.01" value={l.unit_price} onChange={(e) => setInvLine(i, { unit_price: e.target.value })} />
                  </div>
                ))}
                <button type="button" className={s.ghost} onClick={() => setInv({ ...inv, lines: [...inv.lines, { po_item_id: null, description: '', quantity: '', unit_price: '' }] })}>Add line not on the order</button>{' '}
                <button type="submit" className={s.primary} disabled={busy || !inv.lines.length}>Match and save</button>
              </form>
            )}
            {invResult && (
              <div className={`rounded-xl border p-4 ${invResult.status === 'matched' ? 'border-emerald-300' : 'border-red-300'} ${s.card}`}>
                <strong>{invResult.status === 'matched' ? 'Matched the order and the goods received.' : 'Does not match:'}</strong>
                <ul className="mt-1 list-disc pl-5 text-sm">{(invResult.issues || []).map((m, i) => <li key={i}>{m}</li>)}</ul>
              </div>
            )}
            <Grid s={s} head={['Entered', 'Supplier', 'Invoice', 'Total', 'Status', 'Issues', '']}
              rows={(invoices || []).map((v) => [fmtTime(v.created_at), supplierName(v.supplier_id), v.invoice_no, money(v.total), v.status, (v.issues || []).join('; '),
                <span key={v.id} className="flex gap-2">
                  {['matched', 'flagged'].includes(v.status) && s.isManager && <><button type="button" className={s.ghost} onClick={() => decideInvoice(v, false)}>Approve</button><button type="button" className={s.ghost} onClick={() => decideInvoice(v, true)}>Reject</button></>}
                  {v.status === 'approved' && s.isFinance && <button type="button" className={s.ghost} onClick={() => payInvoice(v)}>Pay</button>}
                </span>])} />
          </>
        )}

        {tab === 'counts' && (
          <>
            <form onSubmit={doCount} className={`flex flex-wrap items-end gap-3 rounded-xl border p-4 ${s.card}`}>
              <Field s={s} label="Item"><select className={s.input} value={sc.item_id} onChange={(e) => setSc({ ...sc, item_id: e.target.value })} required><option value="">Choose…</option>{(items || []).map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}</select></Field>
              <Field s={s} label="Counted on the shelf"><input type="number" min="0" step="0.01" className={s.input} value={sc.counted} onChange={(e) => setSc({ ...sc, counted: e.target.value })} required /></Field>
              <Field s={s} label="Note"><input className={s.input} value={sc.note} onChange={(e) => setSc({ ...sc, note: e.target.value })} /></Field>
              <button type="submit" className={s.primary} disabled={busy}>Record count</button>
            </form>
            <Grid s={s} head={['When', 'Item', 'Counted', 'Expected', 'Difference', 'By']} rows={(counts || []).map((c) => [fmtTime(c.counted_at), itemName(c.item_id), c.counted, c.expected, c.difference, who?.[c.counted_by] || ''])} />
          </>
        )}
      </div>
    </DashboardLayout>
  );
};

export default ProcurementPage;
