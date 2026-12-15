"""schema.sql + settings.sql + questions.json -> setup.sql (Supabase SQL Editor uchun bitta fayl).

Ishga tushirish: python make_setup.py
"""
import json
from pathlib import Path

here = Path(__file__).resolve().parent
questions = json.loads((here.parent / "questions.json").read_text(encoding="utf-8"))


def lit(s: str) -> str:
    return "'" + s.replace("'", "''") + "'"


rows = []
for i, q in enumerate(questions, start=1):
    arr = "array[" + ", ".join(lit(v) for v in q["variantlar"]) + "]"
    rows.append(
        f"  ({i}, {lit(q.get('mavzu', ''))}, {lit(q['savol'])}, {arr}, "
        f"{int(q.get('togri', 0))}, {lit(q.get('izoh', ''))})"
    )

seed = (
    "\n-- ------------------------------------------------------------------ savollar\n"
    "-- questions.json dan yaratilgan. Keyin savollarni Table Editor -> questions da o'zgartirsangiz bo'ladi.\n"
    "insert into public.questions (id, mavzu, savol, variantlar, togri, izoh) values\n"
    + ",\n".join(rows)
    + "\non conflict (id) do nothing;\n"
    "select setval(pg_get_serial_sequence('public.questions', 'id'), (select max(id) from public.questions));\n"
)

(here / "setup.sql").write_text((here / "schema.sql").read_text(encoding="utf-8")
    + "\n" + (here / "settings.sql").read_text(encoding="utf-8") + seed, encoding="utf-8")
print(f"setup.sql yozildi: {len(questions)} ta savol")
