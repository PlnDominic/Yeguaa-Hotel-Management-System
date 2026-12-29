import React from 'react';
import Select from '../ui/Select';
import { ADJUSTMENT_MODES } from '../../utils/orderAdjustment';

// Discount / complimentary controls for the order screens. `adj` and `onChange` are the { mode, value, reason } state;
// `result` is applyAdjustment(...) for the current order, used to show the new total and any problem.
const OrderAdjustment = ({ adj, onChange, result, dark }) => {
  const field = `rounded-lg border px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500 ${dark ? 'bg-gray-700 border-gray-600 text-white placeholder-gray-400' : 'bg-gray-50 border-gray-300 text-gray-900'}`;
  const muted = dark ? 'text-gray-400' : 'text-gray-500';
  const set = (patch) => onChange({ ...adj, ...patch });
  return (
    <div className="space-y-2 mb-3">
      <div className="flex gap-2">
        <Select aria-label="Discount or complimentary" value={adj.mode} onChange={(e) => set({ mode: e.target.value, value: '' })} className={`${field} flex-1`}>
          {ADJUSTMENT_MODES.map(([id, label]) => <option key={id} value={id}>{label}</option>)}
        </Select>
        {(adj.mode === 'percent' || adj.mode === 'amount') && (
          <input type="number" min="0" step="0.01" max={adj.mode === 'percent' ? 100 : undefined} inputMode="decimal" aria-label="Discount value"
            value={adj.value} onChange={(e) => set({ value: e.target.value })} placeholder={adj.mode === 'percent' ? '%' : 'GH₵'} className={`${field} w-24`} />
        )}
      </div>
      {adj.mode !== 'none' && (
        <>
          <input value={adj.reason} onChange={(e) => set({ reason: e.target.value })} maxLength={200} aria-label="Reason"
            placeholder={adj.mode === 'comp' ? 'Reason (e.g. guest of the manager)' : 'Reason for the discount'} className={`${field} w-full`} />
          {result.error && <p className="text-xs text-red-500">{result.error}</p>}
          {!result.error && result.discount > 0 && (
            <p className={`text-xs ${muted}`}>
              {result.isComplimentary ? `On the house: GH₵${result.gross.toFixed(2)} not charged` : `Discount GH₵${result.discount.toFixed(2)} off GH₵${result.gross.toFixed(2)}`}
            </p>
          )}
        </>
      )}
    </div>
  );
};

export default OrderAdjustment;
