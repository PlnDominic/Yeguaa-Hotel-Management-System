import React, { useEffect, useMemo, useState } from 'react';
import { FaSearch, FaTrash, FaPlus, FaMinus, FaMoneyBillWave, FaCreditCard, FaHotel, FaShoppingCart, FaReceipt, FaGlassMartiniAlt, FaUtensils, FaShoppingBag, FaMotorcycle, FaConciergeBell, FaChevronLeft } from 'react-icons/fa';
import toast from 'react-hot-toast';
import { useRestaurant } from '../../context/RestaurantContext';
import { useInventory } from '../../context/InventoryContext';
import { useTheme } from '../../context/ThemeContext';
import { useUser } from '../../context/UserContext';
import supabase from '../../supabaseClient';
import ReceiptModal from '../ReceiptModal';
import { issuerName } from '../../utils/tax';
import { categoryHues, categoryTone } from '../../utils/categoryColors';
import useCheckedInGuests from '../../hooks/useCheckedInGuests';
import useMyDay from '../../hooks/useMyDay';
import useLiveStock from '../../hooks/useLiveStock';

import Select from '../ui/Select';
import OrderAdjustment from './OrderAdjustment';
import { applyAdjustment, adjustmentColumns } from '../../utils/orderAdjustment';
const METHODS = [
  ['cash', 'Cash', FaMoneyBillWave],
  ['card', 'Card', FaCreditCard],
  ['room', 'Room charge', FaHotel],
];

// The first screen of the Point of Sale: the waiter picks how the order is served, then sees the menu.
const ORDER_TYPES = [
  { id: 'dine-in', label: 'Dine-in', hint: 'Eating here', icon: FaUtensils, bg: 'linear-gradient(135deg,#2563eb,#1d4ed8)' },
  { id: 'takeaway', label: 'Take Away', hint: 'Collected by the guest', icon: FaShoppingBag, bg: 'linear-gradient(135deg,#f59e0b,#d97706)' },
  { id: 'delivery', label: 'Delivery', hint: 'Sent out to the guest', icon: FaMotorcycle, bg: 'linear-gradient(135deg,#16a34a,#15803d)' },
  { id: 'room-service', label: 'Room Service', hint: 'Charged to a checked-in room', icon: FaConciergeBell, bg: 'linear-gradient(135deg,#9333ea,#7e22ce)' },
];

// Quick-sale screen for one bar: tap drinks, take payment, print a receipt.
// Each sale is a normal restaurant order, so stock, reports and the ledger work as for orders placed on the Orders tab.
const BarPOS = ({ activeBar }) => {
  const { menuItems, categories } = useRestaurant();
  const { processStockUsage } = useInventory();
  const { theme } = useTheme();
  const { currentUser } = useUser();
  const dark = theme === 'dark';

  const hues = useMemo(() => categoryHues(categories), [categories]);
  const [search, setSearch] = useState('');
  const [categoryId, setCategoryId] = useState('');
  const [cart, setCart] = useState([]);
  const [method, setMethod] = useState('cash');
  const { guests, reload: reloadGuests } = useCheckedInGuests(method === 'room');   // checked-in guests, for room charge
  const { closed: dayClosed, reload: reloadDay } = useMyDay();   // a waiter who has closed their day cannot sell
  const { stock, reload: loadStock } = useLiveStock(activeBar);   // inventory_item_id -> units in this bar, live
  const [guestId, setGuestId] = useState('');
  const [busy, setBusy] = useState(false);
  const [receipt, setReceipt] = useState(null);
  const [adj, setAdj] = useState({ mode: 'none', value: '', reason: '' });   // discount / complimentary
  const [orderType, setOrderType] = useState(null);   // null = still choosing how the order is served
  const typeInfo = ORDER_TYPES.find((t) => t.id === orderType);
  const chooseType = (id) => { setOrderType(id); setMethod(id === 'room-service' ? 'room' : 'cash'); };

  useEffect(() => { setCart([]); }, [activeBar]);

  // The list is fetched again every time Room charge is chosen, so a guest who has just checked out is not offered.
  // If the chosen guest is no longer checked in, the choice is cleared.
  useEffect(() => {
    if (guestId && !guests.some((g) => String(g.id) === String(guestId))) setGuestId('');
  }, [guests, guestId]);

  // How many of an item can still be sold; Infinity when it is not tied to stock or has no stock record.
  const maxFor = (item) => {
    if (!item.inventory_item_id || stock[item.inventory_item_id] === undefined) return Infinity;
    return Math.floor(stock[item.inventory_item_id] / (Number(item.inventory_quantity_needed) || 1));
  };

  const items = useMemo(() => menuItems.filter((m) => {
    return m.is_available !== false
      && (!categoryId || m.category_id === categoryId)
      && (!search || m.name.toLowerCase().includes(search.toLowerCase()));
  }), [menuItems, categoryId, search]);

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

  const gross = cart.reduce((sum, l) => sum + (Number(l.item.price) || 0) * l.quantity, 0);
  const adjusted = applyAdjustment(gross, adj);
  const total = adjusted.total;
  const guest = guests.find((g) => g.id === guestId);

  const charge = async () => {
    if (!cart.length || busy) return;
    if (dayClosed) { toast.error('You have closed your day - ask a manager to reopen it'); return; }
    const roomNumber = method === 'room' ? parseInt(guest?.room, 10) : null;
    if (method === 'room' && !Number.isInteger(roomNumber)) { toast.error('Choose a checked-in guest'); return; }
    if (adjusted.error) { toast.error(adjusted.error); return; }

    setBusy(true);
    let orderId = null;
    try {
      const user = (await supabase.auth.getUser()).data.user;
      const { data: order, error } = await supabase.from('restaurant_orders').insert([{
        order_type: method === 'room' ? 'room-service' : orderType,
        room_number: roomNumber,
        server_id: user?.id,
        status: 'completed',
        ...adjustmentColumns(adjusted),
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
        subtotal_amount: adjusted.gross,
        discount_amount: adjusted.discount,
        complimentary: adjusted.isComplimentary,
        discount_reason: adjusted.discount > 0 ? adjusted.reason : '',
        payment_method: method === 'room' ? `Room ${roomNumber}` : method.replace('_', ' '),
        department_label: 'Bar',
        department: 'bar',
        order_type: (ORDER_TYPES.find((t) => t.id === (method === 'room' ? 'room-service' : orderType)) || {}).label || '',
        issued_by: issuerName(currentUser),
        waiter: order.server_name || issuerName(currentUser),
        items: lines.map((l, i) => ({ item_name: cart[i].item.name, quantity: l.quantity, unit_price: l.unit_price, total_price: l.total_price })),
      });
      setCart([]);
      setAdj({ mode: 'none', value: '', reason: '' });
      setOrderType(null);   // next order starts by choosing its type again
      toast.success('Sale completed');
      loadStock();
    } catch (e) {
      console.error('Bar sale failed:', e);
      // Do not leave a half-made sale counted as completed.
      if (orderId) await supabase.from('restaurant_orders').update({ status: 'cancelled' }).eq('id', orderId);
      toast.error(`Sale failed: ${e.message}`);
      if (/no checked-in guest/i.test(e.message || '')) reloadGuests();   // the list was out of date
      if (/day is closed/i.test(e.message || '')) reloadDay();
    } finally {
      setBusy(false);
    }
  };

  const card = `rounded-xl shadow-sm ${dark ? 'bg-gray-800' : 'bg-white'}`;
  const field = `rounded-lg border px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500 ${dark ? 'bg-gray-700 border-gray-600 text-white placeholder-gray-400' : 'bg-gray-50 border-gray-300 text-gray-900 placeholder-gray-500'}`;
  const line = dark ? 'border-gray-700' : 'border-gray-200';
  const text = dark ? 'text-white' : 'text-gray-900';
  const muted = dark ? 'text-gray-400' : 'text-gray-500';

  if (!orderType) {
    return (
      <div className="mt-6">
        <h2 className={`text-xl font-bold mb-1 ${text}`}>New order</h2>
        <p className={`text-sm mb-4 ${muted}`}>How is this order being served?</p>
        <div className="grid grid-cols-1 sm:grid-cols-2 gap-3 sm:gap-4">
          {ORDER_TYPES.map((t) => (
            // Divs, not buttons: the app's global button style turns buttons into pills.
            <div key={t.id} role="button" tabIndex={0} onClick={() => chooseType(t.id)}
              onKeyDown={(e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); chooseType(t.id); } }}
              style={{ background: t.bg }}
              className="flex items-center gap-4 p-5 sm:p-6 min-h-[120px] rounded-2xl text-white cursor-pointer select-none shadow-[0_2px_4px_rgba(16,24,40,0.12),0_10px_24px_rgba(16,24,40,0.22)] transition-all duration-150 hover:-translate-y-0.5 active:scale-[0.98]">
              <t.icon className="text-4xl shrink-0 opacity-95" />
              <div>
                <div className="text-xl sm:text-2xl font-bold leading-tight">{t.label}</div>
                <div className="text-sm opacity-90 mt-1">{t.hint}</div>
              </div>
            </div>
          ))}
        </div>
        <ReceiptModal isOpen={!!receipt} onClose={() => setReceipt(null)} saleData={receipt} />
      </div>
    );
  }

  return (
    <div className="flex flex-col lg:flex-row gap-3 sm:gap-4 mt-4 lg:h-[calc(100vh-190px)] lg:min-h-[480px]">
      {/* Left: drinks */}
      <div className="flex-1 flex flex-col gap-3 sm:gap-4 min-h-0">
        <div className={`${card} p-3 sm:p-4 flex flex-col sm:flex-row gap-3`}>
          <div className="flex-1 relative">
            <FaSearch className={`absolute left-3 top-1/2 -translate-y-1/2 ${muted}`} />
            <input value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Search drinks…" className={`${field} w-full pl-10`} />
          </div>
          <Select value={categoryId} onChange={(e) => setCategoryId(e.target.value)} aria-label="Filter by category" className={`${field} w-full sm:w-48`}>
            <option value="">All categories</option>
            {categories.filter((c) => menuItems.some((m) => m.category_id === c.id)).map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
          </Select>
          <div role="button" tabIndex={0} onClick={() => { if (!cart.length || window.confirm('Discard this order and choose the type again?')) { setCart([]); setOrderType(null); } }}
            onKeyDown={(e) => { if (e.key === 'Enter') setOrderType(null); }}
            style={{ background: typeInfo.bg }} className="inline-flex items-center gap-2 px-4 py-2 rounded-full text-white text-sm font-semibold cursor-pointer select-none shrink-0" title="Change order type">
            <typeInfo.icon /> {typeInfo.label} <FaChevronLeft className="opacity-80" size={10} />
          </div>
        </div>

        <div className="flex gap-2 overflow-x-auto pb-1 -mt-1">
          {[{ id: '', name: 'All' }, ...categories.filter((c) => menuItems.some((m) => m.category_id === c.id))].map((c) => (
            <button key={c.id || 'all'} type="button" onClick={() => setCategoryId(c.id)}
              className={`shrink-0 px-3.5 py-1.5 rounded-full text-sm border transition-colors ${categoryId === c.id
                ? 'bg-blue-600 border-blue-600 text-white'
                : dark ? 'border-gray-700 text-gray-300 hover:bg-gray-800' : 'border-gray-300 text-gray-700 hover:bg-gray-100'}`}>
              {c.id && <span className="inline-block w-2 h-2 rounded-full mr-1.5 align-middle" style={{ background: categoryId === c.id ? '#fff' : categoryTone(hues, c.id, dark).accent }} />}
              {c.name}
            </button>
          ))}
        </div>

        <div className="flex-1 overflow-y-auto">
          {items.length === 0 && <p className={`${card} p-4 text-sm ${muted}`}>No bar items yet. Add them under Menu Management.</p>}
          <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 2xl:grid-cols-5 gap-2.5 sm:gap-3">
            {items.map((m) => {
              const inCart = cart.find((l) => l.item.id === m.id)?.quantity || 0;
              const left = maxFor(m) - inCart;      // drops as the item goes into the order, and as anyone else sells it
              const out = left < 1;
              return (
                // A div, not a <button>: the app's global button style turns buttons into pills, which squashes these tiles.
                <div key={m.id} role="button" tabIndex={out ? -1 : 0} aria-disabled={out}
                  onClick={() => { if (!out) add(m); }}
                  onKeyDown={(e) => { if (!out && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); add(m); } }}
                  style={{ background: categoryTone(hues, m.category_id, dark).bg }}
                  className={`relative flex flex-col justify-between text-left min-h-[84px] p-3 rounded-xl shadow-[0_1px_2px_rgba(16,24,40,0.06),0_5px_14px_rgba(16,24,40,0.10)] transition-all duration-150 select-none ${out ? 'opacity-40 cursor-not-allowed' : 'cursor-pointer active:scale-[0.98] hover:-translate-y-0.5 hover:shadow-[0_2px_4px_rgba(16,24,40,0.08),0_12px_24px_rgba(16,24,40,0.16)]'}`}>
                  <h3 className={`font-medium text-sm leading-snug line-clamp-2 ${text}`}>{m.name}</h3>
                  <div className="mt-2 flex items-end justify-between gap-2">
                    <span className="font-bold text-base tabular-nums" style={{ color: categoryTone(hues, m.category_id, dark).accent }}>₵{Number(m.price).toFixed(2)}</span>
                    {left !== Infinity && (
                      <span className={`text-[11px] whitespace-nowrap font-semibold px-1.5 py-0.5 rounded-full tabular-nums ${out ? 'bg-red-100 text-red-800' : left <= 5 ? 'bg-amber-100 text-amber-800' : 'bg-green-100 text-green-800'}`} title="Left in stock">{out ? 'Out of stock' : `${left} left`}</span>
                    )}
                  </div>
                </div>
              );
            })}
          </div>
        </div>
      </div>

      {/* Right: current order */}
      <div className={`${card} w-full lg:w-96 flex flex-col min-h-[420px] lg:min-h-0 lg:h-full`}>
        <div className={`p-4 border-b ${line}`}>
          <h2 className={`text-xl font-bold flex items-center ${text}`}><FaShoppingCart className="mr-2" /> Current Order</h2>
        </div>

        <div className="flex-1 overflow-y-auto p-3 sm:p-4 space-y-3">
          {cart.length === 0 ? (
            <div className={`flex flex-col items-center justify-center h-full py-12 ${dark ? 'text-gray-500' : 'text-gray-400'}`}>
              <FaShoppingCart size={48} className="mb-4 opacity-50" />
              <p>Cart is empty</p>
            </div>
          ) : cart.map((l) => (
            <div key={l.item.id} className={`flex justify-between items-center p-3 rounded-lg ${dark ? 'bg-gray-700' : 'bg-gray-50'}`}>
              <div className="flex-1 min-w-0">
                <h4 className={`font-medium text-sm sm:text-base truncate ${text}`}>{l.item.name}</h4>
                <span className={`text-xs sm:text-sm ${muted}`}>₵{Number(l.item.price).toFixed(2)} × {l.quantity} = ₵{(Number(l.item.price) * l.quantity).toFixed(2)}</span>
              </div>
              <div className="flex items-center gap-1 sm:gap-2 ml-2">
                <button type="button" aria-label="Fewer" onClick={() => change(l.item.id, -1)} className={`p-1.5 sm:p-2 rounded ${dark ? 'hover:bg-gray-600' : 'hover:bg-gray-200'}`}><FaMinus size={10} /></button>
                <span className={`w-6 text-center font-medium text-sm ${text}`}>{l.quantity}</span>
                <button type="button" aria-label="More" onClick={() => change(l.item.id, 1)} className={`p-1.5 sm:p-2 rounded ${dark ? 'hover:bg-gray-600' : 'hover:bg-gray-200'}`}><FaPlus size={10} /></button>
                <button type="button" aria-label="Remove" onClick={() => change(l.item.id, -l.quantity)} className="text-red-500 hover:text-red-600 p-1.5 sm:p-2"><FaTrash size={12} /></button>
              </div>
            </div>
          ))}
        </div>

        <div className={`p-3 sm:p-4 border-t ${line}`}>
          <OrderAdjustment adj={adj} onChange={setAdj} result={adjusted} dark={dark} />
          <div className="flex justify-between items-center mb-3 sm:mb-4">
            <span className={`text-base sm:text-lg ${dark ? 'text-gray-300' : 'text-gray-600'}`}>Total</span>
            <span className={`text-xl sm:text-2xl font-bold ${text}`}>₵{total.toFixed(2)}</span>
          </div>

          <div className="grid grid-cols-3 gap-2 mb-3 sm:mb-4">
            {METHODS.filter(([id]) => orderType !== 'room-service' || id === 'room').map(([id, label, Icon]) => (
              <button key={id} type="button" onClick={() => setMethod(id)}
                className={`flex flex-col items-center justify-center p-2 sm:p-3 rounded-lg border transition-colors ${method === id
                  ? 'bg-blue-600 text-white border-blue-600'
                  : dark ? 'border-gray-600 text-gray-400 hover:bg-gray-700' : 'border-gray-200 text-gray-600 hover:bg-gray-50'}`}>
                <Icon className="mb-1 text-sm sm:text-base" />
                <span className="text-xs">{label}</span>
              </button>
            ))}
          </div>
          {method === 'room' && (
            <Select value={guestId} onChange={(e) => setGuestId(e.target.value)} className={`${field} w-full mb-3`}>
              <option value="">Choose a checked-in guest…</option>
              {guests.map((g) => <option key={g.id} value={g.id}>{g.name} · Room {g.roomLabel}</option>)}
            </Select>
          )}

          {dayClosed && <p className="text-sm text-red-600 mb-2">You have closed your day. A manager can reopen it.</p>}
          <button type="button" onClick={charge} disabled={!cart.length || busy || dayClosed}
            className={`pos-complete w-full py-3 sm:py-4 rounded-xl font-bold text-base sm:text-lg flex items-center justify-center shadow-lg transition-transform active:scale-95 ${!cart.length || busy || dayClosed ? 'bg-red-600 opacity-50 cursor-not-allowed text-white' : 'bg-red-600 hover:bg-red-700 text-white'}`}>
            <FaReceipt className="mr-2" /> {busy ? 'Processing...' : 'Complete Sale'}
          </button>
        </div>
      </div>

      <ReceiptModal isOpen={!!receipt} onClose={() => setReceipt(null)} saleData={receipt} />
    </div>
  );
};

export default BarPOS;
