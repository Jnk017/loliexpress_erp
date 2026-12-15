-- Run on Gate with active admin and sales accounts. All fixtures roll back.
DO $verification$
DECLARE
    administrator uuid;
    salesperson uuid;
    audit_event uuid := gen_random_uuid();
    investigation uuid := gen_random_uuid();
    anomaly_one uuid := gen_random_uuid();
    anomaly_two uuid := gen_random_uuid();
    template uuid;
    exported uuid;
    address inet := '2001:db8:17::beef';
    start_at timestamptz := now() - interval '1 day';
    calls text[];
    statement text;
BEGIN
    SELECT id INTO STRICT administrator FROM public.user_profiles
    WHERE role='admin' AND is_active AND NOT must_change_password LIMIT 1;
    SELECT id INTO STRICT salesperson FROM public.user_profiles
    WHERE role='sales_rep' AND is_active AND NOT must_change_password LIMIT 1;
    SELECT id INTO STRICT template FROM public.forensic_export_templates
    WHERE template_name='Éléments d’investigation (JSON)';

    INSERT INTO public.audit_logs(id,table_name,record_id,action_type,user_id,ip_address)
    VALUES (audit_event,'qa_audit_rpc',audit_event,'insert',administrator,address);
    INSERT INTO public.ip_geolocation_cache(ip_address,country_name,threat_level)
    VALUES (address,'QA','low') ON CONFLICT (ip_address) DO NOTHING;
    INSERT INTO public.forensic_event_timeline
        (user_id,event_type,event_category,event_timestamp,ip_address,sequence_number)
    VALUES (administrator,'qa_audit_rpc','qa',now(),address,1);
    INSERT INTO public.forensic_investigation_reports
        (id,report_title,report_type,user_id,time_range_start,time_range_end,evidence_audit_logs)
    VALUES (investigation,'QA investigation','incident',administrator,start_at,now(),ARRAY[audit_event]);
    INSERT INTO public.security_anomalies(id,user_id,category,severity,title,description,risk_score)
    VALUES (anomaly_one,administrator,'system','medium','QA correlation','QA',55),
           (anomaly_two,administrator,'system','high','QA correlation','QA',75);
    INSERT INTO public.user_sessions(user_id,session_start,session_end,duration_minutes)
    VALUES (administrator,start_at + interval '1 hour',start_at + interval '2 hours',60);

    calls := ARRAY[
        'SELECT public.run_security_checks()',
        format('SELECT public.audit_forensic_timeline(%L, %L, now())',administrator,start_at),
        format('SELECT public.audit_correlation_patterns(%L)',administrator),
        format('SELECT public.audit_evidence_export(%L, now())',start_at),
        format('SELECT public.audit_ip_export(%L, now())',start_at),
        format('SELECT public.audit_investigation_export(%L)',investigation),
        format('SELECT public.audit_create_export(''QA'', %L, ''json'', %L, now())',template,start_at),
        format('SELECT public.audit_user_productivity(%L, %L, now())',administrator,start_at),
        format('SELECT public.get_all_users_summary(%L)',start_at)
    ];

    SET LOCAL ROLE authenticated;
    PERFORM set_config('request.jwt.claim.sub',administrator::text,true);
    PERFORM public.run_security_checks();
    IF NOT EXISTS (SELECT 1 FROM public.audit_forensic_timeline(administrator,start_at,now())
        WHERE event_id=audit_event)
       OR NOT EXISTS (SELECT 1 FROM public.audit_evidence_export(start_at,now())
        WHERE anomaly_description='qa_audit_rpc')
       OR NOT EXISTS (SELECT 1 FROM public.audit_ip_export(start_at,now())
        WHERE ip_address=address AND connection_count>=1)
       OR NOT EXISTS (SELECT 1 FROM public.audit_investigation_export(investigation)
        WHERE report_title='QA investigation' AND evidence_count=1)
       OR NOT EXISTS (SELECT 1 FROM public.audit_user_productivity(administrator,start_at,now())
        WHERE total_sessions>=1 AND total_session_time_minutes>=60)
       OR NOT EXISTS (SELECT 1 FROM public.get_all_users_summary(start_at)
        WHERE user_id=administrator AND total_sessions>=1)
       OR NOT EXISTS (SELECT 1 FROM public.audit_correlation_patterns(administrator)
        WHERE correlated_anomalies @> ARRAY[anomaly_one,anomaly_two]) THEN
        RAISE EXCEPTION 'Audit RPC omitted expected data';
    END IF;
    exported := public.audit_create_export('QA audit RPC',template,'json',start_at,now());
    UPDATE public.forensic_export_history SET status='completed' WHERE id=exported;
    IF NOT EXISTS (SELECT 1 FROM public.forensic_export_history
        WHERE id=exported AND status='completed' AND exported_by=administrator) THEN
        RAISE EXCEPTION 'Audit export history was not updated';
    END IF;

    PERFORM set_config('request.jwt.claim.sub',salesperson::text,true);
    FOREACH statement IN ARRAY calls LOOP
        BEGIN
            EXECUTE statement;
            RAISE EXCEPTION 'Commercial role had access to %', statement;
        EXCEPTION WHEN insufficient_privilege THEN NULL;
        END;
    END LOOP;
    PERFORM public.record_my_feature_usage(salesperson,'qa audit rpc','qa','view');
    PERFORM public.record_my_feature_usage(salesperson,'qa audit rpc','qa','view');
    BEGIN
        PERFORM public.record_my_feature_usage(administrator,'qa audit rpc','qa','view');
        RAISE EXCEPTION 'Cross-account tracking allowed';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;

    RESET ROLE;
    IF NOT EXISTS (SELECT 1 FROM public.feature_usage_stats
        WHERE user_id=salesperson AND feature_name='qa audit rpc' AND usage_count=2) THEN
        RAISE EXCEPTION 'Own usage counter was not incremented';
    END IF;

    SET LOCAL ROLE anon;
    PERFORM set_config('request.jwt.claim.sub','',true);
    FOREACH statement IN ARRAY calls || format(
        'SELECT public.record_my_feature_usage(%L, ''qa'', ''qa'', ''view'')',salesperson) LOOP
        BEGIN
            EXECUTE statement;
            RAISE EXCEPTION 'Anonymous role had access to %', statement;
        EXCEPTION WHEN insufficient_privilege THEN NULL;
        END;
    END LOOP;

    RAISE SQLSTATE 'P9999';
EXCEPTION WHEN SQLSTATE 'P9999' THEN NULL;
END;
$verification$;
