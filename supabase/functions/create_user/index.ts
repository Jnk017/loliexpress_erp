import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient, type SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";

import { corsHeaders } from "../_shared/cors.ts";

export const allowedRoles = new Set([
  "sales_rep", "warehouse_staff", "b2b_customer", "comptable", "acheteur", "delivery_agent",
  "manager", "site_manager", "cashier", "waiter", "chef",
]);

export function validateCreateUserPayload(body: Record<string, unknown> | null): string | null {
  const email = String(body?.email ?? "").trim().toLowerCase();
  const roles = body?.roles ?? [body?.role];
  if (!email || !email.includes("@")) return "Invalid email";
  if (!Array.isArray(roles) || roles.length === 0 ||
      roles.some((role) => !allowedRoles.has(role))) return "Invalid role";
  if (body?.warehouse_ids !== undefined && (!Array.isArray(body.warehouse_ids) ||
      body.warehouse_ids.some((id) => typeof id !== "string" ||
        !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(id)))) return "Invalid warehouse";
  if (body?.employee_id != null &&
      (typeof body.employee_id !== "string" ||
       !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(body.employee_id))) return "Invalid employee";
  if (body && "password" in body) return "Use the temporary password field";
  const temporary = body?.temporary_password;
  if (temporary !== undefined &&
      (typeof temporary !== "string" || temporary.trim().length < 12 || temporary.length > 72 ||
       new TextEncoder().encode(temporary).length > 72)) return "Invalid temporary password";
  return null;
}

const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), {
  status,
  headers: { ...corsHeaders, "Content-Type": "application/json", "Cache-Control": "no-store" },
});

export function createUserHandler(serviceClient: SupabaseClient, supabaseUrl: string, anonKey: string) {
  return async (req: Request): Promise<Response> => {
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: corsHeaders });
    if (req.method !== "POST") {
      console.warn(JSON.stringify({ event: "create_user_rejected", reason: "method_not_allowed" }));
      return json({ error: "Method not allowed" }, 405);
    }
    const authHeader = req.headers.get("Authorization") ?? "";
    const userClient = createClient(supabaseUrl, anonKey, { global: { headers: { Authorization: authHeader } } });
    const { data: authUser, error: authError } = await userClient.auth.getUser();
    if (authError || !authUser.user) {
      console.warn(JSON.stringify({ event: "create_user_rejected", reason: "unauthorized" }));
      return json({ error: "Unauthorized" }, 401);
    }

    const { data: profile } = await serviceClient.from("user_profiles").select("role,is_active,must_change_password").eq("id", authUser.user.id).single();
    if (profile?.role !== "admin" || profile?.is_active !== true || profile?.must_change_password === true) {
      console.warn(JSON.stringify({ event: "create_user_rejected", reason: "admin_only", actor_id: authUser.user.id }));
      return json({ error: "Admin only" }, 403);
    }

    const body = await req.json().catch(() => null) as Record<string, unknown> | null;
    const email = String(body?.email ?? "").trim().toLowerCase();

    const validationError = validateCreateUserPayload(body);
    if (validationError) {
      console.warn(JSON.stringify({ event: "create_user_rejected", reason: "invalid_payload", actor_id: authUser.user.id }));
      return json({ error: validationError }, 400);
    }

    const roles = (body?.roles ?? [body?.role]) as string[];
    const warehouseIds = (body?.warehouse_ids ?? []) as string[];
    const { error: assignmentError } = await userClient.rpc("validate_user_warehouse_assignment", {
      p_roles: roles, p_warehouse_ids: warehouseIds,
    });
    if (assignmentError) return json({ error: "Invalid role or warehouse assignment" }, 422);
    const legacyRoles = new Set(["sales_rep", "warehouse_staff", "b2b_customer", "comptable", "acheteur", "delivery_agent"]);
    const primaryRole = roles.find((role) => legacyRoles.has(role)) ?? null;

    const temporary = body?.temporary_password as string | undefined;
    const redirectTo = Deno.env.get("INVITE_REDIRECT_URL")?.trim() ||
      "com.loliexpress.erp://auth/callback";
    const target = URL.parse(redirectTo);
    if (!temporary && (!target ||
      (target.href !== "com.loliexpress.erp://auth/callback" &&
       (target.protocol !== "https:" || ["localhost", "127.0.0.1", "[::1]"].includes(target.hostname) ||
        target.username || target.password)))) {
      return json({ error: "Invalid invitation redirect configuration" }, 503);
    }
    const metadata = { full_name: String(body?.full_name ?? ""), must_change_password: true };
    const { data: invited, error } = temporary === undefined
      ? await serviceClient.auth.admin.inviteUserByEmail(email, { redirectTo, data: metadata })
      : await serviceClient.auth.admin.createUser({
        email, password: temporary, email_confirm: true, user_metadata: metadata,
      });
    if (error || !invited.user) {
      console.error(JSON.stringify({ event: "create_user_invitation_failed", actor_id: authUser.user.id }));
      return json({ error: "User provisioning failed" }, 400);
    }

    const { error: passwordStateError } = await serviceClient.from("user_profiles")
      .update({ must_change_password: true }).eq("id", invited.user.id);
    const profileError = passwordStateError || (await userClient.rpc("admin_update_user_access", {
      p_user_id: invited.user.id,
      p_full_name: String(body?.full_name ?? email).trim() || email,
      p_phone: body?.phone || null,
      p_company_name: body?.company_name || null,
      p_primary_role: primaryRole,
      p_roles: roles,
      p_warehouse_ids: warehouseIds,
    })).error;
    if (profileError) {
      await serviceClient.auth.admin.deleteUser(invited.user.id);
      console.error(JSON.stringify({ event: "create_user_rollback", reason: "profile_failed", user_id: invited.user.id }));
      return json({ error: "User provisioning failed" }, 500);
    }

    const { error: auditError } = await serviceClient.from("audit_logs").insert({
      table_name: "user_profiles",
      record_id: invited.user.id,
      action_type: "insert",
      user_id: authUser.user.id,
      new_values: { operation: "user_created_by_admin", email, roles, warehouse_ids: warehouseIds, invitation_sent: temporary === undefined },
    });
    if (auditError) {
      await serviceClient.auth.admin.deleteUser(invited.user.id);
      console.error(JSON.stringify({ event: "create_user_rollback", reason: "audit_failed", user_id: invited.user.id }));
      return json({ error: "User creation rolled back because audit logging failed" }, 500);
    }
    const { error: employeeError } = await userClient.rpc("link_personnel_account", {
      p_user_id: invited.user.id,
      p_employee_id: body?.employee_id ?? null,
    });
    if (employeeError) {
      await serviceClient.auth.admin.deleteUser(invited.user.id);
      console.error(JSON.stringify({ event: "create_user_rollback", reason: "personnel_link_failed", user_id: invited.user.id }));
      return json({ error: "Personnel account link failed" }, 422);
    }
    console.info(JSON.stringify({ event: "user_created_by_admin", actor_id: authUser.user.id, user_id: invited.user.id, roles }));
    return json({ id: invited.user.id, invitation_sent: temporary === undefined }, 201);
  };
}

if (import.meta.main) {
  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  const serviceClient = createClient(supabaseUrl, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  Deno.serve(createUserHandler(serviceClient, supabaseUrl, Deno.env.get("SUPABASE_ANON_KEY")!));
}
