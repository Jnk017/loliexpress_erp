BEGIN;

ALTER TABLE public.personnel_employees
    ADD COLUMN job_title text CHECK (char_length(job_title) <= 120),
    ADD COLUMN email text CHECK (char_length(email) <= 254),
    ADD COLUMN phone text CHECK (char_length(phone) <= 50),
    ADD COLUMN contract_type text CHECK (char_length(contract_type) <= 120),
    ADD COLUMN hired_on date;

CREATE FUNCTION public.update_personnel_employee(
    p_id uuid, p_code text, p_name text, p_job_title text, p_email text,
    p_phone text, p_contract_type text, p_hired_on date
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
    IF coalesce(public.current_user_role(), '') <> 'admin' THEN
        RAISE EXCEPTION 'Employee management denied' USING ERRCODE = '42501';
    END IF;

    UPDATE public.personnel_employees
    SET employee_code = btrim(p_code),
        full_name = btrim(p_name),
        job_title = nullif(btrim(p_job_title), ''),
        email = nullif(btrim(p_email), ''),
        phone = nullif(btrim(p_phone), ''),
        contract_type = nullif(btrim(p_contract_type), ''),
        hired_on = p_hired_on
    WHERE id = p_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Employee not found' USING ERRCODE = 'P0002';
    END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.update_personnel_employee(
    uuid, text, text, text, text, text, text, date
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.update_personnel_employee(
    uuid, text, text, text, text, text, text, date
) TO authenticated;

COMMIT;
