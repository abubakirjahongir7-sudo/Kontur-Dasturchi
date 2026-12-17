# Botni Supabase'ga qo'yish (bepul, karta so'ramaydi)

Bu variantda server kerak emas:
- **Edge Function** Telegram'dan kelgan xabarlarni qabul qiladi (webhook),
- **Postgres bazasi** savollar, javoblar va ballarni saqlaydi,
- **pg_cron** har kuni belgilangan vaqtda savol yuboradi.

Hamma ish brauzerda, Supabase saytida qilinadi.

Fayllar:
- [`setup.sql`](setup.sql) — jadvallar, funksiyalar va 63 ta savol (bitta fayl)
- [`functions/quiz-bot/index.ts`](functions/quiz-bot/index.ts) — bot kodi
- [`cron.sql`](cron.sql) — avtomatik savollar jadvali

## 1. Loyiha ochish
1. https://supabase.com ga kiring → **Start your project** → **Continue with GitHub**.
2. **New project**: nomi `quiz-bot`, Database Password ni o'ylab toping (saqlab qo'ying), Region: **Central EU (Frankfurt)**. Plan: **Free**.
3. **Create new project** bosing, 1-2 daqiqa kuting.

## 2. Bazani tayyorlash
1. Chap menyuda **SQL Editor** → **New query**.
2. [`setup.sql`](setup.sql) faylini GitHub'da oching → **Raw** → hammasini nusxa oling (Ctrl+A, Ctrl+C).
3. SQL Editor'ga qo'ying (Ctrl+V) → **Run**. Pastda `Success` chiqishi kerak.

## 3. Bot kodini joylash
1. Chap menyuda **Edge Functions** → **Deploy a new function** → **Via Editor**.
2. Function name: `quiz-bot` (aynan shunday).
3. Editor'dagi hamma narsani o'chirib, [`index.ts`](functions/quiz-bot/index.ts) faylining **Raw** matnini qo'ying → **Deploy function**.
4. Funksiya sahifasida **Details** (yoki Settings) bo'limida **Verify JWT** (Enforce JWT verification) ni **o'chiring** → **Save**.
   Telegram JWT yubormaydi, shuning uchun bu o'chiq bo'lishi shart. Uning o'rniga bot o'zining maxfiy so'zi bilan himoyalangan.

## 4. Token va maxfiy so'z
1. **Edge Functions** → **Secrets** (yoki Project Settings → Edge Functions → Secrets).
2. Ikkita secret qo'shing:
   - `BOT_TOKEN` = BotFather bergan token
   - `WEBHOOK_SECRET` = o'zingiz o'ylab topgan so'z, faqat lotin harflari va raqamlar, masalan `Savol2026maxfiy`
3. **Save**.

## 5. Telegram'ni botga ulash (webhook)
Loyiha ID sini oling: **Project Settings → General → Project ID** (masalan `abcdxyzqwerty`).

Brauzerning manzil qatoriga quyidagini yozing (3 joyni almashtirib) va Enter bosing:

```
https://api.telegram.org/botTOKEN/setWebhook?url=https://LOYIHA_ID.supabase.co/functions/v1/quiz-bot&secret_token=MAXFIY_SOZ
```

Ekranda `"Webhook was set"` chiqsa, tayyor. Tekshirish uchun: `https://api.telegram.org/botTOKEN/getWebhookInfo`

## 6. Avtomatik savollar
1. **SQL Editor** → **New query**.
2. [`cron.sql`](cron.sql) matnini qo'ying, ichidagi `LOYIHA_ID` va `MAXFIY_SOZ` ni almashtiring → **Run**.

Cron har 5 daqiqada botni uyg'otadi, bot esa guruh sozlamalariga qarab savol yuboradi.
Standart: har kuni Moskva vaqti bilan 09:00, 13:00, 18:00, 21:00. Buni guruhda `/sozlamalar` bilan o'zgartirasiz.

## 7. Guruhga ulash
1. Botni guruhga qo'shing.
2. Guruhda admin sifatida `/yoqish` yozing.
3. Sinash uchun `/savol` yozing.

## Sozlamalar tugmalari (`/sozlamalar`)
Guruhda admin `/sozlamalar` yozsa, tugmali menyu chiqadi:
- **🕐 Soni va vaqti** — kuniga nechta savol (1–6) yoki qaysi soatlarda (06:00–23:00) chiqishini belgilash
- **📅 Kunlar** — haftaning qaysi kunlari savol chiqishi
- **🌍 Vaqt** — Moskva yoki Toshkent vaqti
- **⏸ / ▶️** — avtomatik savollarni to'xtatish yoki yoqish
- **❓ Hozir savol yuborish**
- **🏆 Haftalik top-3 ni guruhga yuborish** — oxirgi 7 kunda eng ko'p to'g'ri javob bergan 3 kishi (buni `/hafta` buyrug'i ham qiladi)

Tugmalarni faqat guruh adminlari bosa oladi.

## Yangilash (eski versiyadan)
1. SQL Editor'da yangi `setup.sql` ni to'liq Run qiling (eski ma'lumotlar o'chmaydi).
2. Edge Function `quiz-bot` kodini yangi `index.ts` bilan almashtirib, Deploy qiling.
3. SQL Editor'da yangi `cron.sql` ni Run qiling (har 5 daqiqa).

## Savollarni o'zgartirish
**Table Editor → questions** jadvalida:
- yangi qator qo'shib yangi savol yozing (`variantlar` — `{"1-variant","2-variant","3-variant"}` ko'rinishida, `togri` — to'g'ri variant raqami, 0 dan boshlanadi),
- `faol` ni `false` qilsangiz, savol boshqa berilmaydi.

## Bilish kerak
- Supabase bepul loyihasi 7 kun davomida umuman ishlatilmasa, uxlatib qo'yiladi. Bot har kuni savol yuborib, a'zolar javob berib tursa, loyiha ishlatilayotgan bo'ladi. Agar uxlab qolsa, Supabase sahifasida **Restore** tugmasi bilan qayta yoqiladi.
- Botning eski versiyasi (Railway yoki boshqa serverda) ishlab tursa, uni o'chiring: webhook va eski bot bir vaqtda ishlay olmaydi.
