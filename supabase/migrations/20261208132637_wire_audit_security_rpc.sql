-- Authenticated RPCs validate the actor before invoking internal routines.
BEGIN;

CREATE FUNCTION public.audit_forensic_timeline(user_id_input uuid, start_time_input timestamp with time zone, end_time_input timestamp with time zone)
RETURNS TABLE(event_id uuid, event_timestamp timestamp with time zone, event_type text, event_category text, event_description text, ip_address inet, device_info jsonb, location_info jsonb, risk_indicator boolean)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_admin() THEN
        RAISE EXCEPTION 'Administrator access required' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY SELECT * FROM public.build_forensic_timeline(user_id_input, start_time_input, end_time_input);
END;
$function$;

CREATE FUNCTION public.audit_correlation_patterns(user_id_input uuid, time_window_hours integer DEFAULT 24)
RETURNS TABLE(pattern_id uuid, pattern_type text, correlated_anomalies uuid[], correlation_score numeric, risk_level text, description text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_admin() THEN
        RAISE EXCEPTION 'Administrator access required' USING ERRCODE = '42501';
    END IF;
    IF time_window_hours IS NULL OR time_window_hours NOT BETWEEN 1 AND 168 THEN
        RAISE EXCEPTION 'Invalid correlation window' USING ERRCODE = '22023';
    END IF;
    RETURN QUERY SELECT * FROM public.detect_correlation_patterns(user_id_input, time_window_hours);
END;
$function$;

CREATE FUNCTION public.audit_evidence_export(p_start_date timestamp with time zone, p_end_date timestamp with time zone, p_user_ids uuid[] DEFAULT NULL::uuid[], p_anomaly_types text[] DEFAULT NULL::text[], p_severity_levels text[] DEFAULT NULL::text[], p_ip_addresses inet[] DEFAULT NULL::inet[])
RETURNS TABLE(evidence_type text, event_timestamp timestamp with time zone, user_email text, ip_address inet, location_info text, device_info text, anomaly_description text, risk_score numeric, evidence_details jsonb)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_admin() THEN
        RAISE EXCEPTION 'Administrator access required' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY SELECT * FROM public.generate_forensic_evidence_export(p_start_date, p_end_date, p_user_ids, p_anomaly_types, p_severity_levels, p_ip_addresses);
END;
$function$;

CREATE FUNCTION public.audit_ip_export(p_start_date timestamp with time zone, p_end_date timestamp with time zone, p_threat_levels text[] DEFAULT NULL::text[])
RETURNS TABLE(ip_address inet, country text, city text, isp text, threat_level text, is_proxy boolean, is_vpn boolean, connection_count bigint, unique_users bigint, first_seen timestamp with time zone, last_seen timestamp with time zone, suspicious_activities jsonb)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_admin() THEN
        RAISE EXCEPTION 'Administrator access required' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY SELECT * FROM public.generate_ip_correlation_export(p_start_date, p_end_date, p_threat_levels);
END;
$function$;

CREATE FUNCTION public.audit_investigation_export(p_investigation_report_id uuid)
RETURNS TABLE(report_title text, report_type text, severity text, status text, investigator_name text, time_range_start timestamp with time zone, time_range_end timestamp with time zone, summary text, findings jsonb, risk_assessment text, recommendations jsonb, evidence_count integer, correlation_patterns jsonb)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_admin() THEN
        RAISE EXCEPTION 'Administrator access required' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY SELECT * FROM public.generate_investigation_summary_export(p_investigation_report_id);
END;
$function$;

CREATE FUNCTION public.audit_create_export(p_export_name text, p_template_id uuid, p_format public.export_format, p_filter_start_date timestamp with time zone, p_filter_end_date timestamp with time zone, p_filter_user_ids uuid[] DEFAULT NULL::uuid[], p_filter_anomaly_types text[] DEFAULT NULL::text[], p_filter_severity_levels text[] DEFAULT NULL::text[])
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_admin() THEN
        RAISE EXCEPTION 'Administrator access required' USING ERRCODE = '42501';
    END IF;
    RETURN public.create_forensic_export_record(p_export_name, p_template_id, p_format, p_filter_start_date, p_filter_end_date, p_filter_user_ids, p_filter_anomaly_types, p_filter_severity_levels);
END;
$function$;

CREATE FUNCTION public.audit_user_productivity(p_user_id uuid, p_start_date timestamp with time zone, p_end_date timestamp with time zone)
RETURNS TABLE(total_sessions integer, total_session_time_minutes numeric, avg_session_duration_minutes numeric, total_screens_visited integer, unique_screens_count integer, most_used_feature text, most_visited_screen text, productivity_score numeric)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_admin() THEN
        RAISE EXCEPTION 'Administrator access required' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY SELECT * FROM public.get_user_productivity_metrics(p_user_id, p_start_date, p_end_date);
END;
$function$;

CREATE FUNCTION public.record_my_feature_usage(p_user_id uuid, p_feature_name text, p_module_name text, p_action_type text, p_time_seconds integer DEFAULT NULL::integer)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_user_id IS DISTINCT FROM auth.uid()
       OR public.current_user_role() IS NULL THEN
        RAISE EXCEPTION 'Active owner access required' USING ERRCODE = '42501';
    END IF;
    IF coalesce(length(btrim(p_feature_name)), 0) NOT BETWEEN 1 AND 120
       OR coalesce(length(btrim(p_module_name)), 0) NOT BETWEEN 1 AND 120
       OR coalesce(length(btrim(p_action_type)), 0) NOT BETWEEN 1 AND 120
       OR p_time_seconds < 0 THEN
        RAISE EXCEPTION 'Invalid usage event' USING ERRCODE = '22023';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended(
        jsonb_build_array(p_user_id, p_feature_name, p_module_name, p_action_type)::text, 73));
    PERFORM public.update_feature_usage_stats(p_user_id, p_feature_name, p_module_name, p_action_type, p_time_seconds);
END;
$function$;

CREATE FUNCTION public.run_security_checks()
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_admin() THEN
        RAISE EXCEPTION 'Administrator access required' USING ERRCODE = '42501';
    END IF;
    PERFORM pg_advisory_xact_lock(73150, 1);
    PERFORM public.detect_suspicious_transactions();
    PERFORM public.detect_unauthorized_access();
    PERFORM public.detect_inventory_anomalies();
    PERFORM public.calculate_user_risk_scores();
END;
$function$;

CREATE FUNCTION public.get_all_users_summary(p_start_date timestamptz)
RETURNS TABLE(user_id uuid, full_name text, role text, email text,
    total_sessions integer, productivity_score numeric)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_admin() THEN
        RAISE EXCEPTION 'Administrator access required' USING ERRCODE = '42501';
    END IF;
    IF p_start_date IS NULL OR p_start_date > now() THEN
        RAISE EXCEPTION 'Invalid analytics period' USING ERRCODE = '22023';
    END IF;
    RETURN QUERY
    SELECT p.id, p.full_name::text, p.role::text, p.email::text,
        m.total_sessions, m.productivity_score
    FROM public.user_profiles p
    CROSS JOIN LATERAL public.get_user_productivity_metrics(p.id, p_start_date, now()) m
    ORDER BY p.full_name, p.id;
END;
$function$;

REVOKE ALL ON FUNCTION public.audit_forensic_timeline(uuid, timestamp with time zone, timestamp with time zone),
    public.audit_correlation_patterns(uuid, integer),
    public.audit_evidence_export(timestamp with time zone, timestamp with time zone, uuid[], text[], text[], inet[]),
    public.audit_ip_export(timestamp with time zone, timestamp with time zone, text[]),
    public.audit_investigation_export(uuid),
    public.audit_create_export(text, uuid, public.export_format, timestamp with time zone, timestamp with time zone, uuid[], text[], text[]),
    public.audit_user_productivity(uuid, timestamp with time zone, timestamp with time zone),
    public.record_my_feature_usage(uuid, text, text, text, integer),
    public.run_security_checks(),
    public.get_all_users_summary(timestamptz)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.audit_forensic_timeline(uuid, timestamp with time zone, timestamp with time zone),
    public.audit_correlation_patterns(uuid, integer),
    public.audit_evidence_export(timestamp with time zone, timestamp with time zone, uuid[], text[], text[], inet[]),
    public.audit_ip_export(timestamp with time zone, timestamp with time zone, text[]),
    public.audit_investigation_export(uuid),
    public.audit_create_export(text, uuid, public.export_format, timestamp with time zone, timestamp with time zone, uuid[], text[], text[]),
    public.audit_user_productivity(uuid, timestamp with time zone, timestamp with time zone),
    public.record_my_feature_usage(uuid, text, text, text, integer),
    public.run_security_checks(),
    public.get_all_users_summary(timestamptz)
TO authenticated;

CREATE OR REPLACE FUNCTION public.get_user_productivity_metrics(p_user_id uuid, p_start_date timestamp with time zone, p_end_date timestamp with time zone)
 RETURNS TABLE(total_sessions integer, total_session_time_minutes numeric, avg_session_duration_minutes numeric, total_screens_visited integer, unique_screens_count integer, most_used_feature text, most_visited_screen text, productivity_score numeric)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
BEGIN
    RETURN QUERY
    WITH session_stats AS (
        SELECT
            COUNT(*) as session_count,
            SUM(duration_minutes) as total_duration,
            AVG(duration_minutes) as avg_duration
        FROM public.user_sessions
        WHERE user_id = p_user_id
            AND session_start BETWEEN p_start_date AND p_end_date
    ),
    screen_stats AS (
        SELECT
            COUNT(*) as total_views,
            COUNT(DISTINCT screen_name) as unique_screens,
            (SELECT screen_name
             FROM public.screen_views
             WHERE user_id = p_user_id
                AND view_timestamp BETWEEN p_start_date AND p_end_date
             GROUP BY screen_name
             ORDER BY COUNT(*) DESC, screen_name
             LIMIT 1) as top_screen
        FROM public.screen_views
        WHERE user_id = p_user_id
            AND view_timestamp BETWEEN p_start_date AND p_end_date
    ),
    feature_stats AS (
        SELECT feature_name as top_feature
        FROM public.feature_usage_stats
        WHERE user_id = p_user_id
            AND last_used_at BETWEEN p_start_date AND p_end_date
        ORDER BY usage_count DESC, feature_name
        LIMIT 1
    )
    SELECT
        COALESCE(ss.session_count::INTEGER, 0),
        COALESCE(ss.total_duration, 0)::numeric,
        COALESCE(ss.avg_duration, 0),
        COALESCE(scr.total_views::INTEGER, 0),
        COALESCE(scr.unique_screens::INTEGER, 0),
        COALESCE(fs.top_feature, 'N/A'::TEXT),
        COALESCE(scr.top_screen, 'N/A'::TEXT),
        -- Productivity score calculation (0-100)
        LEAST(100,
            (COALESCE(ss.session_count, 0) * 5) +
            (COALESCE(scr.unique_screens, 0) * 10) +
            (COALESCE(scr.total_views, 0) * 0.5)
        )::NUMERIC(5,2)
    FROM session_stats ss
    CROSS JOIN screen_stats scr
    LEFT JOIN feature_stats fs ON true;
END;
$function$;

CREATE OR REPLACE FUNCTION public.generate_investigation_summary_export(p_investigation_report_id uuid)
 RETURNS TABLE(report_title text, report_type text, severity text, status text, investigator_name text, time_range_start timestamp with time zone, time_range_end timestamp with time zone, summary text, findings jsonb, risk_assessment text, recommendations jsonb, evidence_count integer, correlation_patterns jsonb)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
BEGIN
    RETURN QUERY
    SELECT
        fir.report_title,
        fir.report_type,
        fir.severity,
        fir.status,
        up.full_name AS investigator_name,
        fir.time_range_start,
        fir.time_range_end,
        fir.summary,
        fir.findings,
        fir.risk_assessment,
        fir.recommendations,
        (coalesce(cardinality(fir.evidence_audit_logs), 0) +
         coalesce(cardinality(fir.evidence_anomalies), 0) +
         coalesce(cardinality(fir.evidence_sessions), 0)) AS evidence_count,
        coalesce(jsonb_agg(jsonb_build_object(
            'pattern_name', acp.pattern_name,
            'pattern_type', acp.pattern_type,
            'risk_level', acp.risk_level,
            'correlation_score', acp.correlation_score,
            'event_count', acp.event_count
        )) FILTER (WHERE acp.id IS NOT NULL), '[]'::jsonb) AS correlation_patterns
    FROM public.forensic_investigation_reports fir
    LEFT JOIN public.user_profiles up ON fir.investigator_id = up.id
    LEFT JOIN public.anomaly_correlation_patterns acp
        ON acp.user_id = fir.user_id
        AND acp.detected_at BETWEEN fir.time_range_start AND fir.time_range_end
    WHERE fir.id = p_investigation_report_id
    GROUP BY fir.id, fir.report_title, fir.report_type, fir.severity, fir.status,
             up.full_name, fir.time_range_start, fir.time_range_end, fir.summary,
             fir.findings, fir.risk_assessment, fir.recommendations,
             fir.evidence_audit_logs, fir.evidence_anomalies, fir.evidence_sessions;
END;
$function$;

INSERT INTO public.forensic_export_templates
    (template_name, template_type, format, is_active)
SELECT v.name, v.kind::public.export_template_type, 'json', true
FROM (VALUES ('Éléments d’investigation (JSON)', 'forensic_evidence'),
             ('Corrélations IP (JSON)', 'ip_correlation')) v(name, kind)
WHERE NOT EXISTS (
    SELECT 1 FROM public.forensic_export_templates t
    WHERE t.template_name = v.name
);

COMMIT;
