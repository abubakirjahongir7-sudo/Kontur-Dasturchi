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
