import React, { useCallback, useEffect, useMemo, useState } from 'react';
import toast from 'react-hot-toast';
import supabase from '../../supabaseClient';
import { useTheme } from '../../context/ThemeContext';
import { useUser } from '../../context/UserContext';
import { useInventory } from '../../context/InventoryContext';
import usePermission from '../../hooks/usePermission';

import Select from '../ui/Select';
const BADGE = { pending: 'bg-amber-100 text-amber-800', approved: 'bg-green-100 text-green-800', fulfilled: 'bg-blue-100 text-blue-800', rejected: 'bg-red-100 text-red-800' };
const DEFAULT_LOCATIONS = ['VIP pub', 'Housekeeping', 'Supermarket', 'Pool'];

// Store requisitions: a department asks the Main Store for items; the department head or a manager approves the
// quantities; a different person from the store issues them, which moves the stock to the department's location.
const StoreRequisitions = ({ location = null, title = 'New store requisition' }) => {
  const { theme } = useTheme();
  const dark = theme === 'dark';
  const { currentUser } = useUser();
  const { inventoryItems } = useInventory();
  const { can } = usePermission();
  const [requests, setRequests] = useState([]);
  const [locations, setLocations] = useState(DEFAULT_LOCATIONS);
  const [form, setForm] = useState({ deliver_to: location || '', notes: '', lines: [{ item_id: '', quantity: '' }] });
  const [approved, setApproved] = useState({});   // line id -> approved qty being typed
  const [busy, setBusy] = useState(false);
  const role = currentUser?.role;
  const isManager = ['admin', 'administrator', 'manager'].includes(role);
  const canIssue = isManager || can('inventory', 'create');

  const load = useCallback(async () => {
    const { data } = await supabase.from('inventory_requests').select('*, inventory_request_items(*)').order('created_at', { ascending: false }).limit(50);
    setRequests((data || []).filter((r) => !location || (r.deliver_to || r.department) === location));
    const { data: ds } = await supabase.from('department_stock').select('department_name');
    setLocations([...new Set([...DEFAULT_LOCATIONS, ...(ds || []).map((d) => d.department_name).filter((n) => n && n !== 'Main Store')])]);
  }, [location]);
  useEffect(() => { load(); }, [load]);

  const mayApprove = (r) => {
    const dept = `${r.deliver_to || ''} ${r.department || ''}`.toLowerCase();
    return isManager
      || (role === 'fb_manager' && /(food|beverage|f&b|bar|pub|restaurant|kitchen)/.test(dept))
      || (role === 'housekeeping_manager' && /(housekeeping|laundry|maintenance)/.test(dept));
  };

  const call = async (fn, args, ok) => {
    setBusy(true);
    const { error } = await supabase.rpc(fn, args);
    setBusy(false);
    if (error) { toast.error(error.message); return false; }
    toast.success(ok); load(); return true;
  };

  const submit = async (e) => {
    e.preventDefault();
    const items = form.lines.filter((l) => l.item_id && Number(l.quantity) > 0).map((l) => ({ item_id: l.item_id, quantity: Number(l.quantity) }));
    if (!items.length) { toast.error('Add at least one item'); return; }
    if (await call('submit_store_requisition', { p_items: items, p_deliver_to: form.deliver_to, p_notes: form.notes || null }, 'Requisition sent to the approver')) {
      setForm({ deliver_to: location || form.deliver_to, notes: '', lines: [{ item_id: '', quantity: '' }] });
    }
  };

  const approve = (r) => call('decide_store_requisition', {
    p_request: r.id, p_reject: false, p_note: null,
    p_lines: (r.inventory_request_items || []).map((l) => ({ line_id: l.id, quantity: Number(approved[l.id] ?? l.quantity_requested) })),
  }, 'Requisition approved');
  const reject = (r) => {
    const note = window.prompt('Why is this requisition rejected?');
    if (note) call('decide_store_requisition', { p_request: r.id, p_reject: true, p_note: note, p_lines: null }, 'Requisition rejected');
  };
  const issue = (r) => call('issue_store_requisition', { p_request: r.id, p_lines: null }, 'Items issued from the Main Store');

  const card = `rounded-xl border p-4 ${dark ? 'bg-gray-800 border-gray-700 text-gray-100' : 'bg-white border-gray-200 text-gray-900'}`;
  const input = `rounded-lg border px-3 py-2 text-sm ${dark ? 'bg-gray-900 border-gray-700 text-gray-100' : 'bg-white border-gray-300'}`;
  const muted = dark ? 'text-gray-400' : 'text-gray-500';
  const btn = 'rounded-lg px-3 py-1.5 text-sm font-medium bg-blue-600 text-white hover:bg-blue-700 disabled:opacity-50';
  const ghost = `rounded-lg px-3 py-1.5 text-sm font-medium border ${dark ? 'border-gray-600 hover:bg-gray-700' : 'border-gray-300 hover:bg-gray-100'}`;
  const items = useMemo(() => inventoryItems || [], [inventoryItems]);

  return (
    <div className="space-y-4">
      <form onSubmit={submit} className={`${card} space-y-3`}>
        <strong>{title}</strong>
        <div className="grid gap-3 md:grid-cols-2">
          {location
            ? <div className={`${input} flex items-center`}>Items are for: <strong className="ml-1">{location}</strong></div>
            : <Select className={input} value={form.deliver_to} onChange={(e) => setForm({ ...form, deliver_to: e.target.value })} required>
              <option value="">Items are for (department location)…</option>
              {locations.map((l) => <option key={l}>{l}</option>)}
            </Select>}
          <input className={input} placeholder="Note (optional)" value={form.notes} onChange={(e) => setForm({ ...form, notes: e.target.value })} />
        </div>
        {form.lines.map((l, i) => (
          <div key={i} className="grid grid-cols-6 gap-2">
            <Select className={`${input} col-span-4`} value={l.item_id} onChange={(e) => setForm({ ...form, lines: form.lines.map((x, k) => (k === i ? { ...x, item_id: e.target.value } : x)) })}>
              <option value="">Item…</option>{items.map((it) => <option key={it.id} value={it.id}>{it.name} ({it.unit_of_measure}) · {it.current_stock} in store</option>)}
            </Select>
            <input className={`${input} col-span-2`} type="number" min="0" step="0.01" placeholder="Quantity" value={l.quantity} onChange={(e) => setForm({ ...form, lines: form.lines.map((x, k) => (k === i ? { ...x, quantity: e.target.value } : x)) })} />
          </div>
        ))}
        <div className="flex gap-2">
          <button type="button" className={ghost} onClick={() => setForm({ ...form, lines: [...form.lines, { item_id: '', quantity: '' }] })}>Add item</button>
          <button type="submit" className={btn} disabled={busy}>Send requisition</button>
        </div>
      </form>

      {requests.length === 0 && <p className={`text-sm ${muted}`}>No requisitions yet.</p>}
      {requests.map((r) => (
        <div key={r.id} className={card}>
          <div className="flex flex-wrap items-center justify-between gap-2">
            <div><strong>REQ-{r.req_no}</strong> <span className={`ml-2 rounded-full px-2 py-0.5 text-xs font-semibold ${BADGE[r.status]}`}>{r.status}</span>
              <div className={`text-xs ${muted}`}>{r.requester_name} · for {r.deliver_to || r.department} · {new Date(r.created_at).toLocaleString()}{r.notes ? ` · ${r.notes}` : ''}</div></div>
            <div className="flex gap-2">
              {r.status === 'pending' && mayApprove(r) && r.requested_by !== currentUser?.id && <>
                <button type="button" className={btn} disabled={busy} onClick={() => approve(r)}>Approve</button>
                <button type="button" className={ghost} disabled={busy} onClick={() => reject(r)}>Reject</button></>}
              {r.status === 'approved' && canIssue && r.requested_by !== currentUser?.id && <button type="button" className={btn} disabled={busy} onClick={() => issue(r)}>Issue from store</button>}
            </div>
          </div>
          <table className="mt-2 w-full text-sm"><thead><tr className={muted}><th className="text-left">Item</th><th className="text-right">Requested</th><th className="text-right">Approved</th><th className="text-right">Issued</th></tr></thead>
            <tbody>{(r.inventory_request_items || []).map((l) => (
              <tr key={l.id}><td>{l.item_name}</td><td className="text-right">{l.quantity_requested}</td>
                <td className="text-right">{r.status === 'pending' && mayApprove(r) ? <input className={`${input} w-24 py-1 text-right`} type="number" min="0" step="0.01" defaultValue={l.quantity_requested} onChange={(e) => setApproved({ ...approved, [l.id]: e.target.value })} /> : (l.quantity_approved ?? '—')}</td>
                <td className="text-right">{l.quantity_fulfilled ?? 0}</td></tr>))}</tbody></table>
          {r.decision_note && <p className={`mt-1 text-xs ${muted}`}>Note: {r.decision_note}</p>}
          {r.issued_by_name && <p className={`mt-1 text-xs ${muted}`}>Issued by {r.issued_by_name}</p>}
        </div>
      ))}
    </div>
  );
};

export default StoreRequisitions;
