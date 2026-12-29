import React, { useState } from 'react';
import { FaPrint, FaCheck, FaTimes, FaTruckLoading, FaEdit, FaTrash } from 'react-icons/fa';
import DashboardLayout from './DashboardLayout';
import supabase from '../supabaseClient';
import { printGrn } from '../utils/grnPrint';
import { printPurchaseOrder } from '../utils/purchaseOrderPrint';
import { Field, Grid, Notice, Tabs, fmtTime, money, names, today, useAction, useFinanceStyles, useLoad } from './finance/shared';
import { DateField } from './ui/DateField';

import Select from './ui/Select';
const ProcurementPage = () => {
  const s = useFinanceStyles();
  const [tab, setTab] = useState('orders');
  const { busy, message, setMessage, run } = useAction();
  const [who] = useLoad(names, []);

  const [suppliers, reloadSuppliers] = useLoad(async () => (await supabase.from('inventory_suppliers').select('id, name').order('name')).data || [], []);
  const [items] = useLoad(async () => ((await supabase.from('inventory_items').select('*').order('name')).data || []).filter((i) => i.is_active !== false), []);
  const [orders, reloadOrders] = useLoad(async () => (await supabase.from('inventory_purchase_orders').select('*, inventory_purchase_order_items(*)').order('created_at', { ascending: false }).limit(60)).data || [], []);
  const [invoices, reloadInvoices] = useLoad(async () => (await supabase.from('supplier_invoices').select('*').order('created_at', { ascending: false }).limit(60)).data || [], []);
  const [receipts, reloadReceipts] = useLoad(async () => (await supabase.from('goods_receipts').select('*, goods_receipt_items(po_item_id, quantity)').order('grn_no', { ascending: false }).limit(60)).data || [], []);
  const [counts, reloadCounts] = useLoad(async () => (await supabase.from('stock_counts').select('*').order('counted_at', { ascending: false }).limit(50)).data || [], []);

  const supplierName = (id) => (suppliers || []).find((x) => x.id === id)?.name || '';
  const itemName = (id) => (items || []).find((x) => x.id === id)?.name || '';

  // --- new order ---
  const [po, setPo] = useState({ supplier_id: '', lines: [{ item_id: '', quantity: '', unit_price: '' }] });
  const [newSupplier, setNewSupplier] = useState('');
  const setLine = (i, patch) => setPo({ ...po, lines: po.lines.map((l, k) => (k === i ? { ...l, ...patch } : l)) });
  const [editingId, setEditingId] = useState(null);   // an unapproved order being changed in the form below
  const startEdit = (o) => {
    setEditingId(o.id);
    setPo({ supplier_id: o.supplier_id || '', lines: (o.inventory_purchase_order_items || []).map((l) => ({ id: l.id, item_id: l.item_id, quantity: String(l.quantity), unit_price: String(l.unit_price) })) });
    setMessage(null);
    if (typeof window !== 'undefined') window.scrollTo({ top: 0, behavior: 'smooth' });
  };
  const stopEdit = () => { setEditingId(null); setPo({ supplier_id: '', lines: [{ item_id: '', quantity: '', unit_price: '' }] }); };
  // Save: add the new lines first, then remove the old ones, so a failure never leaves the order empty.
  const saveEdit = async () => {
    const lines = po.lines.filter((l) => l.item_id && Number(l.quantity) > 0);
    if (!lines.length) return setMessage({ ok: false, text: 'Add at least one item.' });
    const old = (orderOf(editingId)?.inventory_purchase_order_items || []).map((l) => l.id);
    const r = await run(async () => {
      const a = await supabase.from('inventory_purchase_orders').update({ supplier_id: po.supplier_id }).eq('id', editingId);
      if (a.error) return a;
      const b = await supabase.from('inventory_purchase_order_items').insert(lines.map((l) => ({ purchase_order_id: editingId, item_id: l.item_id, quantity: Number(l.quantity), unit_price: Number(l.unit_price) || 0 })));
      if (b.error) return b;
      return old.length ? supabase.from('inventory_purchase_order_items').delete().in('id', old) : b;
    }, 'Order updated. It still needs approval.');
    if (r) { stopEdit(); reloadOrders(); }
  };
  const createOrder = (e) => {
    e.preventDefault();
    if (editingId) return saveEdit();
    const lines = po.lines.filter((l) => l.item_id && Number(l.quantity) > 0);
    if (!lines.length) return setMessage({ ok: false, text: 'Add at least one item.' });
    run(() => supabase.rpc('create_purchase_order', {
      p_supplier: po.supplier_id,
      p_items: lines.map((line) => ({
        item_id: line.item_id,
        quantity: Number(line.quantity),
        unit_price: Number(line.unit_price) || 0
      }))
    }), 'Order created. A manager other than you must approve it before goods can be received.').then((r) => { if (r) { setPo({ supplier_id: po.supplier_id, lines: [{ item_id: '', quantity: '', unit_price: '' }] }); reloadOrders(); } });
  };

  // --- receive goods ---
  const [receiving, setReceiving] = useState(null);   // { order, qty: {lineId: n} }
  const receive = () => {
    const picked = Object.entries(receiving.qty).filter(([, q]) => Number(q) > 0).map(([id, q]) => ({ po_item_id: id, quantity: Number(q) }));
    run(() => supabase.rpc('receive_goods', {
      p_po: receiving.order.id, p_items: picked, p_note: receiving.note || null,
      p_waybill_no: receiving.waybill || null, p_delivery_note_no: receiving.deliveryNote || null, p_delivered_by: receiving.deliveredBy || null
    }), 'Goods received and stock updated. Print the goods received note from the Goods received tab.').then((r) => { if (r) { setReceiving(null); reloadOrders(); reloadReceipts(); } });
  };
  const orderOf = (id) => (orders || []).find((o) => o.id === id);
  const iconBtn = 'am-btn-icon';
  const printOrder = (o) => {
    if (!printPurchaseOrder({ order: o, supplier: supplierName(o.supplier_id), createdBy: who?.[o.created_by] || '', approvedBy: who?.[o.approved_by] || '', itemName })) {
      setMessage({ ok: false, text: 'Allow pop-ups to print the order.' });
    }
  };
  // Every action shows on every order; the ones that do not apply are greyed out and say why in their tooltip.
  const orderButtons = (o) => {
    const open = ['draft', 'pending'].includes(o.status);
    const mine = o.created_by && o.created_by === s.user?.id;
    const isAdmin = ['admin', 'administrator'].includes(s.user?.role);
    const needOpen = open ? '' : `Only orders waiting for approval can be changed (this one is ${o.status}).`;
    const needMgr = s.isManager ? '' : 'Only a manager can do this.';
    return [
      { key: 'print', title: 'Print order', cls: 'is-print', icon: <FaPrint />, ok: true, onClick: () => printOrder(o) },
      { key: 'approve', title: 'Approve order', cls: 'is-approve', icon: <FaCheck />,
        ok: open && s.isManager && !!o.created_by && (!mine || isAdmin),
        why: needOpen || needMgr || (mine && !isAdmin ? 'You created this order. A different manager or an admin must approve it.' : 'This order cannot be approved.'),
        onClick: () => run(() => supabase.rpc('approve_purchase_order', { p_po: o.id }), 'Order approved.').then(reloadOrders) },
      { key: 'edit', title: 'Edit order', cls: 'is-edit', icon: <FaEdit />, ok: open && s.isManager, why: needOpen || needMgr, onClick: () => startEdit(o) },
      { key: 'receive', title: 'Receive goods', cls: 'is-receive', icon: <FaTruckLoading />, ok: ['approved', 'ordered'].includes(o.status),
        why: o.status === 'received' ? 'All goods on this order have been received.' : o.status === 'cancelled' ? 'This order was cancelled.' : 'Approve the order before receiving goods.',
        onClick: () => setReceiving({ order: o, qty: {}, waybill: '', deliveryNote: '', deliveredBy: '', note: '' }) },
      { key: 'cancel', title: 'Cancel order', cls: 'is-cancel', icon: <FaTimes />, ok: open && s.isManager, why: needOpen || needMgr,
        onClick: () => { if (window.confirm('Cancel this purchase order? It cannot be approved or received afterwards.')) run(() => supabase.from('inventory_purchase_orders').update({ status: 'cancelled' }).eq('id', o.id), 'Order cancelled.').then(reloadOrders); } },
      { key: 'delete', title: 'Delete order', cls: 'is-delete', icon: <FaTrash />, ok: open && s.isManager, why: needOpen || needMgr,
        onClick: () => { if (window.confirm('Delete this purchase order permanently? This cannot be undone. (Use Cancel order to keep a record of it.)')) run(async () => { const a = await supabase.from('inventory_purchase_order_items').delete().eq('purchase_order_id', o.id); return a.error ? a : supabase.from('inventory_purchase_orders').delete().eq('id', o.id); }, 'Order deleted.').then((r) => { if (r && editingId === o.id) stopEdit(); reloadOrders(); }); } },
    ];
  };
  const printReceipt = (g) => {
    if (!printGrn({ grn: g, order: orderOf(g.purchase_order_id), received: g.goods_receipt_items || [], supplier: supplierName(orderOf(g.purchase_order_id)?.supplier_id), itemName })) {
      setMessage({ ok: false, text: 'Allow pop-ups to print the note.' });
    }
  };

  // --- document checks before payment ---
  const [docs, setDocs] = useState(null);   // { invoice, proforma, proformaRef, tax, taxRef, waybill, waybillRef }
  const openDocs = (v) => setDocs({ invoice: v, proforma: !!v.proforma_checked, proformaRef: v.proforma_ref || '', tax: !!v.tax_invoice_checked, taxRef: v.tax_invoice_ref || '', waybill: !!v.waybill_checked, waybillRef: v.waybill_ref || '' });
  const saveDocs = () => run(() => supabase.rpc('set_invoice_documents', {
    p_invoice: docs.invoice.id, p_proforma: docs.proforma, p_proforma_ref: docs.proformaRef, p_tax_invoice: docs.tax, p_tax_invoice_ref: docs.taxRef, p_waybill: docs.waybill, p_waybill_ref: docs.waybillRef
  }), (r) => ((r.data?.warnings || []).length ? `Saved. Check: ${r.data.warnings.join('; ')}.` : r.data?.complete ? 'All documents checked. The invoice can be paid.' : 'Saved. Payment needs all three documents checked.'))
    .then((r) => { if (r) { setDocs(null); reloadInvoices(); } });
  const docsDone = (v) => v.proforma_checked && v.tax_invoice_checked && v.waybill_checked;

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
      (r) => (r.data?.queued ? 'Count saved on this device. It is checked against the books when it uploads.' : Number(r.data?.difference) === 0 ? 'Count matches the books.' : `Difference of ${r.data?.difference} against ${r.data?.expected} expected. Management has been told.`))
      .then((result) => { if (result) { setSc({ ...sc, counted: '', note: '' }); reloadCounts(); } });
  };

  return (
    <DashboardLayout activeLink="Procurement" title="Procurement">
      <div className="space-y-4 p-4 md:p-6">
        <Tabs s={s} value={tab} onChange={(t) => { setTab(t); setMessage(null); }} tabs={[['orders', 'Purchase orders'], ['grn', 'Goods received'], ['invoices', 'Supplier invoices'], ['counts', 'Stock counts']]} />
        <Notice message={message} />

        {tab === 'orders' && (
          <>
            {s.isManager && (
              <form onSubmit={createOrder} className={`space-y-3 rounded-xl border p-4 ${s.card}`}>
                <strong>{editingId ? 'Edit purchase order' : 'New purchase order'}</strong>
                <div className="flex flex-wrap items-end gap-3">
                  <Field s={s} label="Supplier"><Select className={s.input} value={po.supplier_id} onChange={(e) => setPo({ ...po, supplier_id: e.target.value })} required><option value="">Choose…</option>{(suppliers || []).map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}</Select></Field>
                    <span className="flex items-end gap-2">
                      <Field s={s} label="New supplier"><input className={s.input} value={newSupplier} onChange={(e) => setNewSupplier(e.target.value)} /></Field>
                      <button type="button" className={s.ghost} disabled={!newSupplier.trim()} onClick={() => run(() => supabase.from('inventory_suppliers').insert({ name: newSupplier.trim() }), 'Supplier added.').then(() => { setNewSupplier(''); reloadSuppliers(); })}>Add</button>
                    </span>
                </div>
                {po.lines.map((l, i) => (
                  <div key={i} className="grid grid-cols-6 gap-2">
                    <Select className={`${s.input} col-span-3`} value={l.item_id} onChange={(e) => setLine(i, { item_id: e.target.value, unit_price: l.unit_price || String((items || []).find((x) => x.id === e.target.value)?.unit_cost || '') })}><option value="">Item…</option>{(items || []).map((x) => <option key={x.id} value={x.id}>{x.name} ({x.unit_of_measure})</option>)}</Select>
                    <input className={s.input} type="number" min="0" step="0.01" placeholder="Qty" value={l.quantity} onChange={(e) => setLine(i, { quantity: e.target.value })} />
                    <input className={`${s.input} col-span-2`} type="number" min="0" step="0.01" placeholder="Unit price (GH₵)" value={l.unit_price} onChange={(e) => setLine(i, { unit_price: e.target.value })} />
                  </div>
                ))}
                <div className="flex gap-2">
                  <button type="button" className={s.ghost} onClick={() => setPo({ ...po, lines: [...po.lines, { item_id: '', quantity: '', unit_price: '' }] })}>Add line</button>
                  <button type="submit" className={s.primary} disabled={busy}>{editingId ? 'Save changes' : 'Create order'}</button>
                  {editingId && <button type="button" className={s.ghost} onClick={stopEdit}>Cancel edit</button>}
                </div>
              </form>
            )}

            <Grid s={s} head={['Created', 'Supplier', 'Lines', 'Total', 'Status', 'By', 'Actions']}
              rows={(orders || []).map((o) => {
                const lines = o.inventory_purchase_order_items || [];
                const total = lines.reduce((t, l) => t + Number(l.quantity) * Number(l.unit_price), 0);
                return [fmtTime(o.created_at), supplierName(o.supplier_id), lines.map((l) => `${itemName(l.item_id)} ${l.received_quantity || 0}/${l.quantity}`).join(', '), money(total), o.status, who?.[o.created_by] || '',
                  <span key={o.id} className="flex flex-nowrap gap-2 min-w-max">
                    {orderButtons(o).map((b) => (
                      <button key={b.key} type="button" className={`${s.ghost} ${iconBtn} ${b.cls}`} title={b.ok ? b.title : b.why} aria-label={b.title} disabled={!b.ok || busy} onClick={b.onClick}>{b.icon}</button>
                    ))}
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
                <div className="grid gap-3 md:grid-cols-4">
                  <Field s={s} label="Waybill no."><input className={s.input} value={receiving.waybill} onChange={(e) => setReceiving({ ...receiving, waybill: e.target.value })} /></Field>
                  <Field s={s} label="or Delivery note no."><input className={s.input} value={receiving.deliveryNote} onChange={(e) => setReceiving({ ...receiving, deliveryNote: e.target.value })} /></Field>
                  <Field s={s} label="Delivered by"><input className={s.input} value={receiving.deliveredBy} onChange={(e) => setReceiving({ ...receiving, deliveredBy: e.target.value })} /></Field>
                  <Field s={s} label="Note"><input className={s.input} value={receiving.note} onChange={(e) => setReceiving({ ...receiving, note: e.target.value })} /></Field>
                </div>
                <p className={`text-xs ${s.muted}`}>The supplier's waybill or delivery note number is required. You are recorded as the receiver.</p>
                <div className="flex gap-2"><button type="button" className={s.primary} disabled={busy} onClick={receive}>Confirm receipt</button><button type="button" className={s.ghost} onClick={() => setReceiving(null)}>Cancel</button></div>
              </div>
            )}
          </>
        )}

        {tab === 'grn' && (
          <Grid s={s} head={['GRN', 'Received', 'Supplier', 'Waybill / delivery note', 'Delivered by', 'Received by', '']}
            rows={(receipts || []).map((g) => [`GRN-${g.grn_no}`, fmtTime(g.received_at), supplierName(orderOf(g.purchase_order_id)?.supplier_id), [g.waybill_no, g.delivery_note_no].filter(Boolean).join(' / ') || '—', g.delivered_by || '', g.received_by_name || who?.[g.received_by] || '',
              <button key={g.id} type="button" className={s.ghost} onClick={() => printReceipt(g)}>Print</button>])} />
        )}

        {tab === 'invoices' && (
          <>
            {s.isFinance && (
              <form onSubmit={submitInvoice} className={`space-y-3 rounded-xl border p-4 ${s.card}`}>
                <strong>Enter a supplier invoice</strong>
                <p className={`text-sm ${s.muted}`}>Choose the order it belongs to. Quantities start at what was received; change prices to match the invoice. Anything that does not match the order or the goods received is flagged.</p>
                <div className="grid gap-3 md:grid-cols-4">
                  <Field s={s} label="Purchase order"><Select className={s.input} value={inv.po_id} onChange={(e) => pickOrder(e.target.value)}><option value="">None (flagged)…</option>{(orders || []).filter((o) => ['ordered', 'received', 'approved'].includes(o.status)).map((o) => <option key={o.id} value={o.id}>{supplierName(o.supplier_id)} · {new Date(o.created_at).toLocaleDateString()}</option>)}</Select></Field>
                  <Field s={s} label="Supplier"><Select className={s.input} value={inv.supplier_id} onChange={(e) => setInv({ ...inv, supplier_id: e.target.value })} required><option value="">Choose…</option>{(suppliers || []).map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}</Select></Field>
                  <Field s={s} label="Invoice number"><input className={s.input} value={inv.invoice_no} onChange={(e) => setInv({ ...inv, invoice_no: e.target.value })} required /></Field>
                  <Field s={s} label="Invoice date"><DateField className={s.input} value={inv.invoice_date} onChange={(e) => setInv({ ...inv, invoice_date: e.target.value })} /></Field>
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
            <Grid s={s} head={['Entered', 'Supplier', 'Invoice', 'Total', 'Status', 'Documents', 'Issues', '']}
              rows={(invoices || []).map((v) => [fmtTime(v.created_at), supplierName(v.supplier_id), v.invoice_no, money(v.total), v.status, ['Proforma', 'Tax invoice', 'Waybill'].map((n, i) => `${[v.proforma_checked, v.tax_invoice_checked, v.waybill_checked][i] ? '☑' : '☐'} ${n}`).join('  '), (v.issues || []).join('; '),
                <span key={v.id} className="flex gap-2">
                  {['matched', 'flagged'].includes(v.status) && s.isManager && <><button type="button" className={s.ghost} onClick={() => decideInvoice(v, false)}>Approve</button><button type="button" className={s.ghost} onClick={() => decideInvoice(v, true)}>Reject</button></>}
                  {s.isFinance && ['matched', 'flagged', 'approved'].includes(v.status) && <button type="button" className={s.ghost} onClick={() => openDocs(v)}>Check documents</button>}
                  {v.status === 'approved' && s.isFinance && <button type="button" className={s.ghost} disabled={!docsDone(v)} title={docsDone(v) ? '' : 'Check the proforma invoice, tax invoice and waybill first'} onClick={() => payInvoice(v)}>Pay</button>}
                </span>])} />
          </>
        )}

        {tab === 'invoices' && docs && (
          <div className={`space-y-3 rounded-xl border p-4 ${s.card}`}>
            <strong>Documents for invoice {docs.invoice.invoice_no}</strong>
            <p className={`text-sm ${s.muted}`}>Tick each document only when you have the paper in hand, and write its number. All three must be checked before the invoice can be paid.</p>
            {[['proforma', 'proformaRef', 'Proforma invoice'], ['tax', 'taxRef', 'Tax invoice'], ['waybill', 'waybillRef', 'Waybill']].map(([flag, ref, label]) => (
              <div key={flag} className="grid grid-cols-4 items-center gap-2 text-sm">
                <label className="col-span-1 flex items-center gap-2"><input type="checkbox" checked={docs[flag]} onChange={(e) => setDocs({ ...docs, [flag]: e.target.checked })} /> {label}</label>
                <input className={`${s.input} col-span-3`} placeholder={`${label} number`} disabled={!docs[flag]} value={docs[ref]} onChange={(e) => setDocs({ ...docs, [ref]: e.target.value })} />
              </div>
            ))}
            <div className="flex gap-2"><button type="button" className={s.primary} disabled={busy} onClick={saveDocs}>Save</button><button type="button" className={s.ghost} onClick={() => setDocs(null)}>Cancel</button></div>
          </div>
        )}

        {tab === 'counts' && (
          <>
            <form onSubmit={doCount} className={`flex flex-wrap items-end gap-3 rounded-xl border p-4 ${s.card}`}>
              <Field s={s} label="Item"><Select className={s.input} value={sc.item_id} onChange={(e) => setSc({ ...sc, item_id: e.target.value })} required><option value="">Choose…</option>{(items || []).map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}</Select></Field>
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
