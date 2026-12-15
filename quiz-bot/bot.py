"""Diniy savol-javob boti (Telegram guruhlar uchun).

Bot guruhga savol yuboradi, a'zolar tugmalardan to'g'ri javobni tanlaydi,
bot har kimga alohida "to'g'ri / noto'g'ri" deb javob beradi va ball yig'adi.

Sozlamalar (environment variables):
  BOT_TOKEN    - BotFather bergan token (majburiy)
  POST_TIMES   - savol yuboriladigan vaqtlar, masalan "09:00,13:00,18:00,21:00"
  TZ_NAME      - vaqt mintaqasi, masalan "Europe/Moscow" yoki "Asia/Tashkent"
  CHAT_ID      - (ixtiyoriy) avtomatik savol yuboriladigan guruh ID si
  ADMIN_IDS    - (ixtiyoriy) guruh adminlaridan tashqari buyruq bera oladigan user ID lar, vergul bilan
  DB_PATH      - SQLite fayl yo'li (Docker ichida /data/quiz.db)
  QUESTIONS_PATH - savollar fayli (standart: bot.py yonidagi questions.json)
"""

from __future__ import annotations

import html
import json
import logging
import os
import random
import sqlite3
from datetime import datetime, time
from pathlib import Path
from zoneinfo import ZoneInfo

from telegram import (
    BotCommand,
    InlineKeyboardButton,
    InlineKeyboardMarkup,
    Update,
)
from telegram.constants import ChatMemberStatus, ChatType, ParseMode
from telegram.error import BadRequest, TelegramError
from telegram.ext import (
    Application,
    CallbackQueryHandler,
    CommandHandler,
    ContextTypes,
)

logging.basicConfig(
    format="%(asctime)s %(levelname)s %(name)s: %(message)s", level=logging.INFO
)
logging.getLogger("httpx").setLevel(logging.WARNING)
log = logging.getLogger("quiz-bot")

BASE_DIR = Path(__file__).resolve().parent
BOT_TOKEN = os.environ.get("BOT_TOKEN", "").strip()
POST_TIMES = os.environ.get("POST_TIMES", "09:00,13:00,18:00,21:00")
TZ = ZoneInfo(os.environ.get("TZ_NAME", "Europe/Moscow"))
CHAT_ID = os.environ.get("CHAT_ID", "").strip()
ADMIN_IDS = {
    int(x) for x in os.environ.get("ADMIN_IDS", "").replace(" ", "").split(",") if x
}
DB_PATH = os.environ.get("DB_PATH", str(BASE_DIR / "quiz.db"))
QUESTIONS_PATH = os.environ.get("QUESTIONS_PATH", str(BASE_DIR / "questions.json"))

LETTERS = ["A", "B", "C", "D", "E", "F"]


# ---------------------------------------------------------------- savollar --

def load_questions() -> list[dict]:
    with open(QUESTIONS_PATH, encoding="utf-8") as f:
        data = json.load(f)
    questions = []
    for i, q in enumerate(data):
        variants = q.get("variantlar") or []
        correct = q.get("togri", 0)
        if not q.get("savol") or len(variants) < 2 or not 0 <= correct < len(variants):
            log.warning("Savol #%d noto'g'ri yozilgan, o'tkazib yuborildi", i + 1)
            continue
        if len(variants) > len(LETTERS):
            log.warning("Savol #%d da variant ko'p (max %d)", i + 1, len(LETTERS))
            continue
        questions.append(
            {
                "savol": q["savol"],
                "variantlar": variants,
                "togri": correct,
                "izoh": q.get("izoh", ""),
                "mavzu": q.get("mavzu", ""),
            }
        )
    if not questions:
        raise SystemExit("questions.json da birorta ham to'g'ri savol yo'q")
    log.info("%d ta savol yuklandi", len(questions))
    return questions


QUESTIONS = load_questions()


# ---------------------------------------------------------------- database --

def db() -> sqlite3.Connection:
    conn = sqlite3.connect(DB_PATH)
    conn.row_factory = sqlite3.Row
    return conn


def init_db() -> None:
    Path(DB_PATH).parent.mkdir(parents=True, exist_ok=True)
    with db() as conn:
        conn.executescript(
            """
            CREATE TABLE IF NOT EXISTS chats (
                chat_id   INTEGER PRIMARY KEY,
                title     TEXT,
                active    INTEGER NOT NULL DEFAULT 1,
                queue     TEXT NOT NULL DEFAULT '[]'
            );
            CREATE TABLE IF NOT EXISTS posts (
                id          INTEGER PRIMARY KEY AUTOINCREMENT,
                chat_id     INTEGER NOT NULL,
                message_id  INTEGER,
                q_index     INTEGER NOT NULL,
                question    TEXT NOT NULL,   -- savol nusxasi (JSON), fayl o'zgarsa ham eski savol buzilmaydi
                order_json  TEXT NOT NULL,   -- variantlar tartibi
                correct_pos INTEGER NOT NULL,
                closed      INTEGER NOT NULL DEFAULT 0,
                posted_at   TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS answers (
                post_id  INTEGER NOT NULL,
                user_id  INTEGER NOT NULL,
                chosen   INTEGER NOT NULL,
                correct  INTEGER NOT NULL,
                PRIMARY KEY (post_id, user_id)
            );
            CREATE TABLE IF NOT EXISTS users (
                chat_id  INTEGER NOT NULL,
                user_id  INTEGER NOT NULL,
                name     TEXT NOT NULL,
                PRIMARY KEY (chat_id, user_id)
            );
            """
        )


def set_chat_active(chat_id: int, title: str | None, active: bool) -> None:
    with db() as conn:
        conn.execute(
            """INSERT INTO chats (chat_id, title, active) VALUES (?, ?, ?)
               ON CONFLICT(chat_id) DO UPDATE SET active = excluded.active,
               title = COALESCE(excluded.title, chats.title)""",
            (chat_id, title, int(active)),
        )


def next_question_index(chat_id: int) -> int:
    """Savollar aralash tartibda, takrorlanmasdan beriladi; tugasa qaytadan."""
    with db() as conn:
        row = conn.execute("SELECT queue FROM chats WHERE chat_id = ?", (chat_id,)).fetchone()
        queue = json.loads(row["queue"]) if row else []
        queue = [i for i in queue if i < len(QUESTIONS)]
        if not queue:
            queue = list(range(len(QUESTIONS)))
            random.shuffle(queue)
        idx = queue.pop(0)
        conn.execute(
            """INSERT INTO chats (chat_id, queue) VALUES (?, ?)
               ON CONFLICT(chat_id) DO UPDATE SET queue = excluded.queue""",
            (chat_id, json.dumps(queue)),
        )
    return idx


def score_of(conn: sqlite3.Connection, chat_id: int, user_id: int) -> tuple[int, int]:
    row = conn.execute(
        """SELECT COALESCE(SUM(a.correct), 0) AS ok, COUNT(*) AS total
           FROM answers a JOIN posts p ON p.id = a.post_id
           WHERE p.chat_id = ? AND a.user_id = ?""",
        (chat_id, user_id),
    ).fetchone()
    return row["ok"], row["total"]


# ------------------------------------------------------------------ helpers --

def display_name(user) -> str:
    name = user.full_name or user.username or str(user.id)
    return name[:40]


async def is_admin(update: Update, context: ContextTypes.DEFAULT_TYPE) -> bool:
    user = update.effective_user
    chat = update.effective_chat
    if user is None or chat is None:
        return False
    if user.id in ADMIN_IDS or chat.type == ChatType.PRIVATE:
        return True
    try:
        member = await context.bot.get_chat_member(chat.id, user.id)
    except TelegramError:
        return False
    return member.status in (ChatMemberStatus.ADMINISTRATOR, ChatMemberStatus.OWNER)


def render_question(post: sqlite3.Row, answered: int, correct_count: int) -> str:
    q = json.loads(post["question"])
    order = json.loads(post["order_json"])
    title = f"🕌 <b>Savol #{post['id']}</b>"
    if q.get("mavzu"):
        title += f" · {html.escape(q['mavzu'], quote=False)}"
    lines = [title, "", f"<b>{html.escape(q['savol'], quote=False)}</b>", ""]
    for pos, vi in enumerate(order):
        lines.append(f"{LETTERS[pos]}) {html.escape(q['variantlar'][vi], quote=False)}")
    lines.append("")
    if post["closed"]:
        right = order[post["correct_pos"]]
        lines.append(
            f"✅ To'g'ri javob: <b>{LETTERS[post['correct_pos']]}) "
            f"{html.escape(q['variantlar'][right], quote=False)}</b>"
        )
        if q.get("izoh"):
            lines.append(f"ℹ️ {html.escape(q['izoh'], quote=False)}")
        lines.append(f"👥 Javob berdi: {answered}, to'g'ri topdi: {correct_count}")
    else:
        lines.append("👇 To'g'ri javobni tanlang")
        lines.append(f"👥 Javob berdi: {answered}")
    return "\n".join(lines)


def keyboard(post_id: int, n: int) -> InlineKeyboardMarkup:
    buttons = [
        InlineKeyboardButton(LETTERS[i], callback_data=f"a:{post_id}:{i}") for i in range(n)
    ]
    rows = [buttons[i : i + 2] for i in range(0, n, 2)] if n > 3 else [buttons]
    return InlineKeyboardMarkup(rows)


def post_stats(conn: sqlite3.Connection, post_id: int) -> tuple[int, int]:
    row = conn.execute(
        "SELECT COUNT(*) AS n, COALESCE(SUM(correct), 0) AS ok FROM answers WHERE post_id = ?",
        (post_id,),
    ).fetchone()
    return row["n"], row["ok"]


# --------------------------------------------------------------- core logic --

async def close_open_posts(bot, chat_id: int) -> None:
    with db() as conn:
        posts = conn.execute(
            "SELECT * FROM posts WHERE chat_id = ? AND closed = 0 AND message_id IS NOT NULL",
            (chat_id,),
        ).fetchall()
        conn.execute("UPDATE posts SET closed = 1 WHERE chat_id = ? AND closed = 0", (chat_id,))
    for p in posts:
        with db() as conn:
            p = conn.execute("SELECT * FROM posts WHERE id = ?", (p["id"],)).fetchone()
            n, ok = post_stats(conn, p["id"])
        try:
            await bot.edit_message_text(
                chat_id=chat_id,
                message_id=p["message_id"],
                text=render_question(p, n, ok),
                parse_mode=ParseMode.HTML,
                reply_markup=None,
            )
        except TelegramError as e:
            log.info("Eski savolni yopib bo'lmadi (%s): %s", p["id"], e)


async def send_question(bot, chat_id: int) -> None:
    await close_open_posts(bot, chat_id)
    idx = next_question_index(chat_id)
    q = QUESTIONS[idx]
    order = list(range(len(q["variantlar"])))
    random.shuffle(order)
    correct_pos = order.index(q["togri"])
    with db() as conn:
        cur = conn.execute(
            """INSERT INTO posts (chat_id, q_index, question, order_json, correct_pos, posted_at)
               VALUES (?, ?, ?, ?, ?, ?)""",
            (
                chat_id,
                idx,
                json.dumps(q, ensure_ascii=False),
                json.dumps(order),
                correct_pos,
                datetime.now(TZ).isoformat(timespec="seconds"),
            ),
        )
        post_id = cur.lastrowid
        post = conn.execute("SELECT * FROM posts WHERE id = ?", (post_id,)).fetchone()
    msg = await bot.send_message(
        chat_id=chat_id,
        text=render_question(post, 0, 0),
        parse_mode=ParseMode.HTML,
        reply_markup=keyboard(post_id, len(order)),
    )
    with db() as conn:
        conn.execute("UPDATE posts SET message_id = ? WHERE id = ?", (msg.message_id, post_id))


async def scheduled_post(context: ContextTypes.DEFAULT_TYPE) -> None:
    with db() as conn:
        chats = [r["chat_id"] for r in conn.execute("SELECT chat_id FROM chats WHERE active = 1")]
    for chat_id in chats:
        try:
            await send_question(context.bot, chat_id)
        except TelegramError as e:
            log.warning("Guruhga (%s) savol yuborilmadi: %s", chat_id, e)


async def refresh_counter(context: ContextTypes.DEFAULT_TYPE) -> None:
    post_id = context.job.data
    context.bot_data.setdefault("pending", set()).discard(post_id)
    with db() as conn:
        p = conn.execute("SELECT * FROM posts WHERE id = ?", (post_id,)).fetchone()
        if p is None or p["closed"]:
            return
        n, ok = post_stats(conn, post_id)
    try:
        await context.bot.edit_message_text(
            chat_id=p["chat_id"],
            message_id=p["message_id"],
            text=render_question(p, n, ok),
            parse_mode=ParseMode.HTML,
            reply_markup=keyboard(post_id, len(json.loads(p["order_json"]))),
        )
    except BadRequest as e:
        if "not modified" not in str(e).lower():
            log.info("Hisoblagichni yangilab bo'lmadi: %s", e)
    except TelegramError as e:
        log.info("Hisoblagichni yangilab bo'lmadi: %s", e)


# ----------------------------------------------------------------- handlers --

HELP = (
    "🕌 <b>Diniy savol-javob boti</b>\n\n"
    "Bot guruhga savol yuboradi. Tugmalardan to'g'ri javobni tanlang: "
    "natija faqat sizga ko'rinadi, to'g'ri javob uchun +1 ball.\n\n"
    "<b>Hamma uchun:</b>\n"
    "/reyting - eng ko'p ball to'plaganlar\n"
    "/ballim - mening ballim\n\n"
    "<b>Guruh adminlari uchun:</b>\n"
    "/yoqish - shu guruhga avtomatik savol yuborishni yoqish\n"
    "/ochirish - avtomatik savollarni to'xtatish\n"
    "/savol - hozir bitta savol yuborish\n"
    "/chatid - guruh ID sini ko'rsatish\n\n"
    "Avtomatik savol vaqtlari: {times} ({tz})"
)


async def cmd_start(update: Update, context: ContextTypes.DEFAULT_TYPE) -> None:
    await update.effective_message.reply_text(
        HELP.format(times=POST_TIMES, tz=TZ.key), parse_mode=ParseMode.HTML
    )


async def cmd_enable(update: Update, context: ContextTypes.DEFAULT_TYPE) -> None:
    if not await is_admin(update, context):
        await update.effective_message.reply_text("Bu buyruq faqat guruh adminlari uchun.")
        return
    chat = update.effective_chat
    set_chat_active(chat.id, chat.title, True)
    await update.effective_message.reply_text(
        f"✅ Avtomatik savollar yoqildi. Har kuni: {POST_TIMES} ({TZ.key})."
    )


async def cmd_disable(update: Update, context: ContextTypes.DEFAULT_TYPE) -> None:
    if not await is_admin(update, context):
        await update.effective_message.reply_text("Bu buyruq faqat guruh adminlari uchun.")
        return
    chat = update.effective_chat
    set_chat_active(chat.id, chat.title, False)
    await update.effective_message.reply_text("⏸ Avtomatik savollar to'xtatildi.")


async def cmd_question(update: Update, context: ContextTypes.DEFAULT_TYPE) -> None:
    if not await is_admin(update, context):
        await update.effective_message.reply_text("Bu buyruq faqat guruh adminlari uchun.")
        return
    await send_question(context.bot, update.effective_chat.id)


async def cmd_chatid(update: Update, context: ContextTypes.DEFAULT_TYPE) -> None:
    await update.effective_message.reply_text(f"Chat ID: <code>{update.effective_chat.id}</code>",
                                              parse_mode=ParseMode.HTML)


async def cmd_top(update: Update, context: ContextTypes.DEFAULT_TYPE) -> None:
    chat_id = update.effective_chat.id
    with db() as conn:
        rows = conn.execute(
            """SELECT a.user_id, COALESCE(u.name, a.user_id) AS name,
                      SUM(a.correct) AS ok, COUNT(*) AS total
               FROM answers a
               JOIN posts p ON p.id = a.post_id
               LEFT JOIN users u ON u.chat_id = p.chat_id AND u.user_id = a.user_id
               WHERE p.chat_id = ?
               GROUP BY a.user_id
               ORDER BY ok DESC, total ASC
               LIMIT 10""",
            (chat_id,),
        ).fetchall()
    if not rows:
        await update.effective_message.reply_text("Hali hech kim javob bermadi.")
        return
    medals = ["🥇", "🥈", "🥉"]
    lines = ["🏆 <b>Reyting (top 10)</b>", ""]
    for i, r in enumerate(rows):
        mark = medals[i] if i < 3 else f"{i + 1}."
        lines.append(f"{mark} {html.escape(str(r['name']), quote=False)} - {r['ok']} ball ({r['total']} ta javob)")
    await update.effective_message.reply_text("\n".join(lines), parse_mode=ParseMode.HTML)


async def cmd_my(update: Update, context: ContextTypes.DEFAULT_TYPE) -> None:
    with db() as conn:
        ok, total = score_of(conn, update.effective_chat.id, update.effective_user.id)
    await update.effective_message.reply_text(
        f"{html.escape(display_name(update.effective_user), quote=False)}: {ok} ball "
        f"({total} ta savoldan {ok} tasi to'g'ri)",
        parse_mode=ParseMode.HTML,
    )


async def on_answer(update: Update, context: ContextTypes.DEFAULT_TYPE) -> None:
    query = update.callback_query
    try:
        _, post_id_s, pos_s = query.data.split(":")
        post_id, pos = int(post_id_s), int(pos_s)
    except ValueError:
        await query.answer()
        return
    user = query.from_user

    with db() as conn:
        post = conn.execute("SELECT * FROM posts WHERE id = ?", (post_id,)).fetchone()
        if post is None:
            await query.answer("Savol topilmadi.", show_alert=True)
            return
        if post["closed"]:
            await query.answer("Bu savol yopilgan. Keyingi savolni kuting!", show_alert=True)
            return
        prev = conn.execute(
            "SELECT chosen, correct FROM answers WHERE post_id = ? AND user_id = ?",
            (post_id, user.id),
        ).fetchone()
        if prev is not None:
            await query.answer(
                f"Siz allaqachon {LETTERS[prev['chosen']]} javobini tanlagansiz.", show_alert=True
            )
            return
        correct = int(pos == post["correct_pos"])
        conn.execute(
            "INSERT INTO answers (post_id, user_id, chosen, correct) VALUES (?, ?, ?, ?)",
            (post_id, user.id, pos, correct),
        )
        conn.execute(
            """INSERT INTO users (chat_id, user_id, name) VALUES (?, ?, ?)
               ON CONFLICT(chat_id, user_id) DO UPDATE SET name = excluded.name""",
            (post["chat_id"], user.id, display_name(user)),
        )
        ok, _ = score_of(conn, post["chat_id"], user.id)

    q = json.loads(post["question"])
    if correct:
        text = f"✅ To'g'ri! +1 ball\nJami ballingiz: {ok}"
    else:
        right = json.loads(post["order_json"])[post["correct_pos"]]
        text = f"❌ Noto'g'ri.\nTo'g'ri javob: {LETTERS[post['correct_pos']]}) {q['variantlar'][right]}"
        if q.get("izoh"):
            text += f"\n\n{q['izoh']}"
    if len(text) > 200:  # Telegram alert chegarasi
        text = text[:197] + "..."
    await query.answer(text, show_alert=True)

    # "Javob berdi: N" ni har bosishda emas, 3 soniyada bir marta yangilaymiz
    pending = context.bot_data.setdefault("pending", set())
    if post_id not in pending:
        pending.add(post_id)
        context.job_queue.run_once(refresh_counter, 3, data=post_id)


# --------------------------------------------------------------------- main --

def parse_times(value: str) -> list[time]:
    times = []
    for part in value.split(","):
        part = part.strip()
        if not part:
            continue
        h, m = part.split(":")
        times.append(time(int(h), int(m), tzinfo=TZ))
    return times


async def post_init(app: Application) -> None:
    await app.bot.set_my_commands(
        [
            BotCommand("savol", "Hozir savol yuborish (admin)"),
            BotCommand("reyting", "Eng ko'p ball to'plaganlar"),
            BotCommand("ballim", "Mening ballim"),
            BotCommand("yoqish", "Avtomatik savollarni yoqish (admin)"),
            BotCommand("ochirish", "Avtomatik savollarni to'xtatish (admin)"),
            BotCommand("yordam", "Bot haqida"),
        ]
    )


def main() -> None:
    if not BOT_TOKEN:
        raise SystemExit("BOT_TOKEN environment variable berilmagan")
    init_db()
    if CHAT_ID:
        set_chat_active(int(CHAT_ID), None, True)

    app = Application.builder().token(BOT_TOKEN).post_init(post_init).build()
    app.add_handler(CommandHandler(["start", "yordam", "help"], cmd_start))
    app.add_handler(CommandHandler("yoqish", cmd_enable))
    app.add_handler(CommandHandler("ochirish", cmd_disable))
    app.add_handler(CommandHandler("savol", cmd_question))
    app.add_handler(CommandHandler("reyting", cmd_top))
    app.add_handler(CommandHandler("ballim", cmd_my))
    app.add_handler(CommandHandler("chatid", cmd_chatid))
    app.add_handler(CallbackQueryHandler(on_answer, pattern=r"^a:\d+:\d+$"))

    for t in parse_times(POST_TIMES):
        app.job_queue.run_daily(scheduled_post, t)
    log.info("Bot ishga tushdi. Savol vaqtlari: %s (%s)", POST_TIMES, TZ.key)
    app.run_polling(allowed_updates=Update.ALL_TYPES)


if __name__ == "__main__":
    main()
