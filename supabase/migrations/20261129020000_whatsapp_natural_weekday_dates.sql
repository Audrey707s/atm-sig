begin;

-- Expand the task-creation date parser to cover everyday Indonesian date and
-- time phrases while refusing ambiguous hours without an AM/PM indicator.
create or replace function public.wa_natural_timestamp(p_text text) returns text
language plpgsql stable security invoker set search_path=pg_catalog,public as $$
declare
 value text:=lower(btrim(p_text));
 m text[];
 date_text text;
 month_text text;
 day date;
 hour integer;
 minute integer;
 month_no integer;
 weekday_no integer;
 current_dow integer;
begin
 value:=regexp_replace(value,'^(mulai|tenggat|deadline|tanggal|mulainya|tenggatnya)(\\s+tanggal)?\\s+','','i');
 value:=regexp_replace(value,'\\s+wib$','','i');
 if value ~ '^\\d{4}-\\d{2}-\\d{2}[ t]\\d{2}:\\d{2}$' then
  begin perform replace(value,'t',' ')::timestamp; return replace(value,'t',' '); exception when others then return null; end;
 end if;

 m:=regexp_match(value,'^(.*?)\\s+(?:jam|pukul)\\s*([0-9]{1,2})(?:[:.]([0-9]{2}))?\\s*(pagi|siang|sore|malam)?$');
 if m is null then return null; end if;
 date_text:=btrim(m[1]);
 hour:=m[2]::integer;
 minute:=coalesce(m[3],'0')::integer;
 if hour not between 0 and 23 or minute not between 0 and 59 then return null; end if;
 if m[4] is null and hour between 1 and 11 then return null; end if;
 if m[4] in ('siang','sore','malam') and hour between 1 and 11 then hour:=hour+12; end if;
 if m[4]='pagi' and hour=12 then hour:=0; end if;
 if m[4]='malam' and hour=12 then hour:=0; end if;

 if date_text in ('hari ini','sekarang') then
  day:=(now() at time zone 'Asia/Jakarta')::date;
 elsif date_text='besok' then
  day:=(now() at time zone 'Asia/Jakarta')::date+1;
 elsif date_text='lusa' then
  day:=(now() at time zone 'Asia/Jakarta')::date+2;
 elsif date_text ~ '^\\d{4}-\\d{2}-\\d{2}$' then
  begin day:=date_text::date; exception when others then return null; end;
 else
  m:=regexp_match(date_text,'(?:hari\\s+)?(senin|selasa|rabu|kamis|jumat|jum\\x27at|sabtu|minggu)');
  if m is not null then
   weekday_no:=case m[1] when 'senin' then 1 when 'selasa' then 2 when 'rabu' then 3 when 'kamis' then 4 when 'jumat' then 5 when 'jum\x27at' then 5 when 'sabtu' then 6 else 0 end;
   current_dow:=extract(dow from (now() at time zone 'Asia/Jakarta')::date)::integer;
   day:=(now() at time zone 'Asia/Jakarta')::date+((weekday_no-current_dow+7)%7);
   if day<=(now() at time zone 'Asia/Jakarta')::date then day:=day+7; end if;
  else
   m:=regexp_match(date_text,'^([0-9]{1,2})\\s+(jan|januari|feb|februari|mar|maret|apr|april|mei|may|jun|juni|jul|juli|agu|agustus|ags|sep|september|okt|oktober|nov|november|des|desember)\\s+([0-9]{4})$');
   if m is null then return null; end if;
   month_text:=m[2];
   month_no:=case month_text
    when 'jan' then 1 when 'januari' then 1
    when 'feb' then 2 when 'februari' then 2
    when 'mar' then 3 when 'maret' then 3
    when 'apr' then 4 when 'april' then 4
    when 'mei' then 5 when 'may' then 5
    when 'jun' then 6 when 'juni' then 6
    when 'jul' then 7 when 'juli' then 7
    when 'agu' then 8 when 'agustus' then 8 when 'ags' then 8
    when 'sep' then 9 when 'september' then 9
    when 'okt' then 10 when 'oktober' then 10
    when 'nov' then 11 when 'november' then 11
    when 'des' then 12 when 'desember' then 12
   end;
   begin day:=make_date(m[3]::integer,month_no,m[1]::integer); exception when others then return null; end;
  end if;
 end if;
 return to_char(day,'YYYY-MM-DD')||' '||lpad(hour::text,2,'0')||':'||lpad(minute::text,2,'0');
end $$;

revoke all on function public.wa_natural_timestamp(text) from public,anon,authenticated;
grant execute on function public.wa_natural_timestamp(text) to service_role;

commit;
