BEGIN;

-- Existing ownership policies still govern reads, read-state updates and deletes.
DROP POLICY IF EXISTS "Authenticated users can insert notifications" ON public.notifications;
REVOKE INSERT, UPDATE, TRUNCATE, REFERENCES, TRIGGER ON public.notifications FROM PUBLIC, anon, authenticated;
GRANT UPDATE ("read", read_at) ON public.notifications TO authenticated;

CREATE OR REPLACE FUNCTION public.app_notification_department(department text)
RETURNS text
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE normalized
    WHEN 'reception' THEN 'frontdesk'
    WHEN 'foodandbeverage' THEN 'foodbeverage'
    ELSE normalized
  END
  FROM (SELECT regexp_replace(lower(trim(department)), '[^a-z]', '', 'g') AS normalized) AS department_name;
$$;

CREATE OR REPLACE FUNCTION public.app_notification_scope(permission_name text, departments text[])
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT public.app_is_active_staff() AND (
    public.app_is_manager()
    OR EXISTS (
      SELECT 1 FROM public.user_profiles AS profile
      WHERE profile.user_id = auth.uid()
        AND public.app_notification_department(profile.department) = ANY (departments)
    )
    OR EXISTS (
      SELECT 1 FROM public.user_permissions AS access
      JOIN public.permissions AS permission ON permission.id = access.permission_id
      WHERE access.user_id = auth.uid() AND permission.name = permission_name
    )
  );
$$;

CREATE OR REPLACE FUNCTION public.app_insert_notifications(
  user_ids uuid[], notification_title text, notification_body text,
  notification_type text, notification_data jsonb, notification_url text
)
RETURNS SETOF public.notifications
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF notification_url IS NULL OR notification_url NOT IN (
    '/', '/billing', '/dashboard', '/inventory', '/reservations', '/restaurant', '/rooms',
    '/services', '/tasks', '/time-attendance'
  ) THEN
    RAISE EXCEPTION 'Unknown notification destination' USING ERRCODE = '22023';
  END IF;

  RETURN QUERY
  INSERT INTO public.notifications (user_id, title, body, type, data, url)
  SELECT DISTINCT recipient.id, notification_title, notification_body,
    notification_type, notification_data, notification_url
  FROM unnest(user_ids) AS recipient(id)
  RETURNING *;
END;
$$;

CREATE OR REPLACE FUNCTION public.send_notification_to_users(
  user_ids uuid[], notification_title text, notification_body text,
  notification_type text DEFAULT 'info', notification_data jsonb DEFAULT '{}',
  notification_url text DEFAULT '/'
)
RETURNS SETOF public.notifications
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Staff access required' USING ERRCODE = '42501';
  END IF;

  IF EXISTS (
    SELECT 1 FROM unnest(user_ids) AS recipient(id)
    LEFT JOIN public.user_profiles AS profile ON profile.user_id = recipient.id
    WHERE recipient.id IS NULL OR NOT (
      coalesce((profile.password_change_required = false AND (
        profile.user_id = auth.uid()
        OR public.app_is_manager()
        OR CASE
          WHEN notification_title = 'New Task Assigned' AND notification_url = '/tasks' THEN
            public.app_notification_scope('manage_tasks', ARRAY['housekeeping', 'frontdesk'])
            AND EXISTS (
              SELECT 1 FROM public.tasks AS task
              WHERE task.id::text = notification_data->>'taskId'
                AND lower(task.assignee) IN (profile.user_id::text, lower(profile.full_name))
            )
          WHEN notification_title = 'Task Completed' AND notification_url = '/tasks' THEN
            profile.role IN ('admin', 'administrator', 'manager')
            AND public.app_notification_scope('manage_tasks', ARRAY['housekeeping', 'frontdesk'])
            AND EXISTS (
              SELECT 1 FROM public.tasks AS task
              WHERE task.id::text = notification_data->>'taskId' AND task.status = 'Completed'
            )
          WHEN notification_title = 'Request Approved' AND notification_url = '/tasks' THEN
            public.app_notification_scope('manage_inventory', ARRAY['inventory'])
            AND EXISTS (
              SELECT 1 FROM public.inventory_requests AS request
              WHERE request.id::text = notification_data->>'requestId'
                AND request.requested_by = profile.user_id
                AND request.approved_by = auth.uid()
                AND request.status IN ('approved', 'fulfilled')
            )
          WHEN notification_title = 'Payment Received' AND notification_url = '/billing' THEN
            profile.role IN ('admin', 'administrator', 'manager')
            AND public.app_notification_scope('manage_billing', ARRAY['frontdesk', 'finance', 'accounting'])
          ELSE false
        END
      )), false)
      OR (
        notification_title = 'Order Ready' AND notification_url = '/restaurant'
        AND public.app_notification_scope('manage_restaurant', ARRAY['foodbeverage'])
        AND EXISTS (
          SELECT 1 FROM public.restaurant_orders AS restaurant_order
          WHERE restaurant_order.id::text = notification_data->>'orderId'
            AND restaurant_order.guest_id = recipient.id
            AND restaurant_order.status = 'ready'
        )
      )
    )
  ) THEN
    RAISE EXCEPTION 'Notification recipient outside permitted scope' USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT * FROM public.app_insert_notifications(
    user_ids, notification_title, notification_body, notification_type, notification_data, notification_url
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.send_notification_to_department(
  department_name text, notification_title text, notification_body text,
  notification_type text DEFAULT 'info', notification_data jsonb DEFAULT '{}',
  notification_url text DEFAULT '/'
)
RETURNS SETOF public.notifications
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  target_department text := public.app_notification_department(department_name);
  recipients uuid[];
BEGIN
  IF NOT public.app_is_active_staff() OR NOT coalesce(
    public.app_is_manager() OR CASE
      WHEN target_department = 'frontdesk' AND notification_title = 'New Reservation' AND notification_url = '/reservations' THEN
        public.app_notification_scope('manage_reservations', ARRAY['frontdesk'])
      WHEN target_department = 'housekeeping' AND notification_title = 'Guest Checked In' AND notification_url = '/rooms' THEN
        public.app_notification_scope('manage_reservations', ARRAY['frontdesk'])
      WHEN target_department = 'housekeeping' AND notification_title = 'Guest Checked Out' AND notification_url = '/tasks' THEN
        public.app_notification_scope('manage_reservations', ARRAY['frontdesk'])
      WHEN target_department = 'maintenance' AND notification_title = 'Maintenance Request' AND notification_url = '/services' THEN
        public.app_notification_scope('manage_services', ARRAY['frontdesk', 'housekeeping', 'maintenance'])
      WHEN target_department = 'foodbeverage' AND notification_title = 'New Order' AND notification_url = '/restaurant' THEN
        public.app_notification_scope('manage_restaurant', ARRAY['foodbeverage'])
      ELSE false
    END, false
  ) THEN
    RAISE EXCEPTION 'Notification department outside permitted scope' USING ERRCODE = '42501';
  END IF;

  SELECT array_agg(profile.user_id) INTO recipients
  FROM public.user_profiles AS profile
  WHERE profile.password_change_required = false
    AND public.app_notification_department(profile.department) = target_department;

  RETURN QUERY
  SELECT * FROM public.app_insert_notifications(
    recipients, notification_title, notification_body, notification_type, notification_data, notification_url
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.send_notification_to_role(
  user_role text, notification_title text, notification_body text,
  notification_type text DEFAULT 'info', notification_data jsonb DEFAULT '{}',
  notification_url text DEFAULT '/'
)
RETURNS SETOF public.notifications
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  recipients uuid[];
BEGIN
  IF NOT public.app_is_active_staff() OR NOT coalesce(
    public.app_is_manager() OR (user_role = 'manager' AND CASE
      WHEN notification_title = 'New Reservation' AND notification_url = '/reservations' THEN
        public.app_notification_scope('manage_reservations', ARRAY['frontdesk'])
      WHEN notification_title = 'Low Stock Alert' AND notification_url = '/inventory' THEN
        public.app_notification_scope('manage_inventory', ARRAY['inventory', 'supermarket'])
      WHEN notification_title = 'New Inventory Request' AND notification_url = '/inventory' THEN EXISTS (
        SELECT 1 FROM public.inventory_requests AS request
        WHERE request.id::text = notification_data->>'requestId'
          AND request.requested_by = auth.uid()
      )
      WHEN notification_title = 'Overdue Payment' AND notification_url = '/billing' THEN
        public.app_notification_scope('manage_billing', ARRAY['frontdesk', 'finance', 'accounting'])
      ELSE false
    END), false
  ) THEN
    RAISE EXCEPTION 'Notification role outside permitted scope' USING ERRCODE = '42501';
  END IF;

  SELECT array_agg(profile.user_id) INTO recipients
  FROM public.user_profiles AS profile
  WHERE profile.password_change_required = false
    AND (profile.role = user_role OR user_role = 'all_staff');

  RETURN QUERY
  SELECT * FROM public.app_insert_notifications(
    recipients, notification_title, notification_body, notification_type, notification_data, notification_url
  );
END;
$$;

REVOKE ALL ON FUNCTION
  public.app_notification_department(text),
  public.app_notification_scope(text, text[]),
  public.app_insert_notifications(uuid[], text, text, text, jsonb, text),
  public.clean_old_notifications()
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.clean_old_notifications() TO service_role;

REVOKE ALL ON FUNCTION
  public.send_notification_to_users(uuid[], text, text, text, jsonb, text),
  public.send_notification_to_department(text, text, text, text, jsonb, text),
  public.send_notification_to_role(text, text, text, text, jsonb, text)
FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION
  public.send_notification_to_users(uuid[], text, text, text, jsonb, text),
  public.send_notification_to_department(text, text, text, text, jsonb, text),
  public.send_notification_to_role(text, text, text, text, jsonb, text)
TO authenticated;

COMMIT;
