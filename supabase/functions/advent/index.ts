// Supabase Edge Function `advent`: оплата адвент-календаря через monobank.
// Деплой: supabase functions deploy advent --no-verify-jwt
//
//   POST ?action=create            → створює токен + рахунок mono, повертає { pageUrl, token }
//                                    тіло: {} = грудневий адвент; { theme: "<slug>", days: 14|30 } = тема зі стартом у день оплати
//                                    + { gift: true, from?, note? } = подарунок: стартує, коли отримувач натисне «Почати»
//                                    { bundle: ["<slug>", "<slug>", "<slug>"] } = набір із 3 тем по 30 днів (ціна — advent_offers.bundle3);
//                                    перша стартує в день оплати, дві інші — коли натиснуть «Почати»
//   GET  ?action=check&k=<token>   → перепитує статус оплати в mono (підстраховка після редіректу)
//   POST ?action=webhook           → вебхук mono
//   POST ?action=finish            → тіло { k: <токен календаря на 14 днів> }: доплата за дні 15–30 → { pageUrl, token }
//   POST ?action=px&k=<token>      → чи має цей браузер надіслати Purchase у Meta (рівно один раз на покупку,
//                                    лише протягом 48 год після оплати) → { fire, value, content_name, content_id }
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

// Кількість продажів і виручка (грудневі покупки без price_kop рахуються за PRICE_KOP)
async function salesTotals(): Promise<{ count: number; uah: number } | null> {
  try {
    const rows = await sb("advent_access?paid=eq.true&select=price_kop") as { price_kop: number | null }[];
    return { count: rows.length, uah: rows.reduce((a, r) => a + (r.price_kop ?? PRICE_KOP), 0) / 100 };
  } catch {
    return null;
  }
}

const contentId = (row: Record<string, any>) =>
  row.bundle_themes?.length ? "bundle3" : row.theme ? `${row.theme}-${row.extends ? "finish" : row.days}` : "advent-2026";

// Назва набору: «Набір із 3 календарів: A, B, C»
async function bundleName(slugs: string[]): Promise<string> {
  const ts = await sb(`advent_themes?slug=in.(${slugs.map(encodeURIComponent).join(",")})&select=slug,title`) as { slug: string; title: string }[];
  return "Набір із 3 календарів: " + slugs.map((x) => ts.find((t) => t.slug === x)?.title ?? x).join(", ");
}

// Назва товару для рахунку, сповіщення і пікселя (days = null у доплати «завершити календар»)
async function productName(theme: string | null, days: number | null): Promise<string> {
  if (!theme) return "Адвент-календар для двох";
  const t = (await sb(`advent_themes?slug=eq.${encodeURIComponent(theme)}&select=title`))?.[0];
  return days ? `Календар «${t?.title ?? theme}» · ${days} днів` : `Календар «${t?.title ?? theme}» · дні 15–30`;
}

async function notifyPurchase(row: Record<string, unknown>, s: Record<string, unknown>) {
  if (!NOTIFY_BOT_TOKEN || !NOTIFY_CHAT_IDS.length) return;
  try {
    const token = row.token as string;
    const [total, name] = await Promise.all([
      salesTotals(),
      ((row.bundle_themes as string[] | null)?.length
        ? bundleName([row.theme as string, ...(row.bundle_themes as string[])])
        : productName(row.theme as string | null, row.days as number | null)).catch(() => String(row.theme ?? "")),
    ]);
    const card = (s.paymentInfo as Record<string, unknown> | undefined)?.maskedPan ?? "";
    const text =
      `${row.theme ? "🎁" : "🎄"} <b>Нова покупка!</b> +${(Number(s.amount) / 100).toFixed(0)} грн\n` +
      `${name}${row.gift ? " · у подарунок 🎀" : ""}\n` +
      (card ? `💳 ${card}\n` : "") +
      (total ? `📊 Усього продажів: <b>${total.count}</b> (${total.uah} грн)\n` : "") +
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
        custom_data: {
          value: Number(s.amount) / 100,
          currency: "UAH",
          content_name: (row.bundle_themes as string[] | null)?.length ? "Набір 3 календарі" : row.theme ? `Календар ${row.theme} ${row.days}` : "Адвент для двох",
          content_ids: [contentId(row)],
          content_type: "product",
        },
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
  const own = (await sb(`advent_access?invoice_id=eq.${encodeURIComponent(invoiceId)}&select=price_kop`))?.[0];
  const paid = s.status === "success" && Number(s.amount) >= (own?.price_kop ?? PRICE_KOP);
  if (paid) {
    // start_date для тем ставить тригер advent_set_start у базі
    // paid=eq.false: оновиться лише раз, тож і сповіщення прийде рівно одне на покупку
    const rows = await sb(
      `advent_access?invoice_id=eq.${encodeURIComponent(invoiceId)}&paid=eq.false`,
      "PATCH",
      { paid: true, paid_at: new Date().toISOString() },
    );
    if (Array.isArray(rows) && rows.length) {
      // доплата «завершити календар»: календар на 14 днів стає 30-денним (лише один раз)
      if (rows[0].extends) {
        await sb(`advent_access?token=eq.${rows[0].extends}&days=eq.14&extended_at=is.null`, "PATCH",
          { days: 30, extended_at: new Date().toISOString() });
      }
      // набір: ще два календарі (оплачені, ціна 0, стартують на «Почати»). Сюди потрапляємо рівно один раз (paid=eq.false вище)
      if (Array.isArray(rows[0].bundle_themes) && rows[0].bundle_themes.length) {
        await sb("advent_access", "POST", rows[0].bundle_themes.map((t: string) => ({
          token: crypto.randomUUID(), theme: t, days: 30, price_kop: 0, paid: true, paid_at: new Date().toISOString(),
          gift: true, bundle_of: rows[0].token, utm: rows[0].utm,
        })));
      }
      await Promise.all([notifyPurchase(rows[0], s), sendCapiPurchase(rows[0], s)]);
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

  // Тема зі стартом у день оплати: ціну і назву беремо тільки з бази, не з браузера
  let theme: string | null = null, days: number | null = null, price = PRICE_KOP, name = "Адвент-календар для двох",
    code = "advent-2026";
  let bundle: string[] | null = null;
  if (Array.isArray(b.bundle)) {
    const list = [...new Set(b.bundle.filter((x) => typeof x === "string" && /^[a-z0-9-]{2,40}$/.test(x)) as string[])];
    if (list.length !== 3 || b.bundle.length !== 3) return json({ error: "bad_product" }, 400);
    const [offer] = await sb("advent_offers?slug=eq.bundle3&active=eq.true&select=price_kop") ?? [];
    const ts = await sb(`advent_themes?slug=in.(${list.join(",")})&active=eq.true&select=slug`) as { slug: string }[];
    if (!offer || ts.length !== 3) return json({ error: "bad_product" }, 400);
    bundle = list; theme = list[0]; days = 30; price = offer.price_kop;
    name = await bundleName(list); code = "bundle3";
  } else if (b.theme !== undefined && b.theme !== null && b.theme !== "") {
    if (typeof b.theme !== "string" || !/^[a-z0-9-]{2,40}$/.test(b.theme) || ![14, 30].includes(Number(b.days))) {
      return json({ error: "bad_product" }, 400);
    }
    const t = (await sb(`advent_themes?slug=eq.${b.theme}&active=eq.true&select=title,price14_kop,price30_kop`))?.[0];
    if (!t) return json({ error: "bad_product" }, 400);
    theme = b.theme;
    days = Number(b.days);
    price = days === 14 ? t.price14_kop : t.price30_kop;
    name = `Календар «${t.title}» · ${days} днів`;
    code = `${theme}-${days}`;
  }
  // Подарунок (лише теми): старт не в день оплати, а коли отримувач відкриє і натисне «Почати»
  const gift = !!theme && !bundle && b.gift === true;
  const text = (v: unknown, n: number) =>
    typeof v === "string" ? v.replace(/[\u0000-\u0008\u000b-\u001f\u007f<>]/g, "").trim().slice(0, n) || null : null;

  await sb("advent_access", "POST", {
    token,
    theme,
    days,
    price_kop: theme ? price : null,
    client_ip: ip || null,
    client_ua: clip(req.headers.get("user-agent"), 500),
    fbp: clip(b.fbp, 200),
    fbc: clip(b.fbc, 500),
    // джерело покупки: "utm_source|utm_medium|utm_campaign|utm_content" з сайту (лише безпечні символи)
    utm: typeof b.utm === "string" && b.utm ? b.utm.replace(/[^\w.:=|-]/g, "").slice(0, 170) || null : null,
    ...(gift ? { gift: true, gift_from: text(b.from, 40), gift_note: text(b.note, 200) } : {}),
    ...(bundle ? { bundle_themes: bundle.slice(1) } : {}),
  });
  const inv = await mono("/api/merchant/invoice/create", "POST", {
    amount: price,
    ccy: 980,
    merchantPaymInfo: {
      reference: token,
      destination: name,
      basketOrder: [{ name, qty: 1, sum: price, code, unit: "шт." }],
    },
    redirectUrl: `${SITE}/?k=${token}${gift ? "&g=1" : ""}`,
    webHookUrl: `${FN_URL}?action=webhook`,
    validity: 3600,
    paymentType: "debit",
  });
  await sb(`advent_access?token=eq.${token}`, "PATCH", { invoice_id: inv.invoiceId });
  return json({ pageUrl: inv.pageUrl, token });
}

// «Завершити календар»: окреме замовлення (свій токен = reference у mono) з extends = токен календаря.
// Ціна — advent_themes.finish_kop, лише з бази. Після оплати mono повертає на сам календар.
async function finish(req: Request) {
  const b = await req.json().catch(() => ({})) as Record<string, unknown>;
  const k = typeof b.k === "string" ? b.k : "";
  if (!UUID_RE.test(k)) return json({ error: "bad_token" }, 400);
  const a = (await sb(`advent_access?token=eq.${k}&select=paid,theme,days,extended_at,extends,gift,start_date`))?.[0];
  if (!a || !a.paid || !a.theme || a.days !== 14 || a.extended_at || a.extends) return json({ error: "not_allowed" }, 400);
  if (a.gift && !a.start_date) return json({ error: "not_allowed" }, 400); // подарунок ще не почали
  const t = (await sb(`advent_themes?slug=eq.${encodeURIComponent(a.theme)}&select=title,finish_kop`))?.[0];
  if (!t?.finish_kop) return json({ error: "not_allowed" }, 400);
  const token = crypto.randomUUID();
  const clip = (v: unknown, n: number) => (typeof v === "string" && v ? v.slice(0, n) : null);
  const ip = (req.headers.get("cf-connecting-ip") ?? req.headers.get("x-forwarded-for")?.split(",")[0] ?? "").trim();
  const name = `Календар «${t.title}» · дні 15–30`;
  await sb("advent_access", "POST", {
    token, theme: a.theme, days: null, price_kop: t.finish_kop, extends: k,
    client_ip: ip || null, client_ua: clip(req.headers.get("user-agent"), 500),
    fbp: clip(b.fbp, 200), fbc: clip(b.fbc, 500),
    utm: typeof b.utm === "string" && b.utm ? b.utm.replace(/[^\w.:=|-]/g, "").slice(0, 170) || null : null,
  });
  const inv = await mono("/api/merchant/invoice/create", "POST", {
    amount: t.finish_kop,
    ccy: 980,
    merchantPaymInfo: {
      reference: token,
      destination: name,
      basketOrder: [{ name, qty: 1, sum: t.finish_kop, code: `${a.theme}-finish`, unit: "шт." }],
    },
    redirectUrl: `${SITE}/?k=${k}&fin=${token}`,
    webHookUrl: `${FN_URL}?action=webhook`,
    validity: 3600,
    paymentType: "debit",
  });
  await sb(`advent_access?token=eq.${token}`, "PATCH", { invoice_id: inv.invoiceId });
  return json({ pageUrl: inv.pageUrl, token, price: t.finish_kop / 100 });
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

// Перший браузер, що відкрив оплачений календар протягом 48 год, «забирає» Purchase.
// PATCH з фільтром px_at=is.null спрацьовує лише один раз — дублів не буде, навіть якщо відкрили двоє одночасно.
async function px(k: string) {
  if (!UUID_RE.test(k)) return json({ error: "bad_token" }, 400);
  const since = new Date(Date.now() - 48 * 3600e3).toISOString();
  const rows = await sb(
    `advent_access?token=eq.${k}&paid=eq.true&px_at=is.null&paid_at=gte.${encodeURIComponent(since)}&bundle_of=is.null&select=theme,days,price_kop,extends,bundle_themes`,
    "PATCH",
    { px_at: new Date().toISOString() },
  );
  const row = Array.isArray(rows) ? rows[0] : null;
  if (!row) return json({ fire: false });
  return json({
    fire: true,
    value: (row.price_kop ?? PRICE_KOP) / 100,
    content_name: row.bundle_themes?.length ? "Набір 3 календарі" : await productName(row.theme, row.days).catch(() => "Адвент для двох"),
    content_id: contentId(row),
  });
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  const url = new URL(req.url);
  const action = url.searchParams.get("action");
  try {
    if (action === "create" && req.method === "POST") return await create(req);
    if (action === "finish" && req.method === "POST") return await finish(req);
    if (action === "check") return await check(url.searchParams.get("k") ?? "");
    if (action === "px" && req.method === "POST") return await px(url.searchParams.get("k") ?? "");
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
