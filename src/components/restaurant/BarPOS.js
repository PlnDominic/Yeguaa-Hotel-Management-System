import React, { useEffect, useMemo, useState } from 'react';
import { FaSearch, FaTrash, FaPlus, FaMinus, FaMoneyBillWave, FaMobileAlt, FaCreditCard, FaHotel } from 'react-icons/fa';
import toast from 'react-hot-toast';
import { useRestaurant } from '../../context/RestaurantContext';
import { useInventory } from '../../context/InventoryContext';
import { useTheme } from '../../context/ThemeContext';
import supabase from '../../supabaseClient';
import ReceiptModal from '../supermarket/ReceiptModal';

const METHODS = [
  ['cash', 'Cash', FaMoneyBillWave],
  ['mobile_money', 'Mobile money', FaMobileAlt],
  ['card', 'Card', FaCreditCard],
  ['room', 'Room charge', FaHotel],
];

// Quick-sale screen for one bar: tap drinks, take payment, print a receipt.
// Each sale is a normal restaurant order, so stock, reports and the ledger work as for orders placed on the Orders tab.
const BarPOS = ({ activeBar }) => {
  const { menuItems, categories } = useRestaurant();
  const { fetchDepartmentStock, processStockUsage } = useInventory();
  const { theme } = useTheme();
  const dark = theme === 'dark';

  const [search, setSearch] = useState('');
  const [categoryId, setCategoryId] = useState('');
  const [cart, setCart] = useState([]);
  const [method, setMethod] = useState('cash');
  const [stock, setStock] = useState({});          // inventory_item_id -> units in this bar
  const [guests, setGuests] = useState([]);        // checked-in guests, for room charge
  const [guestId, setGuestId] = useState('');
  const [busy, setBusy] = useState(false);
  const [receipt, setReceipt] = useState(null);

  const loadStock = async () => {
    const rows = await fetchDepartmentStock(activeBar);
    setStock(Object.fromEntries(rows.map((r) => [r.item_id, Number(r.current_stock) || 0])));
  };

  useEffect(() => { setCart([]); loadStock(); }, [activeBar]);

  useEffect(() => {
    if (method !== 'room' || guests.length) return;
    supabase.from('guests').select('id, name, room').or('status.eq.checked_in,status.eq.Checked In')
      .then(({ data }) => setGuests((data || []).filter((g) => g.room && String(g.room).trim() !== '')));
  }, [method]);

  // How many of an item can still be sold; Infinity when it is not tied to stock or has no stock record.
  const maxFor = (item) => {
    if (!item.inventory_item_id || stock[item.inventory_item_id] === undefined) return Infinity;
    return Math.floor(stock[item.inventory_item_id] / (Number(item.inventory_quantity_needed) || 1));
  };

  const items = useMemo(() => menuItems.filter((m) => {
    const bar = m.bar_location || 'VIP pub';
    return bar === activeBar && m.is_available !== false
      && (!categoryId || m.category_id === categoryId)
      && (!search || m.name.toLowerCase().includes(search.toLowerCase()));
  }), [menuItems, activeBar, categoryId, search]);

  const add = (item) => setCart((c) => {
    const line = c.find((l) => l.item.id === item.id);
    if ((line?.quantity || 0) + 1 > maxFor(item)) { toast.error(`Only ${maxFor(item)} left`); return c; }
    return line ? c.map((l) => (l === line ? { ...l, quantity: l.quantity + 1 } : l)) : [...c, { item, quantity: 1 }];
  });
  const change = (id, delta) => setCart((c) => c.flatMap((l) => {
    if (l.item.id !== id) return [l];
    const quantity = l.quantity + delta;
    if (quantity > maxFor(l.item)) { toast.error(`Only ${maxFor(l.item)} left`); return [l]; }
    return quantity > 0 ? [{ ...l, quantity }] : [];
  }));

  const total = cart.reduce((sum, l) => sum + (Number(l.item.price) || 0) * l.quantity, 0);
  const guest = guests.find((g) => g.id === guestId);

  const charge = async () => {
    if (!cart.length || busy) return;
    const roomNumber = method === 'room' ? parseInt(guest?.room, 10) : null;
    if (method === 'room' && !Number.isInteger(roomNumber)) { toast.error('Choose a checked-in guest'); return; }

    setBusy(true);
    let orderId = null;
    try {
      const user = (await supabase.auth.getUser()).data.user;
      const { data: order, error } = await supabase.from('restaurant_orders').insert([{
        order_type: method === 'room' ? 'room-service' : 'dine-in',
        room_number: roomNumber,
        server_id: user?.id,
        status: 'completed',
        total_amount: total,
        payment_status: 'unpaid',
        payment_method: method === 'room' ? 'room_charge' : method,
        bar_location: activeBar,
      }]).select().single();
      if (error) throw error;
      orderId = order.id;

      const lines = cart.map((l) => ({
        order_id: orderId, menu_item_id: l.item.id, quantity: l.quantity,
        unit_price: Number(l.item.price), total_price: Number(l.item.price) * l.quantity,
      }));
      const { error: itemsError } = await supabase.from('restaurant_order_items').insert(lines);
      if (itemsError) throw itemsError;

      const usage = cart.filter((l) => l.item.inventory_item_id).map((l) => ({
        inventory_item_id: l.item.inventory_item_id,
        quantity: (Number(l.item.inventory_quantity_needed) || 1) * l.quantity,
        department_name: activeBar,
        reference: `Order #${orderId.substring(0, 8)}`,
      }));
      if (usage.length) await processStockUsage(usage);

      // Marking it paid is what posts the money to the ledger. A room charge stays unpaid until the guest settles the bill.
      if (method !== 'room') {
        const { error: paidError } = await supabase.from('restaurant_orders').update({ payment_status: 'paid' }).eq('id', orderId);
        if (paidError) throw paidError;
      }

      setReceipt({
        receipt_number: `BAR-${orderId.substring(0, 8).toUpperCase()}`,
        created_at: new Date().toISOString(),
        total_amount: total,
        payment_method: method === 'room' ? `Room ${roomNumber}` : method.replace('_', ' '),
        department_label: activeBar,
        items: lines.map((l, i) => ({ item_name: cart[i].item.name, quantity: l.quantity, unit_price: l.unit_price, total_price: l.total_price })),
      });
      setCart([]);
      toast.success('Sale completed');
      loadStock();
    } catch (e) {
      console.error('Bar sale failed:', e);
      // Do not leave a half-made sale counted as completed.
      if (orderId) await supabase.from('restaurant_orders').update({ status: 'cancelled' }).eq('id', orderId);
      toast.error(`Sale failed: ${e.message}`);
    } finally {
      setBusy(false);
    }
  };

  const panel = `rounded-xl shadow-sm p-4 ${dark ? 'bg-gray-800 text-gray-100' : 'bg-white text-gray-900'}`;
  const field = `rounded-lg border px-3 py-2 text-sm ${dark ? 'bg-gray-700 border-gray-600 text-white' : 'bg-gray-50 border-gray-300 text-gray-900'}`;

  return (
    <div className="grid grid-cols-1 lg:grid-cols-3 gap-4 mt-4">
      <div className="lg:col-span-2 flex flex-col gap-4">
        <div className={`${panel} flex flex-col sm:flex-row gap-3`}>
          <div className="flex-1 relative">
            <FaSearch className="absolute left-3 top-1/2 -translate-y-1/2 text-gray-400" />
            <input value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Search drinks…" className={`${field} w-full pl-10`} />
          </div>
          <select value={categoryId} onChange={(e) => setCategoryId(e.target.value)} className={field}>
            <option value="">All categories</option>
            {categories.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
          </select>
        </div>

        {items.length === 0 && <p className={`${panel} text-sm`}>No items for {activeBar}. Add them under Menu Management.</p>}
        <div className="grid grid-cols-2 md:grid-cols-3 xl:grid-cols-4 gap-3">
          {items.map((m) => {
            const left = maxFor(m);
            const out = left < 1;
            return (
              <button key={m.id} type="button" disabled={out} onClick={() => add(m)}
                className={`${panel} text-left transition hover:ring-2 hover:ring-blue-500 disabled:opacity-40 disabled:hover:ring-0`}>
                <div className="font-medium leading-tight">{m.name}</div>
                <div className="mt-2 text-lg font-bold text-blue-500">₵{Number(m.price).toFixed(2)}</div>
                <div className={`text-xs mt-1 ${out ? 'text-red-500' : 'text-gray-400'}`}>
                  {out ? 'Out of stock' : left === Infinity ? ' ' : `${left} left`}
                </div>
              </button>
            );
          })}
        </div>
      </div>

      <div className={`${panel} flex flex-col gap-3 lg:sticky lg:top-4 self-start`}>
        <h3 className="text-lg font-semibold">Current sale · {activeBar}</h3>
        {cart.length === 0 && <p className="text-sm text-gray-400">Tap an item to add it.</p>}
        <div className="space-y-2 max-h-[40vh] overflow-y-auto">
          {cart.map((l) => (
            <div key={l.item.id} className="flex items-center gap-2 text-sm">
              <span className="flex-1">{l.item.name}</span>
              <button type="button" aria-label="Fewer" onClick={() => change(l.item.id, -1)} className="p-1.5 rounded bg-gray-500/20"><FaMinus /></button>
              <span className="w-6 text-center tabular-nums">{l.quantity}</span>
              <button type="button" aria-label="More" onClick={() => change(l.item.id, 1)} className="p-1.5 rounded bg-gray-500/20"><FaPlus /></button>
              <span className="w-20 text-right tabular-nums">₵{(Number(l.item.price) * l.quantity).toFixed(2)}</span>
              <button type="button" aria-label="Remove" onClick={() => change(l.item.id, -l.quantity)} className="p-1.5 text-red-500"><FaTrash /></button>
            </div>
          ))}
        </div>

        <div className="grid grid-cols-2 gap-2">
          {METHODS.map(([id, label, Icon]) => (
            <button key={id} type="button" onClick={() => setMethod(id)}
              className={`flex items-center justify-center gap-2 rounded-lg border px-2 py-2 text-sm ${method === id ? 'bg-blue-600 border-blue-600 text-white' : dark ? 'border-gray-600' : 'border-gray-300'}`}>
              <Icon /> {label}
            </button>
          ))}
        </div>
        {method === 'room' && (
          <select value={guestId} onChange={(e) => setGuestId(e.target.value)} className={field}>
            <option value="">Choose a checked-in guest…</option>
            {guests.map((g) => <option key={g.id} value={g.id}>{g.name} · Room {g.room}</option>)}
          </select>
        )}

        <div className="flex justify-between text-xl font-bold border-t pt-3 border-gray-500/30">
          <span>Total</span><span className="tabular-nums">₵{total.toFixed(2)}</span>
        </div>
        <button type="button" onClick={charge} disabled={!cart.length || busy}
          className="rounded-lg bg-green-600 py-3 font-semibold text-white hover:bg-green-700 disabled:opacity-50">
          {busy ? 'Processing…' : method === 'room' ? 'Charge to room' : 'Take payment'}
        </button>
      </div>

      <ReceiptModal isOpen={!!receipt} onClose={() => setReceipt(null)} saleData={receipt} />
    </div>
  );
};

export default BarPOS;
