begin;

create or replace function public.wa_natural_timestamp(p_text text) returns text
language plpgsql stable security invoker set search_path=pg_catalog,public as $$
declare
 value text:=lower(btrim(p_text));
 m text[];
 date_text text;
 month_text text;
 day date;
 today date:=(now() at time zone 'Asia/Jakarta')::date;
 hour integer;
 minute integer;
 month_no integer;
 weekday_no integer;
 current_dow integer;
 has_besok boolean:=false;
 weekday_text text;
 meridiem text;
begin
 value:=regexp_replace(value,'^(mulai|tenggat|deadline|tanggal|mulainya|tenggatnya)([[:space:]]+tanggal)?[[:space:]]+','','i');
 value:=regexp_replace(value,'[[:space:]]+wib$','','i');
 if value ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}[ t][0-9]{2}:[0-9]{2}$' then
  begin perform replace(value,'t',' ')::timestamp; return replace(value,'t',' '); exception when others then return null; end;
 end if;

 -- Accept both "besok jam 13.00" and "jam 13.00 besok Senin".
 m:=regexp_match(value,'^(?:jam|pukul)[[:space:]]*([0-9]{1,2})(?:[:.]([0-9]{2}))?[[:space:]]*(pagi|siang|sore|malam)?[[:space:]]+(.+)$');
 if m is not null then
  hour:=m[1]::integer; minute:=coalesce(m[2],'0')::integer; meridiem:=m[3]; date_text:=btrim(m[4]);
 else
  m:=regexp_match(value,'^(.*?)[[:space:]]+(?:jam|pukul)[[:space:]]*([0-9]{1,2})(?:[:.]([0-9]{2}))?[[:space:]]*(pagi|siang|sore|malam)?$');
  if m is null then return null; end if;
  date_text:=btrim(m[1]); hour:=m[2]::integer; minute:=coalesce(m[3],'0')::integer; meridiem:=m[4];
 end if;
 if hour not between 0 and 23 or minute not between 0 and 59 then return null; end if;
 if meridiem is not null and meridiem in ('pagi','siang','sore','malam') then
  if hour>12 then return null; end if;
  if meridiem='pagi' and hour=12 then hour:=0;
  elsif meridiem in ('siang','sore','malam') and hour<12 then hour:=hour+12;
  end if;
 elsif hour between 1 and 11 then
  -- A 1–11 hour without an AM/PM marker is ambiguous.
  return null;
 end if;

 has_besok:=date_text ~* '^besok\b';
 weekday_text:=substring(date_text from '(senin|selasa|rabu|kamis|jumat|sabtu|minggu)');
 if has_besok then
  day:=today+1;
  if weekday_text is not null then
   weekday_no:=case weekday_text when 'senin' then 1 when 'selasa' then 2 when 'rabu' then 3 when 'kamis' then 4 when 'jumat' then 5 when 'sabtu' then 6 else 0 end;
   if extract(dow from day)::integer<>weekday_no then return null; end if;
  end if;
 elsif date_text in ('hari ini','sekarang') then
  day:=today;
 elsif date_text='lusa' then
  day:=today+2;
 elsif date_text ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
  begin day:=date_text::date; exception when others then return null; end;
 elsif weekday_text is not null then
  weekday_no:=case weekday_text when 'senin' then 1 when 'selasa' then 2 when 'rabu' then 3 when 'kamis' then 4 when 'jumat' then 5 when 'sabtu' then 6 else 0 end;
  current_dow:=extract(dow from today)::integer;
  day:=today+((weekday_no-current_dow+7)%7);
  if day<=today then day:=day+7; end if;
 else
  m:=regexp_match(date_text,'^([0-9]{1,2})[[:space:]]+(jan|januari|feb|februari|mar|maret|apr|april|mei|may|jun|juni|jul|juli|agu|agustus|ags|sep|september|okt|oktober|nov|november|des|desember)[[:space:]]+([0-9]{4})$');
  if m is null then return null; end if;
  month_text:=m[2];
  month_no:=case month_text
   when 'jan' then 1 when 'januari' then 1 when 'feb' then 2 when 'februari' then 2
   when 'mar' then 3 when 'maret' then 3 when 'apr' then 4 when 'april' then 4
   when 'mei' then 5 when 'may' then 5 when 'jun' then 6 when 'juni' then 6
   when 'jul' then 7 when 'juli' then 7 when 'agu' then 8 when 'agustus' then 8 when 'ags' then 8
   when 'sep' then 9 when 'september' then 9 when 'okt' then 10 when 'oktober' then 10
   when 'nov' then 11 when 'november' then 11 when 'des' then 12 when 'desember' then 12
  end;
  begin day:=make_date(m[3]::integer,month_no,m[1]::integer); exception when others then return null; end;
 end if;
 return to_char(day,'YYYY-MM-DD')||' '||lpad(hour::text,2,'0')||':'||lpad(minute::text,2,'0');
end $$;

revoke all on function public.wa_natural_timestamp(text) from public,anon,authenticated;
grant execute on function public.wa_natural_timestamp(text) to service_role;

commit;
