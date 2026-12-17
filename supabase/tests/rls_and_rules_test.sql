-- ============================================================
--  لمّتنا / Lametna — اختبارات RLS وقواعد اللعب
--
--  التشغيل محليًا من Windows PowerShell (يتطلب Supabase CLI و Docker و psql):
--     supabase start
--     supabase db reset            # migrations + seed محليًا فقط
--     $dbLine = supabase status -o env | Select-String '^DB_URL='
--     $env:DB_URL = ($dbLine.Line -replace '^DB_URL=', '').Trim('"')
--     psql $env:DB_URL -v ON_ERROR_STOP=1 -f supabase/tests/rls_and_rules_test.sql
--
--  هذا ملف psql (يحتوي أوامر \echo)، وليس نصًا صالحًا للصق في SQL Editor.
--  ⚠️ محلي فقط: لا تشغّله على staging أو الإنتاج. ينشئ هويات اختبار ثم يتراجع.
-- ============================================================
\set ON_ERROR_STOP on
begin;

create or replace function pg_temp.assert(p_condition boolean, p_label text)
returns void language plpgsql as $$
begin
  if p_condition then
    raise notice '  ✅ %', p_label;
  else
    raise exception '  ❌ FAILED: %', p_label;
  end if;
end $$;

-- يحاكي هوية PostgREST مع role authenticated ومطالبات JWT للاختبار فقط.
-- يفشل فورًا إذا لم تتبدل هوية SQL ومطالبة auth.uid معًا.
create or replace function pg_temp.act_as(p_user uuid, p_email text default null)
returns void language plpgsql as $$
begin
  perform set_config('role', 'authenticated', true);
  perform set_config('request.jwt.claims',
    jsonb_strip_nulls(jsonb_build_object(
      'sub', p_user, 'role', 'authenticated', 'email', p_email
    ))::text, true);
  perform set_config('request.jwt.claim.sub', p_user::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('request.jwt.claim.email', coalesce(p_email, ''), true);

  if current_user <> 'authenticated' or auth.uid() is distinct from p_user then
    raise exception 'TEST_AUTH_CONTEXT_MISMATCH';
  end if;
end $$;

-- يعيد الجلسة إلى role الأصلي (عادة postgres محليًا) للتجهيز والفحص فقط.
-- هذا ليس انتحالًا لـ service_role ولا يُستخدم لتنفيذ إجراءات اللاعب/المشرف.
create or replace function pg_temp.act_as_service()
returns void language plpgsql as $$
begin
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claim.role', '', true);
  perform set_config('request.jwt.claim.email', '', true);

  if current_user is distinct from session_user or auth.uid() is not null then
    raise exception 'TEST_DB_OWNER_CONTEXT_MISMATCH';
  end if;
end $$;

-- ---------- تجهيز لاعبين وهميين -----------------------------
do $$
declare
  v_ids uuid[] := array[
    '11111111-1111-1111-1111-111111111111'::uuid,
    '22222222-2222-2222-2222-222222222222'::uuid,
    '33333333-3333-3333-3333-333333333333'::uuid,
    '44444444-4444-4444-4444-444444444444'::uuid,
    '55555555-5555-5555-5555-555555555555'::uuid,
    '66666666-6666-6666-6666-666666666666'::uuid,
    '77777777-7777-7777-7777-777777777777'::uuid,
    '88888888-8888-8888-8888-888888888888'::uuid,
    '99999999-9999-9999-9999-999999999999'::uuid,
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,
    'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'::uuid
  ];
  v_id uuid;
  v_i int := 0;
begin
  foreach v_id in array v_ids loop
    v_i := v_i + 1;
    insert into auth.users (id, instance_id, aud, role, email, raw_user_meta_data,
                            created_at, updated_at)
    values (v_id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
            case when v_id = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'::uuid
                 then null else 'test' || v_i || '@lametna.test' end,
            json_build_object(
              'nickname', 'تجربة' || v_i,
              'is_guest', v_id = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'::uuid
            )::jsonb,
            now(), now())
    on conflict (id) do nothing;
  end loop;
end $$;

-- أدوار منفصلة لاختبارات صلاحيات الملف الشخصي والإشراف. تُنشأ الهويات
-- ثم تُسند الأدوار من سياق تجهيز الاختبار، لا من جلسات اللاعبين.
do $$
begin
  update public.profiles set role = 'admin'
   where id = '77777777-7777-7777-7777-777777777777';
  update public.profiles set role = 'moderator'
   where id = '88888888-8888-8888-8888-888888888888';

  insert into public.reports (reporter_id, reported_id, reason)
  values ('99999999-9999-9999-9999-999999999999',
          'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'other');
end $$;

\echo '--- 1) إنشاء غرفة والانضمام إليها ---'
do $$
declare
  v_host uuid := '11111111-1111-1111-1111-111111111111';
  v_p2   uuid := '22222222-2222-2222-2222-222222222222';
  v_p3   uuid := '33333333-3333-3333-3333-333333333333';
  v_room public.rooms;
  v_private public.rooms;
  v_code text;
  v_error text;
begin
  perform pg_temp.act_as(v_host);
  v_room := public.create_room('animal_plant_object', true, null, 'غرفة اختبار', 8);
  perform pg_temp.assert(v_room.code ~ '^[A-Z0-9]{6}$', 'رمز الغرفة من 6 خانات');
  perform pg_temp.assert(v_room.host_id = v_host, 'المنشئ هو المضيف');
  v_code := v_room.code;

  perform pg_temp.act_as(v_p2);
  perform public.join_room(v_code);
  perform pg_temp.assert(public.is_room_member(v_room.id, v_p2), 'اللاعب الثاني انضم');

  -- كلمة المرور الخاطئة يجب أن تنتج P0001/WRONG_PASSWORD تحديدًا.
  perform pg_temp.act_as(v_host);
  v_private := public.create_room('liar', false, 'secret123', 'خاصة', 8);
  perform pg_temp.act_as(v_p3);
  v_error := null;
  begin
    perform public.join_room(v_private.code, 'wrong');
  exception when sqlstate 'P0001' then
    get stacked diagnostics v_error = message_text;
  end;
  perform pg_temp.assert(v_error = 'WRONG_PASSWORD', 'رفض كلمة المرور الخاطئة بالخطأ المتوقع');

  perform public.join_room(v_private.code, 'secret123');
  perform pg_temp.assert(public.is_room_member(v_private.id), 'قبول كلمة المرور الصحيحة');
end $$;

\echo '--- 2) العميل لا يستطيع الكتابة مباشرة في الجداول ---'
do $$
declare
  v_user uuid := '22222222-2222-2222-2222-222222222222';
  v_sqlstate text;
  v_rows int;
  v_points int;
begin
  perform pg_temp.act_as(v_user);
  perform pg_temp.assert(current_user = 'authenticated' and auth.uid() = v_user,
    'act_as يبدل دور SQL وهوية JWT معًا');

  v_sqlstate := null;
  begin
    insert into public.scores (user_id, game_key, points)
    values (v_user, 'mafia', 999999);
  exception when sqlstate '42501' then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
  end;
  perform pg_temp.assert(v_sqlstate = '42501',
    'إدراج النقاط المباشر مرفوض بـ SQLSTATE 42501');

  -- الـtrigger قد يسمح بالاستعلام لكنه يعيد الحقول المحمية لقيمها الأصلية.
  update public.profiles set total_points = 999999, games_played = 999
   where id = v_user;
  get diagnostics v_rows = row_count;
  select total_points into v_points from public.profiles where id = v_user;
  perform pg_temp.assert(v_rows = 1 and v_points = 0 and
    (select games_played = 0 from public.profiles where id = v_user),
    'تحديث authenticated المباشر لا يغيّر النقاط أو الإحصاءات');

  perform pg_temp.act_as_service();
  perform pg_temp.assert(current_user = session_user and auth.uid() is null,
    'act_as_service يعيد دور الجلسة ويمسح هوية JWT');
end $$;

\echo '--- 3) فصل صلاحيات اللاعب والمشرف والمدير على profiles ---'
do $$
declare
  v_player uuid := '99999999-9999-9999-9999-999999999999';
  v_other uuid := 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
  v_moderator uuid := '88888888-8888-8888-8888-888888888888';
  v_admin uuid := '77777777-7777-7777-7777-777777777777';
  v_report bigint;
  v_rows int;
  v_profile public.profiles;
  v_stats jsonb;
begin
  -- اللاعب يعدّل ملفه الشخصي ضمن الحقول التي يرسلها التطبيق.
  perform pg_temp.act_as(v_player);
  perform pg_temp.assert(auth.uid() = v_player and
    (select role = 'player' from public.profiles where id = auth.uid())
    and not public.is_super_admin(),
    'الاختبار يعمل بهوية لاعب فعلية ولا يمنحه صلاحية المدير الأعلى');
  update public.profiles set nickname = 'ملف-محدث-ذاتيا' where id = v_player;
  get diagnostics v_rows = row_count;
  perform pg_temp.assert(v_rows = 1 and
    (select nickname = 'ملف-محدث-ذاتيا' from public.profiles where id = v_player),
    'اللاعب يستطيع تعديل حقله الشخصي');

  -- صف لاعب آخر غير مرئي/غير قابل للتحديث من سياسة الصف.
  update public.profiles set nickname = 'محاولة-غير-مصرح' where id = v_other;
  get diagnostics v_rows = row_count;
  perform pg_temp.assert(v_rows = 0, 'اللاعب لا يستطيع تعديل ملف لاعب آخر');

  -- محاولة تغيير الدور والنقاط والإحصاءات وحقول الإدارة لا تغيّر بيانات الخادم.
  update public.profiles
     set role = 'admin', total_points = 999, games_played = 99,
         games_won = 99, win_streak = 99, best_streak = 99,
         is_guest = true, deleted_at = now()
   where id = v_player;
  select * into v_profile from public.profiles where id = v_player;
  perform pg_temp.assert(v_profile.role = 'player' and v_profile.total_points = 0
    and v_profile.games_played = 0 and v_profile.games_won = 0
    and v_profile.win_streak = 0 and v_profile.best_streak = 0
    and not v_profile.is_guest and v_profile.deleted_at is null,
    'اللاعب لا يغيّر دوره أو نقاطه أو إحصاءاته أو حقول الإدارة');

  -- المشرف لا يستطيع تعديل حساسيات لاعب آخر أو ترقية نفسه/غيره.
  perform pg_temp.act_as(v_moderator);
  perform pg_temp.assert(auth.uid() = v_moderator and
    (select role = 'moderator' from public.profiles where id = auth.uid())
    and not public.is_super_admin(),
    'الاختبار يعمل بهوية مشرف فعلية ولا يساويه بالمدير الأعلى');
  update public.profiles set role = 'admin', total_points = 888
   where id = v_moderator;
  select * into v_profile from public.profiles where id = v_moderator;
  perform pg_temp.assert(v_profile.role = 'moderator' and v_profile.total_points = 0,
    'المشرف لا يرقّي نفسه ولا يغيّر نقاطه');

  update public.profiles
     set nickname = 'محاولة-مشرف', role = 'admin', total_points = 777
   where id = v_player;
  get diagnostics v_rows = row_count;
  perform pg_temp.assert(v_rows = 0,
    'المشرف لا يغيّر دور أو نقاط لاعب آخر');

  -- تبقى وظيفة معالجة البلاغات متاحة للمشرف ضمن is_admin الحالية.
  select id into v_report from public.reports
   where reporter_id = v_player and reported_id = v_other and status = 'open';
  perform public.admin_resolve_report(v_report, 'resolved'::public.report_status, null);
  perform pg_temp.assert(exists (select 1 from public.reports
    where id = v_report and status = 'resolved' and handled_by = v_moderator),
    'إجراء الإشراف المعتاد ما زال يعمل للمشرف');

  -- المدير الأعلى يحتفظ بتعديل الحقول الإدارية المقصودة.
  perform pg_temp.act_as(v_admin);
  perform pg_temp.assert(auth.uid() = v_admin and public.is_super_admin(),
    'الاختبار يعمل بهوية مدير أعلى فعلية');
  update public.profiles
     set role = 'moderator', total_points = 42, games_played = 2
   where id = v_player;
  get diagnostics v_rows = row_count;
  select * into v_profile from public.profiles where id = v_player;
  perform pg_temp.assert(v_rows = 1 and v_profile.role = 'moderator'
    and v_profile.total_points = 42 and v_profile.games_played = 2,
    'المدير الأعلى يستطيع إدارة الحقول المحمية');
  v_stats := public.admin_stats();
  perform pg_temp.assert(v_stats is not null,
    'وظيفة لوحة الإدارة ما زالت متاحة للمدير الأعلى');
end $$;

\echo '--- 4) ترقية الضيف وحذف الحساب عبر SECURITY DEFINER ---'
do $$
declare
  v_guest uuid := 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
  v_is_guest boolean;
  v_deleted_at timestamptz;
  v_nickname text;
begin
  perform pg_temp.act_as(v_guest, 'guest-upgrade@lametna.test');
  select is_guest into v_is_guest from public.profiles where id = v_guest;
  perform pg_temp.assert(v_is_guest, 'حساب الاختبار يبدأ كضيف');

  perform public.link_guest_account();
  select is_guest into v_is_guest from public.profiles where id = v_guest;
  perform pg_temp.assert(not v_is_guest,
    'SECURITY DEFINER يسمح بترقية الضيف المرتبط ببريد');

  perform public.delete_my_account();
  select deleted_at, nickname into v_deleted_at, v_nickname
    from public.profiles where id = v_guest;
  perform pg_temp.assert(v_deleted_at is not null and v_nickname like 'حساب-محذوف-%',
    'SECURITY DEFINER يسمح بحذف الحساب دون أن يمنع المشغل التحديث');
end $$;

\echo '--- 5) سرية الأدوار واحتساب النقاط عبر SECURITY DEFINER ---'
do $$
declare
  v_host uuid := '11111111-1111-1111-1111-111111111111';
  v_room public.rooms;
  v_session public.game_sessions;
  v_round uuid;
  v_result jsonb;
  v_players uuid[] := array[
    '22222222-2222-2222-2222-222222222222'::uuid,
    '33333333-3333-3333-3333-333333333333'::uuid,
    '44444444-4444-4444-4444-444444444444'::uuid,
    '55555555-5555-5555-5555-555555555555'::uuid
  ];
  v_p uuid;
  v_visible int;
  v_points int;
  v_games int;
  v_error text;
begin
  perform pg_temp.act_as(v_host);
  v_room := public.create_room('mafia', true, null, 'مافيا اختبار', 10);

  foreach v_p in array v_players loop
    perform pg_temp.act_as(v_p);
    perform public.join_room(v_room.code);
    perform public.set_ready(v_room.id, true);
  end loop;

  perform pg_temp.act_as(v_host);
  v_session := public.start_game(v_room.id);
  perform pg_temp.assert(v_session.status = 'running', 'بدأت مباراة المافيا');

  perform pg_temp.act_as_service();
  perform pg_temp.assert(
    (select count(*) from public.mafia_roles where session_id = v_session.id) = 5,
    'وُزِّع دور لكل لاعب على الخادم');
  perform pg_temp.assert(
    (select count(*) from public.mafia_roles
      where session_id = v_session.id and role = 'mafia') >= 1,
    'يوجد مافيا واحد على الأقل');

  -- لاعب عادي لا يرى إلا دوره
  perform pg_temp.act_as(v_players[1]);
  select count(*) into v_visible from public.mafia_roles where session_id = v_session.id;
  perform pg_temp.assert(v_visible = 1, 'اللاعب يرى دوره فقط (RLS)');
  perform pg_temp.assert(
    (select user_id from public.mafia_roles where session_id = v_session.id) = v_players[1],
    'الدور الظاهر هو دوره هو');

  -- الميت لا يصوّت
  perform pg_temp.act_as_service();
  update public.room_players set is_alive = false
   where room_id = v_room.id and user_id = v_players[2];
  update public.mafia_roles set is_alive = false
   where session_id = v_session.id and user_id = v_players[2];

  perform pg_temp.act_as(v_players[2]);
  v_round := (select id from public.rounds
               where session_id = v_session.id order by round_index desc limit 1);
  v_error := null;
  begin
    perform public.cast_vote(v_round, 'lynch', v_players[1]);
  exception when sqlstate 'P0001' then
    get stacked diagnostics v_error = message_text;
  end;
  perform pg_temp.assert(v_error = 'DEAD_CANNOT_VOTE',
    'الميت يُرفض برمز الخطأ DEAD_CANNOT_VOTE');

  -- جهّز نهاية موثوقة للمباراة: قيمة score تأتي من حالة اللعب، ثم تُحسم
  -- الجولة عبر resolve_round كعضو authenticated. هذا يمر عبر SECURITY DEFINER
  -- الحقيقي وينبغي أن يحدّث profiles، على عكس UPDATE مباشر من العميل.
  perform pg_temp.act_as_service();
  update public.room_players set score = 32
   where room_id = v_room.id and user_id = v_players[1];
  update public.mafia_roles set is_alive = false where session_id = v_session.id;
  update public.rounds set ends_at = now() - interval '1 second' where id = v_round;

  perform pg_temp.act_as(v_host);
  v_result := public.resolve_round(v_round);
  perform pg_temp.assert(coalesce((v_result ->> 'game_over')::boolean, false),
    'حسم الجولة أنهى المباراة عبر المسار الخادمي');

  perform pg_temp.act_as(v_players[1]);
  select total_points, games_played into v_points, v_games
    from public.profiles where id = v_players[1];
  perform pg_temp.assert(v_points = 37 and v_games = 1,
    'SECURITY DEFINER احتسب النقاط والإحصاءات للاعب');

  update public.profiles set total_points = 999999, games_played = 999
   where id = v_players[1];
  select total_points, games_played into v_points, v_games
    from public.profiles where id = v_players[1];
  perform pg_temp.assert(v_points = 37 and v_games = 1,
    'طلب authenticated مباشر لا يغير النقاط أو الإحصاءات بعد احتسابها');
end $$;

\echo '--- 6) الدردشة: الطول والروابط والكلمات الممنوعة ---'
do $$
declare
  v_host uuid := '11111111-1111-1111-1111-111111111111';
  v_room public.rooms;
  v_error text;
begin
  perform pg_temp.act_as(v_host);
  v_room := public.create_room('proverbs', true, null, 'دردشة', 6);

  v_error := null;
  begin
    perform public.send_message(v_room.id, 'تفضلوا https://spam.example.com');
  exception when sqlstate 'P0001' then
    get stacked diagnostics v_error = message_text;
  end;
  perform pg_temp.assert(v_error = 'LINKS_NOT_ALLOWED',
    'رفض الرابط برمز الخطأ LINKS_NOT_ALLOWED');

  v_error := null;
  begin
    perform public.send_message(v_room.id, 'يا غَبِي');
  exception when sqlstate 'P0001' then
    get stacked diagnostics v_error = message_text;
  end;
  perform pg_temp.assert(v_error = 'BLOCKED_CONTENT',
    'رفض المحتوى برمز الخطأ BLOCKED_CONTENT');

  v_error := null;
  begin
    perform public.send_message(v_room.id, repeat('ا', 400));
  exception when sqlstate 'P0001' then
    get stacked diagnostics v_error = message_text;
  end;
  perform pg_temp.assert(v_error = 'BAD_LENGTH',
    'رفض الرسالة الطويلة برمز الخطأ BAD_LENGTH');

  perform pg_temp.assert(
    (public.send_message(v_room.id, 'أهلًا بالجميع 👋')).id is not null,
    'الرسالة النظيفة تمر');
end $$;

\echo '--- 7) التطبيع العربي ومطابقة الإجابات ---'
do $$
begin
  perform pg_temp.assert(public.normalize_ar('أَحْمَــد') = 'احمد', 'تطبيع التشكيل والتطويل');
  perform pg_temp.assert(public.answer_matches('الضيقة', 'الضيق', array['الضيقة']),
                         'قبول رواية بديلة للمثل');
  perform pg_temp.assert(public.answer_matches('الذهب', 'ذهب', '{}', true),
                         'المطابقة المرنة تقبل الفروق البسيطة');
  perform pg_temp.assert(not public.answer_matches('', 'ذهب', '{}'), 'الإجابة الفارغة خاطئة');
end $$;

\echo '--- 8) الغرف غير النشطة تُغلق ---'
do $$
declare v_report jsonb;
begin
  perform pg_temp.act_as_service();
  update public.rooms set last_activity_at = now() - interval '5 hours',
                          expires_at = now() - interval '1 hour'
   where closed_at is null;
  v_report := public.cleanup_stale_rooms();
  perform pg_temp.assert((v_report ->> 'rooms_closed')::int > 0, 'تنظيف الغرف الخاملة يعمل');
end $$;

\echo ''
\echo '✅ كل الاختبارات نجحت — سيتم التراجع عن كل التغييرات (rollback).'

rollback;
