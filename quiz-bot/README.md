# Diniy savol-javob boti

Telegram guruhga diniy savollar yuboradigan bot. A'zolar tugmadan (A, B, C, D) to'g'ri javobni tanlaydi,
bot faqat o'sha odamga "✅ To'g'ri" yoki "❌ Noto'g'ri" deb ko'rsatadi va ball yozib boradi.

- Savollar har kuni belgilangan vaqtlarda avtomatik yuboriladi (standart: 09:00, 13:00, 18:00, 21:00, Moskva vaqti).
- Har kim bitta savolga faqat bir marta javob bera oladi.
- Variantlar har safar aralashtiriladi, savollar takrorlanmasdan navbat bilan beriladi.
- Yangi savol chiqqanda oldingisi yopiladi va to'g'ri javob, izoh, nechta odam topgani ko'rsatiladi.
- Ballar SQLite bazada saqlanadi (`/data/quiz.db`).

> 💡 **Bepul, kartasiz variant:** botni Supabase'ga qo'yish yo'riqnomasi [supabase/README.md](supabase/README.md) da.

## Buyruqlar

| Buyruq | Kim uchun | Nima qiladi |
|---|---|---|
| `/reyting` | hamma | Top 10 reyting |
| `/ballim` | hamma | O'z balingiz |
| `/yoqish` | guruh admini | Shu guruhga avtomatik savollarni yoqish |
| `/ochirish` | guruh admini | Avtomatik savollarni to'xtatish |
| `/savol` | guruh admini | Hozir bitta savol yuborish |
| `/chatid` | hamma | Guruh ID sini ko'rsatish |
| `/yordam` | hamma | Bot haqida |

## Savollarni o'zgartirish

Savollar `questions.json` faylida. Har bir savol:

```json
{
  "mavzu": "Namoz",
  "savol": "Bomdod namozining farzi necha rakat?",
  "variantlar": ["2", "3", "4", "1"],
  "togri": 0,
  "izoh": "Ixtiyoriy qisqa izoh"
}
```

- `togri` — to'g'ri variantning tartib raqami, **0 dan boshlanadi** (birinchi variant = 0).
  Hozirgi savollarda to'g'ri javob doim birinchi yozilgan, bot uni guruhda o'zi aralashtiradi.
- 2 tadan 6 tagacha variant bo'lishi mumkin.
- Faylni GitHub da o'zgartirib, Dokploy da **Deploy** bossangiz yangi savollar kuchga kiradi. Ballar saqlanib qoladi.

> ⚠️ Savollar va javoblarni ustoz yoki imom bilan bir tekshirib chiqing: ular umumiy manbalar asosida
> (Hanafiy mazhabi bo'yicha) tayyorlangan.

## Sozlamalar (Environment)

| O'zgaruvchi | Majburiy | Misol | Izoh |
|---|---|---|---|
| `BOT_TOKEN` | ha | `123456:ABC...` | BotFather bergan token. Hech kimga yubormang, chatga ham yozmang |
| `POST_TIMES` | yo'q | `09:00,13:00,18:00,21:00` | Avtomatik savol vaqtlari |
| `TZ_NAME` | yo'q | `Europe/Moscow` | Toshkent vaqti uchun `Asia/Tashkent` |
| `CHAT_ID` | yo'q | `-1001234567890` | Guruh ID si. Bersangiz, `/yoqish` shart emas |
| `ADMIN_IDS` | yo'q | `11111,22222` | Guruh admini bo'lmasa ham buyruq bera oladiganlar |

## Dokploy orqali serverga qo'yish

1. Dokploy paneliga kiring: http://135.106.172.42:3000
2. **Projects → Create Project**, nomi: `quiz-bot`.
3. Loyiha ichida **Create Service → Application**, nomi: `quiz-bot`.
4. **General** bo'limi:
   - Provider: **GitHub**, Repository: `Kontur-Dasturchi`, Branch: asosiy branch.
   - **Build Path**: `/quiz-bot`
   - Build Type: **Dockerfile**, Docker File: `Dockerfile`
   - **Save**.
5. **Environment** bo'limi, quyidagini yozib **Save**:
   ```
   BOT_TOKEN=bu_yerga_tokenni_qo'ying
   POST_TIMES=09:00,13:00,18:00,21:00
   TZ_NAME=Europe/Moscow
   ```
6. **Advanced → Volumes / Mounts → Add Volume**:
   Mount type: **Volume**, Volume name: `quiz-bot-data`, Mount path: `/data`. (Ballar qayta deploy da o'chib ketmasligi uchun.)
7. **Deploy** tugmasini bosing. **Logs** da `Bot ishga tushdi` yozuvi chiqsa, hammasi joyida.
   Domen yoki port kerak emas.

## Guruhga ulash

1. Botni guruhga qo'shing (guruh sozlamalari → Add members → bot username).
2. Guruhda admin sifatida `/yoqish` yozing — avtomatik savollar boshlanadi.
3. Sinab ko'rish uchun `/savol` yozing.

## Lokal ishga tushirish

```bash
pip install -r requirements.txt
BOT_TOKEN=... python bot.py
```
