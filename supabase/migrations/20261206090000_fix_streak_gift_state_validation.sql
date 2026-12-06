-- Allow a milestone gift to be opened from its authoritative streak state.
-- This keeps migrated/admin-prepared saves working even when historical Daily
-- completion rows were not imported. The run id and reached milestone must match.
create or replace function public.open_streak_gift(p_gift_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  uid uuid := auth.uid();
  gift public.streak_gifts%rowtype;
  streak public.streak_states%rowtype;
  tiers constant text[] := array['common','uncommon','rare','epic','legendary'];
  gift_tier integer;
  draws integer;
  luck integer;
  v_claimed_at timestamptz := now();
  result jsonb;
begin
  perform 1 from public.players where id = uid for update;
  if not found then raise exception 'not_found'; end if;

  select r.result into result
  from public.streak_gift_receipts r
  where r.player_id = uid and r.gift_id = p_gift_id;
  if found then return result; end if;

  select * into gift
  from public.streak_gifts g
  where g.id = p_gift_id and g.player_id = uid
  for update;
  if not found or gift.claimed_at is not null then raise exception 'not_found'; end if;

  gift_tier := case gift.milestone_days
    when 1 then 1 when 3 then 1 when 7 then 1 when 14 then 2
    when 30 then 3 when 60 then 4 when 90 then 5 when 100 then 5
    else case when gift.milestone_days > 100 and gift.milestone_days % 10 = 0 then 5 end
  end;
  if gift_tier is null then raise exception 'not_found'; end if;

  select * into streak
  from public.streak_states s
  where s.player_id = uid
  for update;
  if not found or not (
    (streak.run_id = gift.run_id and streak.current_streak >= gift.milestone_days)
    or
    (streak.broken_run_id = gift.run_id and streak.broken_streak >= gift.milestone_days)
  ) then
    raise exception 'not_found';
  end if;

  draws := case when gift.milestone_days >= 60 then 3
    when gift.milestone_days = 30 then 2 else 1 end;
  luck := public.equipped_bonus('luckyRoll');
  result := public.award_rolled_gear(uid, tiers[gift_tier]) ||
    jsonb_build_object('claimedAt', v_claimed_at, 'bonusDraws', draws);
  for draw in 1..draws loop
    perform public.award_rolled_gear(uid, public.gacha_rarity(random() * 100, luck));
  end loop;

  update public.streak_gifts
  set claimed_at = v_claimed_at
  where id = p_gift_id;
  insert into public.streak_gift_receipts
  values (uid, p_gift_id, gift.run_id, gift.milestone_days, result);
  return result;
end;
$$;

revoke all on function public.open_streak_gift(uuid) from public, anon;
grant execute on function public.open_streak_gift(uuid) to authenticated;
