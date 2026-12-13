BEGIN;
CREATE FUNCTION public.list_delivery_drivers(p_warehouse_id uuid)
RETURNS TABLE(id uuid, full_name text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 SELECT u.id,u.full_name FROM public.user_profiles u
 JOIN public.user_roles r ON r.user_id=u.id AND r.role_code='delivery_agent'
 JOIN public.user_warehouses a ON a.user_id=u.id AND a.warehouse_id=p_warehouse_id
 JOIN public.warehouse_locations w ON w.id=a.warehouse_id AND w.is_active
 WHERE auth.uid() IS NOT NULL AND public.has_rbac_permission('deliveries.manage')
   AND public.can_access_warehouse(p_warehouse_id)
   AND u.is_active AND NOT u.must_change_password
 ORDER BY u.full_name,u.id
$$;
REVOKE ALL ON FUNCTION public.list_delivery_drivers(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.list_delivery_drivers(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_my_delivery_profile()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT jsonb_build_object('warehouse_name',w.name,'employee_code',matched.code)
  FROM public.user_profiles u
  LEFT JOIN public.warehouse_locations w ON w.id=u.warehouse_id
  LEFT JOIN LATERAL (
    SELECT CASE WHEN count(*)=1 THEN min(e.employee_code) END AS code
    FROM public.personnel_employees e
    WHERE e.warehouse_id=u.warehouse_id AND lower(btrim(e.email))=lower(btrim(u.email))
      AND nullif(btrim(u.email),'') IS NOT NULL
  ) matched ON true
  WHERE u.id=auth.uid() AND public.has_rbac_permission('deliveries.assigned')
$$;

CREATE OR REPLACE FUNCTION public.plan_order_delivery(
  p_order_id uuid, p_driver_id uuid, p_warehouse_id uuid, p_address text, p_route_date date
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  locked_order public.sales_orders;
  existing_delivery public.deliveries;
  created_route_id uuid;
  created_delivery_id uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT public.has_rbac_permission('deliveries.manage') THEN
    RAISE EXCEPTION 'Delivery planning denied' USING ERRCODE = '42501';
  END IF;
  IF p_route_date IS NULL OR coalesce(length(btrim(p_address)), 0) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Address and route date required' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO locked_order FROM public.sales_orders WHERE id=p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order unavailable' USING ERRCODE = '22023';
  END IF;
  IF locked_order.warehouse_id IS DISTINCT FROM p_warehouse_id
      OR NOT public.can_access_warehouse(p_warehouse_id) THEN
    RAISE EXCEPTION 'Delivery warehouse must match order origin' USING ERRCODE='42501';
  END IF;
  SELECT * INTO existing_delivery FROM public.deliveries WHERE order_id=p_order_id ORDER BY id LIMIT 1;
  IF FOUND THEN
    IF existing_delivery.warehouse_id = p_warehouse_id
       AND existing_delivery.delivery_address = btrim(p_address)
       AND (SELECT count(*) FROM public.deliveries WHERE order_id=p_order_id) = 1
       AND EXISTS (
         SELECT FROM public.delivery_routes WHERE id=existing_delivery.route_id
           AND driver_id=p_driver_id AND route_date=p_route_date
       ) THEN
      RETURN existing_delivery.id;
    END IF;
    RAISE EXCEPTION 'Order already has a delivery plan' USING ERRCODE = '22023';
  END IF;
  IF locked_order.order_status IS DISTINCT FROM 'shipped'
     OR NOT EXISTS (SELECT FROM public.list_delivery_drivers(p_warehouse_id) AS driver
                    WHERE driver.id=p_driver_id)
     OR NOT EXISTS (SELECT FROM public.warehouse_locations WHERE id=p_warehouse_id AND is_active) THEN
    RAISE EXCEPTION 'Shipped order, active driver and active warehouse required' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.delivery_routes(route_name,driver_id,route_date,status)
    VALUES ('Commande ' || locked_order.order_number,p_driver_id,p_route_date,'pending')
    RETURNING id INTO created_route_id;
  INSERT INTO public.deliveries(order_id,route_id,warehouse_id,delivery_address,status)
    VALUES (p_order_id,created_route_id,p_warehouse_id,btrim(p_address),'pending')
    RETURNING id INTO created_delivery_id;
  INSERT INTO public.audit_logs(table_name,record_id,action_type,user_id,new_values)
    VALUES ('deliveries',created_delivery_id,'insert',auth.uid(),jsonb_build_object(
      'operation','plan_order_delivery','order_id',p_order_id,'route_id',created_route_id,
      'warehouse_id',p_warehouse_id,'driver_id',p_driver_id));
  RETURN created_delivery_id;
END;
$function$;
CREATE OR REPLACE FUNCTION public.finalize_delivery_stock(
    p_delivery_id uuid, p_signature_url text DEFAULT NULL, p_notes text DEFAULT NULL
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $handover$
DECLARE
    delivery_row public.deliveries%ROWTYPE;
    order_row public.sales_orders%ROWTYPE;
    line record;
    available integer;
    ledger_quantity bigint;
BEGIN
    SELECT * INTO delivery_row FROM public.deliveries WHERE id = p_delivery_id FOR UPDATE;
    IF NOT FOUND OR NOT public.can_access_warehouse(delivery_row.warehouse_id) OR NOT (
        public.has_rbac_permission('deliveries.manage') OR
        (public.has_rbac_permission('deliveries.assigned') AND EXISTS (
          SELECT FROM public.delivery_routes r
          WHERE r.id=delivery_row.route_id AND r.driver_id=auth.uid()))
    ) THEN
        RAISE EXCEPTION 'Delivery confirmation denied' USING ERRCODE = '42501';
    END IF;
    IF EXISTS (SELECT 1 FROM public.stock_handovers WHERE delivery_id = p_delivery_id) THEN
        RETURN jsonb_build_object('success',true,'delivery_id',p_delivery_id);
    END IF;
    IF delivery_row.status IS NULL OR delivery_row.status NOT IN ('pending','in_transit')
        OR NOT EXISTS (SELECT 1 FROM public.warehouse_locations WHERE id = delivery_row.warehouse_id AND is_active) THEN
        RAISE EXCEPTION 'Pending delivery and active assigned warehouse required' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO order_row FROM public.sales_orders WHERE id = delivery_row.order_id FOR UPDATE;
    IF NOT FOUND OR order_row.order_status IS DISTINCT FROM 'shipped' THEN
        RAISE EXCEPTION 'The order must be shipped before handover' USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.order_items WHERE order_id = order_row.id)
        OR EXISTS (SELECT 1 FROM public.order_items WHERE order_id = order_row.id
                    AND (product_id IS NULL OR quantity IS NULL OR quantity < 1)) THEN
        RAISE EXCEPTION 'Order items are unavailable' USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.stock_handovers(order_id,delivery_id,warehouse_id,handed_over_by)
    VALUES (order_row.id,p_delivery_id,delivery_row.warehouse_id,auth.uid());
    FOR line IN SELECT product_id,sum(quantity)::integer AS quantity
        FROM public.order_items WHERE order_id = order_row.id GROUP BY product_id ORDER BY product_id
    LOOP
        SELECT s.quantity INTO available FROM public.inventory_stock s
        WHERE s.product_id = line.product_id AND s.warehouse_id = delivery_row.warehouse_id FOR UPDATE;
        IF NOT FOUND OR available IS NULL OR available < line.quantity THEN
            RAISE EXCEPTION 'Insufficient stock in the assigned warehouse' USING ERRCODE = '22003';
        END IF;
        SELECT coalesce(sum(CASE WHEN m.movement_type = 'out' THEN -m.quantity::bigint ELSE m.quantity END),0)
        INTO ledger_quantity FROM public.stock_movements m
        WHERE m.product_id = line.product_id AND m.warehouse_id = delivery_row.warehouse_id;
        IF ledger_quantity <> available THEN
            RAISE EXCEPTION 'Reconcile the warehouse stock before handover' USING ERRCODE = '22003';
        END IF;
        INSERT INTO public.stock_movements(product_id,warehouse_id,movement_type,quantity,
            reference_id,reference_type,created_by)
        VALUES (line.product_id,delivery_row.warehouse_id,'out',line.quantity,
            p_delivery_id,'customer_handover',auth.uid());
    END LOOP;
    UPDATE public.deliveries SET status = 'delivered', actual_delivery_time = now(),
        signature_url = coalesce(p_signature_url,signature_url), notes = coalesce(p_notes,notes)
    WHERE id = p_delivery_id;
    UPDATE public.sales_orders SET order_status = 'delivered' WHERE id = order_row.id;
    INSERT INTO public.audit_logs(table_name,record_id,action_type,new_values,user_id)
    VALUES ('deliveries',p_delivery_id,'update',jsonb_build_object(
        'operation','customer_handover','warehouse_id',delivery_row.warehouse_id),auth.uid());
    RETURN jsonb_build_object('success',true,'delivery_id',p_delivery_id);
EXCEPTION WHEN OTHERS THEN
    RETURN jsonb_build_object('success',false,'error',SQLERRM);
END;
$handover$;
REVOKE ALL ON FUNCTION public.require_stock_handover(),public.require_order_stock_handover() FROM PUBLIC, anon, authenticated;
CREATE OR REPLACE FUNCTION public.delivery_cash_totals()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT coalesce(jsonb_object_agg(currency,amount),'{}'::jsonb)
  FROM (
    SELECT i.currency,sum(public.delivery_cash_due(i)) amount
    FROM public.deliveries d
    JOIN public.delivery_routes r ON r.id=d.route_id
    JOIN public.sales_orders o ON o.id=d.order_id
    JOIN public.invoices i ON i.order_id=o.id
    WHERE auth.uid() IS NOT NULL AND d.status IN ('pending','in_transit')
      AND public.delivery_cash_due(i)>0
      AND public.can_access_warehouse(coalesce(d.warehouse_id,o.warehouse_id))
      AND ((public.has_rbac_permission('deliveries.assigned') AND r.driver_id=auth.uid())
           OR (public.has_rbac_permission('deliveries.manage')
               AND public.can_access_warehouse(coalesce(d.warehouse_id,o.warehouse_id))))
    GROUP BY i.currency
  ) totals
$$;

CREATE OR REPLACE FUNCTION public.list_delivery_missions_base(p_status text DEFAULT NULL,p_route_id uuid DEFAULT NULL,p_limit integer DEFAULT 100)
RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 SELECT jsonb_build_object(
   'id',d.id,'status',d.status,'warehouse_id',coalesce(d.warehouse_id,o.warehouse_id),
   'delivery_address',coalesce(nullif(btrim(d.delivery_address),''),c.address),
   'estimated_time',d.estimated_time,'actual_delivery_time',d.actual_delivery_time,
   'notes',d.notes,'latitude',d.latitude,'longitude',d.longitude,
   'sales_orders',jsonb_build_object('order_number',o.order_number,
     'currency',coalesce(i.currency,o.currency),
     'outstanding',coalesce(CASE WHEN i.id IS NOT NULL THEN greatest(i.total_amount-coalesce(i.amount_paid,0)-i.delivery_fee_credited-i.item_amount_credited,0) END,
       CASE WHEN o.payment_status='paid' THEN 0 ELSE o.total_amount END),
     'customers',jsonb_build_object('company_name',c.company_name,'phone',c.phone)),
   'delivery_routes',jsonb_build_object('route_name',r.route_name,'route_date',r.route_date),
   'items',coalesce((SELECT jsonb_agg(jsonb_build_object('name',p.name,'quantity',coalesce(oi.sale_quantity,oi.quantity),
     'unit',coalesce(oi.sale_unit,p.unit_of_measure)) ORDER BY oi.id) FROM public.order_items oi
     JOIN public.products p ON p.id=oi.product_id WHERE oi.order_id=o.id),'[]'::jsonb))
 FROM public.deliveries d JOIN public.sales_orders o ON o.id=d.order_id
 JOIN public.customers c ON c.id=o.customer_id
 LEFT JOIN public.delivery_routes r ON r.id=d.route_id
 LEFT JOIN public.invoices i ON i.order_id=o.id
 WHERE auth.uid() IS NOT NULL
   AND public.can_access_warehouse(coalesce(d.warehouse_id,o.warehouse_id)) AND
    ((public.has_rbac_permission('deliveries.assigned') AND r.driver_id=auth.uid())
     OR (public.has_rbac_permission('deliveries.manage')
         AND public.can_access_warehouse(coalesce(d.warehouse_id,o.warehouse_id))))
   AND (p_status IS NULL OR d.status::text=p_status)
   AND (p_route_id IS NULL OR r.id=p_route_id)
 ORDER BY d.created_at DESC,d.id LIMIT greatest(1,least(coalesce(p_limit,100),100));
$$;


COMMIT;
