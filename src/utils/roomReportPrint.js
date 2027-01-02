import { HOTEL_NAME } from '../lib/hotelBrand';
import { esc, money, printHtml, PRINT_CSS } from './printDocument';

export const roomRowsHtml = (room) => `<table><thead><tr><th>Room</th><th>Type</th><th>Guest</th><th>Checked in</th><th>Status</th><th class="r">Nights</th><th class="r">Rate</th><th class="r">Revenue</th></tr></thead><tbody>${
  room.lines.map((l) => `<tr><td>${esc(l.room)}</td><td>${esc(l.type)}</td><td>${esc(l.guest)}</td><td>${esc(l.checkIn)}</td><td>${esc(l.status)}</td><td class="r">${esc(l.nights)}</td><td class="r">${money(l.rate)}</td><td class="r">${money(l.amount)}</td></tr>`).join('')
  || '<tr><td colspan="8">No rooms occupied in this period.</td></tr>'}</tbody><tfoot><tr><td colspan="7">Total room revenue</td><td class="r">${money(room.total)}</td></tr></tfoot></table>`;

export const printRoomReport = (room, period, preparedBy = '') => printHtml(`<!doctype html><html><head><meta charset="utf-8"><title>Room report ${esc(period)}</title><style>${PRINT_CSS}</style></head><body>
<h1>${esc(HOTEL_NAME)}</h1><h2>Room report · ${esc(period)}</h2><p class="sub">Each night counts on its own day, starting the day the guest checks in. Room charges only, taxes included.</p>
${roomRowsHtml(room)}
<div class="sig"><div>Prepared by: ${esc(preparedBy)}</div><div>Checked by</div><div>Approved by (manager)</div></div></body></html>`);
