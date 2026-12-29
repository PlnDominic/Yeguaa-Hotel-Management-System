import React, { useCallback, useEffect, useMemo, useState } from 'react';
import { FaPrint, FaFileExcel, FaGlassMartiniAlt, FaUtensils, FaBoxes } from 'react-icons/fa';
import toast from 'react-hot-toast';
import supabase from '../../supabaseClient';
import { useTheme } from '../../context/ThemeContext';
import { useUser } from '../../context/UserContext';
import { accraDate } from '../../hooks/useMyDay';
import { DateField } from '../ui/DateField';
import Select from '../ui/Select';
import { buildSalesReport, stockSheetTotals } from '../../utils/salesReport';
import { printSalesReport, salesReportSheets, longDate } from '../../utils/salesReportPrint';
import { looksLikeFood } from '../../utils/kitchenStation';
import { MEAL_PERIODS, mealOf, mealLabel } from '../../utils/mealPeriod';

const money = (n) => `₵${(Number(n) || 0).toFixed(2)}`;
const qty = (n) => (n === null || n === undefined ? '—' : Number(n).toLocaleString(undefined, { maximumFractionDigits: 2 }));
const PAGE = 1000;

// Every sale of one business day with its lines, the menu item (served from bar or kitchen) and its category.
const fetchDayOrders = async (date) => {
  const out = [];
  // The discount columns arrive with migration 20261237; until it is run, load the report without them.
  let withDiscounts = true;
  for (let from = 0; ; from += PAGE) {
    const cols = (extra) => `id, created_at, status, payment_status, payment_method, total_amount, ${extra}restaurant_order_items(menu_item_id, quantity, unit_price, total_price, status, restaurant_menu_items(name, station, restaurant_categories(name)))`;
    const run = (extra) => supabase.from('restaurant_orders').select(cols(extra)).eq('business_date', date).neq('status', 'cancelled').order('created_at').range(from, from + PAGE - 1);
    let { data, error } = await run(withDiscounts ? 'discount_amount, is_complimentary, ' : '');
    if (error && withDiscounts && /discount_amount|is_complimentary/.test(error.message || '')) {
      withDiscounts = false;
      ({ data, error } = await run(''));
    }
    if (error) throw error;
    out.push(...(data || []));
    if (!data || data.length < PAGE) return out;
  }
};

/**
 * Bar & Restaurant daily report: total drinks and total food sold on a business day, each item's quantity and amount,
 * and the closing stock sheet of every bar and restaurant stock location for the same day. Printable and exportable to Excel.
 */
const DailySalesReport = () => {
  const { theme } = useTheme();
  const { currentUser } = useUser();
  const dark = theme === 'dark';
  const [date, setDate] = useState(accraDate());
  const [orders, setOrders] = useState(null);
  const [stock, setStock] = useState(null);       // [{ location, rows }]
  const [place, setPlace] = useState('all');
  const [meal, setMeal] = useState('all');   // all | breakfast | lunch | dinner
  const [loading, setLoading] = useState(false);

  const load = useCallback(async () => {
    setLoading(true);
    try {
      const [dayOrders, locs] = await Promise.all([
        fetchDayOrders(date),
        supabase.rpc('stock_locations').then(({ data, error }) => { if (error) throw error; return data || []; }),
      ]);
      const sheets = await Promise.all(locs.map(async (location) => {
        const { data, error } = await supabase.rpc('stock_day_sheet', { p_date: date, p_department: location });
        if (error) throw error;
        return { location, rows: data?.rows || [] };
      }));
      setOrders(dayOrders);
      setStock(sheets);
    } catch (e) {
      toast.error(e?.message || 'Could not load the report');
      setOrders((cur) => cur || []); setStock((cur) => cur || []);
    } finally {
      setLoading(false);
    }
  }, [date]);
  useEffect(() => { load(); }, [load]);

  const orderMeal = useCallback((o) => mealOf(o.created_at), []);
  // Totals for every meal of the day, and the report itself narrowed to the chosen meal.
  const dayReport = useMemo(() => buildSalesReport(orders || [], orderMeal), [orders, orderMeal]);
  const report = useMemo(
    () => (meal === 'all' ? dayReport : buildSalesReport((orders || []).filter((o) => orderMeal(o) === meal), orderMeal)),
    [orders, meal, dayReport, orderMeal],
  );
  const shownStock = useMemo(() => (stock || []).filter((s) => place === 'all' || s.location === place), [stock, place]);
  // Food still sold as "Bar" (its menu item was never switched to the kitchen): say so instead of hiding it.
  const foodOnBar = useMemo(() => report.drinks.items.filter((i) => looksLikeFood(i.category)), [report]);

  const preparedBy = currentUser?.fullName || currentUser?.email || '';
  const print = () => {
    if (!printSalesReport({ date, report, dayReport, meal, stock: shownStock, preparedBy })) toast.error('Could not open the print dialog');
  };
  const exportXlsx = async () => {
    try {
      const { downloadXlsx } = await import('../../utils/exportXlsx');
      await downloadXlsx(`Daily sales and stock ${date}${meal === 'all' ? '' : ` ${mealLabel(meal)}`}.xlsx`, salesReportSheets({ date, report, dayReport, meal, stock: shownStock }));
    } catch (e) {
      toast.error('Could not create the Excel file');
    }
  };

  const card = `rounded-xl shadow-sm p-4 sm:p-5 ${dark ? 'bg-gray-800 text-gray-100' : 'bg-white text-gray-900'}`;
  const muted = dark ? 'text-gray-400' : 'text-gray-500';
  const th = `px-3 py-2 text-right text-xs uppercase tracking-wider ${muted}`;
  const field = `rounded-lg border px-3 py-2 text-sm ${dark ? 'bg-gray-700 border-gray-600 text-white' : 'bg-gray-50 border-gray-300'}`;
  const line = `border-t ${dark ? 'border-gray-700' : 'border-gray-100'}`;
  const foot = `border-t-2 font-semibold ${dark ? 'border-gray-600' : 'border-gray-300'}`;
  const ready = orders !== null && stock !== null;
  const showMeals = meal === 'all';

  const section = (title, icon, s, empty) => (
    <div className={card}>
      <div className="flex flex-wrap items-baseline justify-between gap-2">
        <h3 className="font-bold flex items-center">{icon}{title}</h3>
        <span className={`text-sm ${muted}`}>{qty(s.quantity)} items · {s.orders} order{s.orders === 1 ? '' : 's'}{s.unpaid > 0 ? ` · ${money(s.unpaid)} still unpaid` : ''}</span>
      </div>
      <div className="mt-3 overflow-x-auto">
        <table className="w-full text-sm">
          <thead><tr><th className={`${th} !text-left`}>Item</th><th className={`${th} !text-left`}>Category</th><th className={th}>Qty</th>{showMeals && MEAL_PERIODS.map((p) => <th key={p.key} className={th}>{p.label}</th>)}<th className={th}>Unit price</th><th className={th}>Amount</th></tr></thead>
          <tbody>
            {s.items.map((i) => (
              <tr key={`${i.name}|${i.unit_price}`} className={line}>
                <td className="px-3 py-2">{i.name}</td>
                <td className={`px-3 py-2 ${muted}`}>{i.category || '—'}</td>
                <td className="px-3 py-2 text-right">{qty(i.quantity)}</td>
                {showMeals && MEAL_PERIODS.map((p) => <td key={p.key} className={`px-3 py-2 text-right ${muted}`}>{i.meals?.[p.key] ? qty(i.meals[p.key].quantity) : '—'}</td>)}
                <td className="px-3 py-2 text-right">{money(i.unit_price)}</td>
                <td className="px-3 py-2 text-right font-medium">{money(i.amount)}</td>
              </tr>
            ))}
            {s.items.length === 0 && <tr><td colSpan={showMeals ? 8 : 5} className={`px-3 py-5 text-center ${muted}`}>{empty}</td></tr>}
          </tbody>
          {s.items.length > 0 && (
            <tfoot><tr className={foot}><td className="px-3 py-2" colSpan={2}>Total {title.toLowerCase()}</td><td className="px-3 py-2 text-right">{qty(s.quantity)}</td>{showMeals && MEAL_PERIODS.map((p) => <td key={p.key} className={`px-3 py-2 text-right ${muted}`}>{qty(s.items.reduce((a, i) => a + (i.meals?.[p.key]?.quantity || 0), 0))}</td>)}<td /><td className="px-3 py-2 text-right">{money(s.amount)}</td></tr></tfoot>
          )}
        </table>
      </div>
    </div>
  );

  return (
    <div className="mt-4 space-y-4">
      <div className={card}>
        <div className="flex flex-wrap items-end justify-between gap-3">
          <div>
            <h2 className="text-lg font-bold">Daily sales and stock</h2>
            <p className={`text-sm ${muted}`}>Drinks and food sold on {longDate(date)}, item by item, and the stock sheet at the end of the day.</p>
          </div>
          <div className="flex flex-wrap items-center gap-2">
            <DateField className={field} value={date} max={accraDate()} onChange={(e) => e.target.value && setDate(e.target.value)} aria-label="Business date" />
            <button type="button" onClick={print} disabled={!ready || loading} className="px-3 py-2 rounded-lg border text-sm inline-flex items-center disabled:opacity-50"><FaPrint className="mr-2" /> Print{meal !== 'all' ? ` · ${mealLabel(meal)}` : ''}</button>
            <button type="button" onClick={exportXlsx} disabled={!ready || loading} className="px-3 py-2 rounded-lg border text-sm inline-flex items-center disabled:opacity-50"><FaFileExcel className="mr-2" /> Excel{meal !== 'all' ? ` · ${mealLabel(meal)}` : ''}</button>
          </div>
        </div>
        {ready && report.adjustments && (report.adjustments.discount > 0 || report.adjustments.complimentary > 0) && (
          <div className={`mt-4 grid grid-cols-2 sm:grid-cols-4 gap-3 rounded-lg p-3 ${dark ? 'bg-gray-700/50' : 'bg-amber-50'}`}>
            <div><div className={`text-xs ${muted}`}>Discounts given</div><div className="text-xl font-bold">{money(report.adjustments.discount)}</div><div className={`text-xs ${muted}`}>{report.adjustments.discountOrders} order(s)</div></div>
            <div><div className={`text-xs ${muted}`}>Complimentary</div><div className="text-xl font-bold">{money(report.adjustments.complimentary)}</div><div className={`text-xs ${muted}`}>{report.adjustments.complimentaryOrders} order(s)</div></div>
            <div><div className={`text-xs ${muted}`}>Total sales</div><div className="text-xl font-bold">{money(report.total)}</div><div className={`text-xs ${muted}`}>before discounts</div></div>
            <div><div className={`text-xs ${muted}`}>Net takings</div><div className="text-xl font-bold">{money(report.adjustments.net)}</div><div className={`text-xs ${muted}`}>after discounts</div></div>
          </div>
        )}
        {ready && (
          <div className="mt-4 grid grid-cols-2 sm:grid-cols-5 gap-3">
            <div><div className={`text-xs ${muted}`}>Drinks sold</div><div className="text-xl font-bold">{money(report.drinks.amount)}</div><div className={`text-xs ${muted}`}>{qty(report.drinks.quantity)} items</div></div>
            <div><div className={`text-xs ${muted}`}>Food sold</div><div className="text-xl font-bold">{money(report.food.amount)}</div><div className={`text-xs ${muted}`}>{qty(report.food.quantity)} items</div></div>
            <div><div className={`text-xs ${muted}`}>Total sales</div><div className="text-xl font-bold">{money(report.total)}</div></div>
            <div><div className={`text-xs ${muted}`}>Orders</div><div className="text-xl font-bold">{report.orders}</div></div>
            <div><div className={`text-xs ${muted}`}>Still unpaid</div><div className="text-xl font-bold">{money(report.unpaid)}</div><div className={`text-xs ${muted}`}>included in the totals</div></div>
          </div>
        )}
        {ready && (
          <div className="mt-5">
            <div className="flex flex-wrap items-center gap-2" role="group" aria-label="Meal">
              {[{ key: 'all', label: 'Whole day', hours: '' }, ...MEAL_PERIODS].map((p) => (
                <button key={p.key} type="button" onClick={() => setMeal(p.key)} aria-pressed={meal === p.key}
                  className={`px-3 py-1.5 rounded-full text-sm border ${meal === p.key ? 'bg-red-600 border-red-600 text-white' : dark ? 'border-gray-600' : 'border-gray-300'}`}>
                  {p.label}{p.hours ? <span className="opacity-70"> · {p.hours}</span> : null}
                </button>
              ))}
            </div>
            <div className="mt-3 grid grid-cols-1 sm:grid-cols-3 gap-3">
              {MEAL_PERIODS.map((p) => {
                const m = dayReport.meals?.[p.key];
                return (
                  <button key={p.key} type="button" onClick={() => setMeal(meal === p.key ? 'all' : p.key)}
                    className={`text-left rounded-lg border p-3 ${meal === p.key ? 'border-red-600' : dark ? 'border-gray-700' : 'border-gray-200'}`}>
                    <div className={`text-xs ${muted}`}>{p.label} · {p.hours}</div>
                    <div className="text-lg font-bold">{money(m?.amount || 0)}</div>
                    <div className={`text-xs ${muted}`}>{qty(m?.quantity || 0)} items · {m?.orders || 0} order{m?.orders === 1 ? '' : 's'}</div>
                  </button>
                );
              })}
            </div>
            {meal !== 'all' && <p className={`mt-2 text-sm ${muted}`}>Showing {mealLabel(meal).toLowerCase()} only. The totals above and the tables below cover {mealLabel(meal).toLowerCase()} sales; the stock sheet is for the whole day.</p>}
          </div>
        )}
        {loading && <p className={`mt-3 text-sm ${muted}`}>Loading…</p>}
        {ready && foodOnBar.length > 0 && (
          <p className="mt-3 text-sm text-amber-600">
            {foodOnBar.length} item{foodOnBar.length > 1 ? 's' : ''} in food categories ({[...new Set(foodOnBar.map((i) => i.category))].join(', ')}) {foodOnBar.length > 1 ? 'are' : 'is'} still set to be served from the Bar, so {foodOnBar.length > 1 ? 'they are' : 'it is'} counted under drinks. Change it under Menu Management → Edit → Served from Kitchen.
          </p>
        )}
      </div>

      {ready && (
        <>
          {section('Drinks', <FaGlassMartiniAlt className="mr-2" />, report.drinks, 'No drinks sold on this day.')}
          {section('Food', <FaUtensils className="mr-2" />, report.food, 'No food recorded on this day. Food shows here once its menu items are set to Served from Kitchen.')}

          <div className={card}>
            <div className="flex flex-wrap items-end justify-between gap-3">
              <div>
                <h3 className="font-bold flex items-center"><FaBoxes className="mr-2" />Stock sheet at the end of the day</h3>
                <p className={`text-sm ${muted}`}>Closing = opening + received − sold − moved out. Counts are entered on the End of Day tab.</p>
              </div>
              {(stock || []).length > 1 && (
                <Select className={field} value={place} onChange={(e) => setPlace(e.target.value)} aria-label="Stock location">
                  <option value="all">All locations</option>
                  {stock.map((s) => <option key={s.location} value={s.location}>{s.location}</option>)}
                </Select>
              )}
            </div>
            {shownStock.length === 0 && <p className={`mt-4 text-sm ${muted}`}>No bar or restaurant stock locations yet.</p>}
            {shownStock.map((s) => {
              const t = stockSheetTotals(s.rows);
              return (
                <div key={s.location} className="mt-5">
                  <div className="flex flex-wrap items-baseline justify-between gap-2">
                    <h4 className="font-semibold">{s.location}</h4>
                    <span className={`text-xs ${muted}`}>Closing stock at cost {money(t.remainingValue)} · sold at cost {money(t.soldValue)} · {t.counted} of {t.items} counted{t.short ? ` · ${t.short} short` : ''}</span>
                  </div>
                  <div className="mt-2 overflow-x-auto">
                    <table className="w-full text-sm">
                      <thead><tr><th className={`${th} !text-left`}>Item</th><th className={th}>Opening</th><th className={th}>Received</th><th className={th}>Sold</th><th className={th}>Moved out</th><th className={th}>Closing</th><th className={th}>Counted</th><th className={th}>Variance</th></tr></thead>
                      <tbody>
                        {s.rows.map((r) => (
                          <tr key={r.item_id} className={line}>
                            <td className="px-3 py-2">{r.name}<span className={`ml-1 text-xs ${muted}`}>{r.unit}</span></td>
                            <td className="px-3 py-2 text-right">{qty(r.opening)}</td>
                            <td className="px-3 py-2 text-right">{Number(r.received) ? qty(r.received) : '—'}</td>
                            <td className="px-3 py-2 text-right font-medium">{qty(r.sold)}</td>
                            <td className="px-3 py-2 text-right">{Number(r.transferred_out) ? qty(r.transferred_out) : '—'}</td>
                            <td className="px-3 py-2 text-right font-semibold">{qty(r.remaining)}</td>
                            <td className="px-3 py-2 text-right">{qty(r.counted)}</td>
                            <td className={`px-3 py-2 text-right font-semibold ${r.variance == null ? '' : Number(r.variance) < 0 ? 'text-red-600' : Number(r.variance) > 0 ? 'text-amber-600' : 'text-emerald-600'}`}>
                              {r.variance == null ? '—' : `${Number(r.variance) > 0 ? '+' : ''}${qty(r.variance)}`}
                            </td>
                          </tr>
                        ))}
                        {s.rows.length === 0 && <tr><td colSpan={8} className={`px-3 py-5 text-center ${muted}`}>No stock recorded at this location.</td></tr>}
                      </tbody>
                      {s.rows.length > 0 && (
                        <tfoot><tr className={foot}>
                          <td className="px-3 py-2">Total ({t.items} items)</td><td className="px-3 py-2 text-right">{qty(t.opening)}</td><td className="px-3 py-2 text-right">{qty(t.received)}</td>
                          <td className="px-3 py-2 text-right">{qty(t.sold)}</td><td className="px-3 py-2 text-right">{qty(t.movedOut)}</td><td className="px-3 py-2 text-right">{qty(t.remaining)}</td>
                          <td className="px-3 py-2 text-right">{t.counted}</td><td className={`px-3 py-2 text-right ${t.varianceValue < 0 ? 'text-red-600' : ''}`}>{money(t.varianceValue)}</td>
                        </tr></tfoot>
                      )}
                    </table>
                  </div>
                </div>
              );
            })}
            <p className={`mt-3 text-xs ${muted}`}>The variance total is at cost. Ingredients used through recipes come out of the Main Store, so they are not on these sheets.</p>
          </div>
        </>
      )}
    </div>
  );
};

export default DailySalesReport;
