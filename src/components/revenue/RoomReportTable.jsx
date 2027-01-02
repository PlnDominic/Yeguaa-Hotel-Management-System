import React from 'react';

const money = (n) => `GH₵${(Number(n) || 0).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
const HEAD = ['Room', 'Type', 'Guest', 'Checked in', 'Status', 'Nights', 'Rate', 'Revenue'];

/** One line per room stay with its revenue for the period. `room` comes from buildRoomRevenue. */
const RoomReportTable = ({ room }) => (
  <div className="overflow-x-auto">
    <table className="w-full text-sm text-left">
      <caption className="sr-only">Room revenue by room</caption>
      <thead className="text-xs uppercase text-gray-500 dark:text-gray-400">
        <tr>{HEAD.map((h, i) => <th key={h} scope="col" className={`px-4 py-2 ${i > 4 ? 'text-right' : ''}`}>{h}</th>)}</tr>
      </thead>
      <tbody className="divide-y divide-gray-200 dark:divide-gray-700">
        {room.lines.map((l) => (
          <tr key={l.key}>
            <td className="px-4 py-2 font-medium">{l.room}</td>
            <td className="px-4 py-2">{l.type}</td>
            <td className="px-4 py-2">{l.guest}</td>
            <td className="px-4 py-2 whitespace-nowrap">{l.checkIn}</td>
            <td className="px-4 py-2">{l.status}</td>
            <td className="px-4 py-2 text-right">{l.nights}</td>
            <td className="px-4 py-2 text-right">{money(l.rate)}</td>
            <td className="px-4 py-2 text-right font-semibold">{money(l.amount)}</td>
          </tr>
        ))}
        {room.lines.length === 0 && <tr><td colSpan={8} className="px-4 py-6 text-center text-gray-500">No rooms occupied in this period.</td></tr>}
      </tbody>
      <tfoot><tr className="font-semibold border-t-2 border-gray-300 dark:border-gray-600"><td colSpan={7} className="px-4 py-2">Total room revenue</td><td className="px-4 py-2 text-right">{money(room.total)}</td></tr></tfoot>
    </table>
  </div>
);

export default RoomReportTable;
