-- Staff numbers: given automatically, in order, never changed, never repeated.
\set ON_ERROR_STOP on
BEGIN;
INSERT INTO public.staff (first_name, last_name, email, position, department) VALUES ('A','One','a1@x.com','p','d'), ('B','Two','b2@x.com','p','d');
DO $$
DECLARE a text; b text;
BEGIN
  SELECT staff_no INTO a FROM public.staff WHERE email='a1@x.com';
  SELECT staff_no INTO b FROM public.staff WHERE email='b2@x.com';
  IF a !~ '^YIH-\d{4}$' OR b !~ '^YIH-\d{4}$' OR a = b THEN RAISE EXCEPTION 'bad numbers % %', a, b; END IF;
  IF substr(b,5)::int <> substr(a,5)::int + 1 THEN RAISE EXCEPTION 'not in order'; END IF;
  UPDATE public.staff SET staff_no = 'HACK-1', first_name = 'AA' WHERE email='a1@x.com';
  IF (SELECT staff_no FROM public.staff WHERE email='a1@x.com') <> a THEN RAISE EXCEPTION 'number changed'; END IF;
  BEGIN
    INSERT INTO public.staff (first_name, last_name, email, position, department, staff_no) VALUES ('C','Three','c3@x.com','p','d','YIH-9999');
    IF (SELECT staff_no FROM public.staff WHERE email='c3@x.com') = 'YIH-9999' THEN RAISE EXCEPTION 'insert could pick its own number'; END IF;
  END;
  RAISE NOTICE 'staff numbers ok';
END $$;
ROLLBACK;
