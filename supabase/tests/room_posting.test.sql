-- Tests for 20261124_room_posting_checked_in_only.sql. Run after all migrations on a mock-auth Postgres (see finance.test.sql).
\set ON_ERROR_STOP 1
\set VERBOSITY terse

-- Rooms 201 and 202 come from the hotel rooms migration; 903 is a spare for the "never occupied" case.
INSERT INTO rooms (id, room_number, type, status, price, capacity) VALUES (903, 903, 'Standard', 'Available', 350, 2) ON CONFLICT DO NOTHING;
ALTER TABLE guests DISABLE TRIGGER guests_checkout_gate;   -- the checkout gate needs a real settlement; only the room check is tested here
INSERT INTO guests (name, room, status) VALUES ('In House', '201', 'Checked In'), ('Gone', '202', 'Checked Out');
INSERT INTO services (id, name, price, available) VALUES (9001, 'Laundry', 30, true), (9002, 'Extra towels', 0, true);

DO $$
BEGIN
  IF NOT public.room_has_checked_in_guest('201') OR NOT public.room_has_checked_in_guest('Room 201') THEN RAISE EXCEPTION 'occupied room not recognised'; END IF;
  IF public.room_has_checked_in_guest('202') OR public.room_has_checked_in_guest('903') OR public.room_has_checked_in_guest('') OR public.room_has_checked_in_guest(NULL) THEN
    RAISE EXCEPTION 'vacant or checked-out room treated as occupied';
  END IF;

  -- room service: allowed for 201, refused for a checked-out (202) or never-occupied (903) room
  INSERT INTO restaurant_orders (order_type, room_number, status, total_amount) VALUES ('room-service', 201, 'pending', 20);
  BEGIN INSERT INTO restaurant_orders (order_type, room_number, status, total_amount) VALUES ('room-service', 202, 'pending', 20);
        RAISE EXCEPTION 'order to a checked-out room was accepted';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  BEGIN INSERT INTO restaurant_orders (order_type, room_number, status, total_amount) VALUES ('room-service', 903, 'pending', 20);
        RAISE EXCEPTION 'order to a vacant room was accepted';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  -- dine-in orders carry no room and are never blocked; so are cancellations
  INSERT INTO restaurant_orders (order_type, room_number, status, total_amount) VALUES ('dine-in', NULL, 'pending', 20);
  UPDATE restaurant_orders SET status = 'cancelled' WHERE order_type = 'room-service' AND room_number = 201;

  -- an order already on the room can still be completed after the guest leaves
  UPDATE guests SET status = 'Checked Out' WHERE room = '201';
  INSERT INTO guests (name, room, status) VALUES ('In House 2', '201', 'Checked In');
  INSERT INTO restaurant_orders (order_type, room_number, status, total_amount) VALUES ('room-service', 201, 'pending', 20);
  UPDATE guests SET status = 'Checked Out' WHERE room = '201';
  UPDATE restaurant_orders SET payment_status = 'paid' WHERE order_type = 'room-service' AND room_number = 201 AND status = 'pending';

  -- services: priced ones need a checked-in room, free ones do not
  INSERT INTO service_requests (room, service_id, service_name, requested_by, status) VALUES ('202', 9002, 'Extra towels', 'x', 'Pending');
  BEGIN INSERT INTO service_requests (room, service_id, service_name, requested_by, status) VALUES ('202', 9001, 'Laundry', 'x', 'Pending');
        RAISE EXCEPTION 'priced service on a vacant room was accepted';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  INSERT INTO guests (name, room, status) VALUES ('Back Again', '903', 'Checked In');
  INSERT INTO service_requests (room, service_id, service_name, requested_by, status) VALUES ('Room 903', 9001, 'Laundry', 'x', 'Pending');
  UPDATE service_requests SET status = 'Completed' WHERE room = 'Room 903';
END $$;
\echo room_posting: ok
