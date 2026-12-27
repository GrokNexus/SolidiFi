-- Decision 134 (Pentatope's "Push, fix months next", 2026-12-26 10:42): ul.time_fold, one cell's months folded by the
-- account's time balance. ledger.pivot's use of it comes in 0011, after the grid work's 0009 and 0010 replaced
-- ledger.pivot. Drafted by db/tools/migration_draft.py from a database at migration 0007 and a fresh build, then read.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ul.time_fold(p_tb text, p_skip text, p_vals numeric[], p_pos integer[], p_a integer, p_b integer, p_days integer[])
 RETURNS numeric
 LANGUAGE plpgsql
 IMMUTABLE
AS $function$
declare m numeric[] := array_fill(null::numeric, array[greatest(p_b, 1)]); i int; v numeric; sm numeric := 0; w numeric := 0; n int := 0;
        skip_m bool := p_skip in ('missing', 'missing_and_zeros'); skip_z bool := p_skip in ('zeros', 'missing_and_zeros');
begin
  if p_vals is null or cardinality(p_vals) = 0 then return null; end if;
  for i in 1 .. cardinality(p_vals) loop m[p_pos[i]] := coalesce(m[p_pos[i]], 0) + p_vals[i]; end loop;
  if p_tb = 'flow' then
    for i in p_a .. p_b loop if m[i] is not null then sm := sm + m[i]; n := n + 1; end if; end loop;
    return case when n > 0 then sm end;
  elsif p_tb in ('first', 'last') then
    i := case when p_tb = 'first' then p_a else p_b end;
    loop
      exit when i < p_a or i > p_b;
      v := m[i];
      if v is null then
        if not skip_m then return null; end if;
      elsif not (v = 0 and skip_z) then
        return v;
      end if;
      i := i + case when p_tb = 'first' then 1 else -1 end;
    end loop;
    return null;
  elsif p_tb in ('average', 'average_days') then
    for i in p_a .. p_b loop
      if m[i] is not null and not (m[i] = 0 and skip_z) then
        n := n + 1;
        if p_tb = 'average' then sm := sm + m[i]; w := w + 1;
        else sm := sm + m[i] * p_days[i]; w := w + p_days[i]; end if;
      end if;
    end loop;
    return case when n > 0 and w > 0 then ul.round_half_even(sm / w, 0) end;
  else
    return case when p_a = p_b then m[p_a] end;
  end if;
end $function$;

revoke all on function ul.time_fold(p_tb text, p_skip text, p_vals numeric[], p_pos integer[], p_a integer, p_b integer, p_days integer[]) from public;

grant execute on function ul.time_fold(p_tb text, p_skip text, p_vals numeric[], p_pos integer[], p_a integer, p_b integer, p_days integer[]) to public;

grant execute on function ul.time_fold(p_tb text, p_skip text, p_vals numeric[], p_pos integer[], p_a integer, p_b integer, p_days integer[]) to app;

grant execute on function ul.time_fold(p_tb text, p_skip text, p_vals numeric[], p_pos integer[], p_a integer, p_b integer, p_days integer[]) to ledger_owner;
