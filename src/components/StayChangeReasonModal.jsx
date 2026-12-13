import React, { useState } from 'react';

/** Asks reception for the reason behind a room change or an earlier check-out. The reason goes to every admin and manager. */
const StayChangeReasonModal = ({ summary, dark, busy, onConfirm, onCancel }) => {
  const [reason, setReason] = useState('');
  const ready = reason.trim().length >= 5;
  return (
    <div className="fixed inset-0 z-[70] flex items-center justify-center bg-black/60 p-4" onClick={onCancel}>
      <form
        onSubmit={(e) => { e.preventDefault(); if (ready && !busy) onConfirm(reason.trim()); }}
        onClick={(e) => e.stopPropagation()}
        className={`w-full max-w-md space-y-3 rounded-xl p-5 shadow-2xl ${dark ? 'bg-gray-800 text-white' : 'bg-white text-gray-900'}`}
      >
        <h3 className="text-lg font-bold">Reason for the change</h3>
        <p className="text-sm opacity-80">{summary}</p>
        <label className="block text-sm">Why is this being changed? (sent to the admin and managers)
          <textarea
            value={reason}
            onChange={(e) => setReason(e.target.value)}
            rows={3}
            autoFocus
            placeholder="e.g. Guest complained the air conditioner was not cooling"
            className={`mt-1 w-full rounded-lg border px-3 py-2 text-sm ${dark ? 'border-gray-600 bg-gray-700 text-white' : 'border-gray-300 bg-white text-gray-900'}`}
          />
        </label>
        <div className="flex gap-3 pt-1">
          <button type="submit" disabled={!ready || busy} className="flex-1 rounded-lg bg-red-600 py-2 font-semibold text-white hover:bg-red-700 disabled:opacity-50">
            {busy ? 'Saving…' : 'Save change and notify management'}
          </button>
          <button type="button" onClick={onCancel} className={`flex-1 rounded-lg border py-2 ${dark ? 'border-gray-600' : 'border-gray-300'}`}>Cancel</button>
        </div>
      </form>
    </div>
  );
};

export default StayChangeReasonModal;
