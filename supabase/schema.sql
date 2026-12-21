-- 매안초 4→5학년 반배정 DB (Supabase Maean 프로젝트). 학생 데이터는 넣지 않습니다.
-- 첫 비밀번호: insert into ma4_meta(id,rev,pass_hash) values (1,0,encode(extensions.digest('비밀번호','sha256'),'hex'));

create table if not exists public.ma4_students (
  id text primary key, cls int not null, num int not null, name text not null,
  gender text check (gender in ('남','여')), score int check (score between 1 and 5),
  star int not null default 0 check (star between 0 and 3), note text not null default '',
  transfer boolean not null default false, new_cls text check (new_cls in ('A','B','C','D','E','F','G','H')),
  locked boolean not null default false, deleted boolean not null default false,
  updated_at timestamptz not null default now(), updated_by text);
create table if not exists public.ma4_conflicts (
  a text not null references public.ma4_students(id) on delete cascade,
  b text not null references public.ma4_students(id) on delete cascade,
  memo text not null default '', created_by text, created_at timestamptz not null default now(),
  kind text not null default 'sep' check (kind in ('sep','together')),
  primary key (a, b), check (a < b));
create table if not exists public.ma4_settings (key text primary key, value jsonb not null);
create table if not exists public.ma4_meta (id int primary key default 1 check (id = 1), rev bigint not null default 0, pass_hash text not null);
create table if not exists public.ma4_log (id bigserial primary key, at timestamptz not null default now(), who text, msg text);
alter table public.ma4_students enable row level security;
alter table public.ma4_conflicts enable row level security;
alter table public.ma4_settings enable row level security;
alter table public.ma4_meta enable row level security;
alter table public.ma4_log enable row level security;
revoke all on public.ma4_students, public.ma4_conflicts, public.ma4_settings, public.ma4_meta, public.ma4_log from anon, authenticated;

CREATE OR REPLACE FUNCTION public.ma4_bump(p_who text, p_msg text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r bigint;
begin
  update ma4_meta set rev = rev + 1 where id = 1 returning rev into r;
  if p_msg is not null then insert into ma4_log(who, msg) values (left(p_who, 40), left(p_msg, 300)); end if;
  return r;
end $function$
;
CREATE OR REPLACE FUNCTION public.ma4_check(p_code text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
begin
  if not exists (select 1 from ma4_meta where id = 1
                 and pass_hash = encode(extensions.digest(coalesce(p_code,''), 'sha256'), 'hex')) then
    perform pg_sleep(0.7);
    raise exception 'BAD_CODE' using errcode = '28000';
  end if;
end $function$
;
CREATE OR REPLACE FUNCTION public.ma4_conflict(p_code text, p_a text, p_b text, p_on boolean, p_memo text, p_who text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare x text := least(p_a, p_b); y text := greatest(p_a, p_b);
begin
  perform ma4_check(p_code);
  if x = y then raise exception 'SAME'; end if;
  if p_on then
    insert into ma4_conflicts(a, b, memo, created_by, kind) values (x, y, coalesce(p_memo,''), left(p_who,40), 'sep')
    on conflict (a, b) do update set memo = excluded.memo, kind = 'sep';
  else
    delete from ma4_conflicts where a = x and b = y and kind = 'sep';
  end if;
  return ma4_bump(p_who, case when p_on then '분리 지정: ' else '분리 해제: ' end ||
    (select name from ma4_students where id = x) || ' ↔ ' || (select name from ma4_students where id = y));
end $function$
;
CREATE OR REPLACE FUNCTION public.ma4_del_setting(p_code text, p_key text, p_who text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  perform ma4_check(p_code);
  delete from ma4_settings where key = p_key and key like 'file:%';
  return ma4_bump(p_who, '양식 파일 삭제');
end $function$
;
CREATE OR REPLACE FUNCTION public.ma4_get_file(p_code text, p_key text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  perform ma4_check(p_code);
  return (select value from ma4_settings where key = p_key and key like 'file:%');
end $function$
;
CREATE OR REPLACE FUNCTION public.ma4_import(p_code text, p_rows jsonb, p_who text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r jsonb; n int := 0;
begin
  perform ma4_check(p_code);
  for r in select * from jsonb_array_elements(p_rows) loop
    insert into ma4_students(id, cls, num, name, gender, updated_by)
    values (r->>'id', (r->>'cls')::int, (r->>'num')::int, r->>'name', nullif(r->>'gender',''), left(p_who,40))
    on conflict (id) do update set name = excluded.name,
      gender = coalesce(excluded.gender, ma4_students.gender), deleted = false, updated_at = now();
    n := n + 1;
  end loop;
  return ma4_bump(p_who, '명단 불러오기 ' || n || '명');
end $function$
;
CREATE OR REPLACE FUNCTION public.ma4_load(p_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  perform ma4_check(p_code);
  return jsonb_build_object(
    'rev', (select rev from ma4_meta where id = 1),
    'students', coalesce((select jsonb_agg(to_jsonb(s) order by s.cls, s.num) from ma4_students s), '[]'::jsonb),
    'conflicts', coalesce((select jsonb_agg(to_jsonb(c)) from ma4_conflicts c), '[]'::jsonb),
    'settings', coalesce((select jsonb_object_agg(key, case when key like 'file:%' then value - 'b64' else value end) from ma4_settings), '{}'::jsonb),
    'log', coalesce((select jsonb_agg(to_jsonb(l) order by l.id desc) from (select * from ma4_log order by id desc limit 60) l), '[]'::jsonb)
  );
end $function$
;
CREATE OR REPLACE FUNCTION public.ma4_patch(p_code text, p_rows jsonb, p_who text, p_msg text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r jsonb;
begin
  perform ma4_check(p_code);
  for r in select * from jsonb_array_elements(p_rows) loop
    update ma4_students set
      gender   = case when r ? 'gender'   then nullif(r->>'gender','')          else gender   end,
      score    = case when r ? 'score'    then (r->>'score')::int               else score    end,
      star     = case when r ? 'star'     then coalesce((r->>'star')::int, 0)   else star     end,
      note     = case when r ? 'note'     then left(coalesce(r->>'note',''),200) else note    end,
      transfer = case when r ? 'transfer' then (r->>'transfer')::boolean        else transfer end,
      new_cls  = case when r ? 'new_cls'  then nullif(r->>'new_cls','')         else new_cls  end,
      locked   = case when r ? 'locked'   then (r->>'locked')::boolean          else locked   end,
      deleted  = case when r ? 'deleted'  then (r->>'deleted')::boolean         else deleted  end,
      name     = case when r ? 'name'     then left(r->>'name', 20)             else name     end,
      updated_at = now(), updated_by = left(p_who, 40)
    where id = r->>'id';
  end loop;
  return ma4_bump(p_who, p_msg);
end $function$
;
CREATE OR REPLACE FUNCTION public.ma4_purge(p_code text, p_id text, p_who text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare nm text;
begin
  perform ma4_check(p_code);
  delete from ma4_students where id = p_id and deleted returning name into nm;
  return ma4_bump(p_who, '완전 삭제: ' || coalesce(nm, p_id));
end $function$
;
CREATE OR REPLACE FUNCTION public.ma4_rev(p_code text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin perform ma4_check(p_code); return (select rev from ma4_meta where id = 1); end $function$
;
CREATE OR REPLACE FUNCTION public.ma4_set_pass(p_code text, p_new text, p_who text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
begin
  perform ma4_check(p_code);
  if length(coalesce(p_new,'')) < 6 then raise exception 'SHORT'; end if;
  update ma4_meta set pass_hash = encode(extensions.digest(p_new, 'sha256'), 'hex') where id = 1;
  return ma4_bump(p_who, '비밀번호 변경');
end $function$
;
CREATE OR REPLACE FUNCTION public.ma4_setting(p_code text, p_key text, p_value jsonb, p_who text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  perform ma4_check(p_code);
  insert into ma4_settings(key, value) values (p_key, p_value) on conflict (key) do update set value = excluded.value;
  return ma4_bump(p_who, '설정 변경: ' || p_key);
end $function$
;
CREATE OR REPLACE FUNCTION public.ma4_together(p_code text, p_a text, p_b text, p_on boolean, p_memo text, p_who text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare x text := least(p_a, p_b); y text := greatest(p_a, p_b);
begin
  perform ma4_check(p_code);
  if x = y then raise exception 'SAME'; end if;
  if p_on then
    insert into ma4_conflicts(a, b, memo, created_by, kind) values (x, y, coalesce(p_memo,''), left(p_who,40), 'together')
    on conflict (a, b) do update set memo = excluded.memo, kind = 'together';
  else
    delete from ma4_conflicts where a = x and b = y and kind = 'together';
  end if;
  return ma4_bump(p_who, case when p_on then '같은 반 묶기: ' else '묶기 해제: ' end ||
    (select name from ma4_students where id = x) || ' + ' || (select name from ma4_students where id = y));
end $function$
;

revoke all on function public.ma4_check(text), public.ma4_bump(text, text) from public, anon, authenticated;
grant execute on function
  public.ma4_rev(text), public.ma4_load(text), public.ma4_patch(text, jsonb, text, text),
  public.ma4_import(text, jsonb, text), public.ma4_conflict(text, text, text, boolean, text, text),
  public.ma4_together(text, text, text, boolean, text, text),
  public.ma4_setting(text, text, jsonb, text), public.ma4_set_pass(text, text, text),
  public.ma4_purge(text, text, text), public.ma4_get_file(text, text), public.ma4_del_setting(text, text, text)
to anon, authenticated;
