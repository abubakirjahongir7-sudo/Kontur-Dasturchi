-- Avtomatik savollar jadvali (pg_cron + pg_net)
-- 1) Pastdagi 2 joyni o'zingiznikiga almashtiring:
--      LOYIHA_ID      -> Supabase loyihangiz ID si (Project Settings -> General -> Project ID)
--      MAXFIY_SOZ     -> Secrets ga yozgan WEBHOOK_SECRET qiymati
-- 2) SQL Editor ga qo'yib "Run" bosing.
--
-- Cron har 5 daqiqada botni chaqiradi. Savol qaysi soatda, qaysi kunlari chiqishini
-- guruhda /sozlamalar tugmalari bilan o'zgartirasiz (bu faylni qayta o'zgartirish shart emas).

create extension if not exists pg_cron;
create extension if not exists pg_net;

select cron.unschedule('quiz-bot-savol')
where exists (select 1 from cron.job where jobname = 'quiz-bot-savol');

select cron.schedule(
  'quiz-bot-savol',
  '*/5 * * * *',
  $$
  select net.http_post(
    url     := 'https://LOYIHA_ID.supabase.co/functions/v1/quiz-bot',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'X-Telegram-Bot-Api-Secret-Token', 'MAXFIY_SOZ'
    ),
    body    := '{"cron": true}'::jsonb
  );
  $$
);

-- Tekshirish: select * from cron.job;
-- Oxirgi ishga tushishlar: select * from cron.job_run_details order by start_time desc limit 5;
-- To'xtatish: select cron.unschedule('quiz-bot-savol');
