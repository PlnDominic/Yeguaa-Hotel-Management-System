BEGIN;

CREATE TABLE IF NOT EXISTS public.lifecycle_sms_events (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  source TEXT NOT NULL CHECK (source IN ('reservation', 'guest')),
  source_id UUID NOT NULL,
  event TEXT NOT NULL,
  actor_id UUID NOT NULL,
  phone TEXT NOT NULL,
  template_data JSONB NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  claimed_at TIMESTAMPTZ
);

ALTER TABLE public.lifecycle_sms_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.lifecycle_sms_events FROM PUBLIC, anon, authenticated;
CREATE INDEX IF NOT EXISTS lifecycle_sms_events_lookup
  ON public.lifecycle_sms_events (source, source_id, event, id DESC);

CREATE OR REPLACE FUNCTION public.record_lifecycle_sms()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  event_name TEXT;
  actor UUID := auth.uid();
  recipient TEXT;
  message_data JSONB;
  source_name TEXT;
  room_number TEXT;
BEGIN
  IF actor IS NULL OR NOT public.app_notification_scope(
    'manage_reservations', ARRAY['frontdesk']
  ) THEN
    RETURN NEW;
  END IF;

  IF TG_TABLE_NAME = 'reservations' THEN
    source_name := 'reservation';
    IF TG_OP = 'INSERT' THEN
      event_name := CASE NEW.status
        WHEN 'Reserved' THEN 'reservation_created'
        WHEN 'Confirmed' THEN 'reservation_created'
        WHEN 'Checked In' THEN 'checked_in'
      END;
    ELSIF NEW.status IS DISTINCT FROM OLD.status THEN
      event_name := CASE
        WHEN OLD.status IN ('Reserved', 'Confirmed') AND NEW.status = 'Checked In' THEN 'checked_in'
        WHEN OLD.status = 'Checked In' AND NEW.status = 'Checked Out' THEN 'checked_out'
        WHEN OLD.status IN ('Reserved', 'Confirmed') AND NEW.status = 'Cancelled' THEN 'reservation_cancelled'
        WHEN OLD.status IN ('Reserved', 'Confirmed') AND NEW.status = 'No-Show' THEN 'no_show'
      END;
    ELSIF NEW.status IN ('Reserved', 'Confirmed', 'Checked In')
      AND (NEW.room_number, NEW.check_in_date, NEW.check_out_date, NEW.room_price)
        IS DISTINCT FROM (OLD.room_number, OLD.check_in_date, OLD.check_out_date, OLD.room_price)
    THEN
      event_name := 'reservation_updated';
    END IF;

    recipient := NEW.guest_phone;
    message_data := jsonb_build_object(
      'guestName', NEW.guest_name, 'roomNumber', NEW.room_number,
      'checkInDate', NEW.check_in_date, 'checkOutDate', NEW.check_out_date,
      'roomRate', NEW.room_price, 'fee', NEW.cancellation_fee
    );
  ELSE
    source_name := 'guest';
    IF TG_OP = 'INSERT' THEN
      IF NEW.status = 'Checked In' THEN
        event_name := 'checked_in';
      END IF;
    ELSIF OLD.status = 'Checked In' AND NEW.status = 'Checked Out' THEN
      event_name := 'checked_out';
    END IF;

    recipient := NEW.phone;
    SELECT room.room_number::text INTO room_number
      FROM public.rooms AS room WHERE room.id::text = NEW.room LIMIT 1;
    message_data := jsonb_build_object(
      'guestName', NEW.name, 'roomNumber', coalesce(room_number, NEW.room),
      'checkInDate', NEW.check_in, 'checkOutDate', NEW.check_out
    );
  END IF;

  IF event_name IS NOT NULL AND nullif(btrim(recipient), '') IS NOT NULL THEN
    INSERT INTO public.lifecycle_sms_events (source, source_id, event, actor_id, phone, template_data)
    VALUES (source_name, NEW.id, event_name, actor, recipient, message_data);
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS record_reservation_lifecycle_sms ON public.reservations;
CREATE TRIGGER record_reservation_lifecycle_sms
  AFTER INSERT OR UPDATE ON public.reservations
  FOR EACH ROW EXECUTE FUNCTION public.record_lifecycle_sms();

DROP TRIGGER IF EXISTS record_guest_lifecycle_sms ON public.guests;
CREATE TRIGGER record_guest_lifecycle_sms
  AFTER INSERT OR UPDATE ON public.guests
  FOR EACH ROW EXECUTE FUNCTION public.record_lifecycle_sms();

CREATE OR REPLACE FUNCTION public.claim_lifecycle_sms(
  requested_source TEXT, requested_id UUID, requested_event TEXT, requesting_user UUID
)
RETURNS TABLE (phone TEXT, template_data JSONB)
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  UPDATE public.lifecycle_sms_events AS pending
  SET claimed_at = clock_timestamp()
  WHERE pending.id = (
    SELECT latest.id
    FROM public.lifecycle_sms_events AS latest
    WHERE latest.source = requested_source AND latest.source_id = requested_id
      AND latest.event = requested_event
    ORDER BY latest.id DESC
    LIMIT 1
  )
    AND pending.actor_id = requesting_user
    AND pending.claimed_at IS NULL
    AND pending.created_at >= now() - interval '12 hours'
  RETURNING pending.phone, pending.template_data;
$$;

REVOKE ALL ON FUNCTION public.record_lifecycle_sms(), public.claim_lifecycle_sms(TEXT, UUID, TEXT, UUID)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_lifecycle_sms(TEXT, UUID, TEXT, UUID) TO service_role;

COMMIT;
