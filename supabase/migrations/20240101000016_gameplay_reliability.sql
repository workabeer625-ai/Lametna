-- لمّتنا / Lametna — 0016 Reliable rounds, explicit continuation and scoring
-- Apply after 0015. The server remains authoritative; clients only request transitions.

alter table public.rounds add column if not exists next_round_at timestamptz;
alter table public.game_sessions add column if not exists paused_at timestamptz;
create index if not exists rounds_transition_idx on public.rounds(next_round_at)
  where resolved_at is not null and next_round_at is not null;

create table if not exists public.round_scores (
  round_id uuid not null references public.rounds(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  points int not null default 0,
  primary key (round_id, user_id)
);
create index if not exists round_scores_user_idx on public.round_scores(user_id);
alter table public.round_scores enable row level security;
drop policy if exists round_scores_read on public.round_scores;
create policy round_scores_read on public.round_scores for select using (
  public.is_admin() or exists (select 1 from public.rounds r
    where r.id = round_scores.round_id and r.resolved_at is not null
      and public.is_room_member(public.session_room(r.session_id)))
);
revoke all on public.round_scores from anon, authenticated;
grant select on public.round_scores to authenticated;

-- Historical answers still have points; import them without overwriting new scores.
insert into public.round_scores(round_id, user_id, points)
select round_id, user_id, points from public.answers where points <> 0
on conflict (round_id, user_id) do nothing;

-- Backfill result points for historical resolved rounds where answers carried points.
update public.rounds r set result = coalesce(r.result,'{}'::jsonb) || jsonb_build_object(
  'points', (select jsonb_object_agg(rs.user_id::text,rs.points) from public.round_scores rs where rs.round_id=r.id))
where r.resolved_at is not null and not coalesce(r.result,'{}'::jsonb) ? 'points'
  and exists (select 1 from public.round_scores rs where rs.round_id=r.id);

-- Prevent duplicate votes when target_key is null (Postgres NULLs are not equal in UNIQUE).
with duplicates as (
  select id, row_number() over (partition by round_id,voter_id,kind order by created_at desc,id desc) as n
  from public.votes where target_key is null
) delete from public.votes v using duplicates d where v.id = d.id and d.n > 1;
create unique index if not exists votes_one_player_kind_null
  on public.votes(round_id,voter_id,kind) where target_key is null;

-- A finished session may award a player only once.
with duplicates as (
  select id, row_number() over (partition by session_id,user_id order by id) as n
  from public.scores where session_id is not null
) delete from public.scores s using duplicates d where s.id = d.id and d.n > 1;
create unique index if not exists scores_one_session_player
  on public.scores(session_id,user_id) where session_id is not null;

-- Recover sessions left on a resolved latest round by older clients/versions.
update public.rounds r set next_round_at = now() + interval '3 seconds'
from public.game_sessions gs
where r.session_id = gs.id and gs.status = 'running' and r.resolved_at is not null
  and r.next_round_at is null and r.round_index = gs.current_round
  and not exists (select 1 from public.rounds newer where newer.session_id = gs.id and newer.round_index > r.round_index);

create or replace function public._award(p_round uuid, p_user uuid, p_points int)
returns void language plpgsql security definer set search_path = public as $$
declare v_room uuid;
begin
  if p_user is null or p_points = 0 then return; end if;
  v_room := public.round_room(p_round);
  insert into public.round_scores(round_id, user_id, points) values (p_round,p_user,p_points)
    on conflict (round_id,user_id) do update set points = public.round_scores.points + excluded.points;
  update public.answers set points = points + p_points where round_id = p_round and user_id = p_user;
  update public.room_players set score = score + p_points
    where room_id = v_room and user_id = p_user and not is_spectator;
end $$;

create or replace function public.start_game(p_room uuid, p_rounds int default null, p_config jsonb default '{}'::jsonb)
returns public.game_sessions
language plpgsql security definer set search_path = public as $$
declare
  v_room    public.rooms;
  v_game    public.games;
  v_session public.game_sessions;
  v_count   int;
  v_players uuid[];
  v_mafia_n int;
  v_i       int;
  v_roles   mafia_role[];
  v_requested int;
begin
  if not public.is_room_host(p_room) then raise exception 'NOT_HOST'; end if;
  select * into v_room from public.rooms where id = p_room for update;
  if v_room.status not in ('waiting','finished') then raise exception 'ALREADY_STARTED'; end if;
  if exists (select 1 from public.game_sessions where room_id = p_room and status in ('pending','running')) then
    raise exception 'ALREADY_STARTED';
  end if;
  select * into v_game from public.games where key = v_room.game_key;
  v_requested := coalesce(p_rounds, (v_room.settings ->> 'rounds')::int, v_game.default_rounds);
  if v_requested < 1 or v_requested > 20 then raise exception 'INVALID_ROUNDS'; end if;

  select count(*), array_agg(user_id order by seat) into v_count, v_players
    from public.room_players
   where room_id = p_room and left_at is null and not is_spectator;

  if v_count < v_room.min_players then raise exception 'NOT_ENOUGH_PLAYERS'; end if;
  if exists (select 1 from public.room_players
              where room_id = p_room and left_at is null and not is_spectator
                and not is_ready and user_id <> v_room.host_id) then
    raise exception 'PLAYERS_NOT_READY';
  end if;

  -- reset per-match player state (supports "play again")
  update public.room_players
     set score = 0, is_alive = true, state = 'alive'
   where room_id = p_room and left_at is null;

  update public.rooms set status = 'playing' where id = p_room;

  insert into public.game_sessions (room_id, game_key, status, total_rounds, config)
  values (p_room, v_room.game_key, 'running',
          v_requested,
          coalesce(v_room.settings,'{}'::jsonb) || coalesce(p_config,'{}'::jsonb))
  returning * into v_session;

  -- Mafia: roles are assigned HERE, on the server, and never leave the DB
  -- except to their own owner (see RLS policy on mafia_roles).
  if v_room.game_key in ('mafia','wink') then
    if v_room.game_key = 'wink' then
      v_mafia_n := 1;                       -- غمّاز واحد فقط
    else
      v_mafia_n := case when v_count >= 10 then 3 when v_count >= 7 then 2 else 1 end;
    end if;
    v_roles := array_fill('citizen'::mafia_role, array[v_count]);
    for v_i in 1..v_mafia_n loop v_roles[v_i] := 'mafia'; end loop;
    if v_room.game_key = 'mafia' then     -- الأدوار الخاصة في المافيا فقط
      if v_count >= 5 then v_roles[v_mafia_n + 1] := 'doctor'; end if;
      if v_count >= 5 then v_roles[v_mafia_n + 2] := 'detective'; end if;
      if v_count >= 10 then v_roles[v_mafia_n + 3] := 'guard'; end if;
    end if;
    -- Fisher-Yates style shuffle over the player array
    select array_agg(uid order by random()) into v_players from unnest(v_players) as t(uid);
    for v_i in 1..v_count loop
      insert into public.mafia_roles (session_id, user_id, role)
      values (v_session.id, v_players[v_i], v_roles[v_i]);
    end loop;
    update public.game_sessions
       set total_rounds = 40,  -- mafia ends on a win condition, not a round count
           config = v_session.config || jsonb_build_object('mafia_count', v_mafia_n)
     where id = v_session.id
     returning * into v_session;
  end if;

  perform public._begin_round(v_session.id, 1);
  v_session.current_round := 1;
  perform public.log_audit('game.start','session', v_session.id::text,
                           jsonb_build_object('game', v_room.game_key, 'players', v_count));
  return v_session;
end $$;

create or replace function public._begin_round(p_session uuid, p_index int)
returns public.rounds
language plpgsql security definer set search_path = public as $$
declare
  v_s        public.game_sessions;
  v_game     public.games;
  v_room     public.rooms;
  v_round    public.rounds;
  v_seconds  int;
  v_prompt   jsonb := '{}'::jsonb;
  v_secret   jsonb := '{}'::jsonb;
  v_phase    round_phase := 'collecting';
  v_letters  constant text[] := array['ا','ب','ت','ج','ح','خ','د','ر','س','ش','ص','ط','ع','ف','ق','ك','ل','م','ن','ه','و','ي'];
  v_q        public.questions;
  v_players  uuid[];
  v_liar     uuid;
  v_assign   jsonb := '{}'::jsonb;
  v_pid      uuid;
  v_i        int := 0;
  v_spot     uuid;
  v_existing public.rounds;
begin
  select * into v_s from public.game_sessions where id = p_session;
  if not found or v_s.status <> 'running' then raise exception 'SESSION_NOT_RUNNING'; end if;
  if p_index < 1 or p_index > v_s.total_rounds then raise exception 'INVALID_ROUND'; end if;
  select * into v_existing from public.rounds where session_id = p_session and round_index = p_index;
  if found then return v_existing; end if;
  select * into v_room from public.rooms where id = v_s.room_id;
  select * into v_game from public.games where key = v_s.game_key;
  v_seconds := greatest(15, least(600, coalesce((v_s.config ->> 'round_seconds')::int, v_game.round_seconds, 60)));

  select array_agg(user_id order by seat) into v_players
    from public.room_players
   where room_id = v_s.room_id and left_at is null and not is_spectator and is_alive;

  if v_s.game_key = 'animal_plant_object' then
    v_prompt := jsonb_build_object(
      'stage','answer',
      'letter', coalesce((select letter from unnest(v_letters) as l(letter)
        where letter <> all(coalesce((select array_agg(r.prompt ->> 'letter') from public.rounds r
          where r.session_id = p_session and r.prompt ? 'letter'), '{}'::text[]))
        order by random() limit 1), v_letters[1 + floor(random() * array_length(v_letters,1))::int]),
      'categories', coalesce(v_s.config -> 'categories',
        '["name","animal","plant","object","country","city","food","job"]'::jsonb)
    );

  elsif v_s.game_key in ('mafia','wink') then
    if p_index % 2 = 1 then
      v_phase := 'night';
      v_seconds := greatest(15, least(600, coalesce((v_s.config ->> 'night_seconds')::int, 45)));
      v_prompt := jsonb_build_object('stage','night','cycle', (p_index + 1) / 2);
    else
      v_phase := 'voting';
      v_seconds := greatest(15, least(600, coalesce((v_s.config ->> 'day_seconds')::int, 120)));
      v_prompt := jsonb_build_object('stage','day','cycle', p_index / 2);
    end if;

  elsif v_s.game_key in ('true_false','guess_word','proverbs','who_am_i','capitals','flags','riddles','islamic','sports','history','emoji_puzzle','fast_math') then
    select * into v_q from public.questions
     where game_key = v_s.game_key and is_active and locale = v_room.locale
       and id <> all (coalesce(
             (select array_agg((r.prompt ->> 'question_id')::bigint)
                from public.rounds r
               where r.session_id = p_session and r.prompt ? 'question_id' and r.prompt ->> 'question_id' is not null), '{}'::bigint[]))
     order by random() limit 1;
    if v_q.id is null then
      select * into v_q from public.questions
       where game_key = v_s.game_key and is_active order by random() limit 1;
    end if;
    if v_q.id is null then raise exception 'NO_CONTENT_FOR_GAME'; end if;

    v_prompt := jsonb_build_object(
      'stage','answer',
      'question_id', v_q.id,
      'body', v_q.body,
      'choices', v_q.choices,
      -- guess_word reveals hints progressively on the client using a server clock
      'hints', case when v_s.game_key in ('guess_word','riddles','who_am_i','emoji_puzzle') then to_jsonb(v_q.hints) else '[]'::jsonb end,
      'metadata', v_q.metadata
    );
    v_secret := jsonb_build_object('answer', v_q.answer, 'alt', to_jsonb(v_q.alt_answers));

  elsif v_s.game_key in ('liar','secret_job','spy') then
    select * into v_q from public.questions where game_key = v_s.game_key and is_active
       and locale = v_room.locale and id <> all (coalesce((select array_agg((r.prompt ->> 'question_id')::bigint)
         from public.rounds r where r.session_id = p_session and r.prompt ? 'question_id' and r.prompt ->> 'question_id' is not null), '{}'::bigint[]))
     order by random() limit 1;
    if v_q.id is null then
      select * into v_q from public.questions where game_key = v_s.game_key and is_active
       order by random() limit 1;
    end if;
    if v_q.id is null then raise exception 'NO_CONTENT_FOR_GAME'; end if;
    if coalesce(array_length(v_players,1),0) = 0 then raise exception 'NOT_ENOUGH_PLAYERS'; end if;
    v_liar := v_players[1 + floor(random() * array_length(v_players,1))::int];
    foreach v_pid in array v_players loop
      v_assign := v_assign || jsonb_build_object(
        v_pid::text,
        case when v_pid = v_liar then coalesce(v_q.metadata ->> 'decoy', '') else v_q.body end);
    end loop;
    v_prompt := jsonb_build_object('stage','describe', 'question_id', v_q.id,
      'category', coalesce(v_q.metadata ->> 'category',''));
    v_secret := jsonb_build_object('liar', v_liar, 'word', v_q.body, 'assignments', v_assign);

  elsif v_s.game_key in ('group_story','best_answer') then
    select * into v_q from public.questions where game_key = v_s.game_key and is_active
       and locale = v_room.locale and id <> all (coalesce((select array_agg((r.prompt ->> 'question_id')::bigint)
         from public.rounds r where r.session_id = p_session and r.prompt ? 'question_id' and r.prompt ->> 'question_id' is not null), '{}'::bigint[]))
     order by random() limit 1;
    if v_q.id is null then
      select * into v_q from public.questions where game_key = v_s.game_key and is_active order by random() limit 1;
    end if;
    v_prompt := jsonb_build_object('stage','write', 'question_id', v_q.id,
      'opening', coalesce(v_q.body, case when v_room.locale = 'en' then 'Once upon a time…' else 'كان يا ما كان…' end));

  -- ---------- مين فينا؟ (تصويت على لاعب) ----------------------
  elsif v_s.game_key = 'most_likely' then
    select * into v_q from public.questions
     where game_key = v_s.game_key and is_active and locale = v_room.locale
       and id <> all (coalesce(
             (select array_agg((r.prompt ->> 'question_id')::bigint)
                from public.rounds r
               where r.session_id = p_session and r.prompt ? 'question_id' and r.prompt ->> 'question_id' is not null), '{}'::bigint[]))
     order by random() limit 1;
    if v_q.id is null then
      select * into v_q from public.questions
       where game_key = v_s.game_key and is_active order by random() limit 1;
    end if;
    if v_q.id is null then raise exception 'NO_CONTENT_FOR_GAME'; end if;
    v_phase  := 'voting';
    v_prompt := jsonb_build_object('stage','vote_player',
                  'question_id', v_q.id, 'body', v_q.body);

  -- ---------- أنا ما سويت قط / لو خيّروك ----------------------
  elsif v_s.game_key in ('never_have_i','would_you_rather') then
    select * into v_q from public.questions
     where game_key = v_s.game_key and is_active and locale = v_room.locale
       and id <> all (coalesce(
             (select array_agg((r.prompt ->> 'question_id')::bigint)
                from public.rounds r
               where r.session_id = p_session and r.prompt ? 'question_id' and r.prompt ->> 'question_id' is not null), '{}'::bigint[]))
     order by random() limit 1;
    if v_q.id is null then
      select * into v_q from public.questions
       where game_key = v_s.game_key and is_active order by random() limit 1;
    end if;
    if v_q.id is null then raise exception 'NO_CONTENT_FOR_GAME'; end if;
    v_prompt := jsonb_build_object('stage','answer',
                  'question_id', v_q.id, 'body', v_q.body,
                  'choices', coalesce(v_q.choices, '["نعم","لا"]'::jsonb));

  -- ---------- من صاحب الاعتراف؟ (كتابة ثم تخمين) --------------
  elsif v_s.game_key = 'confessions' then
    select * into v_q from public.questions
     where game_key = v_s.game_key and is_active and locale = v_room.locale
       and id <> all (coalesce(
             (select array_agg((r.prompt ->> 'question_id')::bigint)
                from public.rounds r
               where r.session_id = p_session and r.prompt ? 'question_id' and r.prompt ->> 'question_id' is not null), '{}'::bigint[]))
     order by random() limit 1;
    if v_q.id is null then
      select * into v_q from public.questions
       where game_key = v_s.game_key and is_active order by random() limit 1;
    end if;
    if v_q.id is null then raise exception 'NO_CONTENT_FOR_GAME'; end if;
    v_prompt := jsonb_build_object('stage','write',
                  'question_id', v_q.id, 'body', v_q.body);

  -- ---------- صراحة (كرسي الاعتراف بالتناوب) ------------------
  elsif v_s.game_key = 'truth' then
    select * into v_q from public.questions
     where game_key = v_s.game_key and is_active and locale = v_room.locale
       and id <> all (coalesce(
             (select array_agg((r.prompt ->> 'question_id')::bigint)
                from public.rounds r
               where r.session_id = p_session and r.prompt ? 'question_id' and r.prompt ->> 'question_id' is not null), '{}'::bigint[]))
     order by random() limit 1;
    if v_q.id is null then
      select * into v_q from public.questions
       where game_key = v_s.game_key and is_active order by random() limit 1;
    end if;
    if v_q.id is null then raise exception 'NO_CONTENT_FOR_GAME'; end if;
    if coalesce(array_length(v_players,1),0) = 0 then raise exception 'NOT_ENOUGH_PLAYERS'; end if;
    v_spot := v_players[1 + ((p_index - 1) % array_length(v_players,1))];
    v_prompt := jsonb_build_object('stage','spotlight',
                  'question_id', v_q.id, 'body', v_q.body,
                  'spotlight', v_spot,
                  'spotlight_nickname',
                    (select nickname from public.profiles where id = v_spot));

  else
    raise exception 'UNKNOWN_GAME %', v_s.game_key;
  end if;

  insert into public.rounds (session_id, round_index, phase, prompt, secret_data, starts_at, ends_at)
  values (p_session, p_index, v_phase, v_prompt, v_secret, now(), now() + make_interval(secs => v_seconds))
  on conflict (session_id, round_index) do update set round_index = excluded.round_index
  returning * into v_round;

  update public.game_sessions set current_round = p_index where id = p_session;
  perform public.touch_room(v_s.room_id);
  return v_round;
end $$;

create or replace function public._finish_session(p_session uuid, p_winners uuid[], p_reason text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_s      public.game_sessions;
  v_result jsonb;
  v_rp     record;
  v_win    boolean;
begin
  select * into v_s from public.game_sessions where id = p_session for update;
  if v_s.status = 'finished' then return v_s.result; end if;
  if v_s.status <> 'running' then return coalesce(v_s.result,'{}'::jsonb); end if;

  if p_winners is null or array_length(p_winners,1) is null then
    select array_agg(user_id) into p_winners from (
      select user_id from public.room_players
       where room_id = v_s.room_id and left_at is null and not is_spectator
       and score = (select max(score) from public.room_players
         where room_id = v_s.room_id and left_at is null and not is_spectator)
    ) t;
  end if;

  select jsonb_build_object(
           'reason', p_reason,
           'winners', to_jsonb(coalesce(p_winners,'{}'::uuid[])),
           'standings', coalesce(jsonb_agg(jsonb_build_object(
              'user_id', rp.user_id, 'nickname', p.nickname,
              'avatar_key', p.avatar_key, 'score', rp.score)
              order by rp.score desc, p.nickname, rp.user_id), '[]'::jsonb))
    into v_result
    from public.room_players rp
    join public.profiles p on p.id = rp.user_id
   where rp.room_id = v_s.room_id and not rp.is_spectator;

  for v_rp in
    select user_id, score from public.room_players
     where room_id = v_s.room_id and not is_spectator
  loop
    v_win := v_rp.user_id = any(coalesce(p_winners,'{}'::uuid[]));
    insert into public.scores (user_id, session_id, game_key, points, is_win)
    values (v_rp.user_id, p_session, v_s.game_key, greatest(v_rp.score, 0), v_win)
    on conflict (session_id,user_id) where session_id is not null do nothing;
    if not found then continue; end if;

    update public.profiles
       set total_points = total_points + greatest(v_rp.score, 0),
           games_played = games_played + 1,
           games_won    = games_won + (case when v_win then 1 else 0 end),
           win_streak   = case when v_win then win_streak + 1 else 0 end,
           best_streak  = greatest(best_streak, case when v_win then win_streak + 1 else 0 end)
     where id = v_rp.user_id;

    perform public._evaluate_achievements(v_rp.user_id, v_s.game_key, v_win);
  end loop;

  update public.game_sessions set status = 'finished', ended_at = now(), paused_at = null, result = v_result
   where id = p_session;
  update public.rooms set status = 'finished' where id = v_s.room_id;
  update public.rounds set next_round_at = null where session_id = p_session;
  update public.room_players set is_ready = false where room_id = v_s.room_id;

  insert into public.messages (room_id, is_system, body) values (v_s.room_id, true, 'انتهت المباراة');
  perform public.log_audit('game.finish','session', p_session::text, jsonb_build_object('reason', p_reason));
  return v_result;
end $$;

-- ---------- mafia win check ------------------------------------

create or replace function public.resolve_round(p_round uuid)
returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_round   public.rounds;
  v_s       public.game_sessions;
  v_room    uuid;
  v_alive   int;
  v_submitted int;
  v_result  jsonb := '{}'::jsonb;
  v_stage   text;
  v_letter  text;
  v_cats    text[];
  v_cat     text;
  v_ans     record;
  v_val     text;
  v_norm    text;
  v_dups    jsonb;
  v_pts     int;
  v_rank    int;
  v_killed  uuid;
  v_saved   boolean := false;
  v_lynched uuid;
  v_top     int;
  v_winner  text;
  v_liar    uuid;
  v_accused uuid;
  v_correct boolean;
  v_fuzzy   boolean;
  v_author  uuid;
  v_spot    uuid;
  v_likes   int;
  v_session_id uuid;
  v_kind    public.vote_kind;
  v_complete boolean;
begin
  select r.session_id, gs.room_id into v_session_id, v_room
    from public.rounds r join public.game_sessions gs on gs.id = r.session_id where r.id = p_round;
  if not found then raise exception 'ROUND_NOT_FOUND'; end if;
  perform 1 from public.rooms where id = v_room for update;
  select * into v_s from public.game_sessions where id = v_session_id for update;
  select * into v_round from public.rounds where id = p_round for update;
  if v_round.resolved_at is not null then
    return coalesce(v_round.result, '{}'::jsonb) || jsonb_build_object('resolved', true, 'next_round_at', v_round.next_round_at);
  end if;
  if v_s.status <> 'running' then return jsonb_build_object('closed', true); end if;
  if v_s.paused_at is not null then return jsonb_build_object('paused', true); end if;
  if v_round.round_index <> v_s.current_round then return jsonb_build_object('stale', true); end if;
  if not public.is_room_member(v_room) and not public.is_admin() then
    -- also allow the service role (Edge Function cron) which has no auth.uid()
    if auth.uid() is not null then raise exception 'NOT_A_MEMBER'; end if;
  end if;

  select count(*) into v_alive from public.room_players
   where room_id = v_room and left_at is null and not is_spectator and is_alive;

  v_stage := coalesce(v_round.prompt ->> 'stage', 'answer');

  -- Early resolution is allowed only when everyone who *can* act has acted.
  if now() < v_round.ends_at then
    if v_stage in ('answer','describe','write') then
      select count(distinct a.user_id) into v_submitted from public.answers a join public.room_players rp
        on rp.room_id = v_room and rp.user_id = a.user_id and rp.left_at is null and not rp.is_spectator and rp.is_alive
       where a.round_id = p_round;
    elsif v_stage = 'spotlight' then
      -- صراحة: لا ينتظر إلا صاحب كرسي الاعتراف
      select count(*) into v_submitted from public.answers
       where round_id = p_round and user_id = (v_round.prompt ->> 'spotlight')::uuid;
      v_alive := 1;
    elsif v_stage in ('vote','day','vote_player','guess','rate') then
      v_kind := case when v_stage = 'day' then 'lynch'::public.vote_kind
        when v_stage = 'rate' then 'validate_answer'::public.vote_kind
        when v_stage in ('guess','vote_player') then 'best_answer'::public.vote_kind
        when v_s.game_key in ('liar','secret_job','spy') then 'liar'::public.vote_kind
        else 'story_line'::public.vote_kind end;
      select count(distinct v.voter_id) into v_submitted from public.votes v join public.room_players rp
        on rp.room_id = v_room and rp.user_id = v.voter_id and rp.left_at is null and not rp.is_spectator and rp.is_alive
       where v.round_id = p_round and v.kind = v_kind;
      if v_stage = 'rate' then v_alive := greatest(0, v_alive - 1); end if;
    elsif v_stage = 'night' then
      select count(distinct actor_id) into v_submitted from public.mafia_actions where round_id = p_round;
      select count(*) into v_alive from public.mafia_roles
       where session_id = v_s.id and is_alive and role <> 'citizen';
    else
      v_submitted := 0;
    end if;
    if v_alive > 0 and v_submitted < v_alive then
      return jsonb_build_object('pending', true, 'ends_at', v_round.ends_at);
    end if;
  end if;

  -- =========================================================
  -- جماد حيوان نبات  /  Animal-Plant-Object
  -- =========================================================
  if v_s.game_key = 'animal_plant_object' then
    v_letter := v_round.prompt ->> 'letter';
    select array_agg(value::text) into v_cats
      from jsonb_array_elements_text(v_round.prompt -> 'categories') as t(value);

    v_dups := '{}'::jsonb;
    foreach v_cat in array v_cats loop
      -- count normalised duplicates per category
      v_dups := v_dups || jsonb_build_object(v_cat, coalesce((
        select jsonb_object_agg(n, c) from (
          select public.normalize_ar(a.payload ->> v_cat) as n, count(*) as c
            from public.answers a
           where a.round_id = p_round and coalesce(a.payload ->> v_cat,'') <> ''
           group by 1
        ) d), '{}'::jsonb));
    end loop;

    for v_ans in select * from public.answers where round_id = p_round loop
      v_pts := 0;
      foreach v_cat in array v_cats loop
        v_val  := coalesce(v_ans.payload ->> v_cat, '');
        v_norm := public.normalize_ar(v_val);
        if v_norm <> '' and left(v_norm, 1) = public.normalize_ar(v_letter) then
          if coalesce(((v_dups -> v_cat) ->> v_norm)::int, 1) > 1 then
            v_pts := v_pts + 5;
          else
            v_pts := v_pts + 10;
          end if;
        end if;
      end loop;
      perform public._award(p_round, v_ans.user_id, v_pts);
    end loop;

    -- bonus only for the first answer that fills every category correctly by initial letter
    if coalesce((v_s.config ->> 'speed_bonus')::boolean, true) then
      for v_ans in select * from public.answers where round_id = p_round
        order by elapsed_ms asc nulls last, created_at asc, user_id
      loop
        v_complete := true;
        foreach v_cat in array v_cats loop
          v_val := public.normalize_ar(v_ans.payload ->> v_cat);
          if v_val = '' or left(v_val,1) <> public.normalize_ar(v_letter) then v_complete := false; end if;
        end loop;
        if v_complete then
          perform public._award(p_round, v_ans.user_id, 5);
          exit;
        end if;
      end loop;
    end if;

    select jsonb_build_object('stage','scored','letter', v_letter,
             'answers', coalesce(jsonb_agg(jsonb_build_object(
               'user_id', a.user_id, 'nickname', p.nickname,
               'payload', a.payload, 'points', a.points) order by a.points desc), '[]'::jsonb))
      into v_result
      from public.answers a join public.profiles p on p.id = a.user_id
     where a.round_id = p_round;

  -- =========================================================
  -- صح/خطأ، خمن الكلمة، الأمثال، من أنا  (single correct answer)
  -- =========================================================
  elsif v_s.game_key in ('true_false','guess_word','proverbs','who_am_i','capitals','flags','riddles','islamic','sports','history','emoji_puzzle','fast_math') then
    v_fuzzy := v_s.game_key in ('proverbs','who_am_i','guess_word','riddles','emoji_puzzle');
    v_rank := 0;
    for v_ans in
      select a.*, p.nickname from public.answers a join public.profiles p on p.id = a.user_id
       where a.round_id = p_round order by a.elapsed_ms asc nulls last
    loop
      v_correct := public.answer_matches(
        v_ans.payload ->> 'value',
        v_round.secret_data ->> 'answer',
        (select array_agg(x) from jsonb_array_elements_text(coalesce(v_round.secret_data -> 'alt','[]'::jsonb)) t(x)),
        v_fuzzy);
      if v_correct then
        v_rank := v_rank + 1;
        v_pts := 10 + case v_rank when 1 then 5 when 2 then 3 when 3 then 1 else 0 end;
      else
        v_pts := 0;
      end if;
      perform public._award(p_round, v_ans.user_id, v_pts);
      update public.answers set payload = payload || jsonb_build_object('correct', v_correct)
       where id = v_ans.id;
    end loop;

    select jsonb_build_object('stage','scored',
             'correct_answer', v_round.secret_data ->> 'answer',
             'answers', coalesce(jsonb_agg(jsonb_build_object(
               'user_id', a.user_id, 'nickname', p.nickname,
               'value', a.payload ->> 'value',
               'correct', coalesce((a.payload ->> 'correct')::boolean,false),
               'points', a.points) order by a.points desc), '[]'::jsonb))
      into v_result
      from public.answers a join public.profiles p on p.id = a.user_id
     where a.round_id = p_round;

  -- =========================================================
  -- الكذاب بيننا  /  The liar among us  (2 stages)
  -- =========================================================
  elsif v_s.game_key in ('liar','secret_job','spy') then
    if v_stage = 'describe' then
      update public.rounds
         set prompt = prompt || jsonb_build_object('stage','vote',
                        'descriptions', coalesce((
                          select jsonb_agg(jsonb_build_object(
                                   'user_id', a.user_id, 'nickname', p.nickname,
                                   'text', a.payload ->> 'value'))
                            from public.answers a join public.profiles p on p.id = a.user_id
                           where a.round_id = p_round), '[]'::jsonb)),
             ends_at = now() + interval '60 seconds', starts_at = now(), phase = 'voting'
       where id = p_round;
      perform public.touch_room(v_room);
      return jsonb_build_object('stage','vote','advanced', true);
    end if;

    v_liar := (v_round.secret_data ->> 'liar')::uuid;
    select target_user, count(*) into v_accused, v_top from public.votes
     where round_id = p_round and kind = 'liar' and target_user is not null
     group by target_user order by count(*) desc, random() limit 1;

    for v_ans in select voter_id, target_user from public.votes where round_id = p_round and kind = 'liar' loop
      if v_ans.target_user = v_liar then perform public._award(p_round, v_ans.voter_id, 10); end if;
    end loop;
    if v_top is null or v_top * 2 <= (select count(*) from public.votes where round_id = p_round and kind = 'liar') then
      v_accused := null;
    end if;
    if v_accused is distinct from v_liar then
      perform public._award(p_round, v_liar, 20);
    end if;

    v_result := jsonb_build_object('stage','scored',
      'liar', v_liar, 'word', v_round.secret_data ->> 'word',
      'accused', v_accused, 'caught', (v_accused is not null and v_accused = v_liar));

  -- =========================================================
  -- القصة الجماعية  /  Group story  (write → vote)
  -- =========================================================
  elsif v_s.game_key in ('group_story','best_answer') then
    if v_stage = 'write' then
      update public.rounds
         set prompt = prompt || jsonb_build_object('stage','vote',
                        'lines', coalesce((
                          select jsonb_agg(jsonb_build_object(
                                   'user_id', a.user_id, 'nickname', p.nickname,
                                   'text', a.payload ->> 'value') order by a.created_at)
                            from public.answers a join public.profiles p on p.id = a.user_id
                           where a.round_id = p_round), '[]'::jsonb)),
             ends_at = now() + interval '45 seconds', starts_at = now(), phase = 'voting'
       where id = p_round;
      perform public.touch_room(v_room);
      return jsonb_build_object('stage','vote','advanced', true);
    end if;

    for v_ans in select a.user_id, count(v.id) as votes
                   from public.answers a
                   left join public.votes v on v.round_id = p_round
                        and v.kind = 'story_line' and v.target_user = a.user_id
                  where a.round_id = p_round group by a.user_id
    loop
      perform public._award(p_round, v_ans.user_id, 5 + (v_ans.votes * 5)::int);
    end loop;

    select jsonb_build_object('stage','scored','lines', v_round.prompt -> 'lines',
             'best', (select v.target_user from public.votes v
                       where v.round_id = p_round and v.kind = 'story_line'
                       group by v.target_user order by count(*) desc limit 1))
      into v_result;

  -- =========================================================
  -- المافيا  /  Mafia
  -- =========================================================
  elsif v_s.game_key in ('mafia','wink') then
    if v_round.phase = 'night' then
      -- mafia pick by internal majority; ties broken randomly
      select target_id into v_killed from public.mafia_actions
       where round_id = p_round and action = 'kill'
       group by target_id order by count(*) desc, random() limit 1;

      if v_killed is not null then
        v_saved := exists (select 1 from public.mafia_actions
                            where round_id = p_round and action in ('heal','protect')
                              and target_id = v_killed);
        if v_saved then
          perform public._award(p_round, a.actor_id, 10) from public.mafia_actions a
            where a.round_id = p_round and a.action in ('heal','protect') and a.target_id = v_killed;
        else
          update public.mafia_roles set is_alive = false, died_round = v_round.round_index
           where session_id = v_s.id and user_id = v_killed;
          update public.room_players set is_alive = false, state = 'dead'
           where room_id = v_room and user_id = v_killed;
        end if;
      end if;

      perform public._award(p_round, a.actor_id, 10) from public.mafia_actions a
        join public.mafia_roles mr on mr.session_id = v_s.id and mr.user_id = a.target_id and mr.role = 'mafia'
        where a.round_id = p_round and a.action = 'investigate'
          and not exists (select 1 from public.mafia_actions previous join public.rounds pr on pr.id = previous.round_id
            where pr.session_id = v_s.id and pr.round_index < v_round.round_index
              and previous.actor_id = a.actor_id and previous.action = 'investigate' and previous.target_id = a.target_id);

      v_result := jsonb_build_object(
        'stage','night_result',
        'killed', case when v_killed is not null and not v_saved then v_killed else null end,
        'killed_nickname', case when v_killed is not null and not v_saved
                                then (select nickname from public.profiles where id = v_killed) end,
        'saved', v_saved);
    else
      -- day: lynch by plurality; a tie means nobody is lynched
      select target_user, count(*) into v_lynched, v_top from public.votes
       where round_id = p_round and kind = 'lynch' and target_user is not null
       group by target_user order by count(*) desc limit 1;

      if v_lynched is not null and (
           select count(*) from (
             select count(*) c from public.votes
              where round_id = p_round and kind = 'lynch' and target_user is not null
              group by target_user having count(*) = v_top) t) > 1 then
        v_lynched := null; -- tie
      end if;

      if v_lynched is not null then
        update public.mafia_roles set is_alive = false, died_round = v_round.round_index, revealed = true
         where session_id = v_s.id and user_id = v_lynched;
        update public.room_players set is_alive = false, state = 'dead'
         where room_id = v_room and user_id = v_lynched;
      end if;

      v_result := jsonb_build_object(
        'stage','day_result', 'lynched', v_lynched,
        'lynched_nickname', (select nickname from public.profiles where id = v_lynched),
        'lynched_role', (select role from public.mafia_roles
                          where session_id = v_s.id and user_id = v_lynched),
        'votes', coalesce((select jsonb_agg(jsonb_build_object('target', target_user, 'count', c))
                             from (select target_user, count(*) c from public.votes
                                    where round_id = p_round and kind = 'lynch'
                                    group by target_user) t), '[]'::jsonb));
    end if;

    -- survival points
    perform public._award(p_round, rp.user_id, 5) from public.room_players rp
     where rp.room_id = v_room and rp.is_alive and not rp.is_spectator and rp.left_at is null;

  -- =========================================================
  -- مين فينا؟  /  Most likely to
  -- =========================================================
  elsif v_s.game_key = 'most_likely' then
    select target_user, count(*) into v_accused, v_top from public.votes
     where round_id = p_round and kind = 'best_answer' and target_user is not null
     group by target_user order by count(*) desc, random() limit 1;

    perform public._award(p_round, v.voter_id, 3) from public.votes v
      where v.round_id = p_round and v.kind = 'best_answer';
    if v_accused is not null then perform public._award(p_round, v_accused, 10); end if;

    v_result := jsonb_build_object('stage','scored',
      'body', v_round.prompt ->> 'body',
      'winner', v_accused,
      'winner_nickname', (select nickname from public.profiles where id = v_accused),
      'votes', coalesce((
        select jsonb_agg(jsonb_build_object(
                 'user_id', t.target_user,
                 'nickname', (select nickname from public.profiles where id = t.target_user),
                 'count', t.c) order by t.c desc)
          from (select target_user, count(*) c from public.votes
                 where round_id = p_round and kind = 'best_answer' and target_user is not null
                 group by target_user) t), '[]'::jsonb));

  -- =========================================================
  -- أنا ما سويت قط / لو خيّروك  (كشف الاختيارات، بلا صواب وخطأ)
  -- =========================================================
  elsif v_s.game_key in ('never_have_i','would_you_rather') then
    for v_ans in select user_id from public.answers where round_id = p_round loop
      perform public._award(p_round, v_ans.user_id, 5);
    end loop;

    select jsonb_build_object('stage','scored',
             'body', v_round.prompt ->> 'body',
             'answers', coalesce(jsonb_agg(jsonb_build_object(
                'user_id', a.user_id, 'nickname', p.nickname,
                'value', a.payload ->> 'value')), '[]'::jsonb),
             'tally', coalesce((
                select jsonb_object_agg(t.v, t.c) from (
                  select coalesce(a2.payload ->> 'value','—') as v, count(*) as c
                    from public.answers a2 where a2.round_id = p_round group by 1) t),
                '{}'::jsonb))
      into v_result
      from public.answers a join public.profiles p on p.id = a.user_id
     where a.round_id = p_round;

  -- =========================================================
  -- من صاحب الاعتراف؟  (كتابة → تخمين)
  -- =========================================================
  elsif v_s.game_key = 'confessions' then
    if v_stage = 'write' then
      select a.user_id, a.payload ->> 'value' into v_author, v_val
        from public.answers a where a.round_id = p_round order by random() limit 1;
      if v_author is not null then
        update public.rounds
           set prompt = prompt || jsonb_build_object('stage','guess','confession', v_val),
               secret_data = secret_data || jsonb_build_object('author', v_author),
               ends_at = now() + interval '60 seconds', starts_at = now(), phase = 'voting'
         where id = p_round;
        perform public.touch_room(v_room);
        return jsonb_build_object('stage','guess','advanced', true);
      end if;
      v_result := jsonb_build_object('stage','scored','skipped', true);
    else
      v_author := (v_round.secret_data ->> 'author')::uuid;
      perform public._award(p_round, v.voter_id, 10) from public.votes v
        where v.round_id = p_round and v.kind = 'best_answer' and v.target_user = v_author;
      if not exists (select 1 from public.votes
                      where round_id = p_round and kind = 'best_answer'
                        and target_user = v_author) then
        perform public._award(p_round, v_author, 15);
      end if;
      v_result := jsonb_build_object('stage','scored',
        'author', v_author,
        'author_nickname', (select nickname from public.profiles where id = v_author),
        'confession', v_round.prompt ->> 'confession');
    end if;

  -- =========================================================
  -- صراحة  (كرسي الاعتراف → تقييم)
  -- =========================================================
  elsif v_s.game_key = 'truth' then
    v_spot := (v_round.prompt ->> 'spotlight')::uuid;
    if v_stage = 'spotlight' then
      update public.rounds
         set prompt = prompt || jsonb_build_object('stage','rate',
               'answer_text', coalesce((select a.payload ->> 'value' from public.answers a
                                         where a.round_id = p_round and a.user_id = v_spot limit 1), '')),
             ends_at = now() + interval '45 seconds', starts_at = now(), phase = 'voting'
       where id = p_round;
      perform public.touch_room(v_room);
      return jsonb_build_object('stage','rate','advanced', true);
    end if;

    select count(*) into v_likes from public.votes
     where round_id = p_round and kind = 'validate_answer' and coalesce(value, false);

    if exists (select 1 from public.answers a where a.round_id = p_round and a.user_id = v_spot) then
      perform public._award(p_round, v_spot, 5 + (v_likes * 5));
    end if;
    perform public._award(p_round, v.voter_id, 3) from public.votes v
      where v.round_id = p_round and v.kind = 'validate_answer';

    v_result := jsonb_build_object('stage','scored',
      'spotlight', v_spot,
      'spotlight_nickname', (select nickname from public.profiles where id = v_spot),
      'body', v_round.prompt ->> 'body',
      'answer_text', v_round.prompt ->> 'answer_text',
      'likes', v_likes);
  end if;

  -- A resolved round stays visible until the explicit transition deadline.
  -- Points are stored independently from answers, including vote-only games.
  if v_s.game_key in ('mafia','wink') then
    v_winner := public._mafia_check_win(v_s.id);
    if v_winner is not null then
      perform public._award(p_round, mr.user_id, 20) from public.mafia_roles mr
        where mr.session_id = v_s.id and ((v_winner = 'mafia' and mr.role = 'mafia') or (v_winner = 'citizens' and mr.role <> 'mafia'));
      v_result := v_result || jsonb_build_object('game_over', true, 'winning_side', v_winner);
    end if;
  end if;
  if v_round.round_index >= v_s.total_rounds then
    v_result := v_result || jsonb_build_object('game_over', true);
  end if;
  v_result := v_result || jsonb_build_object(
    'points', coalesce((select jsonb_object_agg(rs.user_id::text, rs.points)
      from public.round_scores rs where rs.round_id = p_round), '{}'::jsonb));
  update public.rounds
     set resolved_at = now(), phase = 'revealed', result = v_result,
         next_round_at = now() + interval '7 seconds'
   where id = p_round returning * into v_round;
  perform public.touch_room(v_room);
  return coalesce(v_round.result, '{}'::jsonb) || jsonb_build_object(
    'resolved', true, 'next_round_at', v_round.next_round_at);
end $$;


-- Advance only the latest resolved round. Any room member can continue, so a disconnected host
-- never blocks the match. The caller cannot choose a round or award points.
create or replace function public.advance_round(p_session uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_s public.game_sessions;
  v_round public.rounds;
  v_room public.rooms;
  v_next public.rounds;
  v_winners uuid[];
  v_side text;
  v_result jsonb;
begin
  select * into v_s from public.game_sessions where id = p_session;
  if not found then raise exception 'SESSION_NOT_FOUND'; end if;
  select * into v_room from public.rooms where id = v_s.room_id for update;
  if not public.is_room_member(v_s.room_id) and not public.is_admin() and auth.uid() is not null then
    raise exception 'NOT_A_MEMBER';
  end if;
  select * into v_s from public.game_sessions where id = p_session for update;
  if v_s.status = 'finished' then return coalesce(v_s.result,'{}'::jsonb) || jsonb_build_object('game_over',true); end if;
  if v_s.status <> 'running' then return jsonb_build_object('closed',true); end if;
  if v_s.paused_at is not null or v_room.status = 'paused' then return jsonb_build_object('paused',true); end if;
  select * into v_round from public.rounds where session_id = p_session
    order by round_index desc limit 1 for update;
  if not found then
    v_next := public._begin_round(p_session,1);
    return jsonb_build_object('advanced',true,'round_id',v_next.id,'round_index',v_next.round_index);
  end if;
  if v_round.resolved_at is null then
    return jsonb_build_object('pending',true,'round_id',v_round.id,'ends_at',v_round.ends_at);
  end if;
  if v_round.round_index <> v_s.current_round then
    update public.game_sessions set current_round = v_round.round_index where id = p_session;
  end if;
  if coalesce((v_round.result ->> 'game_over')::boolean,false) or v_round.round_index >= v_s.total_rounds then
    v_side := v_round.result ->> 'winning_side';
    if v_side is not null then
      select array_agg(user_id) into v_winners from public.mafia_roles
        where session_id = p_session and ((v_side = 'mafia' and role = 'mafia') or (v_side = 'citizens' and role <> 'mafia'));
      update public.mafia_roles set revealed = true where session_id = p_session;
    end if;
    v_result := public._finish_session(p_session,v_winners,
      case when v_side is not null then 'mafia_' || v_side else 'rounds_complete' end);
    update public.rounds set result = coalesce(result,'{}'::jsonb) || jsonb_build_object('game_over',true,'final',v_result), next_round_at = null
      where id = v_round.id;
    return v_result || jsonb_build_object('game_over',true);
  end if;
  update public.rounds set next_round_at = null where id = v_round.id;
  v_next := public._begin_round(p_session,v_round.round_index + 1);
  return jsonb_build_object('advanced',true,'round_id',v_next.id,'round_index',v_next.round_index);
end $$;

create or replace function public.pause_game(p_room uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_room public.rooms; v_s public.game_sessions;
begin
  select * into v_room from public.rooms where id = p_room for update;
  if not found then raise exception 'ROOM_NOT_FOUND'; end if;
  if not public.is_room_host(p_room) and not public.is_admin() then raise exception 'NOT_HOST'; end if;
  if v_room.status = 'paused' then return; end if;
  if v_room.status <> 'playing' then raise exception 'SESSION_NOT_RUNNING'; end if;
  select * into v_s from public.game_sessions where room_id = p_room and status = 'running' for update;
  if not found then raise exception 'SESSION_NOT_RUNNING'; end if;
  update public.game_sessions set paused_at = now() where id = v_s.id;
  update public.rooms set status = 'paused' where id = p_room;
  perform public.touch_room(p_room);
end $$;

create or replace function public.resume_game(p_room uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_room public.rooms; v_s public.game_sessions; v_delta interval;
begin
  select * into v_room from public.rooms where id = p_room for update;
  if not found then raise exception 'ROOM_NOT_FOUND'; end if;
  if not public.is_room_host(p_room) and not public.is_admin() then raise exception 'NOT_HOST'; end if;
  if v_room.status = 'playing' then return; end if;
  if v_room.status <> 'paused' then raise exception 'SESSION_NOT_RUNNING'; end if;
  select * into v_s from public.game_sessions where room_id = p_room and status = 'running' for update;
  if not found then raise exception 'SESSION_NOT_RUNNING'; end if;
  v_delta := now() - coalesce(v_s.paused_at,now());
  update public.rounds set starts_at = starts_at + v_delta, ends_at = ends_at + v_delta,
    next_round_at = case when next_round_at is not null then next_round_at + v_delta end
    where session_id = v_s.id and round_index = v_s.current_round;
  update public.game_sessions set paused_at = null where id = v_s.id;
  update public.rooms set status = 'playing' where id = p_room;
  perform public.touch_room(p_room);
end $$;

create or replace function public.my_round_status(p_round uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_r public.rounds; v_s public.game_sessions; v_stage text; v_kind public.vote_kind; v_action public.mafia_actions;
  v_submitted boolean := false; v_voted boolean := false; v_investigation boolean;
begin
  select * into v_r from public.rounds where id = p_round;
  if not found then return '{}'::jsonb; end if;
  select * into v_s from public.game_sessions where id = v_r.session_id;
  if not public.is_room_member(v_s.room_id) then raise exception 'NOT_A_MEMBER'; end if;
  v_stage := coalesce(v_r.prompt ->> 'stage','answer');
  if v_stage in ('answer','describe','write','spotlight') then
    select exists(select 1 from public.answers where round_id = p_round and user_id = auth.uid()) into v_submitted;
  end if;
  v_kind := case when v_stage = 'day' then 'lynch'::public.vote_kind
    when v_stage = 'rate' then 'validate_answer'::public.vote_kind
    when v_stage in ('guess','vote_player') then 'best_answer'::public.vote_kind
    when v_stage = 'vote' and v_s.game_key in ('liar','secret_job','spy') then 'liar'::public.vote_kind
    when v_stage = 'vote' and v_s.game_key in ('group_story','best_answer') then 'story_line'::public.vote_kind else null end;
  if v_kind is not null then
    select exists(select 1 from public.votes where round_id = p_round and voter_id = auth.uid() and kind = v_kind) into v_voted;
  end if;
  if v_stage = 'night' then
    select * into v_action from public.mafia_actions where round_id = p_round and actor_id = auth.uid() limit 1;
    if v_action.action = 'investigate' then
      select role = 'mafia' into v_investigation from public.mafia_roles
        where session_id = v_s.id and user_id = v_action.target_id;
    end if;
  end if;
  return jsonb_build_object('submitted',v_submitted,'voted',v_voted,
    'action_sent',v_action.id is not null,'investigation',v_investigation);
end $$;

-- Validate game/stage and prevent spectators or dead players from submitting.
create or replace function public.submit_answer(p_round uuid, p_payload jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid(); v_r public.rounds; v_s public.game_sessions; v_room uuid; v_txt text; v_key text; v_stage text; v_count int := 0;
begin
  select session_id into v_s.id from public.rounds where id = p_round;
  if not found then raise exception 'ROUND_NOT_FOUND'; end if;
  select room_id into v_room from public.game_sessions where id = v_s.id;
  perform 1 from public.rooms where id = v_room for key share;
  select * into v_s from public.game_sessions where id = v_s.id for key share;
  select * into v_r from public.rounds where id = p_round for share;
  if not public.is_room_member(v_room) then raise exception 'NOT_A_MEMBER'; end if;
  if v_s.status <> 'running' or v_s.paused_at is not null then raise exception 'GAME_PAUSED'; end if;
  if v_r.round_index <> v_s.current_round or v_r.resolved_at is not null then raise exception 'ROUND_CLOSED'; end if;
  if now() >= v_r.ends_at then raise exception 'TIME_OVER'; end if;
  if not exists(select 1 from public.room_players where room_id=v_room and user_id=v_uid and left_at is null and not is_spectator and is_alive) then raise exception 'NOT_ALIVE'; end if;
  v_stage := coalesce(v_r.prompt ->> 'stage','answer');
  if v_stage not in ('answer','describe','write','spotlight') then raise exception 'ROUND_CLOSED'; end if;
  if v_stage = 'spotlight' and (v_r.prompt ->> 'spotlight')::uuid is distinct from v_uid then raise exception 'ACTION_NOT_ALLOWED'; end if;
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then raise exception 'BAD_LENGTH'; end if;
  for v_key,v_txt in select key,value from jsonb_each_text(p_payload) loop
    if char_length(v_txt) > 200 then raise exception 'ANSWER_TOO_LONG'; end if;
    if v_txt <> '' and (public.contains_link(v_txt) or public.contains_banned_word(v_txt)) then raise exception 'BLOCKED_CONTENT'; end if;
    if coalesce(trim(v_txt),'') <> '' then v_count := v_count + 1; end if;
  end loop;
  if v_count = 0 then raise exception 'BAD_LENGTH'; end if;
  if v_s.game_key <> 'animal_plant_object' and coalesce(trim(p_payload ->> 'value'),'') = '' then raise exception 'BAD_LENGTH'; end if;
  insert into public.answers(round_id,user_id,payload,elapsed_ms)
    values(p_round,v_uid,p_payload,greatest(0,extract(epoch from (now()-v_r.starts_at))*1000)::int)
    on conflict(round_id,user_id) do nothing;
  if not found then raise exception 'ALREADY_SUBMITTED'; end if;
  perform public.touch_room(v_room);
end $$;

create or replace function public.cast_vote(p_round uuid,p_kind vote_kind,p_target_user uuid default null,p_target_key text default null,p_value boolean default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_r public.rounds; v_s public.game_sessions; v_room uuid; v_stage text; v_expected public.vote_kind;
begin
  select session_id into v_s.id from public.rounds where id=p_round;
  if not found then raise exception 'ROUND_NOT_FOUND'; end if;
  select room_id into v_room from public.game_sessions where id=v_s.id;
  perform 1 from public.rooms where id=v_room for key share;
  select * into v_s from public.game_sessions where id=v_s.id for key share;
  select * into v_r from public.rounds where id=p_round for share;
  if not public.is_room_member(v_room) then raise exception 'NOT_A_MEMBER'; end if;
  if v_s.status <> 'running' or v_s.paused_at is not null then raise exception 'GAME_PAUSED'; end if;
  if v_r.round_index <> v_s.current_round or v_r.resolved_at is not null then raise exception 'ROUND_CLOSED'; end if;
  if now() >= v_r.ends_at then raise exception 'TIME_OVER'; end if;
  if not exists(select 1 from public.room_players where room_id=v_room and user_id=v_uid and left_at is null and not is_spectator and is_alive) then raise exception 'DEAD_CANNOT_VOTE'; end if;
  v_stage := coalesce(v_r.prompt ->> 'stage','answer');
  v_expected := case when v_stage='day' then 'lynch'::public.vote_kind
    when v_stage='rate' then 'validate_answer'::public.vote_kind
    when v_stage in ('guess','vote_player') then 'best_answer'::public.vote_kind
    when v_stage='vote' and v_s.game_key in ('liar','secret_job','spy') then 'liar'::public.vote_kind
    when v_stage='vote' and v_s.game_key in ('group_story','best_answer') then 'story_line'::public.vote_kind else null end;
  if v_expected is null or p_kind is distinct from v_expected then raise exception 'ACTION_NOT_ALLOWED'; end if;
  if p_kind='validate_answer' then
    if p_value is null then raise exception 'ACTION_NOT_ALLOWED'; end if;
    if (v_r.prompt ->> 'spotlight')::uuid = v_uid then raise exception 'CANNOT_VOTE_SELF'; end if;
  else
    if p_target_user is null or not exists(select 1 from public.room_players where room_id=v_room and user_id=p_target_user and left_at is null and not is_spectator and is_alive) then raise exception 'TARGET_NOT_MEMBER'; end if;
    if p_target_user=v_uid and not (v_s.game_key='most_likely' and p_kind='best_answer') then raise exception 'CANNOT_VOTE_SELF'; end if;
    if p_kind='story_line' and not exists(select 1 from public.answers where round_id=p_round and user_id=p_target_user) then raise exception 'TARGET_NOT_MEMBER'; end if;
  end if;
  if p_kind='lynch' and p_target_key is null then
    delete from public.votes where round_id=p_round and voter_id=v_uid and kind='lynch' and target_key is null;
  end if;
  if p_target_key is null then
    insert into public.votes(round_id,voter_id,target_user,target_key,kind,value)
      values(p_round,v_uid,p_target_user,p_target_key,p_kind,p_value)
      on conflict(round_id,voter_id,kind) where target_key is null do update set target_user=excluded.target_user,value=excluded.value,created_at=now();
  else
    insert into public.votes(round_id,voter_id,target_user,target_key,kind,value)
      values(p_round,v_uid,p_target_user,p_target_key,p_kind,p_value)
      on conflict(round_id,voter_id,kind,target_key) do update set target_user=excluded.target_user,value=excluded.value,created_at=now();
  end if;
  perform public.touch_room(v_room);
end $$;

create or replace function public.abort_game(p_room uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_s uuid;
begin
  perform 1 from public.rooms where id=p_room for update;
  if not public.is_room_host(p_room) and not public.is_admin() then raise exception 'NOT_HOST'; end if;
  select id into v_s from public.game_sessions where room_id=p_room and status in ('pending','running') limit 1 for update;
  if v_s is not null then
    update public.game_sessions set status='aborted', ended_at=now(), paused_at=null where id=v_s;
    update public.rounds set next_round_at=null where session_id=v_s;
  end if;
  update public.rooms set status='waiting' where id=p_room;
  update public.room_players set is_ready=false,is_alive=true,state='connected',score=0 where room_id=p_room and left_at is null;
  insert into public.messages(room_id,is_system,body) values(p_room,true,'تم إيقاف المباراة');
  perform public.touch_room(p_room);
end $$;

create or replace function public.play_again(p_room uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform 1 from public.rooms where id=p_room for update;
  if not public.is_room_host(p_room) then raise exception 'NOT_HOST'; end if;
  update public.rooms set status='waiting' where id=p_room;
  update public.room_players set is_ready=false,is_alive=true,state='connected',score=0 where room_id=p_room and left_at is null;
  perform public.touch_room(p_room);
end $$;

revoke execute on function public._begin_round(uuid,int), public._award(uuid,uuid,int), public._finish_session(uuid,uuid[],text) from public, anon, authenticated;
grant execute on function public.start_game(uuid,int,jsonb), public.resolve_round(uuid), public.advance_round(uuid), public.pause_game(uuid), public.resume_game(uuid), public.my_round_status(uuid), public.submit_answer(uuid,jsonb), public.cast_vote(uuid,vote_kind,uuid,text,boolean), public.abort_game(uuid), public.play_again(uuid) to authenticated;


-- A former player must not continue receiving secret role/partner data after leaving.
create or replace function public.my_mafia_role(p_room uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_s uuid; v_r record;
begin
  if not public.is_room_member(p_room) then raise exception 'NOT_A_MEMBER'; end if;
  select id into v_s from public.game_sessions
   where room_id=p_room and status='running' order by started_at desc limit 1;
  if v_s is null then return null; end if;
  select role,is_alive into v_r from public.mafia_roles where session_id=v_s and user_id=auth.uid();
  if not found then return null; end if;
  return jsonb_build_object('role',v_r.role,'is_alive',v_r.is_alive,'partners',
    case when v_r.role='mafia' then coalesce((select jsonb_agg(jsonb_build_object('user_id',m.user_id,'nickname',p.nickname))
      from public.mafia_roles m join public.profiles p on p.id=m.user_id
      where m.session_id=v_s and m.role='mafia' and m.user_id<>auth.uid()),'[]'::jsonb) else '[]'::jsonb end);
end $$;

revoke execute on function public.my_mafia_role(uuid), public.my_round_secret(uuid) from public, anon;
grant execute on function public.my_mafia_role(uuid), public.my_round_secret(uuid) to authenticated;

-- Night actions are immutable, stage-specific and respect pause/reconnection state.
create or replace function public.submit_mafia_action(p_round uuid,p_action mafia_action_kind,p_target uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid(); v_r public.rounds; v_s public.game_sessions; v_room uuid; v_role mafia_role; v_alive boolean; v_result jsonb := '{}'::jsonb;
begin
  select session_id into v_s.id from public.rounds where id=p_round;
  if not found then raise exception 'ROUND_NOT_FOUND'; end if;
  select room_id into v_room from public.game_sessions where id=v_s.id;
  perform 1 from public.rooms where id=v_room for key share;
  select * into v_s from public.game_sessions where id=v_s.id for key share;
  select * into v_r from public.rounds where id=p_round for share;
  if v_s.status <> 'running' or v_s.paused_at is not null then raise exception 'GAME_PAUSED'; end if;
  if v_r.round_index <> v_s.current_round or v_r.resolved_at is not null or now() >= v_r.ends_at then raise exception 'ROUND_CLOSED'; end if;
  if v_r.phase <> 'night' then raise exception 'NOT_NIGHT'; end if;
  select role,is_alive into v_role,v_alive from public.mafia_roles where session_id=v_s.id and user_id=v_uid;
  if v_role is null or not public.is_room_member(v_room) then raise exception 'NOT_IN_GAME'; end if;
  if not v_alive then raise exception 'DEAD_CANNOT_ACT'; end if;
  if (p_action='kill' and v_role<>'mafia') or (p_action='heal' and v_role<>'doctor')
     or (p_action='investigate' and v_role<>'detective') or (p_action='protect' and v_role<>'guard') then raise exception 'ACTION_NOT_ALLOWED'; end if;
  if not exists(select 1 from public.mafia_roles where session_id=v_s.id and user_id=p_target and is_alive) then raise exception 'TARGET_NOT_ALIVE'; end if;
  if p_target=v_uid and p_action in ('kill','investigate') then raise exception 'CANNOT_VOTE_SELF'; end if;
  if p_action='kill' and exists(select 1 from public.mafia_roles where session_id=v_s.id and user_id=p_target and role='mafia') then raise exception 'ACTION_NOT_ALLOWED'; end if;
  insert into public.mafia_actions(round_id,actor_id,action,target_id) values(p_round,v_uid,p_action,p_target)
    on conflict(round_id,actor_id,action) do nothing;
  if not found then raise exception 'ACTION_ALREADY_SUBMITTED'; end if;
  if p_action='investigate' then
    select jsonb_build_object('is_mafia',role='mafia') into v_result from public.mafia_roles where session_id=v_s.id and user_id=p_target;
  end if;
  perform public.touch_room(v_room);
  return v_result;
end $$;

-- Fix Arabic letter normalization: ى -> ي, ة -> ه (the previous mapping was reversed).
create or replace function public.normalize_ar(p_text text)
returns text language sql immutable as $$
  select lower(trim(regexp_replace(
    translate(regexp_replace(coalesce(p_text,''), '[\u064B-\u0652\u0640]', '', 'g'),
      'أإآىةؤئ', 'ااايهوي'), '\s+', ' ', 'g')));
$$;

-- The Arabic definite article is optional in fuzzy answers (الذهب / ذهب),
-- but never strip short words such as الله or treat a different word as exact.
create or replace function public.answer_matches(p_given text, p_answer text, p_alt text[], p_fuzzy boolean default false)
returns boolean language sql stable security definer set search_path = public, extensions as $$
  with normalized as (
    select public.normalize_ar(p_given) as given, public.normalize_ar(coalesce(p_answer,'')) as answer
  )
  select case
    when given = '' then false
    when given = answer then true
    when exists (select 1 from unnest(coalesce(p_alt,'{}'::text[])) a
                  where public.normalize_ar(a) = given) then true
    when p_fuzzy and answer <> '' and (
      (char_length(given) > 4 and left(given,2) = 'ال' and substr(given,3) = answer)
      or (char_length(answer) > 4 and left(answer,2) = 'ال' and substr(answer,3) = given)
      or extensions.similarity(given,answer) >= 0.72
    ) then true
    else false
  end from normalized;
$$;

-- Fix an incorrect Oman flag in the bundled question bank; do not change user-created questions.
update public.questions set body = '🇴🇲 ما هذه الدولة؟'
where game_key='flags' and locale='ar' and body='🇶🇦 ما هذه الدولة؟' and answer='عُمان';
insert into public.questions(game_key,locale,region,difficulty,body,answer,alt_answers,choices)
select 'flags','ar','arab',2,'🇶🇦 ما هذه الدولة؟','قطر',array['دولة قطر'],'["قطر","البحرين","عُمان","الكويت"]'::jsonb
where not exists (select 1 from public.questions where game_key='flags' and locale='ar' and body='🇶🇦 ما هذه الدولة؟');

revoke execute on function public.resolve_round(uuid), public.advance_round(uuid), public.pause_game(uuid), public.resume_game(uuid), public.my_round_status(uuid), public.submit_mafia_action(uuid,mafia_action_kind,uuid) from public, anon;
grant execute on function public.resolve_round(uuid), public.advance_round(uuid) to service_role;
grant execute on function public.submit_mafia_action(uuid,mafia_action_kind,uuid) to authenticated;

-- The old SECURITY DEFINER trigger ran as postgres even for direct player updates.
-- SECURITY INVOKER lets us distinguish an authenticated direct write from a server RPC.
create or replace function public.tg_protect_profile_stats()
returns trigger language plpgsql security invoker set search_path = public as $$
begin
  if current_user in ('postgres','supabase_admin','service_role') or public.is_admin() then return new; end if;
  new.total_points := old.total_points;
  new.games_played := old.games_played;
  new.games_won := old.games_won;
  new.win_streak := old.win_streak;
  new.best_streak := old.best_streak;
  new.role := old.role;
  if old.is_guest and nullif(auth.jwt() ->> 'email','') is not null then
    new.is_guest := false;
  else
    new.is_guest := old.is_guest;
  end if;
  return new;
end $$;

create or replace function public.join_room(
  p_code     text,
  p_password text default null,
  p_as_spectator boolean default false
) returns public.rooms
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_uid   uuid := auth.uid();
  v_room  public.rooms;
  v_count int;
  v_seat  int;
  v_existing public.room_players;
begin
  if v_uid is null then raise exception 'AUTH_REQUIRED'; end if;
  if public.is_globally_banned(v_uid) then raise exception 'USER_BANNED'; end if;

  select * into v_room from public.rooms
   where code = upper(trim(p_code)) and closed_at is null
   for update;
  if not found then raise exception 'ROOM_NOT_FOUND'; end if;
  if v_room.status in ('finished','cancelled') then raise exception 'ROOM_CLOSED'; end if;

  if exists (select 1 from public.bans b
              where b.user_id = v_uid and b.room_id = v_room.id
                and (b.expires_at is null or b.expires_at > now())) then
    raise exception 'ROOM_BANNED';
  end if;

  if v_room.password_hash is not null
     and extensions.crypt(coalesce(p_password,''), v_room.password_hash) <> v_room.password_hash then
    raise exception 'WRONG_PASSWORD';
  end if;

  -- rejoin (reconnect) path
  select * into v_existing from public.room_players
    where room_id = v_room.id and user_id = v_uid;
  if found then
    update public.room_players
       set left_at = null, state = 'connected', last_seen_at = now(),
           is_spectator = case when p_as_spectator then true else v_existing.is_spectator end
     where room_id = v_room.id and user_id = v_uid;
    perform public.touch_room(v_room.id);
    v_room.password_hash := null;
    return v_room;
  end if;

  select count(*) into v_count from public.room_players
   where room_id = v_room.id and left_at is null and not is_spectator;

  if not p_as_spectator and v_count >= v_room.max_players then
    raise exception 'ROOM_FULL';
  end if;
  if v_room.status in ('playing','paused') and not p_as_spectator then
    raise exception 'GAME_IN_PROGRESS';
  end if;

  select coalesce(max(seat),0) + 1 into v_seat from public.room_players
   where room_id = v_room.id and left_at is null;

  insert into public.room_players (room_id, user_id, state, is_spectator, seat)
  values (v_room.id, v_uid, 'connected', p_as_spectator,
          case when p_as_spectator then null else v_seat end);

  insert into public.messages (room_id, is_system, body)
  values (v_room.id, true,
          (select nickname from public.profiles where id = v_uid) || ' انضم إلى الغرفة');

  perform public.touch_room(v_room.id);
  v_room.password_hash := null;
  return v_room;
end $$;

-- ---------- leave_room ---------------------------------------

create or replace function public.list_public_rooms(p_game_key text default null, p_limit int default 30)
returns table (
  id uuid, code text, game_key text, title text, status room_status,
  player_count bigint, max_players int, has_password boolean,
  host_nickname text, locale text, created_at timestamptz
) language sql stable security definer set search_path = public as $$
  select r.id, r.code, r.game_key, r.title, r.status,
         (select count(*) from public.room_players rp
           where rp.room_id = r.id and rp.left_at is null and not rp.is_spectator),
         r.max_players,
         r.password_hash is not null,
         p.nickname, r.locale, r.created_at
    from public.rooms r
    join public.profiles p on p.id = r.host_id
   where r.is_public
     and r.closed_at is null
     and r.status in ('waiting','starting','playing','paused')
     and r.expires_at > now()
     and (p_game_key is null or r.game_key = p_game_key)
   order by r.status asc, r.last_activity_at desc
   limit greatest(1, least(coalesce(p_limit,30), 50));
$$;

-- ---------- cleanup (called by the scheduled Edge Function) ---------

grant execute on function public.join_room(text,text,boolean), public.list_public_rooms(text,int) to authenticated;

-- Missing optional achievement seeds must never abort match finalization.
create or replace function public._grant_achievement(p_user uuid, p_key text)
returns void language plpgsql security definer set search_path = public as $$
begin
  insert into public.user_achievements (user_id, achievement_key)
    select p_user, a.key from public.achievements a where a.key = p_key
    on conflict do nothing;
  if found then
    insert into public.notifications (user_id, title_ar, title_en, body_ar, body_en, kind, payload)
    select p_user, 'شارة جديدة! 🏅', 'New badge! 🏅', a.name_ar, a.name_en, 'achievement',
           jsonb_build_object('key', a.key)
      from public.achievements a where a.key = p_key;
  end if;
end $$;
revoke execute on function public._grant_achievement(uuid,text) from public, anon, authenticated;

-- Column-scoped publication: do not send server-only secrets over Realtime.
-- PostgreSQL 15+ supports publication column lists (Supabase's minimum baseline).
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    if exists (select 1 from pg_publication_rel pr join pg_publication p on p.oid = pr.prpubid
               where p.pubname = 'supabase_realtime' and pr.prrelid = 'public.rounds'::regclass) then
      alter publication supabase_realtime drop table public.rounds;
    end if;
    alter publication supabase_realtime add table public.rounds
      (id, session_id, round_index, phase, prompt, starts_at, ends_at, resolved_at, next_round_at, result);
    if exists (select 1 from pg_publication_rel pr join pg_publication p on p.oid = pr.prpubid
               where p.pubname = 'supabase_realtime' and pr.prrelid = 'public.rooms'::regclass) then
      alter publication supabase_realtime drop table public.rooms;
    end if;
    alter publication supabase_realtime add table public.rooms
      (id, code, game_key, host_id, title, is_public, status, min_players, max_players, settings, locale, created_at, last_activity_at, expires_at, closed_at);
  end if;
end $$;

-- An authenticated player can rediscover their own active room after an app restart.
create or replace function public.my_active_room()
returns public.rooms language sql stable security definer set search_path = public as $$
  select jsonb_populate_record(null::public.rooms, to_jsonb(r) - 'password_hash') from public.rooms r join public.room_players rp on rp.room_id = r.id
   where rp.user_id = auth.uid() and rp.left_at is null and r.closed_at is null
     and r.status in ('waiting','starting','playing','paused')
   order by case r.status when 'playing' then 0 when 'paused' then 1 when 'starting' then 2 else 3 end,
            r.last_activity_at desc limit 1;
$$;
revoke execute on function public.my_active_room() from public, anon;
grant execute on function public.my_active_room() to authenticated;

-- Make column restrictions effective even when Supabase grants table-level SELECT.
revoke select on public.rounds, public.rooms from anon, authenticated;
grant select (id,session_id,round_index,phase,prompt,starts_at,ends_at,resolved_at,next_round_at,result) on public.rounds to anon, authenticated;
grant select (id,code,game_key,host_id,title,is_public,status,min_players,max_players,settings,locale,created_at,last_activity_at,expires_at,closed_at) on public.rooms to anon, authenticated;
alter table public.rounds replica identity default;
alter table public.rooms replica identity default;

create or replace function public.create_room(
  p_game_key    text,
  p_is_public   boolean default true,
  p_password    text default null,
  p_title       text default '',
  p_max_players int default null,
  p_settings    jsonb default '{}'::jsonb,
  p_locale      text default 'ar'
) returns public.rooms
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_uid  uuid := auth.uid();
  v_game public.games;
  v_room public.rooms;
  v_active int;
begin
  if v_uid is null then raise exception 'AUTH_REQUIRED'; end if;
  if public.is_globally_banned(v_uid) then raise exception 'USER_BANNED'; end if;

  select * into v_game from public.games where key = p_game_key and is_active;
  if not found then raise exception 'GAME_NOT_FOUND'; end if;

  -- free-tier guard: max 2 open rooms hosted per user
  select count(*) into v_active from public.rooms
   where host_id = v_uid and closed_at is null and status <> 'finished';
  if v_active >= 2 then raise exception 'TOO_MANY_ROOMS'; end if;

  -- leave any previous room first
  perform public.leave_room(rp.room_id) from public.room_players rp
    where rp.user_id = v_uid and rp.left_at is null;

  insert into public.rooms (code, game_key, host_id, title, is_public, password_hash,
                            min_players, max_players, settings, locale)
  values (
    public.generate_room_code(),
    p_game_key,
    v_uid,
    left(coalesce(nullif(trim(p_title),''), ''), 48),
    coalesce(p_is_public, true),
    case when nullif(p_password,'') is null then null
         else extensions.crypt(p_password, extensions.gen_salt('bf', 8)) end,
    v_game.min_players,
    least(coalesce(p_max_players, v_game.max_players), v_game.max_players),
    coalesce(p_settings, '{}'::jsonb),
    coalesce(p_locale, 'ar')
  )
  returning * into v_room;

  insert into public.room_players (room_id, user_id, state, seat)
  values (v_room.id, v_uid, 'connected', 1);

  insert into public.messages (room_id, is_system, body)
  values (v_room.id, true, 'تم إنشاء الغرفة');

  perform public.log_audit('room.create','room', v_room.id::text,
                           jsonb_build_object('game', p_game_key, 'public', p_is_public));
  v_room.password_hash := null;
  return v_room;
end $$;

grant execute on function public.create_room(text,boolean,text,text,int,jsonb,text) to authenticated;

-- Make Who Am I playable: the bundled questions previously had only a broad category.
update public.questions set hints = case answer
  when 'عبده خال' then array['كاتب يمني','اشتهر بالأعمال القصصية','من مدينة تعز']
  when 'أبو بكر سالم' then array['فنان يمني','اشتهر بالغناء','من حضرموت']
  when 'توكل كرمان' then array['ناشطة يمنية','حصلت على جائزة عالمية','جائزة نوبل للسلام']
  when 'بلقيس' then array['شخصية تاريخية','ارتبط اسمها بسبأ','ملكة مشهورة']
  when 'أحمد شوقي' then array['شاعر عربي','مصري','أمير الشعراء']
  when 'نجيب محفوظ' then array['كاتب مصري','حصل على نوبل','اشتهر بالرواية']
  when 'ابن بطوطة' then array['رحالة عربي','من المغرب','كتب رحلة مشهورة']
  when 'أم كلثوم' then array['فنانة عربية','اشتهرت بالغناء','كوكب الشرق']
  when 'ألبرت أينشتاين' then array['عالم مشهور','درس الفيزياء','النسبية']
  when 'ليونيل ميسي' then array['رياضي عالمي','يلعب كرة القدم','أرجنتيني']
  when 'نيلسون مانديلا' then array['قائد سياسي','من جنوب أفريقيا','رمز ضد الفصل العنصري']
  when 'ابن سينا' then array['عالم مسلم','اشتهر بالطب','كتب القانون في الطب']
  else hints end
where game_key='who_am_i' and locale='ar' and cardinality(hints)=0
  and answer in ('عبده خال','أبو بكر سالم','توكل كرمان','بلقيس','أحمد شوقي','نجيب محفوظ','ابن بطوطة','أم كلثوم','ألبرت أينشتاين','ليونيل ميسي','نيلسون مانديلا','ابن سينا');
