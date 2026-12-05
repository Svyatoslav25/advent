// Supabase Edge Function `advent`: оплата адвент-календаря через monobank.
// Деплой: supabase functions deploy advent --no-verify-jwt
//
//   POST ?action=create            → створює токен + рахунок mono, повертає { pageUrl, token }
//   GET  ?action=check&k=<token>   → перепитує статус оплати в mono (підстраховка після редіректу)
//   POST ?action=webhook           → вебхук mono
//
// Секрети: MONO_TOKEN, ADVENT_SITE_URL, META_CAPI_TOKEN (SUPABASE_URL і SUPABASE_SERVICE_ROLE_KEY є автоматично)

const SB_URL = Deno.env.get("SUPABASE_URL")!;
const SB_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const MONO_TOKEN = Deno.env.get("MONO_TOKEN")!;
const SITE = (Deno.env.get("ADVENT_SITE_URL") ?? "").replace(/\/$/, "");
const PRICE_KOP = Number(Deno.env.get("ADVENT_PRICE_KOP") ?? 12900); // 129 грн
const FN_URL = `${SB_URL}/functions/v1/advent`;
// Сповіщення про покупки в Telegram (бот Лапки). Кому — через кому; за замовчуванням Свят.
const NOTIFY_BOT_TOKEN =
  Deno.env.get("ADVENT_NOTIFY_BOT_TOKEN") ?? Deno.env.get("BOT_TOKEN") ?? Deno.env.get("TELEGRAM_BOT_TOKEN") ?? "";
const NOTIFY_CHAT_IDS = (Deno.env.get("ADVENT_NOTIFY_CHAT_IDS") ?? "243673347").split(",").map((x) => x.trim()).filter(Boolean);
// Meta Conversions API: Purchase із сервера (ловить і тих, хто оплатив у застосунку банку й не повернувся)
const META_PIXEL_ID = Deno.env.get("META_PIXEL_ID") ?? "3515762101942444";
const META_CAPI_TOKEN = Deno.env.get("META_CAPI_TOKEN") ?? "";
const META_GRAPH_VERSION = Deno.env.get("META_GRAPH_VERSION") ?? "v23.0";
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const cors = {
  "Access-Control-Allow-Origin": SITE || "*",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  "Access-Control-Allow-Headers": "content-type, apikey, authorization, x-client-info",
};
const json = (data: unknown, status = 200) =>
  new Response(JSON.stringify(data), { status, headers: { ...cors, "Content-Type": "application/json" } });

async function sb(path: string, method = "GET", body?: unknown) {
  const r = await fetch(`${SB_URL}/rest/v1/${path}`, {
    method,
    headers: {
      apikey: SB_KEY,
      // новий формат ключів (sb_secret_...) — тільки в apikey; старий JWT — ще й у Authorization
      ...(SB_KEY.startsWith("sb_") ? {} : { Authorization: `Bearer ${SB_KEY}` }),
      "Content-Type": "application/json",
      Prefer: "return=representation",
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await r.text();
  if (!r.ok) throw new Error(`Supabase ${r.status}: ${text}`);
  return text ? JSON.parse(text) : null;
}

async function mono(path: string, method = "GET", body?: unknown) {
  const r = await fetch(`https://api.monobank.ua${path}`, {
    method,
    headers: { "X-Token": MONO_TOKEN, "Content-Type": "application/json" },
    body: body ? JSON.stringify(body) : undefined,
  });
  const data = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(`mono ${r.status}: ${JSON.stringify(data)}`);
  return data;
}

async function countPaid(): Promise<number | null> {
  try {
    const r = await fetch(`${SB_URL}/rest/v1/advent_access?paid=eq.true&select=token`, {
      method: "HEAD",
      headers: {
        apikey: SB_KEY,
        ...(SB_KEY.startsWith("sb_") ? {} : { Authorization: `Bearer ${SB_KEY}` }),
        Prefer: "count=exact",
        Range: "0-0",
      },
    });
    const total = r.headers.get("content-range")?.split("/")[1];
    return total ? Number(total) : null;
  } catch {
    return null;
  }
}

async function notifyPurchase(token: string, s: Record<string, unknown>) {
  if (!NOTIFY_BOT_TOKEN || !NOTIFY_CHAT_IDS.length) return;
  try {
    const total = await countPaid();
    const card = (s.paymentInfo as Record<string, unknown> | undefined)?.maskedPan ?? "";
    const text =
      `🎄 <b>Нова покупка адвенту!</b> +${(Number(s.amount) / 100).toFixed(0)} грн\n` +
      (card ? `💳 ${card}\n` : "") +
      (total !== null ? `📊 Усього продажів: <b>${total}</b> (${total * PRICE_KOP / 100} грн)\n` : "") +
      `🔗 <code>${SITE}/?k=${token}</code>`;
    await Promise.all(NOTIFY_CHAT_IDS.map((chat_id) =>
      fetch(`https://api.telegram.org/bot${NOTIFY_BOT_TOKEN}/sendMessage`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ chat_id, text, parse_mode: "HTML", disable_web_page_preview: true }),
      })
    ));
  } catch (e) {
    console.error("notify", e); // сповіщення ніколи не ламає оплату
  }
}

async function sendCapiPurchase(row: Record<string, unknown>, s: Record<string, unknown>) {
  if (!META_CAPI_TOKEN || !META_PIXEL_ID) return;
  try {
    const user_data: Record<string, unknown> = {};
    if (row.client_ip) user_data.client_ip_address = row.client_ip;
    if (row.client_ua) user_data.client_user_agent = row.client_ua;
    if (row.fbp) user_data.fbp = row.fbp;
    if (row.fbc) user_data.fbc = row.fbc;
    const body = {
      data: [{
        event_name: "Purchase",
        event_time: Math.floor(Date.now() / 1000),
        event_id: row.token, // той самий eventID, що й у пікселя на сайті: Meta прибере дубль
        action_source: "website",
        event_source_url: `${SITE}/`,
        user_data,
        custom_data: { value: Number(s.amount) / 100, currency: "UAH", content_name: "Адвент для двох" },
      }],
    };
    const r = await fetch(
      `https://graph.facebook.com/${META_GRAPH_VERSION}/${META_PIXEL_ID}/events?access_token=${encodeURIComponent(META_CAPI_TOKEN)}`,
      { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) },
    );
    if (!r.ok) console.error("capi", r.status, await r.text());
  } catch (e) {
    console.error("capi", e); // CAPI ніколи не ламає оплату
  }
}

// Вебхуку не довіряємо: статус завжди перепитуємо в mono, тож підробити оплату не вийде.
async function syncInvoice(invoiceId: string) {
  const s = await mono(`/api/merchant/invoice/status?invoiceId=${encodeURIComponent(invoiceId)}`);
  const paid = s.status === "success" && Number(s.amount) >= PRICE_KOP;
  if (paid) {
    // paid=eq.false: оновиться лише раз, тож і сповіщення прийде рівно одне на покупку
    const rows = await sb(
      `advent_access?invoice_id=eq.${encodeURIComponent(invoiceId)}&paid=eq.false`,
      "PATCH",
      { paid: true, paid_at: new Date().toISOString() },
    );
    if (Array.isArray(rows) && rows.length) {
      await Promise.all([notifyPurchase(rows[0].token, s), sendCapiPurchase(rows[0], s)]);
    }
  }
  return { paid, status: s.status };
}

async function create(req: Request) {
  const token = crypto.randomUUID();
  // дані для Meta CAPI: IP і браузер покупця + куки пікселя, які сайт передав у тілі запиту
  const b = await req.json().catch(() => ({})) as Record<string, unknown>;
  const clip = (v: unknown, n: number) => (typeof v === "string" && v ? v.slice(0, n) : null);
  const ip = (req.headers.get("cf-connecting-ip") ?? req.headers.get("x-forwarded-for")?.split(",")[0] ?? "").trim();
  await sb("advent_access", "POST", {
    token,
    client_ip: ip || null,
    client_ua: clip(req.headers.get("user-agent"), 500),
    fbp: clip(b.fbp, 200),
    fbc: clip(b.fbc, 500),
  });
  const name = "Адвент-календар для двох";
  const inv = await mono("/api/merchant/invoice/create", "POST", {
    amount: PRICE_KOP,
    ccy: 980,
    merchantPaymInfo: {
      reference: token,
      destination: name,
      basketOrder: [{ name, qty: 1, sum: PRICE_KOP, code: "advent-2026", unit: "шт." }],
    },
    redirectUrl: `${SITE}/?k=${token}`,
    webHookUrl: `${FN_URL}?action=webhook`,
    validity: 3600,
    paymentType: "debit",
  });
  await sb(`advent_access?token=eq.${token}`, "PATCH", { invoice_id: inv.invoiceId });
  return json({ pageUrl: inv.pageUrl, token });
}

async function check(k: string) {
  if (!UUID_RE.test(k)) return json({ error: "bad_token" }, 400);
  const rows = await sb(`advent_access?token=eq.${k}&select=invoice_id,paid`);
  const row = rows?.[0];
  if (!row) return json({ error: "not_found" }, 404);
  if (row.paid) return json({ paid: true });
  if (!row.invoice_id) return json({ paid: false });
  return json(await syncInvoice(row.invoice_id));
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  const url = new URL(req.url);
  const action = url.searchParams.get("action");
  try {
    if (action === "create" && req.method === "POST") return await create(req);
    if (action === "check") return await check(url.searchParams.get("k") ?? "");
    if (action === "webhook" && req.method === "POST") {
      try {
        const body = await req.json();
        if (body?.invoiceId) await syncInvoice(body.invoiceId);
      } catch (e) {
        console.error("webhook", e);
      }
      return json({ ok: true }); // завжди 200, щоб mono не ретраїв безкінечно
    }
    return json({ error: "not_found" }, 404);
  } catch (e) {
    console.error(action, e);
    return json({ error: "failed" }, 500);
  }
});
