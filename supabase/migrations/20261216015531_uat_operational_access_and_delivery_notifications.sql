BEGIN;

INSERT INTO public.permissions(code) VALUES ('support.manage'),('customers.contact.edit'),('fx.rates.set')
ON CONFLICT DO NOTHING;
INSERT INTO public.role_permissions(role_code, permission_code) VALUES
 ('manager','support.manage'),
 ('comptable','stock.read'),
 ('comptable','fx.counter'),
 ('comptable','fx.rates.set'),
 ('comptable','customers.contact.edit')
ON CONFLICT DO NOTHING;

-- Manager access to support does not grant administrative document access.
CREATE POLICY manager_read_b2b_support ON public.support_tickets FOR SELECT TO authenticated
USING (public.has_rbac_permission('support.manage'));

CREATE POLICY accountant_read_forex_cash_requests ON public.forex_cash_requests
FOR SELECT TO authenticated USING (public.has_rbac_permission('finance.fx_report')
  AND public.has_cross_site_visibility());

CREATE FUNCTION public.set_accounting_exchange_quote(p_buyer numeric, p_seller numeric)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
BEGIN
 IF NOT public.has_rbac_permission('fx.rates.set') THEN
   RAISE EXCEPTION 'Change rate update denied' USING ERRCODE='42501';
 END IF;
 IF p_buyer IS NULL OR p_seller IS NULL OR NOT (p_buyer>0 AND p_seller>=p_buyer AND p_seller<1e12)
 THEN RAISE EXCEPTION 'Invalid exchange rate' USING ERRCODE='22023'; END IF;
 UPDATE public.exchange_rates SET buyer_rate=p_buyer,seller_rate=p_seller,
   rate=(p_buyer+p_seller)/2,source='manual',effective_at=now() WHERE currency_pair='USD/CDF';
 IF NOT FOUND THEN RAISE EXCEPTION 'Rate has not been initialized' USING ERRCODE='22023'; END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.set_accounting_exchange_quote(numeric,numeric) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.set_accounting_exchange_quote(numeric,numeric) TO authenticated;

CREATE FUNCTION public.update_customer_accounting_contact(p_id uuid,p_contact text,p_phone text,p_email text,p_address text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
BEGIN
 IF NOT public.has_rbac_permission('customers.contact.edit') THEN
   RAISE EXCEPTION 'Contact update denied' USING ERRCODE='42501';
 END IF;
 IF coalesce(length(btrim(p_contact)),0) NOT BETWEEN 1 AND 160
    OR coalesce(length(btrim(p_phone)),0) NOT BETWEEN 1 AND 50
    OR p_email IS NULL OR length(btrim(p_email)) > 254
    OR p_address IS NULL OR length(btrim(p_address)) > 500
 THEN RAISE EXCEPTION 'Invalid customer contact' USING ERRCODE='22023'; END IF;
 UPDATE public.customers c SET contact_person=btrim(p_contact),phone=btrim(p_phone),
      email=btrim(p_email),address=nullif(btrim(p_address),'')
 WHERE c.id=p_id AND c.is_active AND public.can_access_customer_site(c.id,c.warehouse_id);
 IF NOT FOUND THEN RAISE EXCEPTION 'Customer unavailable' USING ERRCODE='42501'; END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.update_customer_accounting_contact(uuid,text,text,text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.update_customer_accounting_contact(uuid,text,text,text,text) TO authenticated;

ALTER TYPE public.notification_type ADD VALUE IF NOT EXISTS 'delivery_assigned';

CREATE FUNCTION public.notify_driver_of_new_delivery()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
BEGIN
  INSERT INTO public.notification_queue(notification_type,recipient_id,recipient_email,channel,subject,message,related_entity_type,related_entity_id)
  SELECT 'delivery_assigned',u.id,u.email,'push','Nouvelle livraison assignée',
    'Ouvrez vos missions pour consulter cette livraison.','delivery',NEW.id
  FROM public.delivery_routes r JOIN public.user_profiles u ON u.id=r.driver_id
  WHERE r.id=NEW.route_id AND u.is_active AND u.email IS NOT NULL;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.notify_driver_of_new_delivery() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER notify_driver_of_new_delivery AFTER INSERT ON public.deliveries FOR EACH ROW
EXECUTE FUNCTION public.notify_driver_of_new_delivery();

COMMIT;
