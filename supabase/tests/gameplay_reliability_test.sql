-- Lametna gameplay reliability regression tests. Run after migrations on a local/staging DB.
-- All data is rolled back. No psql meta commands, so this can also run under PGlite.
begin;

create or replace function pg_temp.assert(p_condition boolean, p_label text)
returns void language plpgsql as $$
begin
  if not p_condition then raise exception 'FAILED: %', p_label; end if;
end $$;

create or replace function pg_temp.as_user(p_user uuid)
returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p_user, 'role', 'authenticated')::text, true);
end $$;

do $$
declare
  v_host uuid := '77777777-7777-7777-7777-777777777777';
  v_guest uuid := '88888888-8888-8888-8888-888888888888';
  v_room uuid := 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
  v_vote_room uuid := 'cccccccc-cccc-cccc-cccc-cccccccccccc';
  v_s public.game_sessions;
  v_r public.rounds;
  v_r2 public.rounds;
  v_result jsonb;
  v_before timestamptz;
  v_total int;
  v_answer text;
begin
  insert into auth.users(id, raw_user_meta_data) values
    (v_host, jsonb_build_object('nickname','ReliabilityHost','is_guest',false)),
    (v_guest, jsonb_build_object('nickname','ReliabilityGuest','is_guest',false))
    on conflict (id) do nothing;
  insert into public.games(key,name_ar,name_en,min_players,max_players,default_rounds,round_seconds)
    values ('true_false','صح','True',2,12,3,30),('most_likely','مين','Most',2,12,3,30)
    on conflict (key) do nothing;
  insert into public.questions(game_key,locale,body,answer,choices) values
    ('true_false','ar','Reliability Q1','صح','["صح","خطأ"]'),
    ('true_false','ar','Reliability Q2','خطأ','["صح","خطأ"]'),
    ('true_false','ar','Reliability Q3','صح','["صح","خطأ"]'),
    ('most_likely','ar','Reliability vote','',null);
  insert into public.rooms(id,code,game_key,host_id,min_players,max_players,password_hash) values
    (v_room,'RLY111','true_false',v_host,2,12,'hidden'),
    (v_vote_room,'RLY222','most_likely',v_host,2,12,null);
  insert into public.room_players(room_id,user_id,seat,is_ready) values
    (v_room,v_host,1,true),(v_room,v_guest,2,true),
    (v_vote_room,v_host,1,true),(v_vote_room,v_guest,2,true);

  perform pg_temp.assert(public.answer_matches('الذهب','ذهب','{}',true),'fuzzy Arabic accepts the definite article');
  perform pg_temp.assert(not public.answer_matches('الذهب','ذهب','{}',false),'strict Arabic keeps distinct words');
  perform pg_temp.assert(not public.answer_matches('الله','له','{}',true),'fuzzy Arabic does not strip short words');

  perform pg_temp.as_user(v_host);
  v_s := public.start_game(v_room,2);
  perform pg_temp.assert(v_s.status='running' and v_s.current_round=1,'match starts at round one');
  select * into v_r from public.rounds where session_id=v_s.id and round_index=1;
  v_answer := v_r.secret_data ->> 'answer';
  perform public.submit_answer(v_r.id,jsonb_build_object('value',v_answer));
  perform pg_temp.assert((public.my_round_status(v_r.id)->>'submitted')::boolean,'submission is recoverable');
  v_result := public.resolve_round(v_r.id);
  perform pg_temp.assert((v_result->>'pending')::boolean,'early resolution waits for all answers');

  perform pg_temp.as_user(v_guest);
  perform public.submit_answer(v_r.id,jsonb_build_object('value',v_answer));
  v_result := public.resolve_round(v_r.id);
  perform pg_temp.assert((v_result->>'resolved')::boolean and v_result ? 'points','resolved result includes points');
  perform pg_temp.assert((select count(*) from public.rounds where session_id=v_s.id)=1,'result does not immediately create round two');
  select coalesce(sum(points),0) into v_total from public.round_scores where round_id=v_r.id;
  perform pg_temp.assert(v_total=28,'correct answers earn 15 and 13 including speed bonuses');
  perform public.resolve_round(v_r.id);
  perform pg_temp.assert((select sum(points) from public.round_scores where round_id=v_r.id)=28,'repeated resolution does not double award');

  begin
    perform public.pause_game(v_room);
    perform pg_temp.assert(false,'guest cannot pause');
  exception when others then
    perform pg_temp.assert(sqlerrm like '%NOT_HOST%','guest cannot pause');
  end;

  perform pg_temp.as_user(v_host);
  perform public.pause_game(v_room);
  perform pg_temp.assert((public.advance_round(v_s.id)->>'paused')::boolean,'paused match cannot advance');
  select next_round_at into v_before from public.rounds where id=v_r.id;
  update public.game_sessions set paused_at=now()-interval '10 seconds' where id=v_s.id;
  perform public.resume_game(v_room);
  perform pg_temp.assert((select next_round_at from public.rounds where id=v_r.id)=v_before+interval '10 seconds','resume shifts transition deadline');
  v_result := public.advance_round(v_s.id);
  perform pg_temp.assert((v_result->>'advanced')::boolean and (v_result->>'round_index')::int=2,'explicit transition opens round two');
  select * into v_r2 from public.rounds where session_id=v_s.id and round_index=2;
  perform pg_temp.assert(v_r2.id<>v_r.id and v_r2.resolved_at is null,'round two has a distinct live ID');
  v_answer := v_r2.secret_data ->> 'answer';
  perform public.submit_answer(v_r2.id,jsonb_build_object('value',v_answer));
  perform pg_temp.as_user(v_guest);
  perform public.submit_answer(v_r2.id,jsonb_build_object('value',v_answer));
  perform public.resolve_round(v_r2.id);
  v_result := public.advance_round(v_s.id);
  perform pg_temp.assert((v_result->>'game_over')::boolean,'final transition finishes the match');
  perform pg_temp.assert((select status='finished' from public.game_sessions where id=v_s.id),'session is finished');
  perform pg_temp.assert((select count(*) from public.scores where session_id=v_s.id)=2,'final scores are written once per player');
  perform public.advance_round(v_s.id);
  perform pg_temp.assert((select count(*) from public.scores where session_id=v_s.id)=2,'repeated final transition is idempotent');
  perform pg_temp.assert((select total_points from public.profiles where id=v_host)>0,'profile receives points');

  perform pg_temp.as_user(v_host);
  v_s := public.start_game(v_vote_room,1);
  select * into v_r from public.rounds where session_id=v_s.id and round_index=1;
  perform public.cast_vote(v_r.id,'best_answer',v_guest);
  perform pg_temp.assert((public.my_round_status(v_r.id)->>'voted')::boolean,'vote is recoverable');
  perform pg_temp.as_user(v_guest);
  perform public.cast_vote(v_r.id,'best_answer',v_host);
  perform public.resolve_round(v_r.id);
  perform pg_temp.assert((select count(*) from public.round_scores where round_id=v_r.id)=2,'vote-only games have per-round scores');
  perform pg_temp.assert((select sum(points) from public.round_scores where round_id=v_r.id)=16,'vote-only scores are deterministic in total');

  perform pg_temp.assert(not has_column_privilege('authenticated','public.rounds','secret_data','SELECT'),'round secrets are not selectable');
  perform pg_temp.assert(not has_column_privilege('authenticated','public.rooms','password_hash','SELECT'),'room password hashes are not selectable');
  perform pg_temp.assert(not has_function_privilege('authenticated','public._award(uuid,uuid,int)','EXECUTE'),'internal scoring is not callable');
  perform pg_temp.assert(exists(select 1 from public.questions where game_key='flags' and locale='ar' and body='🇴🇲 ما هذه الدولة؟' and answer='عُمان'),'Oman flag matches its answer');
  perform pg_temp.assert(exists(select 1 from public.questions where game_key='flags' and locale='ar' and body='🇶🇦 ما هذه الدولة؟' and answer='قطر'),'Qatar flag matches its answer');
  begin
    perform public.my_mafia_role('dddddddd-dddd-dddd-dddd-dddddddddddd');
    perform pg_temp.assert(false,'former/nonmembers cannot read secret roles');
  exception when others then
    perform pg_temp.assert(sqlerrm like '%NOT_A_MEMBER%','former/nonmembers cannot read secret roles');
  end;

end $$;

rollback;
