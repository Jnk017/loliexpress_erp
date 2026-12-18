import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { corsHeaders } from "../_shared/cors.ts";

import { openRouterMetadata, openRouterUrl, selectOpenRouterModels } from "./openrouter.ts";

const allowedProviders = new Set([
  "https://api.openai.com/v1",
  "https://generativelanguage.googleapis.com/v1beta/openai",
  openRouterUrl,
]);
const topics = ["open_orders", "receivables", "stock", "deliveries", "expenses", "kitchen", "purchases", "sales", "profit", "margin", "forecast", "cash", "bank"] as const;
type Topic = typeof topics[number];

const reply = (body: Record<string, unknown>, status = 200) =>
  Response.json(body, { status, headers: corsHeaders });

export function recognize(question: string): Topic | undefined {
  const normalized = question.toLowerCase().normalize("NFD").replace(/\p{M}/gu, "");
  if (/solde.*banque|compte bancaire|banques?\b/.test(normalized)) return "bank";
  if (/caisse|especes disponibles/.test(normalized)) return "cash";
  if (/prevision|projection|tendance|prevoi/.test(normalized)) return "forecast";
  if (/marge brute/.test(normalized)) return "margin";
  if (/profit|benefice|resultat net|marge nette/.test(normalized)) return "profit";
  if (/cuisine|restaurant|ticket|plat|preparation/.test(normalized)) return "kitchen";
  if (/achat|approvisionnement|commande.*fournisseur/.test(normalized)) return "purchases";
  if (/colis|tournee|mission|livrais|livrer/.test(normalized)) return "deliveries";
  if (/factur|creanc|impay|encaisse|doit|devoir|regler|a payer/.test(normalized)) return "receivables";
  if (/command|livrai|expedi/.test(normalized)) return "open_orders";
  if (/depens|charges payees|frais payes/.test(normalized)) return "expenses";
  if (/inventair|stock|disponib/.test(normalized)) return "stock";
  if (/vente|chiffre d.?affaire|revenu|marge/.test(normalized)) return "sales";
}

async function classify(question: string, tools: readonly Topic[]): Promise<Topic | undefined> {
  const fallback = () => {
    const topic = recognize(question);
    if (topic && tools.includes(topic)) return topic;
    if (topic === "deliveries" && tools.includes("open_orders")) return "open_orders";
    return undefined;
  };
  const recognized = recognize(question);
  if (recognized && tools.includes(recognized)) return recognized;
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
      headers: {
        Authorization: "Bearer " + data.api_key,
        "Content-Type": "application/json",
        ...(data.base_url === openRouterUrl ? openRouterMetadata : {}),
      },
      body: JSON.stringify({
        model: data.model,
        messages: [{
          role: "system",
          content: "Tu es Mariel, assistant de gestion de LoliExpress ERP. Tu peux consulter les ventes, stocks, créances et dépenses selon les droits et le site de l’utilisateur connecté. Sois professionnel, concis et ne divulgue jamais de données confidentielles. Sélectionne seulement un outil proposé. Pour les colis ou la tournée du livreur, utilise deliveries.",
        }, { role: "user", content: question }],
        tools: tools.map((name) => ({
          type: "function",
          function: { name, description: {
            open_orders: "Compter les commandes en cours",
            receivables: "Totaliser les factures impayées par devise",
            stock: "Compter les lignes de stock non vides",
            expenses: "Totaliser les dépenses payées du mois en cours par devise",
            deliveries: "Compter les missions de livraison en cours affectées au livreur connecté",
            kitchen: "Compter les tickets restaurant en cours sur le périmètre de la cuisine ou du service",
            purchases: "Compter les achats fournisseurs restant à réceptionner",
            sales: "Totaliser le revenu net des ventes livrées du mois par devise",
            profit: "Résultat net marchandises et taux de marge nette du mois",
            margin: "Marge brute marchandises et taux du mois",
            forecast: "Projection des ventes sur les mois complets documentés",
            cash: "Solde des caisses accessibles, par devise",
            bank: "Solde des comptes bancaires accessibles, par devise",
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

async function openRouterSettings(action: "models" | "test", submittedKey: unknown) {
  if (submittedKey != null &&
      (typeof submittedKey !== "string" || !/^sk-or-[A-Za-z0-9_-]{4,2042}$/.test(submittedKey))) {
    return reply({ error: "invalid_key" }, 400);
  }
  try {
    let key = submittedKey;
    if (!key) {
      const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
      if (!serviceKey) return reply({ error: "unavailable" }, 503);
      const service = createClient(Deno.env.get("SUPABASE_URL")!, serviceKey, {
        auth: { persistSession: false },
      });
      const { data, error } = await service.rpc("get_assistant_runtime_configuration");
      if (error) return reply({ error: "unavailable" }, 503);
      if (data?.base_url !== openRouterUrl || !data.api_key) {
        return reply({ error: "key_required" }, 400);
      }
      key = data.api_key;
    }
    const response = await fetch(openRouterUrl + (action === "models" ? "/models" : "/key"), {
      headers: { ...openRouterMetadata, Authorization: "Bearer " + key },
      redirect: "error",
      signal: AbortSignal.timeout(6500),
    });
    if ([401, 403].includes(response.status)) return reply({ error: "invalid_key" }, 422);
    if (!response.ok) return reply({ error: "unavailable" }, 503);
    const payload = await response.json();
    if (action === "test") {
      return payload?.data && typeof payload.data === "object"
        ? reply({ verified: true })
        : reply({ error: "unavailable" }, 503);
    }
    const models = Array.isArray(payload?.data) ? selectOpenRouterModels(payload.data) : [];
    return models.length ? reply({ models }) : reply({ error: "unavailable" }, 503);
  } catch {
    return reply({ error: "unavailable" }, 503);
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
  const action = input?.action;
  if (action !== undefined && action !== "models" && action !== "test") {
    return reply({ error: "invalid_action" }, 400);
  }
  if (!action && (!question || question.length > 2000)) return reply({ error: "question" }, 400);

  try {
    const { data: grants, error } = await user.rpc("get_my_permissions");
    if (error || !Array.isArray(grants) || !grants.length) return reply({ error: "forbidden" }, 403);
    const has = (...permissions: string[]) => permissions.some((permission) => grants.includes(permission));
    if (action === "models" || action === "test") {
      if (!has("users.manage_roles")) return reply({ error: "forbidden" }, 403);
      return await openRouterSettings(action, input.api_key);
    }
    const customer = has("customer.portal") && has("compat.b2b_customer") && !has("finance.reports");
    const tools: Topic[] = customer ? ["open_orders", "receivables"] : [
      ...(has("orders.assigned", "sales.pos", "sales.backoffice", "orders.fulfill", "invoices.accounting.read") ? ["open_orders" as const] : []),
      ...(has("invoices.accounting.read", "finance.reports") ? ["receivables" as const] : []),
      ...(has("finance.reports") ? ["expenses", "sales", "profit", "margin", "forecast"] as const : []),
      ...(has("finance.reports") && has("finance.treasury") ? ["cash", "bank"] as const : []),
      ...(has("stock.read") ? ["stock" as const] : []),
      ...(has("deliveries.assigned") ? ["deliveries" as const] : []),
      ...(has("restaurant.pos", "restaurant.kds") ? ["kitchen" as const] : []),
      ...(has("purchases.manage", "purchases.receive") ? ["purchases" as const] : []),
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
    if (topic === "kitchen") {
      if (!has("restaurant.kds", "restaurant.pos")) return denied();
      const { data, error } = await user.rpc("get_restaurant_workflow", {
        p_screen: has("restaurant.kds") ? "kds" : "pos",
      });
      if (error || !Array.isArray(data?.tickets)) return reply({ error: "unavailable" }, 503);
      return reply({ answer: `Tickets restaurant en cours sur votre périmètre : ${formatter.format(data.tickets.length)}.` });
    }
    if (topic === "purchases") {
      if (!has("purchases.manage", "purchases.receive")) return denied();
      const { count, error } = await user.from("purchases")
        .select("id", { count: "exact", head: true }).not("status", "in", "(received,cancelled)");
      if (error || count === null) return reply({ error: "unavailable" }, 503);
      return reply({ answer: `Achats restant à réceptionner sur votre périmètre : ${formatter.format(count)}.` });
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
    if (topic === "cash" || topic === "bank") {
      if (!has("finance.reports") || !has("finance.treasury")) return denied();
      const end = new Date();
      const { data, error } = await user.rpc("get_accounting_dashboard", {
        p_start: new Date(Date.UTC(end.getUTCFullYear(), end.getUTCMonth(), 1) - 3600000).toISOString(),
        p_end: end.toISOString(),
        p_currency: "CDF",
        p_include_position: true,
      });
      if (error || !Array.isArray(data?.accounts)) return reply({ error: "unavailable" }, 503);
      const balances: Record<string, number> = {};
      for (const account of data.accounts) {
        if (account.channel !== topic || typeof account.balance !== "number") continue;
        balances[account.currency] = (balances[account.currency] ?? 0) + account.balance;
      }
      return reply({ answer: `${topic === "cash" ? "Soldes de caisse" : "Soldes bancaires"} sur votre périmètre : ${amount(balances) || "aucun compte actif"}.` });
    }
    if (topic === "expenses" || topic === "sales" || topic === "profit" || topic === "margin" || topic === "forecast") {
      if (!has("finance.reports")) return denied();
      const local = new Date(Date.now() + 3600000);
      const monthStart = Date.UTC(local.getUTCFullYear(), local.getUTCMonth(), 1) - 3600000;
      const following = Date.UTC(local.getUTCFullYear(), local.getUTCMonth() + 1, 1) - 3600000;
      const currencies = ["CDF", "USD"];
      if (topic === "forecast") {
        const projections = await Promise.all(currencies.map(async (currency) => {
          const { data, error } = await user.rpc("get_decision_report", {
            p_start: new Date(monthStart).toISOString(),
            p_end: new Date(following).toISOString(),
            p_currency: currency,
          });
          if (error || !Array.isArray(data?.history)) return null;
          const history = data.history.filter((row: { month?: string; amount?: number }) =>
            typeof row.month === "string" && typeof row.amount === "number");
          const months = new Set(history.map((row: { month: string }) => row.month)).size;
          if (months < 2) return `${currency} : historique insuffisant (deux mois complets de ventes documentées sont nécessaires)`;
          const total = history.reduce((sum: number, row: { amount: number }) => sum + row.amount, 0);
          return `${currency} : ${formatter.format(total / months)} par mois (moyenne sur ${months} mois)`;
        }));
        if (projections.some((value) => value === null)) return reply({ error: "unavailable" }, 503);
        return reply({ answer: `Prévision mensuelle — ${projections.join(" ; ")}.` });
      }
      const reports = await Promise.all(currencies.map((currency) => user.rpc("get_report_profit", {
        p_start: new Date(monthStart).toISOString(),
        p_end: new Date(following).toISOString(),
        p_currency: currency,
      })));
      if (topic === "profit" || topic === "margin") {
        if (reports.some(({ data, error }) => error || !data)) return reply({ error: "unavailable" }, 503);
        const fields = topic === "profit" ? ["netProfitBeforeRebates", "netMarginBeforeRebates"] : ["grossProfit", "profitMargin"];
        const entries = reports.map(({ data }, index) => {
          const currency = currencies[index];
          const value = data[fields[0]];
          const rate = data[fields[1]];
          return typeof value === "number"
            ? `${formatter.format(value)} ${currency}${typeof rate === "number" ? ` (${formatter.format(rate)} %)` : ""}`
            : `${currency} : indisponible (vérifiez les coûts et les taux historiques)`;
        });
        const label = topic === "profit" ? "Résultat net avant ristournes" : "Marge brute marchandises";
        const includingRebates = topic === "profit"
          ? reports.flatMap(({ data }, index) => typeof data.netProfit === "number" && Number(data.rebatesReceived) > 0
            ? [`${formatter.format(data.netProfit)} ${currencies[index]}`] : [])
          : [];
        return reply({ answer: `${label} du mois sur votre périmètre : ${entries.join(" ; ")}.${includingRebates.length ? ` Après ristournes encaissées : ${includingRebates.join(" ; ")}.` : ""}` });
      }
      const field = topic === "sales" ? "totalRevenue" : "totalExpenses";
      if (reports.some(({ data, error }) => error || typeof data?.[field] !== "number")) {
        return reply({ error: "unavailable" }, 503);
      }
      const totals = Object.fromEntries(reports.map(({ data }, index) => [currencies[index], data[field]]));
      const label = topic === "sales" ? "Revenu net des ventes livrées" : "Dépenses payées";
      return reply({ answer: `${label} du mois sur votre périmètre : ${amount(totals)}.` });
    }
    const requested = recognize(question);
    if (requested && !tools.includes(requested)) return denied();
    const suggestions = {
      open_orders: "les commandes en cours", receivables: "les factures impayées",
      expenses: "les dépenses payées du mois", stock: "le stock disponible", deliveries: "vos missions et colis à livrer",
      kitchen: "les tickets restaurant en cours", purchases: "les achats à réceptionner",
      sales: "les ventes livrées du mois", profit: "le résultat net",
      margin: "la marge brute", forecast: "les prévisions de ventes",
      cash: "les soldes de caisse", bank: "les soldes bancaires",
    };
    return reply({ answer: tools.length
      ? `Je peux consulter ${new Intl.ListFormat("fr").format(tools.map((tool) => suggestions[tool]))} pour votre compte. Sur quel sujet souhaitez-vous des informations ?`
      : "Votre profil ne dispose pas de données consultables dans Mariel." });
  } catch {
    return reply({ error: "unavailable" }, 503);
  }
});
