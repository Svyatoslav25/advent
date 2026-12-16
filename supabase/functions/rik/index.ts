// Supabase Edge Function `rik`: «Наш рік» — піксельна гра-подарунок про рік пари.
// Деплой: Supabase → Edge Functions → Create function «rik» → вставити код → Deploy (Verify JWT вимкнено).
//
//   POST ?action=new                     → чернетка { e: <edit_key> }
//   GET  ?action=get&e=<edit_key>        → { data, files, paid, view } для конструктора і перегляду
//   POST ?action=save                    → { e, data } — зберегти (і після оплати теж можна)
//   POST ?action=upload                  → { e, kind: photo|video|voice, ext } → { path, url } для PUT файлу
//   POST ?action=pay                     → { e, fbp?, fbc? } → { pageUrl } рахунок mono
//   GET  ?action=check&e=<edit_key>      → перепитує статус оплати в mono
//   GET  ?action=view&g=<view_key>       → гра для отримувача (лише оплачені; лист — лише після unlockAt)
//   POST ?action=webhook                 → вебхук mono (статусу не довіряємо, перепитуємо)
//   POST ?action=tg                      → { e?, auth: дані Telegram Login Widget } → { names, pets } з «Лапки в лапку»
//                                          (лише читання таблиць Лапки, контракт: lapka/docs/contracts/RIK_FROM_LAPKA.md)
//
// Секрети: RIK_MONO_TOKEN (необов'язково: токен окремого магазину mono «Наш рік»; інакше MONO_TOKEN адвенту), ADVENT_SITE_URL (той самий сайт, що й адвент), RIK_PRICE_KOP (необов'язково, 19900 за замовч.),
//          BOT_TOKEN (бот Лапки — ним підписаний вхід через Telegram; у BotFather /setdomain → dliadvokh.com.ua)

const SB_URL = Deno.env.get("SUPABASE_URL")!;
const SB_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const MONO_TOKEN = (Deno.env.get("RIK_MONO_TOKEN") || Deno.env.get("MONO_TOKEN"))!; // окремий магазин mono з назвою «Наш рік», якщо є
const SITE = (Deno.env.get("ADVENT_SITE_URL") ?? "https://dliadvokh.com.ua").replace(/\/$/, "");
const PRICE_KOP = Number(Deno.env.get("RIK_PRICE_KOP") ?? 19900);
const FN_URL = `${SB_URL}/functions/v1/rik`;
const BUCKET = "rik";
const NOTIFY_BOT_TOKEN =
  Deno.env.get("ADVENT_NOTIFY_BOT_TOKEN") ?? Deno.env.get("BOT_TOKEN") ?? Deno.env.get("TELEGRAM_BOT_TOKEN") ?? "";
const NOTIFY_CHAT_IDS = (Deno.env.get("ADVENT_NOTIFY_CHAT_IDS") ?? "243673347").split(",").map((x) => x.trim()).filter(Boolean);
const LAPKA_BOT_TOKEN = Deno.env.get("BOT_TOKEN") ?? "";
const LAPKA_BOT_NAME = "lapka_v_lapku_bot";
const PET_TYPES = ["cat","dog","bunny","hamster","fox","panda","capy","giraffe","lion","monkey","snake","llama","pig","seal","rat"];
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const VIEW_RE = /^[A-Za-z0-9]{10}$/;

// Ліміти
const MAX_PHOTOS = 5;        // фото/відео на місяць
const MAX_VIDEOS = 1;        // з них відео
const SIGN_TTL = 6 * 3600;   // скільки живуть посилання на файли (с)

const cors = {
  "Access-Control-Allow-Origin": SITE,
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  "Access-Control-Allow-Headers": "content-type, apikey, authorization, x-client-info",
};
const json = (data: unknown, status = 200) =>
  new Response(JSON.stringify(data), { status, headers: { ...cors, "Content-Type": "application/json" } });

const authHeaders = () => ({
  apikey: SB_KEY,
  ...(SB_KEY.startsWith("sb_") ? {} : { Authorization: `Bearer ${SB_KEY}` }),
});

async function sb(path: string, method = "GET", body?: unknown) {
  const r = await fetch(`${SB_URL}/rest/v1/${path}`, {
    method,
    headers: { ...authHeaders(), "Content-Type": "application/json", Prefer: "return=representation" },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await r.text();
  if (!r.ok) throw new Error(`Supabase ${r.status}: ${text}`);
  return text ? JSON.parse(text) : null;
}

async function storage(path: string, method = "POST", body?: unknown) {
  const r = await fetch(`${SB_URL}/storage/v1/${path}`, {
    method,
    headers: { ...authHeaders(), "Content-Type": "application/json" },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await r.text();
  if (!r.ok) throw new Error(`Storage ${r.status}: ${text}`);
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

function viewKey() {
  const abc = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789";
  const b = crypto.getRandomValues(new Uint8Array(10));
  let s = "";
  for (const x of b) s += abc[x % abc.length];
  return s;
}

/* ---------------- Дані: тільки дозволені поля й розміри ---------------- */
const str = (v: unknown, n: number) => (typeof v === "string" ? v.replace(/\u0000/g, "").slice(0, n) : "");
const color = (v: unknown, d: string) => (typeof v === "string" && /^#[0-9a-f]{6}$/i.test(v) ? v.toLowerCase() : d);
const oneOf = <T extends string>(v: unknown, list: T[], d: T): T => (list.includes(v as T) ? (v as T) : d);

function cleanLook(v: unknown, i: number) {
  const o = (v && typeof v === "object" ? v : {}) as Record<string, unknown>;
  return {
    skin: color(o.skin, "#f1c7a0"),
    hair: color(o.hair, i ? "#c9772f" : "#3b2416"),
    style: oneOf(o.style, ["short", "long"], i ? "long" : "short"),
    top: color(o.top, i ? "#e2557d" : "#3f6fd8"),
    bottom: o.bottom === "skirt" ? "skirt" : color(o.bottom, "#2b2f45"),
    acc: oneOf(o.acc, ["", "glasses", "bow", "cap"], ""),
  };
}

function cleanData(v: unknown, id: string) {
  const d = (v && typeof v === "object" ? v : {}) as Record<string, unknown>;
  const own = (p: unknown) => typeof p === "string" && p.startsWith(`${id}/`) && /^[0-9a-f-]{36}\/[a-z0-9_.-]{1,80}$/i.test(p);
  const months = Array.isArray(d.months) ? d.months : [];
  const names = Array.isArray(d.names) ? d.names : [];
  const looks = Array.isArray(d.look) ? d.look : [];
  const notes = Array.isArray(d.notes) ? d.notes : [];
  const year = Number(d.year);
  let unlockAt: string | null = null;
  if (typeof d.unlockAt === "string" && d.unlockAt) {
    const t = Date.parse(d.unlockAt);
    if (!Number.isNaN(t) && t < Date.now() + 400 * 86400e3) unlockAt = new Date(t).toISOString();
  }
  return {
    v: 1,
    year: year >= 2000 && year <= 2100 ? Math.round(year) : new Date().getFullYear(),
    names: [str(names[0], 24), str(names[1], 24)],
    look: [cleanLook(looks[0], 0), cleanLook(looks[1], 1)],
    pets: (Array.isArray(d.pets) ? d.pets : []).slice(0, 3).map((p: Record<string, unknown>) => ({
      type: oneOf(p?.type, PET_TYPES, "cat"),
      c1: color(p?.c1, "#a9afb8"),
      c2: color(p?.c2, "#7d848e"),
      name: str(p?.name, 20),
    })),
    months: Array.from({ length: 12 }, (_, i) => {
      const m = (months[i] && typeof months[i] === "object" ? months[i] : {}) as Record<string, unknown>;
      const ph = (Array.isArray(m.photos) ? m.photos : []).filter(own);
      const vids = ph.filter((p: string) => /\.(mp4|mov|webm)$/i.test(p));
      const photos = ph.filter((p: string) => !/\.(mp4|mov|webm)$/i.test(p) || vids.indexOf(p) < MAX_VIDEOS).slice(0, MAX_PHOTOS);
      return { text: str(m.text, 400), photos, voice: own(m.voice) ? m.voice as string : null };
    }),
    notes: Array.from({ length: 12 }, (_, i) => str(notes[i], 90)),
    letter: str(d.letter, 4000),
    from: str(d.from, 40),
    unlockAt,
  };
}

function filesOf(d: Record<string, unknown>): string[] {
  const out: string[] = [];
  for (const m of (d.months as Record<string, unknown>[] | undefined) ?? []) {
    for (const p of (m.photos as string[] | undefined) ?? []) out.push(p);
    if (m.voice) out.push(m.voice as string);
  }
  return out;
}

async function signAll(paths: string[]) {
  if (!paths.length) return {};
  const res = await storage(`object/sign/${BUCKET}`, "POST", { expiresIn: SIGN_TTL, paths });
  const out: Record<string, string> = {};
  for (const r of res ?? []) if (r.signedURL && r.path) out[r.path] = `${SB_URL}/storage/v1${r.signedURL}`;
  return out;
}

async function byEdit(e: string) {
  if (!UUID_RE.test(e)) return null;
  return (await sb(`rik_gifts?edit_key=eq.${e}&select=id,view_key,data,paid,invoice_id,price_kop`))?.[0] ?? null;
}

/* ---------------- Дії ---------------- */
async function create(req: Request) {
  const b = await req.json().catch(() => ({})) as Record<string, unknown>;
  const ip = (req.headers.get("cf-connecting-ip") ?? req.headers.get("x-forwarded-for")?.split(",")[0] ?? "").trim();
  const id = crypto.randomUUID();
  const utm = b.utm && typeof b.utm === "object"
    ? Object.fromEntries(Object.entries(b.utm as Record<string, unknown>).slice(0, 6).map(([k, v]) => [str(k, 20), str(v, 80)]))
    : null;
  const rows = await sb("rik_gifts", "POST", {
    id,
    view_key: viewKey(),
    data: cleanData(b.data ?? {}, id),
    client_ip: ip || null,
    client_ua: str(req.headers.get("user-agent"), 500) || null,
    utm,
  });
  return json({ e: rows[0].edit_key, view: rows[0].view_key });
}

async function get(e: string) {
  const row = await byEdit(e);
  if (!row) return json({ error: "not_found" }, 404);
  const files = await signAll(filesOf(row.data));
  return json({ data: row.data, files, paid: row.paid, view: row.paid ? row.view_key : null, letter: row.data.letter ?? "" });
}

async function save(req: Request) {
  const b = await req.json().catch(() => ({})) as Record<string, unknown>;
  const row = await byEdit(String(b.e ?? ""));
  if (!row) return json({ error: "not_found" }, 404);
  const data = cleanData(b.data, row.id);
  // файли, які автор прибрав, видаляємо зі сховища
  const keep = new Set(filesOf(data));
  const gone = filesOf(row.data).filter((p) => !keep.has(p));
  await sb(`rik_gifts?id=eq.${row.id}`, "PATCH", { data, updated_at: new Date().toISOString() });
  if (gone.length) await storage(`object/${BUCKET}`, "DELETE", { prefixes: gone }).catch((e) => console.error("rm", e));
  return json({ ok: true });
}

async function upload(req: Request) {
  const b = await req.json().catch(() => ({})) as Record<string, unknown>;
  const row = await byEdit(String(b.e ?? ""));
  if (!row) return json({ error: "not_found" }, 404);
  const kind = oneOf(b.kind, ["photo", "video", "voice"], "photo");
  const ext = String(b.ext ?? "").toLowerCase();
  const allowed: Record<string, string[]> = {
    photo: ["jpg", "webp"],
    video: ["mp4", "mov", "webm"],
    voice: ["webm", "mp4", "m4a", "mp3", "ogg", "aac"],
  };
  if (!allowed[kind].includes(ext)) return json({ error: "bad_type" }, 400);
  // захист від засмічення сховища: не більше ~150 файлів на подарунок
  const list = await storage(`object/list/${BUCKET}`, "POST", { prefix: `${row.id}/`, limit: 200 }).catch(() => []);
  if (Array.isArray(list) && list.length >= 150) return json({ error: "too_many_files" }, 400);
  const path = `${row.id}/${kind}-${crypto.randomUUID().slice(0, 13)}.${ext}`;
  const res = await storage(`object/upload/sign/${BUCKET}/${path}`, "POST", {});
  return json({ path, url: `${SB_URL}/storage/v1${res.url}` });
}

async function notifyPurchase(row: Record<string, unknown>, s: Record<string, unknown>) {
  if (!NOTIFY_BOT_TOKEN || !NOTIFY_CHAT_IDS.length) return;
  try {
    const n = await sb("rik_gifts?paid=eq.true&select=price_kop");
    const total = Array.isArray(n) ? n.reduce((a: number, r: { price_kop: number | null }) => a + (r.price_kop ?? PRICE_KOP), 0) / 100 : 0;
    const card = (s.paymentInfo as Record<string, unknown> | undefined)?.maskedPan ?? "";
    const text =
      `🎮 <b>«Наш рік» — нова покупка!</b> +${(Number(s.amount) / 100).toFixed(0)} грн\n` +
      (card ? `💳 ${card}\n` : "") +
      `📊 Усього «Наш рік»: <b>${Array.isArray(n) ? n.length : "?"}</b> (${total} грн)\n` +
      `🔗 <code>${SITE}/rik/play.html?g=${row.view_key}</code>`;
    await Promise.all(NOTIFY_CHAT_IDS.map((chat_id) =>
      fetch(`https://api.telegram.org/bot${NOTIFY_BOT_TOKEN}/sendMessage`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ chat_id, text, parse_mode: "HTML", disable_web_page_preview: true }),
      })
    ));
  } catch (e) {
    console.error("notify", e);
  }
}

async function syncInvoice(invoiceId: string) {
  const s = await mono(`/api/merchant/invoice/status?invoiceId=${encodeURIComponent(invoiceId)}`);
  const own = (await sb(`rik_gifts?invoice_id=eq.${encodeURIComponent(invoiceId)}&select=price_kop`))?.[0];
  const paid = s.status === "success" && Number(s.amount) >= (own?.price_kop ?? PRICE_KOP);
  if (paid) {
    const rows = await sb(
      `rik_gifts?invoice_id=eq.${encodeURIComponent(invoiceId)}&paid=eq.false`,
      "PATCH",
      { paid: true, paid_at: new Date().toISOString() },
    );
    if (Array.isArray(rows) && rows.length) await notifyPurchase(rows[0], s);
  }
  return { paid, status: s.status };
}

async function pay(req: Request) {
  const b = await req.json().catch(() => ({})) as Record<string, unknown>;
  const row = await byEdit(String(b.e ?? ""));
  if (!row) return json({ error: "not_found" }, 404);
  if (row.paid) return json({ paid: true });
  const name = "Гра-подарунок «Наш рік»";
  const inv = await mono("/api/merchant/invoice/create", "POST", {
    amount: PRICE_KOP,
    ccy: 980,
    merchantPaymInfo: {
      reference: row.id,
      destination: name,
      basketOrder: [{ name, qty: 1, sum: PRICE_KOP, code: "nash-rik", unit: "шт." }],
    },
    redirectUrl: `${SITE}/rik/make.html?e=${b.e}&paid=1`,
    webHookUrl: `${FN_URL}?action=webhook`,
    validity: 3600,
    paymentType: "debit",
  });
  await sb(`rik_gifts?id=eq.${row.id}`, "PATCH", {
    invoice_id: inv.invoiceId,
    price_kop: PRICE_KOP,
    fbp: str(b.fbp, 200) || null,
    fbc: str(b.fbc, 500) || null,
  });
  return json({ pageUrl: inv.pageUrl });
}

async function check(e: string) {
  const row = await byEdit(e);
  if (!row) return json({ error: "not_found" }, 404);
  if (row.paid) return json({ paid: true, view: row.view_key });
  if (!row.invoice_id) return json({ paid: false });
  const r = await syncInvoice(row.invoice_id);
  return json({ ...r, view: r.paid ? row.view_key : null });
}

async function view(g: string) {
  if (!VIEW_RE.test(g)) return json({ error: "bad_link" }, 400);
  const row = (await sb(`rik_gifts?view_key=eq.${g}&paid=eq.true&select=data`))?.[0];
  if (!row) return json({ error: "not_found" }, 404);
  const d = { ...row.data } as Record<string, unknown>;
  // лист не віддаємо до моменту відкриття, щоб його не можна було підглянути
  const locked = typeof d.unlockAt === "string" && Date.parse(d.unlockAt) > Date.now();
  const letter = locked ? "" : (d.letter as string ?? "");
  delete d.letter;
  const files = await signAll(filesOf(d));
  return json({ data: d, files, letter, letterLocked: locked });
}

/* ---------------- Вхід через Telegram → імена й улюбленці з Лапки ---------------- */
async function hmacRaw(key: Uint8Array, msg: string) {
  const k = await crypto.subtle.importKey("raw", key, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return new Uint8Array(await crypto.subtle.sign("HMAC", k, new TextEncoder().encode(msg)));
}
const toHex = (b: Uint8Array) => [...b].map((x) => x.toString(16).padStart(2, "0")).join("");
async function verifyLogin(a: Record<string, unknown>) {
  if (!LAPKA_BOT_TOKEN || !a || typeof a.hash !== "string") return null;
  const dcs = Object.keys(a).filter((k) => k !== "hash" && a[k] !== undefined && a[k] !== null).sort().map((k) => `${k}=${a[k]}`).join("\n");
  const secret = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(LAPKA_BOT_TOKEN)));
  if (toHex(await hmacRaw(secret, dcs)) !== a.hash) return null;
  if (Date.now() / 1000 - Number(a.auth_date) > 86400) return null; // вхід не старший за добу
  return Number(a.id);
}
async function tgLogin(req: Request) {
  const b = await req.json().catch(() => ({})) as Record<string, unknown>;
  const uid = await verifyLogin((b.auth ?? {}) as Record<string, unknown>);
  if (!uid) return json({ error: "bad_login" }, 401);
  return json(await lapkaOf(uid, str((b.auth as Record<string, unknown>).first_name, 24), String(b.e ?? "")));
}
// імена й улюбленці з Лапки (лише читання) + позначка tg_id на подарунку
async function lapkaOf(uid: number, firstName: string, e: string) {
  // простір у Лапці: найсвіжіше членство користувача
  const mem = (await sb(`members?user_id=eq.${uid}&select=space_id,joined_at&order=joined_at.desc&limit=1`))?.[0];
  let names: string[] = [firstName, ""], pets: unknown[] = [];
  if (mem) {
    const [space, mates] = await Promise.all([
      sb(`spaces?id=eq.${mem.space_id}&select=*`).then((r) => r?.[0] ?? {}),
      sb(`members?space_id=eq.${mem.space_id}&select=user_id,display_name,users(first_name)&order=joined_at`),
    ]);
    const nm = (x: Record<string, any>) => str(x.display_name || x.users?.first_name || "", 24);
    const me = (mates ?? []).find((x: Record<string, unknown>) => Number(x.user_id) === uid);
    const other = (mates ?? []).find((x: Record<string, unknown>) => Number(x.user_id) !== uid);
    names = [me ? nm(me) || names[0] : names[0], other ? nm(other) : ""];
    const raw = Array.isArray(space.pets) ? space.pets : space.pet ? [{ type: space.pet, color: space.pet_color, name: space.pet_name }] : [];
    pets = raw.filter((p: Record<string, unknown>) => p && PET_TYPES.includes(String(p.type)))
      .slice(0, 3).map((p: Record<string, unknown>) => ({ type: p.type, color: str(p.color, 20), name: str(p.name, 20) }));
  }
  if (UUID_RE.test(e)) await sb(`rik_gifts?edit_key=eq.${e}`, "PATCH", { tg_id: uid }).catch(() => {});
  return { found: !!mem, names, pets };
}
/* Вхід через застосунок Telegram: сайт бере код, відкриває t.me/<бот>?start=rik_<код>,
   бот Лапки записує в rik_login_codes, хто натиснув Start (контракт docs/RIK_BOT_CONTRACT.md), сайт опитує tgcheck. */
const CODE_RE = /^[0-9a-f]{32}$/;
async function tgCode() {
  const code = toHex(crypto.getRandomValues(new Uint8Array(16)));
  await sb("rik_login_codes", "POST", { code });
  return json({ code, url: `https://t.me/${LAPKA_BOT_NAME}?start=rik_${code}` });
}
async function tgCheck(req: Request) {
  const b = await req.json().catch(() => ({})) as Record<string, unknown>;
  const code = String(b.code ?? "").toLowerCase();
  if (!CODE_RE.test(code)) return json({ error: "bad_code" }, 400);
  const since = new Date(Date.now() - 15 * 60_000).toISOString();
  const row = (await sb(`rik_login_codes?code=eq.${code}&created_at=gte.${since}&select=user_id,first_name`))?.[0];
  if (!row) return json({ error: "expired" }, 410);
  if (!row.user_id) return json({ wait: true });
  await sb(`rik_login_codes?code=eq.${code}`, "DELETE").catch(() => {}); // код одноразовий
  return json(await lapkaOf(Number(row.user_id), str(row.first_name ?? "", 24), String(b.e ?? "")));
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  const url = new URL(req.url);
  const action = url.searchParams.get("action");
  try {
    if (action === "new" && req.method === "POST") return await create(req);
    if (action === "get") return await get(url.searchParams.get("e") ?? "");
    if (action === "save" && req.method === "POST") return await save(req);
    if (action === "upload" && req.method === "POST") return await upload(req);
    if (action === "pay" && req.method === "POST") return await pay(req);
    if (action === "check") return await check(url.searchParams.get("e") ?? "");
    if (action === "tg" && req.method === "POST") return await tgLogin(req);
    if (action === "tgcode" && req.method === "POST") return await tgCode();
    if (action === "tgcheck" && req.method === "POST") return await tgCheck(req);
    if (action === "view") return await view(url.searchParams.get("g") ?? "");
    if (action === "webhook" && req.method === "POST") {
      try {
        const body = await req.json();
        if (body?.invoiceId) await syncInvoice(body.invoiceId);
      } catch (e) {
        console.error("webhook", e);
      }
      return json({ ok: true });
    }
    return json({ error: "not_found" }, 404);
  } catch (e) {
    console.error(action, e);
    return json({ error: "failed" }, 500);
  }
});
