-- Run against a migrated local database. Fixtures are rolled back.
begin;
set local plpgsql.check_asserts = on;
select set_config('request.jwt.claim.sub', gen_random_uuid()::text, true);
insert into auth.users(id) values (auth.uid());
insert into public.players(id,display_name,gold) values (auth.uid(),'Streak test',1250);
insert into public.equipment(player_id) values (auth.uid());
insert into public.quests(id,player_id,title,description,category,difficulty,status,experience_reward,gold_reward,quest_type,recurrence,source)
  values ('00000000-0000-4000-8000-000000000001',auth.uid(),'Daily','','home','normal','active',10,10,'daily','daily','system');
insert into public.quest_occurrences(player_id,quest_id,period_key,status,experience_reward,gold_reward)
  select auth.uid(),'00000000-0000-4000-8000-000000000001', (current_date - day)::text,'completed',10,10
  from generate_series(2,8) as day;
insert into public.quest_completions(player_id,quest_id,occurrence_id,experience_awarded,gold_awarded,quest_type,period_key)
  select player_id,quest_id,id,10,10,'daily',period_key from public.quest_occurrences where player_id=auth.uid();
insert into public.streak_states(player_id,best_streak,last_active_on,broken_streak,broken_run_id,missed_on)
  values (auth.uid(),7,current_date-2,7,'00000000-0000-4000-8000-000000000002',current_date-1);
insert into public.streak_gifts(id,player_id,run_id,milestone_days,min_rarity,gacha_rolls)
  values ('00000000-0000-4000-8000-000000000003',auth.uid(),'00000000-0000-4000-8000-000000000002',7,'uncommon',1);

set local role authenticated;
do $$
declare
  gift_id constant uuid := '00000000-0000-4000-8000-000000000003';
  gift jsonb;
  previous jsonb;
  restored jsonb;
  recovery jsonb;
  saved public.players;
begin
  gift := public.open_streak_gift(gift_id);
  assert gift->>'rarity' = 'common';
  assert (gift->>'bonusDraws')::int = 1;
  assert (select count(*) from public.inventory_entries)=2;
  assert public.open_streak_gift(gift_id)=gift;
  assert (select count(*) from public.inventory_entries)=2;
  assert (select claimed_at is not null from public.streak_gifts where id=gift_id);
  assert (select gold=1250 from public.players);

  select to_jsonb(s) into previous from public.streak_states s where player_id=auth.uid();
  restored := previous || jsonb_build_object('current_streak',7,'run_id',previous->>'broken_run_id',
    'broken_streak',0,'broken_run_id',null,'missed_on',null,'updated_at',clock_timestamp());
  recovery := jsonb_build_object('id',gen_random_uuid(),'player_id',auth.uid(),'missed_on',current_date-1,
    'method','shield_gold','status','completed','restored_streak',7,'gold_spent',1000,'created_at',now(),'completed_at',now());
  saved := public.commit_streak_recovery(restored,recovery,previous);
  assert saved.gold=250;
  assert (select current_streak=7 and missed_on is null from public.streak_states);
  assert (select count(*) from public.streak_recoveries)=1;
  begin
    perform public.commit_streak_recovery(restored,recovery,previous);
    raise exception 'recovery was repeated';
  exception when raise_exception then assert sqlerrm = 'streak_not_recoverable'; end;
  assert (select gold=250 from public.players);

  -- Admin-prepared and migrated saves may have an authoritative streak state
  -- without one historical Daily completion row per day. The matching run and
  -- reached milestone are sufficient, while the receipt still prevents repeats.
  update public.streak_states
  set current_streak=90, best_streak=90,
      run_id='00000000-0000-4000-8000-000000000004',
      broken_streak=0, broken_run_id=null, missed_on=null,
      last_active_on=current_date, updated_at=clock_timestamp()
  where player_id=auth.uid();
  insert into public.streak_gifts(id,player_id,run_id,milestone_days,min_rarity,gacha_rolls)
  values ('00000000-0000-4000-8000-000000000005',auth.uid(),
    '00000000-0000-4000-8000-000000000004',90,'legendary',3);
  gift := public.open_streak_gift('00000000-0000-4000-8000-000000000005');
  assert gift->>'rarity' = 'legendary';
  assert (gift->>'bonusDraws')::int = 3;
  assert public.open_streak_gift('00000000-0000-4000-8000-000000000005')=gift;
end;
$$;
rollback;
