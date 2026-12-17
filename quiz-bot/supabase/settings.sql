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
