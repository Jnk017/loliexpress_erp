import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { corsHeaders } from "../_shared/cors.ts";

const allowedProviders = new Set([
  "https://api.openai.com/v1",
  "https://generativelanguage.googleapis.com/v1beta/openai",
  "https://openrouter.ai/api/v1",
]);
const topics = ["open_orders", "receivables", "stock", "deliveries"] as const;
type Topic = typeof topics[number];

const reply = (body: Record<string, unknown>, status = 200) =>
  Response.json(body, { status, headers: corsHeaders });

export function recognize(question: string): Topic | undefined {
  const normalized = question.toLowerCase().normalize("NFD").replace(/\p{M}/gu, "");
  if (/colis|tournee|mission|livrais|livrer/.test(normalized)) return "deliveries";
  if (/factur|creanc|impay|encaisse|doit|devoir|regler|a payer/.test(normalized)) return "receivables";
  if (/command|livrai|expedi/.test(normalized)) return "open_orders";
  if (/inventair|stock|disponib/.test(normalized)) return "stock";
}

async function classify(question: string, tools: readonly Topic[]): Promise<Topic | undefined> {
  const fallback = () => {
    const topic = recognize(question);
    if (topic && tools.includes(topic)) return topic;
    if (topic === "deliveries" && tools.includes("open_orders")) return "open_orders";
    return undefined;
  };
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!key || !tools.length) return fallback();
  try {
    const cfg = createClient(Deno.env.get("SUPABASE_URL")!, key);
    const { data } = await cfg.rpc("get_assistant_runtime_configuration");
    if (!data?.api_key || !allowedProviders.has(data.base_url)) return fallback();
    const result = await fetch(data.base_url + "/chat/completions", {
      method: "POST",
      redirect: "error",
      signal: AbortSignal.timeout(6500),
      headers: { Authorization: "Bearer " + data.api_key, "Content-Type": "application/json" },
      body: JSON.stringify({
        model: data.model,
        messages: [{
          role: "system",
          content: "Tu es Mariel. Les outils proposés correspondent aux habilitations du compte et à son métier. Pour une question sur ses colis ou sa tournée, un livreur utilise deliveries. Aucun outil hors périmètre.",
        }, { role: "user", content: question }],
        tools: tools.map((name) => ({
          type: "function",
          function: { name, description: {
            open_orders: "Compter les commandes en cours",
            receivables: "Totaliser les factures impayées par devise",
            stock: "Compter les lignes de stock non vides",
            deliveries: "Compter les missions de livraison en cours affectées au livreur connecté",
          }[name], parameters: { type: "object", properties: {}, additionalProperties: false } },
        })),
      }),
    });
    if (!result.ok) return fallback();
    const decision = (await result.json()).choices?.[0]?.message?.tool_calls?.[0]?.function?.name;
    return tools.includes(decision) ? decision : fallback();
  } catch {
    return fallback();
  }
}

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") return new Response(null, { headers: corsHeaders });
  if (request.method !== "POST") return reply({ error: "method" }, 405);
  const authorization = request.headers.get("Authorization");
  if (!authorization?.startsWith("Bearer ")) return reply({ error: "unauthorized" }, 401);
  const user = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false },
  });
  const identity = await user.auth.getUser(authorization.slice(7));
  if (!identity.data.user) return reply({ error: "unauthorized" }, 401);
  const input = await request.json().catch(() => null);
  const question = typeof input?.question === "string" ? input.question.trim() : "";
  if (!question || question.length > 2000) return reply({ error: "question" }, 400);

  try {
    const { data: grants, error } = await user.rpc("get_my_permissions");
    if (error || !Array.isArray(grants) || !grants.length) return reply({ error: "forbidden" }, 403);
    const has = (...permissions: string[]) => permissions.some((permission) => grants.includes(permission));
    const customer = has("customer.portal");
    const tools: Topic[] = customer ? ["open_orders", "receivables"] : [
      ...(has("orders.assigned", "sales.pos", "sales.backoffice", "orders.fulfill", "invoices.accounting.read") ? ["open_orders" as const] : []),
      ...(has("invoices.accounting.read", "finance.reports") ? ["receivables" as const] : []),
      ...(has("stock.read") ? ["stock" as const] : []),
      ...(has("deliveries.assigned") ? ["deliveries" as const] : []),
    ];
    const topic = await classify(question, tools);
    const formatter = new Intl.NumberFormat("fr", { maximumFractionDigits: 2 });
    const amount = (totals: Record<string, number>) =>
      Object.entries(totals).map(([currency, value]) => `${formatter.format(value)} ${currency}`).join(" et ");
    const denied = () => reply({ answer: "Ce sujet est indisponible avec les droits de votre compte." });
    if (customer) {
      if (topic !== "open_orders" && topic !== "receivables") {
        return reply({ answer: "Je peux vous renseigner sur les commandes et les factures de votre entreprise. Pour un litige, sélectionnez « Parler à un humain »." });
      }
      const { data, error } = await user.rpc("get_b2b_mariel_summary", { p_topic: topic });
      if (error) return reply({ error: "unavailable" }, 503);
      if (data === null) return denied();
      return reply({ answer: topic === "open_orders"
        ? `Commandes en cours de votre entreprise : ${formatter.format(Number(data))}.`
        : `Factures impayées de votre entreprise : ${amount(data) || "aucune"}.` });
    }
    if (topic === "deliveries") {
      const { data, error } = await user.rpc("get_my_delivery_summary");
      if (error) return reply({ error: "unavailable" }, 503);
      if (!data) return denied();
      return reply({ answer: `Missions en cours qui vous sont affectées : ${formatter.format(Number(data.missions))}.` });
    }
    if (topic === "open_orders") {
      if (!has("orders.assigned", "sales.pos", "sales.backoffice", "orders.fulfill", "invoices.accounting.read")) return denied();
      const { count, error } = await user.from("sales_orders").select("id", { head: true, count: "exact" })
        .in("order_status", ["pending", "confirmed", "processing", "shipped"]);
      if (error || count === null) return reply({ error: "unavailable" }, 503);
      return reply({ answer: `Commandes en cours sur votre périmètre : ${formatter.format(count)}.` });
    }
    if (topic === "stock") {
      if (!has("stock.read")) return denied();
      const { count, error } = await user.from("inventory_stock").select("id", { head: true, count: "exact" }).gt("quantity", 0);
      if (error || count === null) return reply({ error: "unavailable" }, 503);
      return reply({ answer: `Lignes de stock disponibles sur votre périmètre : ${formatter.format(count)}.` });
    }
    if (topic === "receivables") {
      if (!has("invoices.accounting.read", "finance.reports")) return denied();
      const totals: Record<string, number> = {};
      for (let offset = 0; offset < 5000; offset += 250) {
        const { data, error } = await user.from("invoice_open_balances").select("currency,outstanding_amount")
          .gt("outstanding_amount", 0).order("invoice_id").range(offset, offset + 249);
        if (error || !data) return reply({ error: "unavailable" }, 503);
        for (const r of data) {
          if (r.currency !== "CDF" && r.currency !== "USD") continue;
          totals[r.currency] = (totals[r.currency] ?? 0) + Number(r.outstanding_amount);
        }
        if (data.length < 250) return reply({ answer: `Factures impayées sur votre périmètre : ${amount(totals) || "aucune"}.` });
      }
      return reply({ answer: "Consultez le rapport des créances pour obtenir le total complet." });
    }
    const suggestions = {
      open_orders: "les commandes en cours", receivables: "les factures impayées",
      stock: "le stock disponible", deliveries: "vos missions et colis à livrer",
    };
    return reply({ answer: tools.length
      ? `Je peux consulter ${new Intl.ListFormat("fr").format(tools.map((tool) => suggestions[tool]))} pour votre compte. Sur quel sujet souhaitez-vous des informations ?`
      : "Votre profil ne dispose pas de données consultables dans Mariel." });
  } catch {
    return reply({ error: "unavailable" }, 503);
  }
});
