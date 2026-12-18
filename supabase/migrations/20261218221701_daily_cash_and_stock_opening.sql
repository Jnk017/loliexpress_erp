CREATE TABLE public.daily_control_sessions (
  id uuid PRIMARY KEY,
  kind text NOT NULL CHECK (kind IN ('cash','stock')),
  warehouse_id uuid NOT NULL REFERENCES public.warehouse_locations(id),
  session_date date NOT NULL,
  status text NOT NULL DEFAULT 'pending_opening_approval' CHECK (status IN (
    'pending_opening_approval','open','pending_closing_approval','closed','rejected')),
  initiated_by uuid NOT NULL REFERENCES public.user_profiles(id),
  opening_approved_by uuid REFERENCES public.user_profiles(id),
  opened_at timestamptz,
  closing_requested_at timestamptz,
  closing_approved_by uuid REFERENCES public.user_profiles(id),
  closed_at timestamptz,
  rejection_reason text,
  variance_reason text CHECK (variance_reason IN ('casse','erreur_saisie','vol','autre')),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX daily_control_one_session_per_day
 ON public.daily_control_sessions(kind,warehouse_id,session_date) WHERE status<>'rejected';
CREATE UNIQUE INDEX daily_control_one_unfinished_session
 ON public.daily_control_sessions(kind,warehouse_id) WHERE status NOT IN ('closed','rejected');

CREATE TABLE public.daily_control_cash_lines (
  session_id uuid NOT NULL REFERENCES public.daily_control_sessions(id),
  cash_register_id uuid NOT NULL REFERENCES public.cash_registers(id),
  currency text NOT NULL CHECK (currency IN ('CDF','USD')),
  opening_amount numeric(18,2) NOT NULL CHECK (opening_amount>=0),
  opening_notes jsonb NOT NULL,
  theoretical_amount numeric(18,2),
  funds_in_transit numeric(18,2),
  closing_amount numeric(18,2),
  closing_notes jsonb,
  variance numeric(18,2) GENERATED ALWAYS AS (closing_amount-theoretical_amount) STORED,
  PRIMARY KEY(session_id,cash_register_id)
);

CREATE TABLE public.daily_control_stock_lines (
  session_id uuid NOT NULL REFERENCES public.daily_control_sessions(id),
  product_id uuid NOT NULL REFERENCES public.products(id),
  opening_theoretical integer NOT NULL CHECK (opening_theoretical>=0),
  opening_quantity integer NOT NULL CHECK (opening_quantity>=0),
  closing_theoretical integer CHECK (closing_theoretical>=0),
  closing_quantity integer CHECK (closing_quantity>=0),
  closing_unit_cost_cdf numeric(48,12),
  variance integer GENERATED ALWAYS AS (closing_quantity-closing_theoretical) STORED,
  PRIMARY KEY(session_id,product_id)
);

CREATE FUNCTION public.daily_control_day() RETURNS date
LANGUAGE sql STABLE SET search_path='' AS $$
 SELECT (now() AT TIME ZONE 'Africa/Kinshasa')::date;
$$;

CREATE FUNCTION public.daily_control_counted_cash(p_notes jsonb)
RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path='' AS $$
 SELECT CASE WHEN p_notes='[]'::jsonb THEN 0 ELSE public.cash_denominations_total(p_notes) END;
$$;

CREATE FUNCTION public.can_read_daily_control_session(p_kind text,p_site uuid,p_owner uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT public.daily_control_has_role('admin','manager','comptable')
   OR (public.can_access_warehouse(p_site) AND (
     public.daily_control_has_role('site_manager')
     OR (p_owner=auth.uid() AND (
       (p_kind='cash' AND public.daily_control_has_role('cashier'))
       OR (p_kind='stock' AND public.daily_control_has_role('warehouse_staff'))
     ))
   ));
$$;

ALTER TABLE public.daily_control_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.daily_control_cash_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.daily_control_stock_lines ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.daily_control_sessions,public.daily_control_cash_lines,
 public.daily_control_stock_lines FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.daily_control_sessions,public.daily_control_cash_lines,
 public.daily_control_stock_lines TO authenticated;
REVOKE SELECT ON public.daily_control_stock_lines FROM authenticated;
GRANT SELECT (session_id,product_id,opening_theoretical,opening_quantity,closing_theoretical,closing_quantity,variance)
ON public.daily_control_stock_lines TO authenticated;
CREATE POLICY daily_control_sessions_read ON public.daily_control_sessions FOR SELECT TO authenticated
 USING(public.can_read_daily_control_session(kind,warehouse_id,initiated_by));
CREATE POLICY daily_control_cash_lines_read ON public.daily_control_cash_lines FOR SELECT TO authenticated
 USING(EXISTS(SELECT FROM public.daily_control_sessions s WHERE s.id=session_id));
CREATE POLICY daily_control_stock_lines_read ON public.daily_control_stock_lines FOR SELECT TO authenticated
 USING(EXISTS(SELECT FROM public.daily_control_sessions s WHERE s.id=session_id));

CREATE FUNCTION public.submit_daily_control_opening(p_id uuid,p_kind text,p_site uuid,p_counts jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE existing public.daily_control_sessions; n integer;
BEGIN
 IF p_kind NOT IN ('cash','stock') OR p_kind IS NULL
    OR NOT public.can_access_warehouse(p_site)
    OR NOT (CASE p_kind WHEN 'cash' THEN public.daily_control_has_role('cashier')
                                  ELSE public.daily_control_has_role('warehouse_staff') END)
 THEN RAISE EXCEPTION 'Ouverture hors périmètre' USING ERRCODE='42501'; END IF;
 IF p_id IS NULL OR jsonb_typeof(p_counts) IS DISTINCT FROM 'object' THEN
   RAISE EXCEPTION 'Comptage invalide' USING ERRCODE='22023';
 END IF;
 PERFORM FROM public.warehouse_locations w WHERE w.id=p_site AND w.is_active FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Entrepôt actif requis' USING ERRCODE='22023'; END IF;
 SELECT * INTO existing FROM public.daily_control_sessions WHERE id=p_id;
 IF FOUND THEN
   IF existing.initiated_by=auth.uid() AND existing.kind=p_kind AND existing.warehouse_id=p_site
     AND p_counts = (CASE p_kind WHEN 'cash' THEN
       (SELECT coalesce(jsonb_object_agg(c.cash_register_id,c.opening_notes),'{}') FROM public.daily_control_cash_lines c WHERE c.session_id=p_id)
       ELSE (SELECT coalesce(jsonb_object_agg(s.product_id,s.opening_quantity),'{}') FROM public.daily_control_stock_lines s WHERE s.session_id=p_id) END)
   THEN RETURN p_id; END IF;
   RAISE EXCEPTION 'Référence déjà utilisée' USING ERRCODE='22023';
 END IF;
 INSERT INTO public.daily_control_sessions(id,kind,warehouse_id,session_date,initiated_by)
 VALUES(p_id,p_kind,p_site,public.daily_control_day(),auth.uid());
 IF p_kind='cash' THEN
   INSERT INTO public.daily_control_cash_lines(session_id,cash_register_id,currency,opening_amount,opening_notes)
   SELECT p_id,c.id,c.currency,public.daily_control_counted_cash(x.value),x.value
   FROM jsonb_each(p_counts) x JOIN public.cash_registers c ON c.id=x.key::uuid
   WHERE c.warehouse_id=p_site AND c.is_active AND c.currency IN ('CDF','USD');
   GET DIAGNOSTICS n=ROW_COUNT;
   IF n=0 OR EXISTS(SELECT FROM public.cash_registers c
    WHERE c.warehouse_id=p_site AND c.is_active AND c.currency IN ('CDF','USD')
     AND NOT (p_counts ? c.id::text))
   THEN RAISE EXCEPTION 'Comptez toutes les caisses actives du site' USING ERRCODE='22023'; END IF;
 ELSE
   INSERT INTO public.daily_control_stock_lines(session_id,product_id,opening_theoretical,opening_quantity)
   SELECT p_id,s.product_id,s.quantity,x.value::text::integer
   FROM jsonb_each(p_counts) x JOIN public.inventory_stock s ON s.product_id=x.key::uuid
   WHERE s.warehouse_id=p_site;
   GET DIAGNOSTICS n=ROW_COUNT;
   IF EXISTS(SELECT FROM public.inventory_stock s WHERE s.warehouse_id=p_site AND s.quantity<>0
        AND NOT (p_counts ? s.product_id::text))
   THEN RAISE EXCEPTION 'Comptez tous les produits présents' USING ERRCODE='22023'; END IF;
 END IF;
 IF n<>(SELECT count(*) FROM jsonb_each(p_counts)) THEN
   RAISE EXCEPTION 'Comptage hors périmètre' USING ERRCODE='22023';
 END IF;
 RETURN p_id;
END
$$;

CREATE FUNCTION public.review_daily_control_opening(p_id uuid,p_approve boolean,p_rejection text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s public.daily_control_sessions;
BEGIN
 IF NOT public.daily_control_has_role('comptable') THEN
   RAISE EXCEPTION 'Approbation réservée au Comptable' USING ERRCODE='42501';
 END IF;
 SELECT * INTO STRICT s FROM public.daily_control_sessions WHERE id=p_id FOR UPDATE;
 IF s.status=(CASE WHEN p_approve THEN 'open' ELSE 'rejected' END) THEN RETURN; END IF;
 IF p_approve IS NULL OR s.status<>'pending_opening_approval' THEN
   RAISE EXCEPTION 'Ouverture déjà traitée' USING ERRCODE='22023';
 END IF;
 IF NOT p_approve AND NULLIF(btrim(p_rejection),'') IS NULL THEN
   RAISE EXCEPTION 'Motif du rejet obligatoire' USING ERRCODE='22023';
 END IF;
 IF p_approve THEN
   IF s.session_date<>public.daily_control_day() THEN
     RAISE EXCEPTION 'La journée de cette ouverture est passée' USING ERRCODE='22023';
   END IF;
   IF EXISTS(SELECT FROM public.daily_control_cash_lines l JOIN public.cash_registers c
          ON c.id=l.cash_register_id WHERE l.session_id=p_id AND
            (l.opening_amount<>c.current_balance-public.daily_cash_reserved(c.id) OR NOT c.is_active))
      OR EXISTS(SELECT FROM public.daily_control_stock_lines WHERE session_id=p_id AND opening_theoretical<>opening_quantity)
   THEN RAISE EXCEPTION 'Le comptage initial doit être rapproché avant ouverture' USING ERRCODE='22023'; END IF;
 END IF;
 UPDATE public.daily_control_sessions SET status=CASE WHEN p_approve THEN 'open' ELSE 'rejected' END,
  opening_approved_by=auth.uid(),opened_at=CASE WHEN p_approve THEN now() END,
  rejection_reason=CASE WHEN NOT p_approve THEN btrim(p_rejection) END WHERE id=p_id;
END
$$;

REVOKE ALL ON FUNCTION public.daily_control_day(),public.daily_control_counted_cash(jsonb),
 public.can_read_daily_control_session(text,uuid,uuid),public.submit_daily_control_opening(uuid,text,uuid,jsonb),
 public.review_daily_control_opening(uuid,boolean,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.can_read_daily_control_session(text,uuid,uuid),
 public.submit_daily_control_opening(uuid,text,uuid,jsonb),public.review_daily_control_opening(uuid,boolean,text)
 TO authenticated;
