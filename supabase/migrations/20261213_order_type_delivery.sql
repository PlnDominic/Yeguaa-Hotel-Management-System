-- The Point of Sale now offers Delivery as an order type next to Dine-in, Take Away and Room Service.
DO $$
DECLARE c TEXT;
BEGIN
  FOR c IN SELECT conname FROM pg_constraint
           WHERE conrelid = 'public.restaurant_orders'::regclass AND contype = 'c' AND pg_get_constraintdef(oid) ILIKE '%order_type%'
  LOOP
    EXECUTE format('ALTER TABLE public.restaurant_orders DROP CONSTRAINT %I', c);
  END LOOP;
  ALTER TABLE public.restaurant_orders
    ADD CONSTRAINT restaurant_orders_order_type_check CHECK (order_type IN ('dine-in','room-service','takeaway','delivery'));
END $$;
