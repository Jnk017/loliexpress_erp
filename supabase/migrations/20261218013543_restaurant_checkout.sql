ALTER TABLE public.restaurant_tickets ADD COLUMN invoice_id uuid UNIQUE REFERENCES public.invoices(id);
CREATE TABLE public.restaurant_counter_customers (
 warehouse_id uuid PRIMARY KEY REFERENCES public.warehouse_locations(id),
 customer_id uuid NOT NULL UNIQUE REFERENCES public.customers(id)
);
ALTER TABLE public.restaurant_counter_customers ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.restaurant_counter_customers FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.restaurant_payment_accounts(p_id uuid)
RETURNS TABLE(id uuid,name text,kind text,method text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
 WITH eligible AS (
  SELECT coalesce(w.kitchen_site_warehouse_id,w.id) site,r.currency
  FROM public.restaurant_tickets t JOIN public.warehouse_locations w ON w.id=t.warehouse_id
   JOIN public.restaurant_recipes r ON r.id=t.recipe_id
  WHERE t.id=p_id AND t.status IN ('served','sold','prepared')
   AND public.can_access_warehouse(t.warehouse_id)
   AND (public.has_rbac_permission('restaurant.manage') OR
    (public.has_rbac_permission('restaurant.pos') AND t.created_by=auth.uid()))
 )
 SELECT c.id,c.name::text,'cash','cash' FROM eligible e JOIN public.cash_registers c
   ON c.warehouse_id=e.site AND c.currency=e.currency
 WHERE c.is_active AND c.delivery_driver_id IS NULL
 UNION ALL
 SELECT b.id,b.account_name::text,'bank','mobile_money' FROM eligible e JOIN public.bank_accounts b
   ON b.warehouse_id=e.site AND b.currency=e.currency
 WHERE b.is_active AND b.account_channel='mobile_money'
$$;

CREATE FUNCTION public.settle_restaurant_ticket(p_id uuid,p_kind text,p_account_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE
 t public.restaurant_tickets; r public.restaurant_recipes; i public.invoices;
 site uuid; customer uuid; total numeric; method text; rate numeric := 1;
BEGIN
 SELECT * INTO t FROM public.restaurant_tickets WHERE id=p_id FOR UPDATE;
 IF auth.uid() IS NULL OR t.id IS NULL OR NOT public.can_access_warehouse(t.warehouse_id)
    OR NOT (public.has_rbac_permission('restaurant.manage') OR
      (public.has_rbac_permission('restaurant.pos') AND t.created_by=auth.uid()))
 THEN RAISE EXCEPTION 'Restaurant checkout denied' USING ERRCODE='42501'; END IF;
 IF t.status NOT IN ('served','sold') AND NOT
    (t.status='prepared' AND public.has_rbac_permission('restaurant.manage'))
 THEN RAISE EXCEPTION 'Ticket must be served before checkout' USING ERRCODE='P4304'; END IF;
 SELECT * INTO STRICT r FROM public.restaurant_recipes WHERE id=t.recipe_id;
 total:=r.price*t.quantity;
 IF t.invoice_id IS NOT NULL THEN
   IF NOT EXISTS(SELECT FROM public.operational_treasury_postings x
     WHERE x.source_type='restaurant_sale' AND x.source_id=p_id AND x.account_id=p_account_id
       AND x.account_kind=p_kind AND x.currency=r.currency AND x.signed_amount=total)
   THEN RAISE EXCEPTION 'Ticket is already paid to another account' USING ERRCODE='22023'; END IF;
   SELECT * INTO STRICT i FROM public.invoices WHERE id=t.invoice_id;
   RETURN jsonb_build_object('id',i.id,'invoice_number',i.invoice_number);
 END IF;
 SELECT a.method INTO method FROM public.restaurant_payment_accounts(p_id) a WHERE a.id=p_account_id AND a.kind=p_kind;
 IF method IS NULL THEN RAISE EXCEPTION 'Restaurant account denied' USING ERRCODE='42501'; END IF;
 SELECT coalesce(w.kitchen_site_warehouse_id,w.id) INTO STRICT site FROM public.warehouse_locations w WHERE w.id=t.warehouse_id;
 PERFORM pg_advisory_xact_lock(hashtextextended(site::text,545));
 SELECT cm.customer_id INTO customer FROM public.restaurant_counter_customers cm WHERE cm.warehouse_id=site;
 IF customer IS NULL THEN
  INSERT INTO public.customers(company_name,contact_person,phone,warehouse_id,is_active)
  VALUES('Client comptoir · Restaurant','Client comptoir','Non renseigné',site,true) RETURNING id INTO customer;
  INSERT INTO public.restaurant_counter_customers VALUES(site,customer);
 END IF;
 IF r.currency='USD' THEN
  SELECT e.rate INTO rate FROM public.exchange_rates e WHERE e.currency_pair='USD/CDF' AND
   e.effective_at<=now() AND e.rate>0 AND e.rate<'Infinity'::numeric ORDER BY e.effective_at DESC,e.id DESC LIMIT 1;
  IF rate IS NULL THEN RAISE EXCEPTION 'USD/CDF rate required' USING ERRCODE='22023'; END IF;
 END IF;
 INSERT INTO public.invoices(id,customer_id,invoice_date,due_date,subtotal,tax_amount,total_amount,
   amount_paid,payment_status,notes,created_at,currency,exchange_rate,payment_condition,home_delivery,delivery_fee)
 VALUES(gen_random_uuid(),customer,now(),now(),total,0,total,total,'paid',
   format('Restaurant · %s × %s · Ticket %s',t.quantity,r.dish_name,t.id),now(),r.currency,rate,'Comptant',false,0)
 RETURNING * INTO i;
 INSERT INTO public.payments(id,invoice_id,payment_date,amount,payment_method,reference_number,created_at,currency)
 VALUES(gen_random_uuid(),i.id,now(),total,method,t.id::text,now(),r.currency);
 UPDATE public.restaurant_tickets SET invoice_id=i.id WHERE id=t.id;
 PERFORM public.post_operational_treasury('restaurant_sale',t.id,t.id,p_kind,p_account_id,r.currency,total);
 UPDATE public.restaurant_tickets SET status='sold',completed_at=now() WHERE id=t.id;
 RETURN jsonb_build_object('id',i.id,'invoice_number',i.invoice_number);
END
$$;

ALTER FUNCTION public.transition_restaurant_ticket(uuid,text,text,uuid,text) RENAME TO transition_restaurant_ticket_before_checkout;
REVOKE ALL ON FUNCTION public.transition_restaurant_ticket_before_checkout(uuid,text,text,uuid,text) FROM PUBLIC,anon,authenticated;
CREATE FUNCTION public.transition_restaurant_ticket(p_id uuid,p_action text,p_kind text DEFAULT NULL,
 p_account_id uuid DEFAULT NULL,p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE t public.restaurant_tickets;
BEGIN
 IF p_action='sell' THEN
   PERFORM public.settle_restaurant_ticket(p_id,p_kind,p_account_id);
 ELSIF p_action='lose' THEN
   SELECT * INTO t FROM public.restaurant_tickets WHERE id=p_id FOR UPDATE;
   IF t.status='served' THEN
     IF NOT public.has_rbac_permission('restaurant.approve_cancellation')
       OR NOT public.can_access_warehouse(t.warehouse_id)
     THEN RAISE EXCEPTION 'Restaurant loss denied' USING ERRCODE='42501'; END IF;
     IF coalesce(char_length(btrim(p_reason)),0) NOT BETWEEN 1 AND 250
       OR t.prepared_cost_cdf IS NULL
     THEN RAISE EXCEPTION 'Restaurant loss requires reason and cost' USING ERRCODE='22023'; END IF;
     INSERT INTO public.expenses(id,category,description,amount,currency,status,requested_by,
       created_by,expense_date,executed_at,urgency)
     VALUES(t.id,'Perte/Casse Restaurant',btrim(p_reason),round(t.prepared_cost_cdf,2),'CDF',
       'executed',auth.uid(),auth.uid(),(now() AT TIME ZONE 'Africa/Kinshasa')::date,now(),'normal');
     UPDATE public.restaurant_tickets SET status='lost',loss_expense_id=t.id,
       loss_reason=btrim(p_reason),completed_at=now() WHERE id=t.id;
   ELSE
     PERFORM public.transition_restaurant_ticket_before_checkout(p_id,p_action,p_kind,p_account_id,p_reason);
   END IF;
 ELSE
   PERFORM public.transition_restaurant_ticket_before_checkout(p_id,p_action,p_kind,p_account_id,p_reason);
 END IF;
END
$$;

REVOKE ALL ON FUNCTION public.restaurant_payment_accounts(uuid),public.settle_restaurant_ticket(uuid,text,uuid),
public.transition_restaurant_ticket(uuid,text,text,uuid,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.restaurant_payment_accounts(uuid),public.settle_restaurant_ticket(uuid,text,uuid),
public.transition_restaurant_ticket(uuid,text,text,uuid,text) TO authenticated;

CREATE FUNCTION public.list_restaurant_invoices()
RETURNS TABLE(id uuid,invoice_number text,invoice_date timestamptz,total_amount numeric,currency text,notes text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
 SELECT i.id,i.invoice_number::text,i.invoice_date,i.total_amount,i.currency,i.notes
 FROM public.restaurant_tickets t JOIN public.invoices i ON i.id=t.invoice_id
 WHERE auth.uid() IS NOT NULL AND public.can_access_warehouse(t.warehouse_id)
 AND (public.has_rbac_permission('invoices.accounting.read') OR public.has_rbac_permission('invoices.manage')
      OR public.has_rbac_permission('restaurant.manage')
      OR (public.has_rbac_permission('restaurant.pos') AND t.created_by=auth.uid()))
 ORDER BY i.invoice_date DESC,i.id LIMIT 100
$$;
REVOKE ALL ON FUNCTION public.list_restaurant_invoices() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.list_restaurant_invoices() TO authenticated;
CREATE OR REPLACE FUNCTION public.get_restaurant_workflow(p_screen text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result jsonb;
BEGIN
    IF p_screen IS NULL OR p_screen NOT IN ('pos','kds')
        OR NOT public.has_rbac_permission('restaurant.'||p_screen) THEN
        RAISE EXCEPTION 'Restaurant screen denied' USING ERRCODE='42501';
    END IF;
    SELECT jsonb_build_object(
        'recipes',CASE WHEN p_screen='pos' THEN coalesce((
            SELECT jsonb_agg(jsonb_build_object('id',latest.id,'name',d.name) ORDER BY d.name)
            FROM public.restaurant_dishes d CROSS JOIN LATERAL (
              SELECT r.id FROM public.restaurant_recipes r WHERE r.dish_id=d.id ORDER BY r.version DESC LIMIT 1
            ) latest),'[]'::jsonb) ELSE '[]'::jsonb END,
        'kitchens',CASE WHEN p_screen='pos' THEN coalesce((
            SELECT jsonb_agg(jsonb_build_object('id',id,'name',name) ORDER BY name)
            FROM public.warehouse_locations WHERE is_active AND stock_purpose='kitchen'
              AND public.can_access_warehouse(id)
        ),'[]'::jsonb) ELSE '[]'::jsonb END,
        'tickets',coalesce((SELECT jsonb_agg(to_jsonb(t) ORDER BY t.created_at,t.id) FROM (
            SELECT x.id,x.status,x.table_label,x.quantity,x.created_at,x.invoice_id,r.price*x.quantity AS amount,r.currency,r.dish_name AS dish,w.name AS kitchen
            FROM public.restaurant_tickets x JOIN public.restaurant_recipes r ON r.id=x.recipe_id
            JOIN public.warehouse_locations w ON w.id=x.warehouse_id
            WHERE (x.status IN ('ordered','preparing','prepared') OR (p_screen='pos' AND x.status='served'))
              AND public.can_access_warehouse(x.warehouse_id)
              AND (p_screen='kds' OR x.created_by=auth.uid()
                   OR public.has_rbac_permission('restaurant.approve_cancellation'))
            ORDER BY x.created_at,x.id
        ) t),'[]'::jsonb)
    ) INTO result;
    RETURN result;
END;
$$;

CREATE OR REPLACE FUNCTION public.report_accounting_lines(
  p_start timestamptz, p_end timestamptz, p_currency text
)
RETURNS TABLE (
  kind text, id uuid, reference text, party text, occurred_at timestamptz,
  amount numeric, cost numeric
)
LANGUAGE sql STABLE SET search_path TO ''
AS $$
  WITH delivered AS NOT MATERIALIZED (
    SELECT i.id,i.order_id,i.invoice_number::text AS number,i.currency,
           h.delivery_id,h.warehouse_id,c.company_name::text AS customer,
           greatest(i.invoice_date,h.handed_over_at) AS recognized_at,
           i.subtotal-coalesce(i.discount_amount,0) AS goods_net,
           CASE WHEN i.currency='CDF' THEN 1::numeric
                WHEN i.exchange_rate>0 AND i.exchange_rate<'Infinity'::numeric THEN i.exchange_rate END AS rate
    FROM public.invoices i
    JOIN public.stock_handovers h ON h.order_id=i.order_id
    LEFT JOIN public.customers c ON c.id=i.customer_id
    WHERE i.currency=p_currency AND i.invoice_date<p_end AND h.handed_over_at<p_end
      AND public.can_access_warehouse(h.warehouse_id)
  )
  SELECT 'sale',d.id,d.number,d.customer,d.recognized_at,d.goods_net,
         shops.value_cdf/d.rate
  FROM delivered d
  CROSS JOIN LATERAL (
    WITH expected AS (
      SELECT oi.product_id,sum(l.original_qty) AS quantity
      FROM public.invoice_lines l JOIN public.order_items oi ON oi.id=l.order_item_id
      WHERE l.invoice_id=d.id GROUP BY oi.product_id
    ), outgoing AS (
      SELECT m.product_id,sum(m.quantity) AS quantity,sum(-v.value_delta_cdf) AS value,
             bool_and(v.value_delta_cdf IS NOT NULL AND v.quantity_delta=-m.quantity) AS priced
      FROM public.stock_movements m LEFT JOIN public.inventory_movement_costs v ON v.movement_id=m.id
      WHERE m.reference_type='customer_handover' AND m.reference_id=d.delivery_id
        AND m.warehouse_id=d.warehouse_id AND m.movement_type='out'
      GROUP BY m.product_id
    )
    SELECT CASE WHEN count(*)>0 AND bool_and(e.quantity IS NOT NULL AND o.quantity IS NOT NULL
               AND e.quantity=o.quantity AND o.priced) THEN sum(o.value) END AS value_cdf
    FROM expected e FULL JOIN outgoing o USING(product_id)
  ) shops
  WHERE d.recognized_at>=p_start
  UNION ALL
  SELECT 'credit',c.id,d.number,d.customer,greatest(c.created_at,d.recognized_at),-c.amount,0
  FROM public.invoice_item_credits c JOIN delivered d ON d.id=c.invoice_id
  WHERE c.created_at<p_end AND greatest(c.created_at,d.recognized_at)>=p_start
  UNION ALL
  SELECT 'return',r.id,d.number,d.customer,greatest(r.inspected_at,d.recognized_at),0,-recovered.value_cdf/d.rate
  FROM public.customer_return_inspections r
  JOIN public.order_items oi ON oi.id=r.order_item_id
  JOIN delivered d ON d.order_id=oi.order_id
  CROSS JOIN LATERAL (
    SELECT CASE WHEN count(*)=1 AND bool_and(v.value_delta_cdf IS NOT NULL
               AND v.quantity_delta=r.sellable_quantity AND m.quantity=r.sellable_quantity)
                THEN sum(v.value_delta_cdf) END AS value_cdf
    FROM public.stock_movements m LEFT JOIN public.inventory_movement_costs v ON v.movement_id=m.id
    WHERE m.reference_type='inspected_customer_return' AND m.reference_id=r.id
      AND m.product_id=oi.product_id AND m.warehouse_id=r.warehouse_id AND m.movement_type='return'
  ) recovered
  WHERE r.sellable_quantity>0 AND r.inspected_at<p_end
    AND greatest(r.inspected_at,d.recognized_at)>=p_start
    AND public.can_access_warehouse(r.warehouse_id)
  UNION ALL
  SELECT 'expense',e.id,e.description,e.category,
         e.expense_date::timestamp AT TIME ZONE 'Africa/Kinshasa',e.amount,0
  FROM public.expenses e
  WHERE e.currency=p_currency AND e.status IN ('paid','executed')
    AND e.expense_date::timestamp AT TIME ZONE 'Africa/Kinshasa'>=p_start
    AND e.expense_date::timestamp AT TIME ZONE 'Africa/Kinshasa'<p_end
    AND public.can_access_warehouse(e.warehouse_id)
  UNION ALL
  SELECT 'sale',i.id,i.invoice_number::text,'Restaurant',i.invoice_date,i.subtotal,
         CASE WHEN i.currency='CDF' THEN t.prepared_cost_cdf
              WHEN i.exchange_rate>0 THEN t.prepared_cost_cdf/i.exchange_rate END
  FROM public.restaurant_tickets t JOIN public.invoices i ON i.id=t.invoice_id
  WHERE t.status='sold' AND i.currency=p_currency AND i.invoice_date>=p_start AND i.invoice_date<p_end
     AND public.can_access_warehouse(t.warehouse_id)
$$;

