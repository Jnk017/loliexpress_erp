-- Run against Gate with an active account for each role and the default categories.
DO $test$
DECLARE
    administrator uuid;
    accountant uuid;
    salesperson uuid;
BEGIN
    SELECT id INTO STRICT administrator FROM public.user_profiles
    WHERE role='admin' AND is_active AND NOT must_change_password LIMIT 1;
    SELECT id INTO STRICT accountant FROM public.user_profiles
    WHERE role='comptable' AND is_active AND NOT must_change_password LIMIT 1;
    SELECT id INTO STRICT salesperson FROM public.user_profiles
    WHERE role='sales_rep' AND is_active AND NOT must_change_password LIMIT 1;

    SET LOCAL ROLE authenticated;
    PERFORM set_config('request.jwt.claim.sub',administrator::text,true);
    IF NOT EXISTS (SELECT FROM public.personnel_payment_categories WHERE label='Salaire') THEN
        RAISE EXCEPTION 'Admin cannot read personnel categories';
    END IF;

    PERFORM set_config('request.jwt.claim.sub',accountant::text,true);
    IF NOT EXISTS (SELECT FROM public.personnel_payment_categories WHERE label='Salaire') THEN
        RAISE EXCEPTION 'Accountant cannot read personnel categories';
    END IF;

    PERFORM set_config('request.jwt.claim.sub',salesperson::text,true);
    IF EXISTS (SELECT FROM public.personnel_payment_categories) THEN
        RAISE EXCEPTION 'Sales role can read personnel categories';
    END IF;
END;
$test$;
