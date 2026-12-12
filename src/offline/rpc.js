// What the screen is told when a server function is saved for later (offline), and what it changes on screen meanwhile.
const optimisticRpc = (name, args = {}, newId) => {
  switch (name) {
    case 'record_reservation_deposit': return newId();
    case 'record_stock_count': return { queued: true, difference: 'checked when uploaded', expected: 'pending' };
    case 'check_in_reservation': return true;
    default: return { queued: true, offline: true };
  }
};

/** Row changes to lay over saved reads until the call is uploaded: [{ table, match: [[col, value]], set }]. */
const rpcEffects = (name, args = {}) => {
  switch (name) {
    case 'check_in_reservation':
      return [{ table: 'reservations', match: [['id', String(args.p_reservation)]], set: { status: 'Checked In' } }];
    case 'record_reservation_deposit':
      return [{ table: 'reservation_deposits', insert: { reservation_id: String(args.p_reservation), amount: Number(args.p_amount) || 0, method: args.p_method || 'cash' } }];
    case 'kitchen_advance':
      return [{ table: 'restaurant_order_items', match: [['id', String(args.p_item)]], set: { status: args.p_status } }];
    case 'settle_checkout':
      return [{ table: 'rooms', match: [['id', String(args.p_room)]], set: { status: 'Available', housekeeping_status: 'Dirty', guest: null } }];
    default: return [];
  }
};

module.exports = { optimisticRpc, rpcEffects };
