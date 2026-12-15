BEGIN;
ALTER TABLE public.personnel_employees
    ADD COLUMN address text CHECK (length(address) <= 500),
    ADD COLUMN emergency_contact text CHECK (length(emergency_contact) <= 200),
    ADD COLUMN warehouse_id uuid REFERENCES public.warehouse_locations(id) ON DELETE RESTRICT;
ALTER TABLE public.user_profiles
    ADD COLUMN job_title text CHECK (length(job_title) <= 120),
    ADD COLUMN address text CHECK (length(address) <= 500),
    ADD COLUMN emergency_contact text CHECK (length(emergency_contact) <= 200),
    ADD COLUMN warehouse_id uuid REFERENCES public.warehouse_locations(id) ON DELETE RESTRICT;
-- Existing profiles keep their current assignment until manually reconciled.
CREATE FUNCTION public.guard_profile_warehouse_assignment()
RETURNS trigger LANGUAGE plpgsql SET search_path TO ''
AS $$
BEGIN
  IF current_user IN ('anon','authenticated')
       AND NEW.warehouse_id IS DISTINCT FROM OLD.warehouse_id
       AND NOT public.has_rbac_permission('users.manage_roles') THEN
    RAISE EXCEPTION 'Warehouse assignment denied' USING ERRCODE='42501';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER guard_profile_warehouse_assignment
BEFORE UPDATE OF warehouse_id ON public.user_profiles
FOR EACH ROW EXECUTE FUNCTION public.guard_profile_warehouse_assignment();
CREATE TABLE public.personnel_fixed_payments (
    employee_id uuid NOT NULL REFERENCES public.personnel_employees(id) ON DELETE CASCADE,
    category_id uuid NOT NULL REFERENCES public.personnel_payment_categories(id),
    amount numeric(12,2) NOT NULL CHECK (amount > 0 AND amount <> 'NaN'::numeric),
    currency text NOT NULL CHECK (currency IN ('CDF','USD')),
    PRIMARY KEY (employee_id, category_id)
);
ALTER TABLE public.personnel_fixed_payments ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.personnel_fixed_payments FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.personnel_fixed_payments TO authenticated;
CREATE POLICY personnel_fixed_payments_read ON public.personnel_fixed_payments
FOR SELECT TO authenticated USING (public.has_rbac_permission('personnel.manage'));

CREATE FUNCTION public.save_personnel_profile(p_id uuid,p_profile jsonb,p_fixed_payments jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid := p_id;
        v_site uuid;
        v_line record;
BEGIN
  IF NOT public.has_rbac_permission('personnel.references.manage') THEN
    RAISE EXCEPTION 'Employee management denied' USING ERRCODE='42501';
  END IF;
  IF jsonb_typeof(p_profile) IS DISTINCT FROM 'object'
     OR octet_length(p_profile::text)>8192
     OR jsonb_typeof(p_fixed_payments) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Invalid employee profile' USING ERRCODE='22023';
  END IF;
  IF jsonb_array_length(p_fixed_payments)>100 THEN
    RAISE EXCEPTION 'Too many fixed payments' USING ERRCODE='22023';
  END IF;
  v_site := (p_profile->>'warehouse_id')::uuid;
  PERFORM 1 FROM public.warehouse_locations WHERE id=v_site AND is_active FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Active warehouse required' USING ERRCODE='22023'; END IF;
  IF coalesce(length(btrim(p_profile->>'employee_code')),0) NOT BETWEEN 1 AND 48
     OR coalesce(length(btrim(p_profile->>'full_name')),0) NOT BETWEEN 1 AND 160 THEN
    RAISE EXCEPTION 'Employee code and name required' USING ERRCODE='22023';
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO public.personnel_employees(employee_code,full_name,warehouse_id)
    VALUES (btrim(p_profile->>'employee_code'),btrim(p_profile->>'full_name'),v_site)
    RETURNING id INTO v_id;
  END IF;
  UPDATE public.personnel_employees SET
      employee_code=btrim(p_profile->>'employee_code'),full_name=btrim(p_profile->>'full_name'),
      job_title=nullif(btrim(p_profile->>'job_title'),''),
      email=nullif(btrim(p_profile->>'email'),''),
      phone=nullif(btrim(p_profile->>'phone'),''),
      address=nullif(btrim(p_profile->>'address'),''),
      emergency_contact=nullif(btrim(p_profile->>'emergency_contact'),''),
      contract_type=nullif(btrim(p_profile->>'contract_type'),''),
      hired_on=(p_profile->>'hired_on')::date,
      warehouse_id=v_site
  WHERE id=v_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Employee not found' USING ERRCODE='P0002'; END IF;
  DELETE FROM public.personnel_fixed_payments WHERE employee_id=v_id;
  FOR v_line IN SELECT * FROM jsonb_to_recordset(p_fixed_payments)
      AS f(category_id uuid,amount numeric,currency text)
  LOOP
    IF v_line.amount IS NULL OR v_line.amount::text IN ('NaN','Infinity','-Infinity')
       OR v_line.amount<=0 OR v_line.amount>=1e10 OR v_line.amount<>round(v_line.amount,2)
       OR v_line.currency IS NULL OR v_line.currency NOT IN ('CDF','USD')
       OR NOT EXISTS (SELECT 1 FROM public.personnel_payment_categories c
           WHERE c.id=v_line.category_id AND c.is_active) THEN
      RAISE EXCEPTION 'Invalid fixed payment' USING ERRCODE='22023';
    END IF;
    INSERT INTO public.personnel_fixed_payments(employee_id,category_id,amount,currency)
    VALUES (v_id,v_line.category_id,v_line.amount,v_line.currency);
  END LOOP;
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION public.save_personnel_profile(uuid,jsonb,jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.save_personnel_profile(uuid,jsonb,jsonb) TO authenticated;
-- The full-profile RPC is the only client write path for employee identities.
REVOKE EXECUTE ON FUNCTION public.create_personnel_employee(text,text),
    public.update_personnel_employee(uuid,text,text,text,text,text,text,date)
    FROM PUBLIC, anon, authenticated;
COMMIT;
