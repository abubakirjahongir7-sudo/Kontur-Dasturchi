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
const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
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
    headers: {
      "Content-Type": "application/json",
      apikey: SERVICE_KEY,
      Authorization: `Bearer ${SERVICE_KEY}`,
    },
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

async function postToAllChats() {
  const chats: number[] = await rpc("quiz_active_chats", {});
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
  if (msg.chat.type === "private" || ADMIN_IDS.includes(msg.from.id)) return true;
  const r = await tg("getChatMember", { chat_id: msg.chat.id, user_id: msg.from.id });
  return r.ok && ["administrator", "creator"].includes(r.result.status);
}

const HELP =
  "🕌 <b>Diniy savol-javob boti</b>\n\n" +
  "Bot guruhga savol yuboradi. Tugmalardan to'g'ri javobni tanlang: " +
  "natija faqat sizga ko'rinadi, to'g'ri javob uchun +1 ball.\n\n" +
  "<b>Hamma uchun:</b>\n/reyting - eng ko'p ball to'plaganlar\n/ballim - mening ballim\n\n" +
  "<b>Guruh adminlari uchun:</b>\n" +
  "/yoqish - shu guruhga avtomatik savol yuborishni yoqish\n" +
  "/ochirish - avtomatik savollarni to'xtatish\n" +
  "/savol - hozir bitta savol yuborish";

async function onCommand(msg: Any) {
  const cmd = String(msg.text).split(/\s+/)[0].split("@")[0].toLowerCase();
  const chatId = msg.chat.id;
  const reply = (text: string) =>
    tg("sendMessage", { chat_id: chatId, text, parse_mode: "HTML" });
  const adminOnly = ["/yoqish", "/ochirish", "/savol"];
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
    case "/chatid":
      await reply(`Chat ID: <code>${chatId}</code>`);
      break;
  }
}

async function onAnswer(cq: Any) {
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

// --------------------------------------------------------------------- entry
export async function handle(req: Request): Promise<Response> {
  if (req.method !== "POST") return new Response("quiz-bot ishlayapti", { status: 200 });
  if (!WEBHOOK_SECRET || req.headers.get("x-telegram-bot-api-secret-token") !== WEBHOOK_SECRET) {
    return new Response("forbidden", { status: 401 });
  }
  const update = await req.json().catch(() => ({}));
  try {
    if (update.cron) {
      const n = await postToAllChats();
      return new Response(`savol yuborildi: ${n} ta guruh`);
    }
    if (update.callback_query) await onAnswer(update.callback_query);
    else if (update.message?.text?.startsWith("/")) await onCommand(update.message);
  } catch (e) {
    console.log("Xato:", e);
  }
  // Telegram'ga doim 200 qaytaramiz, aks holda u bir xil xabarni qayta-qayta yuboradi
  return new Response("ok");
}

Deno.serve(handle);
