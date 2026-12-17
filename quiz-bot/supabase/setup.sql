-- Diniy savol-javob boti: Supabase bazasi
-- Supabase -> SQL Editor ga to'liq qo'yib "Run" bosing. Qayta ishga tushirsa ham xavfsiz.

-- ------------------------------------------------------------------ jadvallar
create table if not exists public.questions (
  id          serial primary key,
  mavzu       text not null default '',
  savol       text not null,
  variantlar  text[] not null,
  togri       int  not null default 0,     -- to'g'ri variant raqami, 0 dan boshlanadi
  izoh        text not null default '',
  faol        boolean not null default true, -- false qilsangiz savol berilmaydi
  check (array_length(variantlar, 1) between 2 and 6),
  check (togri >= 0 and togri < array_length(variantlar, 1))
);

create table if not exists public.quiz_chats (
  chat_id  bigint primary key,
  title    text,
  active   boolean not null default true,
  queue    int[] not null default '{}'
);

create table if not exists public.quiz_posts (
  id           bigserial primary key,
  chat_id      bigint not null,
  message_id   bigint,
  question_id  int,
  q            jsonb not null,  -- savol nusxasi, variantlar guruhda ko'rsatilgan tartibda
  correct_pos  int not null,
  closed       boolean not null default false,
  posted_at    timestamptz not null default now()
);
create index if not exists quiz_posts_chat_open on public.quiz_posts (chat_id) where not closed;

create table if not exists public.quiz_answers (
  post_id  bigint not null references public.quiz_posts(id) on delete cascade,
  user_id  bigint not null,
  chosen   int not null,
  correct  boolean not null,
  answered_at timestamptz not null default now(),
  primary key (post_id, user_id)
);

create table if not exists public.quiz_users (
  chat_id  bigint not null,
  user_id  bigint not null,
  name     text not null,
  primary key (chat_id, user_id)
);

-- Yangi Supabase loyihalarida service_role ga jadval huquqlari avtomatik berilmaydi
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant usage on schema public to service_role;
    grant select, insert, update, delete on
      public.questions, public.quiz_chats, public.quiz_posts, public.quiz_answers, public.quiz_users
      to service_role;
    grant usage, select on sequence public.questions_id_seq, public.quiz_posts_id_seq to service_role;
  end if;
end $$;

-- Faqat bot (service role) kira oladi: RLS yoqiq, ochiq ruxsat yo'q
alter table public.questions    enable row level security;
alter table public.quiz_chats   enable row level security;
alter table public.quiz_posts   enable row level security;
alter table public.quiz_answers enable row level security;
alter table public.quiz_users   enable row level security;

-- ------------------------------------------------------------------ funksiyalar
-- Savolni chizish uchun kerakli hamma ma'lumot
create or replace function public.quiz_post_view(p_post bigint)
returns jsonb language sql stable as $$
  select jsonb_build_object(
    'id', p.id, 'chat_id', p.chat_id, 'message_id', p.message_id,
    'q', p.q, 'correct_pos', p.correct_pos, 'closed', p.closed,
    'answered', (select count(*) from public.quiz_answers a where a.post_id = p.id),
    'ok',       (select count(*) from public.quiz_answers a where a.post_id = p.id and a.correct)
  )
  from public.quiz_posts p where p.id = p_post
$$;

create or replace function public.quiz_set_active(p_chat bigint, p_title text, p_active boolean)
returns void language sql as $$
  insert into public.quiz_chats (chat_id, title, active) values (p_chat, p_title, p_active)
  on conflict (chat_id) do update
    set active = excluded.active, title = coalesce(excluded.title, quiz_chats.title)
$$;

create or replace function public.quiz_active_chats()
returns setof bigint language sql stable as $$
  select chat_id from public.quiz_chats where active
$$;

-- Ochiq savollarni yopadi, yangi savol tanlaydi. Natija: {"post": {...}, "closed": [{...}]}
create or replace function public.quiz_new_post(p_chat bigint)
returns jsonb language plpgsql as $$
declare
  v_queue   int[];
  v_qid     int;
  v_q       public.questions;
  v_order   int[];
  v_post    bigint;
  v_closed  jsonb;
begin
  -- 1) oldingi ochiq savollarni yopish
  with c as (
    update public.quiz_posts set closed = true
    where chat_id = p_chat and not closed
    returning id, message_id
  )
  select array_agg(c.id) filter (where c.message_id is not null) into v_order from c;
  select coalesce(jsonb_agg(public.quiz_post_view(x)), '[]') into v_closed
    from unnest(coalesce(v_order, '{}')) x;

  -- 2) navbatdagi savol (aralash tartibda, takrorlanmasdan)
  insert into public.quiz_chats (chat_id, active) values (p_chat, false) on conflict do nothing;
  select queue into v_queue from public.quiz_chats where chat_id = p_chat for update;
  loop
    if coalesce(array_length(v_queue, 1), 0) = 0 then
      select array_agg(id order by random()) into v_queue from public.questions where faol;
      if v_queue is null then
        raise exception 'questions jadvalida faol savol yo''q';
      end if;
    end if;
    v_qid := v_queue[1];
    v_queue := v_queue[2:];
    select * into v_q from public.questions where id = v_qid and faol;
    exit when found;
  end loop;
  update public.quiz_chats set queue = v_queue where chat_id = p_chat;

  -- 3) variantlarni aralashtirish
  select array_agg(i order by random()) into v_order
    from generate_series(0, array_length(v_q.variantlar, 1) - 1) i;

  insert into public.quiz_posts (chat_id, question_id, q, correct_pos)
  values (
    p_chat, v_q.id,
    jsonb_build_object(
      'mavzu', v_q.mavzu, 'savol', v_q.savol, 'izoh', v_q.izoh,
      'variantlar', (select jsonb_agg(v_q.variantlar[o + 1] order by n)
                     from unnest(v_order) with ordinality t(o, n))
    ),
    array_position(v_order, v_q.togri) - 1
  ) returning id into v_post;

  return jsonb_build_object('post', public.quiz_post_view(v_post), 'closed', v_closed);
end $$;

create or replace function public.quiz_set_message(p_post bigint, p_message bigint)
returns void language sql as $$
  update public.quiz_posts set message_id = p_message where id = p_post
$$;

create or replace function public.quiz_score(p_chat bigint, p_user bigint)
returns jsonb language sql stable as $$
  select jsonb_build_object('ok', count(*) filter (where a.correct), 'total', count(*))
  from public.quiz_answers a join public.quiz_posts p on p.id = a.post_id
  where p.chat_id = p_chat and a.user_id = p_user
$$;

-- Javobni yozadi. status: notfound | closed | already | ok
create or replace function public.quiz_answer(p_post bigint, p_user bigint, p_name text, p_pos int)
returns jsonb language plpgsql as $$
declare
  v_p     public.quiz_posts;
  v_prev  int;
  v_ok    boolean;
begin
  select * into v_p from public.quiz_posts where id = p_post;
  if not found then return jsonb_build_object('status', 'notfound'); end if;
  if v_p.closed then return jsonb_build_object('status', 'closed'); end if;

  select chosen into v_prev from public.quiz_answers where post_id = p_post and user_id = p_user;
  if found then return jsonb_build_object('status', 'already', 'chosen', v_prev); end if;

  v_ok := (p_pos = v_p.correct_pos);
  insert into public.quiz_answers (post_id, user_id, chosen, correct)
  values (p_post, p_user, p_pos, v_ok)
  on conflict do nothing;
  if not found then
    return jsonb_build_object('status', 'already', 'chosen', p_pos);
  end if;

  insert into public.quiz_users (chat_id, user_id, name) values (v_p.chat_id, p_user, p_name)
  on conflict (chat_id, user_id) do update set name = excluded.name;

  return jsonb_build_object(
    'status', 'ok', 'correct', v_ok,
    'score', public.quiz_score(v_p.chat_id, p_user),
    'post', public.quiz_post_view(p_post)
  );
end $$;

create or replace function public.quiz_top(p_chat bigint)
returns table (name text, ok bigint, total bigint) language sql stable as $$
  select coalesce(u.name, a.user_id::text), count(*) filter (where a.correct), count(*)
  from public.quiz_answers a
  join public.quiz_posts p on p.id = a.post_id
  left join public.quiz_users u on u.chat_id = p.chat_id and u.user_id = a.user_id
  where p.chat_id = p_chat
  group by a.user_id, u.name
  order by 2 desc, 3 asc
  limit 10
$$;

-- Funksiyalarni faqat bot chaqira oladi
do $$
declare f text;
begin
  foreach f in array array[
    'quiz_post_view(bigint)', 'quiz_set_active(bigint,text,boolean)', 'quiz_active_chats()',
    'quiz_new_post(bigint)', 'quiz_set_message(bigint,bigint)', 'quiz_score(bigint,bigint)',
    'quiz_answer(bigint,bigint,text,int)', 'quiz_top(bigint)'
  ] loop
    execute format('revoke all on function public.%s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then
      execute format('revoke all on function public.%s from anon, authenticated', f);
      execute format('grant execute on function public.%s to service_role', f);
    end if;
  end loop;
end $$;

-- ------------------------------------------------------------------ sozlamalar
-- Har bir guruh uchun: qaysi soatlarda, qaysi kunlarda savol chiqadi, qaysi vaqt mintaqasi.
-- Qayta ishga tushirsa ham xavfsiz.

alter table public.quiz_chats add column if not exists times text[] not null
  default '{09:00,13:00,18:00,21:00}';
alter table public.quiz_chats add column if not exists days int[] not null
  default '{1,2,3,4,5,6,7}';                     -- 1 = dushanba ... 7 = yakshanba
alter table public.quiz_chats add column if not exists tz text not null
  default 'Europe/Moscow';
alter table public.quiz_chats add column if not exists last_slot timestamp;  -- oxirgi yuborilgan vaqt (mahalliy)

create or replace function public.quiz_get_settings(p_chat bigint)
returns jsonb language plpgsql as $$
declare c public.quiz_chats;
begin
  insert into public.quiz_chats (chat_id, active) values (p_chat, false) on conflict do nothing;
  select * into c from public.quiz_chats where chat_id = p_chat;
  return jsonb_build_object('active', c.active, 'times', to_jsonb(c.times),
                            'days', to_jsonb(c.days), 'tz', c.tz);
end $$;

-- null berilgan maydon o'zgarmaydi
create or replace function public.quiz_update_settings(
  p_chat bigint, p_times text[], p_days int[], p_tz text, p_active boolean
) returns jsonb language plpgsql as $$
begin
  insert into public.quiz_chats (chat_id, active) values (p_chat, false) on conflict do nothing;
  update public.quiz_chats set
    times  = coalesce((select array_agg(t order by t) from unnest(p_times) t), times),
    days   = coalesce((select array_agg(d order by d) from unnest(p_days) d), days),
    tz     = coalesce(p_tz, tz),
    active = coalesce(p_active, active)
  where chat_id = p_chat;
  return public.quiz_get_settings(p_chat);
end $$;

-- Cron har 5 daqiqada chaqiradi: hozir savol yuborish vaqti kelgan guruhlarni qaytaradi
-- va ularni "yuborildi" deb belgilaydi (bir vaqt ikki marta yuborilmaydi).
create or replace function public.quiz_due_chats()
returns setof bigint language plpgsql as $$
declare
  c     public.quiz_chats;
  loc   timestamp;
  slot  timestamp;
begin
  for c in select * from public.quiz_chats where active for update loop
    loc := now() at time zone c.tz;
    if not (extract(isodow from loc)::int = any (c.days)) then
      continue;
    end if;
    select max(loc::date + t::time) into slot
      from unnest(c.times) t
     where loc::date + t::time <= loc
       and loc::date + t::time > loc - interval '20 minutes';
    if slot is not null and (c.last_slot is null or c.last_slot < slot) then
      update public.quiz_chats set last_slot = slot where chat_id = c.chat_id;
      return next c.chat_id;
    end if;
  end loop;
end $$;

-- Oxirgi 7 kunda eng ko'p to'g'ri javob berganlar (teng bo'lsa, kam xato qilgan yuqorida)
create or replace function public.quiz_week_top(p_chat bigint, p_limit int default 3)
returns table (name text, ok bigint, total bigint) language sql stable as $$
  select coalesce(u.name, a.user_id::text), count(*) filter (where a.correct), count(*)
  from public.quiz_answers a
  join public.quiz_posts p on p.id = a.post_id
  left join public.quiz_users u on u.chat_id = p.chat_id and u.user_id = a.user_id
  where p.chat_id = p_chat and a.answered_at >= now() - interval '7 days'
  group by a.user_id, u.name
  having count(*) filter (where a.correct) > 0
  order by 2 desc, 3 asc
  limit p_limit
$$;

do $$
declare f text;
begin
  foreach f in array array[
    'quiz_get_settings(bigint)', 'quiz_update_settings(bigint,text[],int[],text,boolean)',
    'quiz_due_chats()', 'quiz_week_top(bigint,int)'
  ] loop
    execute format('revoke all on function public.%s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then
      execute format('revoke all on function public.%s from anon, authenticated', f);
      execute format('grant execute on function public.%s to service_role', f);
    end if;
  end loop;
end $$;

-- ------------------------------------------------------------------ savollar
-- questions.json dan yaratilgan. Keyin savollarni Table Editor -> questions da o'zgartirsangiz bo'ladi.
insert into public.questions (id, mavzu, savol, variantlar, togri, izoh) values
  (1, 'Fiqh va aqida', 'Islomning nechta rukni (asosi) bor?', array['5', '4', '6', '7'], 0, 'Kalimai shahodat, namoz, zakot, ro''za va haj.'),
  (2, 'Fiqh va aqida', 'Imonning nechta rukni bor?', array['6', '5', '7', '4'], 0, 'Allohga, farishtalarga, kitoblarga, payg''ambarlarga, oxirat kuniga va qadarga imon.'),
  (3, 'Namoz', 'Bir kecha-kunduzda necha vaqt farz namoz o''qiladi?', array['5', '3', '4', '6'], 0, 'Bomdod, peshin, asr, shom va xufton.'),
  (4, 'Namoz', 'Bomdod namozining farzi necha rakat?', array['2', '3', '4', '1'], 0, ''),
  (5, 'Namoz', 'Shom namozining farzi necha rakat?', array['3', '2', '4', '5'], 0, ''),
  (6, 'Namoz', 'Peshin namozining farzi necha rakat?', array['4', '2', '3', '6'], 0, ''),
  (7, 'Qur''on', 'Qur''oni Karimda nechta sura bor?', array['114', '110', '120', '99'], 0, ''),
  (8, 'Qur''on', 'Qur''oni Karim necha pora (juz)ga bo''lingan?', array['30', '40', '25', '60'], 0, ''),
  (9, 'Qur''on', 'Qur''onning birinchi surasi qaysi?', array['Fotiha', 'Baqara', 'Ixlos', 'Nos'], 0, ''),
  (10, 'Qur''on', 'Qur''onning eng uzun surasi qaysi?', array['Baqara', 'Oli Imron', 'Niso', 'Yosin'], 0, ''),
  (11, 'Qur''on', 'Qur''onning eng qisqa surasi qaysi?', array['Kavsar', 'Ixlos', 'Asr', 'Nasr'], 0, 'Kavsar surasi 3 oyatdan iborat.'),
  (12, 'Qur''on', 'Qaysi sura "Bismillahir rohmanir rohiym" bilan boshlanmaydi?', array['Tavba', 'Fotiha', 'Mulk', 'Yosin'], 0, ''),
  (13, 'Qur''on', 'Qur''onda nomi zikr qilingan yagona ayol kim?', array['Maryam', 'Xadicha', 'Oisha', 'Fotima'], 0, 'Maryam surasi ham uning nomi bilan atalgan.'),
  (14, 'Fiqh va aqida', 'Ramazon hijriy taqvimning nechanchi oyi?', array['9-oy', '7-oy', '10-oy', '12-oy'], 0, ''),
  (15, 'Fiqh va aqida', 'Haj qaysi hijriy oyda ado etiladi?', array['Zulhijja', 'Ramazon', 'Shavvol', 'Muharram'], 0, ''),
  (16, 'Fiqh va aqida', 'Hijriy yil hisobi qaysi voqeadan boshlanadi?', array['Makkadan Madinaga hijrat', 'Payg''ambarimiz tug''ilishi', 'Birinchi vahiy', 'Makka fathi'], 0, ''),
  (17, 'Fiqh va aqida', 'Zakot nisobga yetgan moldan qancha miqdorda beriladi?', array['2,5% (qirqdan bir)', '10%', '5%', '1%'], 0, ''),
  (18, 'Fiqh va aqida', 'Juma namozi haftaning qaysi kuni o''qiladi?', array['Juma', 'Payshanba', 'Shanba', 'Yakshanba'], 0, ''),
  (19, 'Siyrat', 'Payg''ambarimiz Muhammad (s.a.v.) qaysi shaharda tug''ilganlar?', array['Makka', 'Madina', 'Quddus', 'Toif'], 0, ''),
  (20, 'Siyrat', 'Payg''ambarimiz (s.a.v.) qaysi shaharga hijrat qilganlar?', array['Madina', 'Toif', 'Quddus', 'Damashq'], 0, 'Madinaning avvalgi nomi Yasrib edi.'),
  (21, 'Siyrat', 'Payg''ambarimiz (s.a.v.)ning onalari kim?', array['Omina', 'Halima', 'Xadicha', 'Fotima'], 0, ''),
  (22, 'Siyrat', 'Payg''ambarimiz (s.a.v.)ning otalari kim?', array['Abdulloh', 'Abdulmuttalib', 'Abu Tolib', 'Hamza'], 0, ''),
  (23, 'Siyrat', 'Payg''ambarimiz (s.a.v.)ga birinchi vahiy qayerda nozil bo''lgan?', array['Hiro g''orida', 'Savr g''orida', 'Ka''bada', 'Uhud tog''ida'], 0, ''),
  (24, 'Qur''on', 'Birinchi nozil bo''lgan oyat qaysi so''z bilan boshlanadi?', array['Iqro'' (O''qi)', 'Alhamdu', 'Qul', 'Yaa ayyuhallaziyna'], 0, 'Alaq surasining birinchi oyati.'),
  (25, 'Siyrat', 'Payg''ambarimiz (s.a.v.)ga payg''ambarlik necha yoshlarida kelgan?', array['40 yosh', '25 yosh', '33 yosh', '50 yosh'], 0, ''),
  (26, 'Siyrat', 'Payg''ambarimiz (s.a.v.) necha yoshlarida vafot etganlar?', array['63 yosh', '60 yosh', '70 yosh', '53 yosh'], 0, ''),
  (27, 'Siyrat', 'Payg''ambarimiz (s.a.v.)ning birinchi ayollari kim?', array['Xadicha', 'Oisha', 'Hafsa', 'Zaynab'], 0, ''),
  (28, 'Siyrat', 'Vahiy keltirgan farishta kim?', array['Jabroil', 'Mikoil', 'Isrofil', 'Azroil'], 0, ''),
  (29, 'Sahobalar', 'Birinchi xalifa kim bo''lgan?', array['Abu Bakr Siddiq', 'Umar ibn Xattob', 'Usmon ibn Affon', 'Ali ibn Abu Tolib'], 0, ''),
  (30, 'Sahobalar', 'Ikkinchi xalifa kim bo''lgan?', array['Umar ibn Xattob', 'Abu Bakr Siddiq', 'Usmon ibn Affon', 'Ali ibn Abu Tolib'], 0, ''),
  (31, 'Payg''ambarlar va ulamolar', 'Birinchi inson va birinchi payg''ambar kim?', array['Odam (a.s.)', 'Nuh (a.s.)', 'Ibrohim (a.s.)', 'Idris (a.s.)'], 0, ''),
  (32, 'Payg''ambarlar va ulamolar', 'Kema qurib, to''fondan qutulgan payg''ambar kim?', array['Nuh (a.s.)', 'Muso (a.s.)', 'Yunus (a.s.)', 'Hud (a.s.)'], 0, ''),
  (33, 'Payg''ambarlar va ulamolar', 'Baliq qornida qolgan payg''ambar kim?', array['Yunus (a.s.)', 'Yusuf (a.s.)', 'Ayyub (a.s.)', 'Zakariyo (a.s.)'], 0, ''),
  (34, 'Fiqh va aqida', 'Ka''ba qaysi shaharda joylashgan?', array['Makka', 'Madina', 'Quddus', 'Jidda'], 0, ''),
  (35, 'Fiqh va aqida', 'Hanafiy mazhabida tahoratning nechta farzi bor?', array['4', '3', '6', '7'], 0, 'Yuzni yuvish, qo''llarni tirsak bilan yuvish, boshning to''rtdan biriga mash tortish, oyoqlarni to''piq bilan yuvish.'),
  (36, 'Payg''ambarlar va ulamolar', 'Imom Buxoriy qayerda dafn etilgan?', array['Samarqand yaqinidagi Hartang qishlog''ida', 'Buxoroda', 'Makkada', 'Bag''dodda'], 0, ''),
  (37, 'Namoz', 'Asr namozining farzi necha rakat?', array['4', '2', '3', '6'], 0, ''),
  (38, 'Namoz', 'Xufton namozining farzi necha rakat?', array['4', '3', '2', '5'], 0, ''),
  (39, 'Namoz', 'Hanafiy mazhabida namozning tashqi farzlari (shartlari) nechta?', array['6', '4', '5', '7'], 0, 'Hadasdan poklik, najosatdan poklik, avratni yopish, qiblaga yuzlanish, vaqt va niyat.'),
  (40, 'Namoz', 'Hanafiy mazhabida namozning ichki farzlari (ruknlari) nechta?', array['6', '4', '5', '8'], 0, 'Takbiri tahrima, qiyom, qiroat, ruku'', sajda va qa''dai oxir.'),
  (41, 'Namoz', 'Namozni boshlaydigan birinchi "Allohu akbar" nima deb ataladi?', array['Takbiri tahrima', 'Iqomat', 'Tashahhud', 'Qunut'], 0, ''),
  (42, 'Namoz', 'Hanafiy mazhabida vitr namozining hukmi qanday?', array['Vojib', 'Farz', 'Sunnat', 'Mustahab'], 0, ''),
  (43, 'Namoz', 'Hanafiy mazhabida vitr namozi necha rakat?', array['3', '1', '2', '4'], 0, ''),
  (44, 'Namoz', 'Besh vaqt namoz qaysi voqea paytida farz qilingan?', array['Me''roj kechasi', 'Badr jangida', 'Hijrat paytida', 'Makka fathida'], 0, ''),
  (45, 'Fiqh va aqida', 'Hanafiy mazhabida g''uslning nechta farzi bor?', array['3', '4', '2', '5'], 0, 'Og''izni chayish, burunga suv olish va butun badanni yuvish.'),
  (46, 'Fiqh va aqida', 'Hanafiy mazhabining asoschisi kim?', array['Imom Abu Hanifa', 'Imom Shofe''iy', 'Imom Molik', 'Imom Ahmad'], 0, 'Ismi Nu''mon ibn Sobit.'),
  (47, 'Qur''on', 'Oyatul Kursi qaysi surada joylashgan?', array['Baqara', 'Oli Imron', 'Yosin', 'Mulk'], 0, ''),
  (48, 'Qur''on', 'Qaysi sura Qur''onning uchdan biriga teng deyilgan?', array['Ixlos', 'Fotiha', 'Kavsar', 'Nos'], 0, 'Imom Buxoriy rivoyat qilgan hadisda kelgan.'),
  (49, 'Siyrat', 'Payg''ambarimiz (s.a.v.) qaysi qabiladan bo''lganlar?', array['Quraysh', 'Avs', 'Xazraj', 'Saqif'], 0, ''),
  (50, 'Siyrat', 'Payg''ambarimiz (s.a.v.) qaysi yili tug''ilganlar?', array['Fil yili', 'Hijrat yili', 'Badr yili', 'Xandaq yili'], 0, ''),
  (51, 'Siyrat', 'Payg''ambarimizni (s.a.v.) yoshliklarida emizgan enagalari kim?', array['Halima Sa''diya', 'Omina', 'Xadicha', 'Ummu Salama'], 0, ''),
  (52, 'Siyrat', 'Hijrat yo''lida Payg''ambarimiz (s.a.v.) qaysi g''orda yashiringanlar?', array['Savr g''ori', 'Hiro g''ori', 'Uhud g''ori', 'Nur g''ori'], 0, ''),
  (53, 'Siyrat', 'Badr jangi hijratning nechanchi yilida bo''lgan?', array['2-yil', '1-yil', '5-yil', '8-yil'], 0, ''),
  (54, 'Siyrat', 'Payg''ambarimiz (s.a.v.) qayerda dafn etilganlar?', array['Madinada, Masjidi Nabaviyda', 'Makkada', 'Quddusda', 'Toifda'], 0, ''),
  (55, 'Sahobalar', 'Hijrat yo''lida Payg''ambarimiz (s.a.v.)ga kim hamroh bo''lgan?', array['Abu Bakr Siddiq', 'Umar ibn Xattob', 'Ali ibn Abu Tolib', 'Bilol ibn Raboh'], 0, ''),
  (56, 'Sahobalar', 'Uchinchi xalifa kim bo''lgan?', array['Usmon ibn Affon', 'Ali ibn Abu Tolib', 'Umar ibn Xattob', 'Abu Bakr Siddiq'], 0, ''),
  (57, 'Sahobalar', 'To''rtinchi xalifa kim bo''lgan?', array['Ali ibn Abu Tolib', 'Usmon ibn Affon', 'Umar ibn Xattob', 'Muoviya'], 0, ''),
  (58, 'Sahobalar', 'Islomdagi birinchi muazzin kim?', array['Bilol ibn Raboh', 'Salmon Forsiy', 'Ammor ibn Yosir', 'Abu Hurayra'], 0, ''),
  (59, 'Sahobalar', '"Zun-nurayn" (ikki nur sohibi) laqabli sahoba kim?', array['Usmon ibn Affon', 'Ali ibn Abu Tolib', 'Abu Bakr Siddiq', 'Umar ibn Xattob'], 0, 'Payg''ambarimizning ikki qizlariga uylangani uchun shunday atalgan.'),
  (60, 'Sahobalar', '"Foruq" laqabli sahoba kim?', array['Umar ibn Xattob', 'Abu Bakr Siddiq', 'Usmon ibn Affon', 'Xolid ibn Valid'], 0, ''),
  (61, 'Sahobalar', '"Allohning sheri" deb atalgan, Payg''ambarimizning amakilari kim?', array['Hamza', 'Abbos', 'Abu Tolib', 'Abu Lahab'], 0, ''),
  (62, 'Sahobalar', 'Ali (r.a.)ning ayollari, Payg''ambarimizning qizlari kim?', array['Fotima', 'Zaynab', 'Ruqayya', 'Ummu Kulsum'], 0, ''),
  (63, 'Sahobalar', '"Allohning qilichi" laqabli sarkarda sahoba kim?', array['Xolid ibn Valid', 'Hamza', 'Ali ibn Abu Tolib', 'Sa''d ibn Abu Vaqqos'], 0, '')
on conflict (id) do nothing;
select setval(pg_get_serial_sequence('public.questions', 'id'), (select max(id) from public.questions));
