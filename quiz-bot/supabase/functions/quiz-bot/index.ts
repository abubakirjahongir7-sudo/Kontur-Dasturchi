// Diniy savol-javob boti: Supabase Edge Function (Telegram webhook)
//
// Secrets (Edge Functions -> Secrets):
//   BOT_TOKEN       - BotFather bergan token
//   WEBHOOK_SECRET  - o'zingiz o'ylab topgan maxfiy so'z (faqat harf, raqam, _ va -)
// SUPABASE_URL va SUPABASE_SERVICE_ROLE_KEY ni Supabase o'zi beradi.
//
// Bu fayl hech qanday tashqi kutubxonasiz ishlaydi: dashboard'dagi editorga to'liq qo'yib Deploy qilinadi.

const BOT_TOKEN = Deno.env.get("BOT_TOKEN") ?? "";
const WEBHOOK_SECRET = Deno.env.get("WEBHOOK_SECRET") ?? "";
const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
// Yangi loyihalarda "sb_secret_..." kalit, eskilarida service_role JWT bo'ladi
function serviceKey(): string {
  try {
    const keys = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}");
    if (keys.default) return keys.default;
  } catch (_) { /* e'tiborsiz */ }
  return Deno.env.get("SUPABASE_SECRET_KEY") ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
}
const SERVICE_KEY = serviceKey();
const ADMIN_IDS = (Deno.env.get("ADMIN_IDS") ?? "")
  .split(",").map((s) => s.trim()).filter(Boolean).map(Number);

const LETTERS = ["A", "B", "C", "D", "E", "F"];

// ------------------------------------------------------------------ helpers
// deno-lint-ignore no-explicit-any
type Any = any;

async function tg(method: string, body: Record<string, unknown>): Promise<Any> {
  const r = await fetch(`https://api.telegram.org/bot${BOT_TOKEN}/${method}`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
  const data = await r.json();
  if (!data.ok) console.log(`Telegram ${method} xato:`, data.description);
  return data;
}

async function rpc(fn: string, args: Record<string, unknown>): Promise<Any> {
  const r = await fetch(`${SUPABASE_URL}/rest/v1/rpc/${fn}`, {
    method: "POST",
    headers: SERVICE_KEY.startsWith("sb_")
      ? { "Content-Type": "application/json", apikey: SERVICE_KEY }
      : { "Content-Type": "application/json", apikey: SERVICE_KEY, Authorization: `Bearer ${SERVICE_KEY}` },
    body: JSON.stringify(args),
  });
  const text = await r.text();
  if (!r.ok) throw new Error(`rpc ${fn}: ${r.status} ${text}`);
  return text ? JSON.parse(text) : null;
}

const esc = (s: unknown) =>
  String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");

function displayName(u: Any): string {
  const n = [u.first_name, u.last_name].filter(Boolean).join(" ") || u.username || String(u.id);
  return n.slice(0, 40);
}

function render(p: Any): string {
  const q = p.q;
  let title = `🕌 <b>Savol #${p.id}</b>`;
  if (q.mavzu) title += ` · ${esc(q.mavzu)}`;
  const lines = [title, "", `<b>${esc(q.savol)}</b>`, ""];
  q.variantlar.forEach((v: string, i: number) => lines.push(`${LETTERS[i]}) ${esc(v)}`));
  lines.push("");
  if (p.closed) {
    lines.push(`✅ To'g'ri javob: <b>${LETTERS[p.correct_pos]}) ${esc(q.variantlar[p.correct_pos])}</b>`);
    if (q.izoh) lines.push(`ℹ️ ${esc(q.izoh)}`);
    lines.push(`👥 Javob berdi: ${p.answered}, to'g'ri topdi: ${p.ok}`);
  } else {
    lines.push("👇 To'g'ri javobni tanlang");
    lines.push(`👥 Javob berdi: ${p.answered}`);
  }
  return lines.join("\n");
}

function keyboard(postId: number, n: number) {
  const buttons = Array.from({ length: n }, (_, i) => ({
    text: LETTERS[i],
    callback_data: `a:${postId}:${i}`,
  }));
  const rows = n > 3 ? [buttons.slice(0, 2), buttons.slice(2, 4), buttons.slice(4)] : [buttons];
  return { inline_keyboard: rows.filter((r) => r.length) };
}

// --------------------------------------------------------------- core logic
async function sendQuestion(chatId: number) {
  const res = await rpc("quiz_new_post", { p_chat: chatId });
  for (const old of res.closed ?? []) {
    await tg("editMessageText", {
      chat_id: old.chat_id,
      message_id: old.message_id,
      text: render(old),
      parse_mode: "HTML",
    });
  }
  const p = res.post;
  const msg = await tg("sendMessage", {
    chat_id: chatId,
    text: render(p),
    parse_mode: "HTML",
    reply_markup: keyboard(p.id, p.q.variantlar.length),
  });
  if (msg.ok) await rpc("quiz_set_message", { p_post: p.id, p_message: msg.result.message_id });
}

async function postToDueChats() {
  // Har 5 daqiqada cron chaqiradi; baza vaqti kelgan guruhlarni qaytaradi
  const chats: number[] = await rpc("quiz_due_chats", {});
  for (const c of chats) {
    try {
      await sendQuestion(c);
    } catch (e) {
      console.log("Guruhga savol yuborilmadi", c, e);
    }
  }
  return chats.length;
}

async function isAdmin(msg: Any): Promise<boolean> {
  return await isAdminIn(msg.chat, msg.from.id);
}

async function isAdminIn(chat: Any, userId: number): Promise<boolean> {
  if (chat.type === "private" || ADMIN_IDS.includes(userId)) return true;
  const r = await tg("getChatMember", { chat_id: chat.id, user_id: userId });
  return r.ok && ["administrator", "creator"].includes(r.result.status);
}

const HELP =
  "🕌 <b>Diniy savol-javob boti</b>\n\n" +
  "Bot guruhga savol yuboradi. Tugmalardan to'g'ri javobni tanlang: " +
  "natija faqat sizga ko'rinadi, to'g'ri javob uchun +1 ball.\n\n" +
  "<b>Hamma uchun:</b>\n/reyting - eng ko'p ball to'plaganlar\n/ballim - mening ballim\n\n" +
  "<b>Guruh adminlari uchun:</b>\n" +
  "/sozlamalar - savollar soni, vaqti va kunlarini tugmalar bilan sozlash\n" +
  "/hafta - haftaning top-3 ishtirokchisini guruhga yuborish\n" +
  "/yoqish - shu guruhga avtomatik savol yuborishni yoqish\n" +
  "/ochirish - avtomatik savollarni to'xtatish\n" +
  "/savol - hozir bitta savol yuborish";

async function onCommand(msg: Any) {
  const cmd = String(msg.text).split(/\s+/)[0].split("@")[0].toLowerCase();
  const chatId = msg.chat.id;
  const reply = (text: string) =>
    tg("sendMessage", { chat_id: chatId, text, parse_mode: "HTML" });
  const adminOnly = ["/yoqish", "/ochirish", "/savol", "/sozlamalar", "/hafta"];
  if (adminOnly.includes(cmd) && !(await isAdmin(msg))) {
    await reply("Bu buyruq faqat guruh adminlari uchun.");
    return;
  }
  switch (cmd) {
    case "/start":
    case "/yordam":
    case "/help":
      await reply(HELP);
      break;
    case "/yoqish":
      await rpc("quiz_set_active", { p_chat: chatId, p_title: msg.chat.title ?? null, p_active: true });
      await reply("✅ Avtomatik savollar yoqildi.");
      break;
    case "/ochirish":
      await rpc("quiz_set_active", { p_chat: chatId, p_title: msg.chat.title ?? null, p_active: false });
      await reply("⏸ Avtomatik savollar to'xtatildi.");
      break;
    case "/savol":
      await sendQuestion(chatId);
      break;
    case "/reyting": {
      const rows: Any[] = await rpc("quiz_top", { p_chat: chatId });
      if (!rows.length) {
        await reply("Hali hech kim javob bermadi.");
        break;
      }
      const medals = ["🥇", "🥈", "🥉"];
      const lines = ["🏆 <b>Reyting (top 10)</b>", ""];
      rows.forEach((r, i) =>
        lines.push(`${medals[i] ?? `${i + 1}.`} ${esc(r.name)} - ${r.ok} ball (${r.total} ta javob)`)
      );
      await reply(lines.join("\n"));
      break;
    }
    case "/ballim": {
      const s = await rpc("quiz_score", { p_chat: chatId, p_user: msg.from.id });
      await reply(`${esc(displayName(msg.from))}: ${s.ok} ball (${s.total} ta savoldan ${s.ok} tasi to'g'ri)`);
      break;
    }
    case "/sozlamalar": {
      const st = await rpc("quiz_get_settings", { p_chat: chatId });
      const v = settingsView("m", st);
      await tg("sendMessage", { chat_id: chatId, text: v.text, parse_mode: "HTML", reply_markup: v.kb });
      break;
    }
    case "/hafta":
      await sendWeekTop(chatId);
      break;
    case "/chatid":
      await reply(`Chat ID: <code>${chatId}</code>`);
      break;
  }
}

async function onAnswer(cq: Any) {
  if (String(cq.data ?? "").startsWith("s:")) return await onSettings(cq);
  const m = /^a:(\d+):(\d+)$/.exec(cq.data ?? "");
  if (!m) {
    await tg("answerCallbackQuery", { callback_query_id: cq.id });
    return;
  }
  const postId = Number(m[1]);
  const pos = Number(m[2]);
  const r = await rpc("quiz_answer", {
    p_post: postId,
    p_user: cq.from.id,
    p_name: displayName(cq.from),
    p_pos: pos,
  });
  let text: string;
  if (r.status === "notfound") text = "Savol topilmadi.";
  else if (r.status === "closed") text = "Bu savol yopilgan. Keyingi savolni kuting!";
  else if (r.status === "already") text = `Siz allaqachon ${LETTERS[r.chosen]} javobini tanlagansiz.`;
  else if (r.correct) text = `✅ To'g'ri! +1 ball\nJami ballingiz: ${r.score.ok}`;
  else {
    const p = r.post;
    text = `❌ Noto'g'ri.\nTo'g'ri javob: ${LETTERS[p.correct_pos]}) ${p.q.variantlar[p.correct_pos]}`;
    if (p.q.izoh) text += `\n\n${p.q.izoh}`;
  }
  if (text.length > 200) text = text.slice(0, 197) + "...";
  await tg("answerCallbackQuery", { callback_query_id: cq.id, text, show_alert: true });

  if (r.status === "ok") {
    const p = r.post;
    await tg("editMessageText", {
      chat_id: p.chat_id,
      message_id: p.message_id,
      text: render(p),
      parse_mode: "HTML",
      reply_markup: keyboard(p.id, p.q.variantlar.length),
    });
  }
}


// ---------------------------------------------------------------- sozlamalar
const DAY_NAMES = ["Du", "Se", "Cho", "Pa", "Ju", "Sha", "Ya"]; // 1 = dushanba
const TZ_NAMES: Record<string, string> = {
  "Europe/Moscow": "Moskva",
  "Asia/Tashkent": "Toshkent",
};
const PRESETS: Record<number, string[]> = {
  1: ["09:00"],
  2: ["09:00", "21:00"],
  3: ["09:00", "15:00", "21:00"],
  4: ["09:00", "13:00", "18:00", "21:00"],
  5: ["08:00", "11:00", "14:00", "17:00", "20:00"],
  6: ["08:00", "10:00", "12:00", "15:00", "18:00", "21:00"],
};
const HOURS = Array.from({ length: 18 }, (_, i) => String(i + 6).padStart(2, "0") + ":00"); // 06..23

type Btn = { text: string; callback_data: string };
const b = (text: string, data: string): Btn => ({ text, callback_data: `s:${data}` });

function settingsView(view: string, st: Any): { text: string; kb: { inline_keyboard: Btn[][] } } {
  const times: string[] = st.times ?? [];
  const days: number[] = st.days ?? [];
  const tzName = TZ_NAMES[st.tz] ?? st.tz;
  const daysText = days.length === 7 ? "har kuni" : days.map((d) => DAY_NAMES[d - 1]).join(", ");
  const summary =
    `Holat: ${st.active ? "✅ yoqiq" : "⏸ to'xtatilgan"}\n` +
    `Kuniga: <b>${times.length} ta savol</b>\n` +
    `Vaqtlar: ${times.join(", ")} (${esc(tzName)} vaqti)\n` +
    `Kunlar: ${daysText}`;

  if (view === "t") {
    const rows: Btn[][] = [Object.keys(PRESETS).map((n) => b(`${n}`, `n:${n}`))];
    for (let i = 0; i < HOURS.length; i += 6) {
      rows.push(HOURS.slice(i, i + 6).map((h) =>
        b(`${times.includes(h) ? "✅" : ""}${h.slice(0, 2)}`, `h:${h.slice(0, 2)}`)
      ));
    }
    rows.push([b("⬅️ Orqaga", "m")]);
    return {
      text: "🕐 <b>Savollar soni va vaqti</b>\n\n" + summary +
        "\n\nYuqori qatorda kuniga nechta savol bo'lishini tanlang (vaqtlar avtomatik qo'yiladi) " +
        "yoki pastda soatlarni o'zingiz belgilang: ✅ belgili soatda savol chiqadi.",
      kb: { inline_keyboard: rows },
    };
  }
  if (view === "d") {
    const row1 = DAY_NAMES.slice(0, 4).map((n, i) => b(`${days.includes(i + 1) ? "✅" : ""}${n}`, `d:${i + 1}`));
    const row2 = DAY_NAMES.slice(4).map((n, i) => b(`${days.includes(i + 5) ? "✅" : ""}${n}`, `d:${i + 5}`));
    return {
      text: "📅 <b>Qaysi kunlari savol chiqsin?</b>\n\n" + summary + "\n\n✅ belgili kunlarda savol chiqadi.",
      kb: { inline_keyboard: [row1, row2, [b("Har kuni", "d:all")], [b("⬅️ Orqaga", "m")]] },
    };
  }
  return {
    text: "⚙️ <b>Bot sozlamalari</b>\n\n" + summary,
    kb: {
      inline_keyboard: [
        [b("🕐 Soni va vaqti", "t"), b("📅 Kunlar", "d")],
        [b(`🌍 Vaqt: ${tzName} (almashtirish)`, "tz")],
        [st.active ? b("⏸ Avtomatik savollarni to'xtatish", "off") : b("▶️ Avtomatik savollarni yoqish", "on")],
        [b("❓ Hozir savol yuborish", "q")],
        [b("🏆 Haftalik top-3 ni guruhga yuborish", "top")],
        [b("✖️ Yopish", "x")],
      ],
    },
  };
}

async function sendWeekTop(chatId: number) {
  const rows: Any[] = await rpc("quiz_week_top", { p_chat: chatId, p_limit: 3 });
  if (!rows.length) {
    await tg("sendMessage", { chat_id: chatId, text: "Bu hafta hali hech kim to'g'ri javob bermadi." });
    return;
  }
  const medals = ["🥇", "🥈", "🥉"];
  const lines = ["🏆 <b>Haftaning eng yaxshi 3 ishtirokchisi</b>", ""];
  rows.forEach((r, i) =>
    lines.push(`${medals[i]} <b>${esc(r.name)}</b> - ${r.ok} ta to'g'ri javob (${r.total} ta savoldan)`)
  );
  lines.push("", "Barakalla! Alloh ilmingizni ziyoda qilsin 🤲");
  await tg("sendMessage", { chat_id: chatId, text: lines.join("\n"), parse_mode: "HTML" });
}

async function onSettings(cq: Any) {
  const msg = cq.message;
  if (!msg) return await tg("answerCallbackQuery", { callback_query_id: cq.id });
  const chatId = msg.chat.id;
  if (!(await isAdminIn(msg.chat, cq.from.id))) {
    return await tg("answerCallbackQuery", {
      callback_query_id: cq.id, text: "Sozlamalarni faqat guruh adminlari o'zgartira oladi.", show_alert: true,
    });
  }
  const [, action, arg] = String(cq.data).split(":");
  let st = await rpc("quiz_get_settings", { p_chat: chatId });
  let view = "m";
  let note = "";
  const save = (ch: { times?: string[]; days?: number[]; tz?: string; active?: boolean }) =>
    rpc("quiz_update_settings", {
      p_chat: chatId, p_times: ch.times ?? null, p_days: ch.days ?? null,
      p_tz: ch.tz ?? null, p_active: ch.active ?? null,
    });

  if (action === "m" || action === "t" || (action === "d" && !arg)) {
    view = action;
  } else if (action === "n") {
    st = await save({ times: PRESETS[Number(arg)] });
    view = "t";
    note = `Kuniga ${arg} ta savol`;
  } else if (action === "h") {
    const h = `${arg}:00`;
    const times: string[] = st.times.includes(h) ? st.times.filter((t: string) => t !== h) : [...st.times, h];
    view = "t";
    if (!times.length) note = "Kamida bitta vaqt qolishi kerak";
    else st = await save({ times });
  } else if (action === "d") {
    view = "d";
    if (arg === "all") st = await save({ days: [1, 2, 3, 4, 5, 6, 7] });
    else {
      const d = Number(arg);
      const days: number[] = st.days.includes(d) ? st.days.filter((x: number) => x !== d) : [...st.days, d];
      if (!days.length) note = "Kamida bitta kun qolishi kerak";
      else st = await save({ days });
    }
  }
  if (action === "tz") st = await save({ tz: st.tz === "Asia/Tashkent" ? "Europe/Moscow" : "Asia/Tashkent" });
  if (action === "on" || action === "off") st = await save({ active: action === "on" });
  if (action === "x") {
    await tg("answerCallbackQuery", { callback_query_id: cq.id });
    await tg("deleteMessage", { chat_id: chatId, message_id: msg.message_id });
    return;
  }
  if (action === "top") {
    await sendWeekTop(chatId);
    note = "Top-3 guruhga yuborildi";
  }
  if (action === "q") {
    await sendQuestion(chatId);
    note = "Savol yuborildi";
  }

  await tg("answerCallbackQuery", { callback_query_id: cq.id, text: note || undefined });
  const v = settingsView(view, st);
  await tg("editMessageText", {
    chat_id: chatId, message_id: msg.message_id, text: v.text, parse_mode: "HTML", reply_markup: v.kb,
  });
}

// Brauzerda funksiya manzilini ochsangiz, nima ishlamayotganini ko'rsatadi (maxfiy narsalarni ko'rsatmaydi)
async function diagnose(): Promise<Response> {
  const out: Record<string, unknown> = {
    BOT_TOKEN: BOT_TOKEN ? "bor" : "YO'Q - Secrets ga BOT_TOKEN qo'shing",
    WEBHOOK_SECRET: WEBHOOK_SECRET ? "bor" : "YO'Q - Secrets ga WEBHOOK_SECRET qo'shing",
    baza_kaliti: SERVICE_KEY ? (SERVICE_KEY.startsWith("sb_") ? "sb_secret" : "service_role") : "YO'Q",
  };
  try {
    const chats = await rpc("quiz_active_chats", {});
    out.baza = `ishlayapti, faol guruhlar: ${chats.length}`;
    try {
      await rpc("quiz_get_settings", { p_chat: 0 });
      out.sozlamalar = "yangi setup.sql o'rnatilgan";
    } catch (_) {
      out.sozlamalar = "YO'Q - yangi setup.sql ni SQL Editor da Run qiling";
    }
  } catch (e) {
    out.baza = `XATO: ${String(e).slice(0, 300)}`;
  }
  if (BOT_TOKEN) {
    const me = await fetch(`https://api.telegram.org/bot${BOT_TOKEN}/getMe`).then((r) => r.json()).catch((e) => ({ ok: false, description: String(e) }));
    out.bot = me.ok ? `@${me.result.username}` : `XATO: ${me.description} (token noto'g'ri bo'lishi mumkin)`;
    const wh = await fetch(`https://api.telegram.org/bot${BOT_TOKEN}/getWebhookInfo`).then((r) => r.json()).catch(() => null);
    if (wh?.ok) {
      out.webhook_url = wh.result.url || "YO'Q - setWebhook havolasini oching";
      out.kutayotgan_xabarlar = wh.result.pending_update_count;
      if (wh.result.last_error_message) {
        out.oxirgi_xato = wh.result.last_error_message;
        out.oxirgi_xato_vaqti = new Date(wh.result.last_error_date * 1000).toISOString();
      }
    }
  }
  return new Response(JSON.stringify(out, null, 2), {
    headers: { "Content-Type": "application/json; charset=utf-8" },
  });
}

// --------------------------------------------------------------------- entry
export async function handle(req: Request): Promise<Response> {
  if (req.method !== "POST") return await diagnose();
  if (!WEBHOOK_SECRET || req.headers.get("x-telegram-bot-api-secret-token") !== WEBHOOK_SECRET) {
    return new Response("forbidden", { status: 401 });
  }
  const update = await req.json().catch(() => ({}));
  try {
    if (update.cron) {
      const n = await postToDueChats();
      return new Response(`savol yuborildi: ${n} ta guruh`);
    }
    // Bot ishlamay turgan paytdagi eski buyruqlarni (10 daqiqadan eski) bajarmaymiz
    const msgDate = update.message?.date;
    if (msgDate && Date.now() / 1000 - msgDate > 600) return new Response("ok (eski xabar)");
    if (update.callback_query) await onAnswer(update.callback_query);
    else if (update.message?.text?.startsWith("/")) await onCommand(update.message);
  } catch (e) {
    console.log("Xato:", e);
  }
  // Telegram'ga doim 200 qaytaramiz, aks holda u bir xil xabarni qayta-qayta yuboradi
  return new Response("ok");
}

Deno.serve(handle);
