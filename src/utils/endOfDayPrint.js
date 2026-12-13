import { HOTEL_NAME } from '../lib/hotelBrand';
import { esc, money, printHtml, PRINT_CSS } from './printDocument';

const METHOD = { cash: 'Cash', card: 'Card', mobile_money: 'Mobile money', momo: 'Mobile money', bank: 'Bank', room_charge: 'Room charge', unknown: 'Other' };
const label = (m) => METHOD[m] || String(m).replace('_', ' ');

/**
 * End of Day slip for one person's day.
 * kpis: [[label, value]], methods: { cash: 12 }, table: { title, head: [..], body: [[..]], right: [col indexes] }, counted/overShort optional.
 */
export const endOfDayHtml = ({ title, person, personLabel = 'Staff', date, kpis = [], methods = {}, counted = null, overShort = null, table = null, notes = '', closedLabel = '', preparedBy = '' }) => {
  const methodRows = Object.entries(methods || {}).map(([k, v]) => `<tr><td>${esc(label(k))}</td><td class="r">${money(v)}</td></tr>`).join('');
  const cash = Number(methods?.cash) || 0;
  const t = table && table.body.length ? `<h3>${esc(table.title)}</h3><table><thead><tr>${table.head.map((h, i) => `<th${(table.right || []).includes(i) ? ' class="r"' : ''}>${esc(h)}</th>`).join('')}</tr></thead><tbody>${table.body.map((r) => `<tr>${r.map((c, i) => `<td${(table.right || []).includes(i) ? ' class="r"' : ''}>${esc(c)}</td>`).join('')}</tr>`).join('')}</tbody></table>` : '';
  return `<!doctype html><html><head><meta charset="utf-8"><title>${esc(title)} ${esc(date)}</title><style>${PRINT_CSS}</style></head><body>
<h1>${esc(HOTEL_NAME)}</h1><h2>${esc(title)} · ${esc(date)}</h2>
<p class="sub">${esc(personLabel)}: <b>${esc(person || '—')}</b>${closedLabel ? ` · ${esc(closedLabel)}` : ''} · Printed ${esc(new Date().toLocaleString())}</p>
<div class="kpis">${kpis.map(([k, v]) => `<div class="kpi">${esc(k)}<b>${esc(v)}</b></div>`).join('')}</div>
<h3>Takings by method</h3><table><tbody>${methodRows || '<tr><td>No takings</td><td class="r">—</td></tr>'}</tbody></table>
<h3>Cash</h3><table><tbody><tr><td>Cash expected</td><td class="r">${money(cash)}</td></tr>
<tr><td>Cash counted</td><td class="r">${counted == null || counted === '' ? '—' : money(counted)}</td></tr>
<tr class="tot"><td>Over / (short)</td><td class="r">${overShort == null ? (counted == null || counted === '' ? '—' : money(Number(counted) - cash)) : money(overShort)}</td></tr></tbody></table>
${t}${notes ? `<p class="note"><b>Handover notes:</b> ${esc(notes)}</p>` : ''}
<div class="sig"><div>${esc(personLabel)}: ${esc(person || '')}</div><div>Checked by</div><div>Approved by (manager)</div></div>
${preparedBy ? `<p class="note">Printed by ${esc(preparedBy)}</p>` : ''}</body></html>`;
};

export const printEndOfDay = (opts) => printHtml(endOfDayHtml(opts));
