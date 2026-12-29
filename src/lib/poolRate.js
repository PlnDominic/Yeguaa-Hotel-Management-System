// Pool entry rates. The database enforces the same amounts (record_pool_payment, 20261237), so this is display only.
export const POOL_ENTRY_RATE = 30;
export const POOL_PASS_TYPE = 'Pool Entry';
export const POOL_RATES = [
  { pass: 'Pool Entry', label: 'Standard', amount: 30 },
  { pass: 'Child Rate', label: 'Child', amount: 25 },
  { pass: 'Female Rate', label: 'Female', amount: 25 },
  { pass: 'Complimentary', label: 'Complimentary (free)', amount: 0 },
];
