BEGIN;
ALTER TABLE public.cash_registers ADD COLUMN delivery_driver_id uuid
  REFERENCES public.user_profiles(id) ON DELETE SET NULL;
CREATE UNIQUE INDEX cash_register_driver_site_currency
  ON public.cash_registers(delivery_driver_id,warehouse_id,currency);

CREATE FUNCTION public.delivery_cash_due(i public.invoices)
RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $$
  SELECT CASE WHEN i.payment_condition='Cash à la livraison'
    THEN greatest(i.total_amount-coalesce(i.amount_paid,0)
      -coalesce(i.delivery_fee_credited,0)-coalesce(i.item_amount_credited,0),0)
    ELSE 0 END
$$;
REVOKE ALL ON FUNCTION public.delivery_cash_due(public.invoices) FROM PUBLIC,anon,authenticated;

ALTER FUNCTION public.list_scoped_delivery_missions(text,uuid,integer)
  RENAME TO list_delivery_missions_base;
REVOKE ALL ON FUNCTION public.list_delivery_missions_base(text,uuid,integer)
  FROM PUBLIC,anon,authenticated;
CREATE FUNCTION public.list_scoped_delivery_missions(
  p_status text DEFAULT NULL,p_route_id uuid DEFAULT NULL,p_limit integer DEFAULT 100
) RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT jsonb_set(base,'{sales_orders,cod_amount}',to_jsonb(public.delivery_cash_due(i)))
  FROM public.list_delivery_missions_base(p_status,p_route_id,p_limit) base
  JOIN public.deliveries d ON d.id=(base->>'id')::uuid
  LEFT JOIN public.invoices i ON i.order_id=d.order_id
  ORDER BY d.created_at DESC,d.id
$$;
REVOKE ALL ON FUNCTION public.list_scoped_delivery_missions(text,uuid,integer)
  FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.list_scoped_delivery_missions(text,uuid,integer) TO authenticated;

CREATE FUNCTION public.delivery_cash_totals()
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
      AND ((public.has_rbac_permission('deliveries.assigned') AND r.driver_id=auth.uid())
           OR (public.has_rbac_permission('deliveries.manage')
               AND public.can_access_warehouse(coalesce(d.warehouse_id,o.warehouse_id))))
    GROUP BY i.currency
  ) totals
$$;

ALTER FUNCTION public.confirm_delivery(uuid,text,text) RENAME TO finalize_delivery_stock;
REVOKE ALL ON FUNCTION public.finalize_delivery_stock(uuid,text,text) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.complete_delivery_with_cash(p_delivery_id uuid,p_collected numeric,
  p_signature_url text,p_notes text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  mission public.deliveries;
  route public.delivery_routes;
  order_row public.sales_orders;
  invoice public.invoices;
  result jsonb;
  due numeric;
  site uuid;
  drawer_id uuid;
  paid_id uuid;
BEGIN
  SELECT * INTO mission FROM public.deliveries WHERE id=p_delivery_id FOR UPDATE;
  SELECT * INTO route FROM public.delivery_routes WHERE id=mission.route_id FOR SHARE;
  SELECT * INTO order_row FROM public.sales_orders WHERE id=mission.order_id FOR UPDATE;
  site := coalesce(mission.warehouse_id,order_row.warehouse_id);
  IF auth.uid() IS NULL OR NOT coalesce(
     (public.has_rbac_permission('deliveries.assigned') AND route.driver_id=auth.uid())
     OR (public.has_rbac_permission('deliveries.manage') AND public.can_access_warehouse(site)),false)
  THEN RAISE EXCEPTION 'Delivery confirmation denied' USING ERRCODE='42501'; END IF;
  IF EXISTS (SELECT FROM public.stock_handovers WHERE delivery_id=mission.id) THEN
    RETURN jsonb_build_object('success',true,'delivery_id',mission.id);
  END IF;
  IF site IS NULL THEN
    RAISE EXCEPTION 'Pending delivery and active assigned warehouse required' USING ERRCODE='22023';
  END IF;
  IF order_row.warehouse_id IS NOT NULL AND order_row.warehouse_id<>site THEN
    RAISE EXCEPTION 'Delivery warehouse must match order origin' USING ERRCODE='22023';
  END IF;
  SELECT * INTO invoice FROM public.invoices WHERE order_id=mission.order_id FOR UPDATE;
  due := public.delivery_cash_due(invoice);
  IF due IS DISTINCT FROM coalesce(p_collected,0) THEN
    RAISE EXCEPTION 'Confirm the exact cash collected for this invoice' USING ERRCODE='22023';
  END IF;
  IF due>0 AND route.driver_id IS NULL THEN
    RAISE EXCEPTION 'An assigned driver is required for cash collection' USING ERRCODE='22023';
  END IF;
  IF mission.warehouse_id IS NULL THEN
    UPDATE public.deliveries SET warehouse_id=site WHERE id=mission.id;
  END IF;
  result := public.finalize_delivery_stock(mission.id,p_signature_url,p_notes);
  IF result->>'success' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION USING MESSAGE=coalesce(result->>'error','Delivery unavailable'), ERRCODE='P0001';
  END IF;
  IF due>0 THEN
    INSERT INTO public.cash_registers(name,currency,opening_balance,current_balance,is_active,warehouse_id,delivery_driver_id)
    VALUES ('Caisse livraison ' || left(route.driver_id::text,8) || ' · ' || invoice.currency,
      invoice.currency,0,0,true,site,route.driver_id)
    ON CONFLICT(delivery_driver_id,warehouse_id,currency) DO NOTHING;
    SELECT id INTO STRICT drawer_id FROM public.cash_registers
    WHERE delivery_driver_id=route.driver_id AND warehouse_id=site AND currency=invoice.currency;
    INSERT INTO public.payments(invoice_id,amount,payment_method,reference_number,currency)
    VALUES (invoice.id,due,'Espèces','LIV-' || mission.id,invoice.currency) RETURNING id INTO paid_id;
    PERFORM public.post_operational_treasury('customer_payment',paid_id,mission.id,'cash',
      drawer_id,invoice.currency,due);
    UPDATE public.operational_treasury_postings SET payment_method='cash'
      WHERE source_type='customer_payment' AND source_id=paid_id;
    UPDATE public.invoices SET amount_paid=coalesce(amount_paid,0)+due,payment_status='paid'
      WHERE id=invoice.id;
    UPDATE public.sales_orders SET payment_status='paid' WHERE id=mission.order_id;
    INSERT INTO public.audit_logs(table_name,record_id,action_type,user_id,new_values)
    VALUES ('payments',paid_id,'insert',auth.uid(),jsonb_build_object(
      'operation','delivery_cash_collection','delivery_id',mission.id,'amount',due,'currency',invoice.currency));
  END IF;
  RETURN result;
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('success',false,'error',SQLERRM,'code',SQLSTATE);
END;
$$;

CREATE FUNCTION public.confirm_delivery(p_delivery_id uuid,p_signature_url text DEFAULT NULL,p_notes text DEFAULT NULL)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path TO ''
AS $$ SELECT public.complete_delivery_with_cash(p_delivery_id,NULL,p_signature_url,p_notes); $$;

DROP FUNCTION public.confirm_delivery_mission(uuid);
CREATE FUNCTION public.confirm_delivery_mission(p_delivery_id uuid,p_collected numeric DEFAULT NULL)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path TO ''
AS $$ SELECT public.complete_delivery_with_cash(p_delivery_id,p_collected,NULL,NULL); $$;

REVOKE ALL ON FUNCTION public.complete_delivery_with_cash(uuid,numeric,text,text),
 public.confirm_delivery(uuid,text,text),public.confirm_delivery_mission(uuid,numeric),
 public.delivery_cash_totals() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.confirm_delivery(uuid,text,text),
 public.confirm_delivery_mission(uuid,numeric),public.delivery_cash_totals() TO authenticated;
COMMIT;
