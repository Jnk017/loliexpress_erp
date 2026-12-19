BEGIN;

CREATE TABLE public.customer_pricing_proposals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  customer_id uuid NOT NULL REFERENCES public.customers(id),
  warehouse_id uuid REFERENCES public.warehouse_locations(id),
  proposed_by uuid NOT NULL REFERENCES public.user_profiles(id),
  proposed_lines jsonb NOT NULL CHECK (
    jsonb_typeof(proposed_lines)='array' AND jsonb_array_length(proposed_lines) BETWEEN 1 AND 50),
  reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 1000),
  status text NOT NULL DEFAULT 'pending_approval'
    CHECK (status IN ('pending_approval','approved','rejected')),
  created_at timestamptz NOT NULL DEFAULT now(),
  decided_by uuid REFERENCES public.user_profiles(id),
  decided_at timestamptz,
  decision_reason text
);

CREATE INDEX customer_pricing_proposals_customer
  ON public.customer_pricing_proposals(customer_id, created_at DESC);
CREATE INDEX customer_pricing_proposals_pending
  ON public.customer_pricing_proposals(created_at, id) WHERE status='pending_approval';

CREATE FUNCTION public.pricing_proposal_has_role(VARIADIC allowed text[])
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
 SELECT EXISTS (
   SELECT FROM public.user_roles r JOIN public.user_profiles u ON u.id=r.user_id
   WHERE r.user_id=auth.uid() AND r.role_code=ANY(allowed)
     AND u.is_active AND NOT coalesce(u.must_change_password,false)
 )
$$;

CREATE FUNCTION public.can_propose_customer_pricing(p_customer_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
 SELECT EXISTS (
   SELECT FROM public.customers c WHERE c.id=p_customer_id AND c.is_active AND (
     public.pricing_proposal_has_role('admin','manager') OR (
       EXISTS (SELECT FROM public.user_warehouses w
               WHERE w.user_id=auth.uid() AND w.warehouse_id=c.warehouse_id)
       AND (public.pricing_proposal_has_role('site_manager') OR (
         c.commercial_id=auth.uid() AND public.pricing_proposal_has_role('sales_rep')
       ))
     )
   )
 )
$$;

ALTER TABLE public.customer_pricing_proposals ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.customer_pricing_proposals FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.customer_pricing_proposals TO authenticated;
CREATE POLICY customer_pricing_proposals_read ON public.customer_pricing_proposals
FOR SELECT TO authenticated USING (
  public.pricing_proposal_has_role('admin','manager')
  OR (proposed_by=auth.uid() AND public.can_propose_customer_pricing(customer_id))
);

CREATE FUNCTION public.validate_customer_pricing_lines(p_lines jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=''
AS $$
DECLARE
  line jsonb;
  priced_product public.products;
  unit_name text;
  currency_code text;
  amount numeric;
  legacy boolean;
  result jsonb := '[]'::jsonb;
BEGIN
  IF jsonb_typeof(p_lines) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Liste tarifaire invalide' USING ERRCODE='22023';
  END IF;
  IF jsonb_array_length(p_lines) NOT BETWEEN 1 AND 50 THEN
    RAISE EXCEPTION 'Ajoutez entre 1 et 50 tarifs' USING ERRCODE='22023';
  END IF;
  FOR line IN SELECT value FROM jsonb_array_elements(p_lines) LOOP
    unit_name:=lower(btrim(line->>'sale_unit'));
    currency_code:=line->>'currency';
    legacy:=coalesce(line->'legacy'='true'::jsonb,false);
    IF coalesce(jsonb_typeof(line->'price'),'') NOT IN ('number','null')
       OR unit_name IS NULL OR currency_code IS NULL OR currency_code NOT IN ('CDF','USD') THEN
      RAISE EXCEPTION 'Conditionnement, devise ou prix invalide' USING ERRCODE='22023';
    END IF;
    amount:=(line->>'price')::numeric;
    SELECT * INTO priced_product FROM public.products p
      WHERE p.id=(line->>'product_id')::uuid AND p.is_active;
    IF NOT FOUND OR public.catalog_sale_packaged_price(priced_product,unit_name) IS NULL
       OR (amount IS NOT NULL AND (NOT (amount BETWEEN 0 AND 9999999999.99) OR amount<>round(amount,2)))
       OR (legacy AND (amount IS NOT NULL OR unit_name<>lower(coalesce(priced_product.unit_of_measure,'pièce')))) THEN
      RAISE EXCEPTION 'Produit, conditionnement ou prix invalide' USING ERRCODE='22023';
    END IF;
    IF result @> jsonb_build_array(jsonb_build_object(
      'product_id',priced_product.id,'sale_unit',unit_name,'currency',currency_code)) THEN
      RAISE EXCEPTION 'Le même tarif figure plusieurs fois' USING ERRCODE='22023';
    END IF;
    result:=result || jsonb_build_array(jsonb_build_object(
      'product_id',priced_product.id,'product_name',priced_product.name,
      'sale_unit',unit_name,'currency',currency_code,'price',amount,'legacy',legacy));
  END LOOP;
  RETURN result;
END
$$;

CREATE FUNCTION public.journal_customer_pricing(p_row public.customer_pricing_proposals,p_event text)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path=''
AS $$
 INSERT INTO public.operation_journal(
   operation_date,operation_type,reference_document,direction,warehouse_id,warehouse_name,
   actor_user_id,actor_name,customer_id,source_table,source_id,event,impact_summary,metadata)
 SELECT now(),'tarif_negocie_'||p_event,p_row.id::text,'internal',p_row.warehouse_id,
   w.name,u.id,u.full_name,p_row.customer_id,'customer_pricing_proposals',p_row.id,p_event,
   CASE p_event WHEN 'approuve' THEN 'Tarifs applicables aux prochaines ventes'
     WHEN 'rejete' THEN 'Proposition rejetée' ELSE 'Proposition en attente' END,
   jsonb_build_object('status',p_row.status,'line_count',jsonb_array_length(p_row.proposed_lines),
     'proposed_by',p_row.proposed_by,'decided_by',p_row.decided_by)
 FROM public.user_profiles u LEFT JOIN public.warehouse_locations w ON w.id=p_row.warehouse_id
 WHERE u.id=auth.uid()
$$;

CREATE FUNCTION public.propose_customer_pricing(p_customer_id uuid,p_lines jsonb,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE
  proposal public.customer_pricing_proposals;
BEGIN
  IF NOT public.can_propose_customer_pricing(p_customer_id) THEN
    RAISE EXCEPTION 'Accès aux propositions tarifaires refusé' USING ERRCODE='42501';
  END IF;
  INSERT INTO public.customer_pricing_proposals(customer_id,warehouse_id,proposed_by,proposed_lines,reason)
  SELECT c.id,c.warehouse_id,auth.uid(),public.validate_customer_pricing_lines(p_lines),btrim(p_reason)
  FROM public.customers c WHERE c.id=p_customer_id RETURNING * INTO proposal;
  PERFORM public.journal_customer_pricing(proposal,'propose');
  RETURN proposal.id;
END
$$;

CREATE FUNCTION public.decide_customer_pricing(p_id uuid,p_approve boolean,p_reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE
  proposal public.customer_pricing_proposals;
  lines jsonb;
  removal record;
BEGIN
  IF NOT public.pricing_proposal_has_role('admin','manager') THEN
    RAISE EXCEPTION 'Validation tarifaire réservée au Manager global et au Super Admin'
      USING ERRCODE='42501';
  END IF;
  SELECT * INTO proposal FROM public.customer_pricing_proposals WHERE id=p_id FOR UPDATE;
  IF NOT FOUND OR proposal.status<>'pending_approval' THEN
    RAISE EXCEPTION 'Proposition indisponible ou déjà traitée' USING ERRCODE='P0002';
  END IF;
  IF p_approve THEN
    PERFORM FROM public.customers c WHERE c.id=proposal.customer_id AND c.is_active
      AND c.warehouse_id IS NOT DISTINCT FROM proposal.warehouse_id FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Le client a changé de site ou est inactif' USING ERRCODE='22023';
    END IF;
    PERFORM FROM public.products p
      WHERE p.id IN (SELECT (v->>'product_id')::uuid FROM jsonb_array_elements(proposal.proposed_lines) v)
      ORDER BY p.id FOR SHARE;
    lines:=public.validate_customer_pricing_lines(proposal.proposed_lines);
    FOR removal IN SELECT * FROM jsonb_to_recordset(lines)
      r(product_id uuid,sale_unit text,currency text,price numeric,legacy boolean)
      WHERE r.price IS NULL
    LOOP
      IF removal.legacy THEN
        IF EXISTS (SELECT FROM public.customer_product_prices t
          WHERE t.customer_id=proposal.customer_id AND t.product_id=removal.product_id
            AND t.currency=removal.currency) THEN
          PERFORM public.set_customer_product_price(proposal.customer_id,removal.product_id,NULL,removal.currency);
        END IF;
      ELSE
        PERFORM public.set_customer_packaged_price(proposal.customer_id,removal.product_id,
          removal.sale_unit,removal.currency,NULL);
      END IF;
    END LOOP;
    INSERT INTO public.customer_packaged_prices(customer_id,product_id,sale_unit,currency,price)
    SELECT proposal.customer_id,r.product_id,r.sale_unit,r.currency,r.price
    FROM jsonb_to_recordset(lines) r(product_id uuid,sale_unit text,currency text,price numeric)
    WHERE r.price IS NOT NULL
    ORDER BY r.product_id,r.sale_unit,r.currency
    ON CONFLICT (customer_id,product_id,sale_unit,currency) DO UPDATE SET price=excluded.price
    WHERE customer_packaged_prices.price IS DISTINCT FROM excluded.price;
  ELSIF coalesce(length(btrim(p_reason)),0) NOT BETWEEN 1 AND 1000 THEN
    RAISE EXCEPTION 'Un motif de rejet est obligatoire' USING ERRCODE='22023';
  END IF;
  UPDATE public.customer_pricing_proposals SET
    status=CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
    decided_by=auth.uid(),decided_at=now(),decision_reason=nullif(btrim(p_reason),'')
  WHERE id=p_id RETURNING * INTO proposal;
  PERFORM public.journal_customer_pricing(proposal,CASE WHEN p_approve THEN 'approuve' ELSE 'rejete' END);
  IF NOT p_approve THEN
    INSERT INTO public.notification_queue(notification_type,recipient_id,recipient_email,channel,subject,
      message,related_entity_type,related_entity_id)
    SELECT 'change_request',u.id,coalesce(u.email,''),'push','Proposition tarifaire rejetée',
      'Motif : '||proposal.decision_reason,'customer_pricing_proposals',p_id
    FROM auth.users u WHERE u.id=proposal.proposed_by;
  END IF;
END
$$;

CREATE FUNCTION public.approve_customer_pricing_proposal(p_id uuid)
RETURNS void LANGUAGE sql SET search_path='' SECURITY DEFINER
AS $$ SELECT public.decide_customer_pricing(p_id,true,NULL) $$;

CREATE FUNCTION public.reject_customer_pricing_proposal(p_id uuid,p_reason text)
RETURNS void LANGUAGE sql SET search_path='' SECURITY DEFINER
AS $$ SELECT public.decide_customer_pricing(p_id,false,p_reason) $$;

CREATE FUNCTION public.list_pending_customer_pricing_proposals()
RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
 SELECT to_jsonb(p)||jsonb_build_object('company_name',c.company_name)
 FROM public.customer_pricing_proposals p JOIN public.customers c ON c.id=p.customer_id
 WHERE public.pricing_proposal_has_role('admin','manager') AND p.status='pending_approval'
 ORDER BY p.created_at,p.id
$$;

CREATE FUNCTION public.customer_pricing_directory(p_ids uuid[])
RETURNS TABLE(customer_id uuid,negotiated_count bigint,pending boolean,can_propose boolean,can_approve boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
 SELECT c.id,(SELECT count(*) FROM (
   SELECT sale_unit,currency,product_id FROM public.customer_packaged_prices WHERE customer_id=c.id
   UNION
   SELECT lower(coalesce(p.unit_of_measure,'pièce')),t.currency,t.product_id
   FROM public.customer_product_prices t JOIN public.products p ON p.id=t.product_id
   WHERE t.customer_id=c.id
 ) tariffs),
 EXISTS (SELECT FROM public.customer_pricing_proposals pp
   WHERE pp.customer_id=c.id AND pp.status='pending_approval' AND
     (pp.proposed_by=auth.uid() OR public.pricing_proposal_has_role('admin','manager'))),
 true,public.pricing_proposal_has_role('admin','manager')
 FROM public.customers c WHERE c.id=ANY(p_ids) AND public.can_propose_customer_pricing(c.id)
$$;

REVOKE ALL ON FUNCTION public.validate_customer_pricing_lines(jsonb),
 public.journal_customer_pricing(public.customer_pricing_proposals,text),
 public.decide_customer_pricing(uuid,boolean,text),
 public.pricing_proposal_has_role(text[]),public.can_propose_customer_pricing(uuid),
 public.propose_customer_pricing(uuid,jsonb,text),public.approve_customer_pricing_proposal(uuid),
 public.reject_customer_pricing_proposal(uuid,text),public.list_pending_customer_pricing_proposals(),
 public.customer_pricing_directory(uuid[])
 FROM PUBLIC,anon,authenticated;

GRANT EXECUTE ON FUNCTION public.pricing_proposal_has_role(text[]),public.can_propose_customer_pricing(uuid),
 public.propose_customer_pricing(uuid,jsonb,text),public.approve_customer_pricing_proposal(uuid),
 public.reject_customer_pricing_proposal(uuid,text),public.list_pending_customer_pricing_proposals(),
 public.customer_pricing_directory(uuid[]) TO authenticated;

CREATE OR REPLACE FUNCTION public.require_customer_price_manager(p_customer_id uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=''
AS $$
BEGIN
  IF NOT public.can_propose_customer_pricing(p_customer_id) THEN
    RAISE EXCEPTION 'Accès aux tarifs client refusé' USING ERRCODE='42501';
  END IF;
END
$$;

REVOKE EXECUTE ON FUNCTION public.set_customer_packaged_price(uuid,uuid,text,text,numeric),
 public.set_customer_product_price(uuid,uuid,numeric,text) FROM PUBLIC,anon,authenticated;

COMMIT;
