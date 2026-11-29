begin;

-- Keep the Fonnte native guided flow and ATM Agent date interpretation identical.
CREATE OR REPLACE FUNCTION public.wa_natural_timestamp(p_text text)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'pg_catalog', 'public'
AS $function$
declare
 value text:=lower(btrim(p_text));
 m text[];
 date_text text;
 month_text text;
 day date;
 today date:=(now() at time zone 'Asia/Jakarta')::date;
 hour integer;
 minute integer;
 hour_text text;
 month_no integer;
 weekday_no integer;
 current_dow integer;
 meridiem text;
 weekday_text text;
 midnight_rollover boolean:=false;
begin
 value:=regexp_replace(value,'^(mulai|tenggat|deadline|tanggal|mulainya|tenggatnya)([[:space:]]+tanggal)?[[:space:]]+','','i');
 value:=regexp_replace(value,'[[:space:]]+wib$','','i');
 if value ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}[ t][0-9]{2}:[0-9]{2}$' then
  begin perform replace(value,'t',' ')::timestamp; return replace(value,'t',' '); exception when others then return null; end;
 end if;
 -- Accept both date-first and time-first Indonesian phrases.
 m:=regexp_match(value,'^(?:jam|pukul)[[:space:]]*([0-9]{1,2})(?:[:.]([0-9]{2}))?[[:space:]]*(pagi|siang|sore|malam|dini[[:space:]]+hari)?[[:space:]]+(.+)$');
 if m is not null then
  hour_text:=m[1];hour:=m[1]::integer;minute:=coalesce(m[2],'0')::integer;meridiem:=replace(m[3],'  ',' ');date_text:=btrim(m[4]);
 else
  m:=regexp_match(value,'^(.*?)[[:space:]]+(?:jam|pukul)[[:space:]]*([0-9]{1,2})(?:[:.]([0-9]{2}))?[[:space:]]*(pagi|siang|sore|malam|dini[[:space:]]+hari)?$');
  if m is null then return null; end if;
  date_text:=btrim(m[1]);hour_text:=m[2];hour:=m[2]::integer;minute:=coalesce(m[3],'0')::integer;meridiem:=replace(m[4],'  ',' ');
 end if;
 if hour not between 0 and 23 or minute not between 0 and 59 then return null; end if;
 if meridiem is not null then
  if hour>12 then return null; end if;
  if meridiem in ('pagi','dini hari') and hour=12 then hour:=0;
  elsif meridiem='malam' and hour=12 then hour:=0;midnight_rollover:=true;
  elsif meridiem in ('siang','sore') and hour between 1 and 11 then hour:=hour+12;
  elsif meridiem='malam' and hour between 6 and 11 then hour:=hour+12;
  elsif meridiem='malam' and hour between 1 and 5 then return null;
  end if;
 elsif hour between 1 and 11 and not (length(hour_text)=2 and left(hour_text,1)='0') then
  -- A non-zero-padded 1–11 hour needs an explicit period marker.
  return null;
 end if;
 weekday_text:=substring(date_text from '(senin|selasa|rabu|kamis|jumat|sabtu|minggu)');
 if date_text ~* '^besok([[:space:]]|$)' then
  day:=today+1;
  if weekday_text is not null then
   weekday_no:=case weekday_text when 'senin' then 1 when 'selasa' then 2 when 'rabu' then 3 when 'kamis' then 4 when 'jumat' then 5 when 'sabtu' then 6 else 0 end;
   if extract(dow from day)::integer<>weekday_no then return null; end if;
  end if;
 elsif date_text in ('hari ini','sekarang') then day:=today;
 elsif date_text='lusa' then day:=today+2;
 elsif date_text ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
  begin day:=date_text::date;exception when others then return null;end;
 elsif weekday_text is not null then
  weekday_no:=case weekday_text when 'senin' then 1 when 'selasa' then 2 when 'rabu' then 3 when 'kamis' then 4 when 'jumat' then 5 when 'sabtu' then 6 else 0 end;
  current_dow:=extract(dow from today)::integer;
  day:=today+((weekday_no-current_dow+7)%7);
  if day<=today then day:=day+7;end if;
 else
  m:=regexp_match(date_text,'^([0-9]{1,2})[[:space:]]+(jan|januari|feb|februari|mar|maret|apr|april|mei|may|jun|juni|jul|juli|agu|agustus|ags|sep|september|okt|oktober|nov|november|des|desember)[[:space:]]+([0-9]{4})$');
  if m is null then return null;end if;
  month_text:=m[2];
  month_no:=case month_text when 'jan' then 1 when 'januari' then 1 when 'feb' then 2 when 'februari' then 2 when 'mar' then 3 when 'maret' then 3 when 'apr' then 4 when 'april' then 4 when 'mei' then 5 when 'may' then 5 when 'jun' then 6 when 'juni' then 6 when 'jul' then 7 when 'juli' then 7 when 'agu' then 8 when 'agustus' then 8 when 'ags' then 8 when 'sep' then 9 when 'september' then 9 when 'okt' then 10 when 'oktober' then 10 when 'nov' then 11 when 'november' then 11 when 'des' then 12 when 'desember' then 12 end;
  begin day:=make_date(m[3]::integer,month_no,m[1]::integer);exception when others then return null;end;
 end if;
 if midnight_rollover then day:=day+1;end if;
 return to_char(day,'YYYY-MM-DD')||' '||lpad(hour::text,2,'0')||':'||lpad(minute::text,2,'0');
end $function$;

CREATE OR REPLACE FUNCTION public.atm_ai_guided_fields(p_actor uuid, p_op text, p_data jsonb, p_target text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'pg_catalog', 'public'
AS $function$
declare d jsonb:=coalesce(p_data,'{}'); spec jsonb:=public.wa_operation_catalog()->p_op; field text; question text; options jsonb:='[]'; result jsonb;
 actor_level integer; actor_org integer; owner_id uuid:=p_actor; owner_org integer; matches uuid[]; value text; section_id integer;
 old_role text:=current_user; old_claims text:=current_setting('request.jwt.claims',true); old_sub text:=current_setting('request.jwt.claim.sub',true);
begin
 select u.org_unit_id,r.level into actor_org,actor_level from public.users u join public.roles r on r.id=u.role_id where u.id=p_actor and u.status='aktif';
 if actor_level is null or spec is null or actor_level<(spec->>'minimumRole')::integer then return jsonb_build_object('ok',false,'message','Aksi berada di luar hak akses Anda.');end if;
 for field in select jsonb_object_keys(d) loop if not (spec->'fields')?field then return jsonb_build_object('ok',false,'message','Isian tidak tersedia untuk aksi ini.');end if;end loop;
 field:=null;
 <<dates>> begin
  if p_op in ('task_create','task_duplicate','task_deadline','task_update') then
   for value in select key from jsonb_each_text(d) where key in ('mulai','tenggat') loop
    if d->>value !~ '^\\d{4}-\\d{2}-\\d{2}[ T]\\d{2}:\\d{2}$' then
     if public.wa_natural_timestamp(d->>value) is null then
      d:=coalesce(d,p_data)-value;field:=value;
      if coalesce(p_data->>value,'') ~* '(jam|pukul)[[:space:]]*[1-9]([:.][0-9]{2})?([[:space:]]|$)'
         and coalesce(p_data->>value,'') !~* '(pagi|siang|sore|malam|dini[[:space:]]+hari)' then
       question:='Jam tersebut masih ambigu: apakah pagi atau sore? Balas misalnya “besok jam 4.30 sore” atau “besok jam 16.30”.';
      elsif coalesce(p_data->>value,'') ~* '(jam|pukul)[[:space:]]*[1-5]([:.][0-9]{2})?[[:space:]]*malam' then
       question:='Jam malam tersebut masih ambigu: apakah dini hari atau sore? Balas misalnya “besok jam 04.30 dini hari” atau “besok jam 16.30”.';
      else
       question:='Tanggal/jam belum terbaca. Gunakan “besok jam 8 pagi”, “besok jam 16.30”, atau tanggal dan jam WIB (YYYY-MM-DD HH:MM).';
      end if;
      exit dates;
     end if;
     d:=jsonb_set(d,array[value],to_jsonb(public.wa_natural_timestamp(d->>value)));
    end if;
    begin perform (d->>value)::timestamp;
    exception when invalid_datetime_format or datetime_field_overflow then
     d:=d-value;field:=value;question:='Tanggal atau jam itu tidak valid. Kirim ulang tanggal/jam yang benar.';exit dates;
    end;
   end loop;
   if d?'mulai' and d?'tenggat' and (d->>'tenggat')::timestamp<=(d->>'mulai')::timestamp then
    d:=d-'tenggat';field:='tenggat';
    question:='Waktu mulai tercatat '||to_char((d->>'mulai')::timestamp,'DD-MM-YYYY HH24:MI')||
      ' WIB, sedangkan tenggat yang dikirim lebih awal atau sama. Tenggat harus setelah waktu mulai. Kirim tanggal/jam yang lebih akhir.';
    exit dates;
   end if;
  end if;
 end dates;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',p_actor,'role','authenticated')::text,true);perform set_config('request.jwt.claim.sub',p_actor::text,true);perform set_config('role','authenticated',true);
 <<guided>> begin
  if field is not null then exit guided;end if;
  if p_op in ('task_create','task_duplicate','template_create','task_reassign') and d?'pic' and lower(d->>'pic')<>'saya' then
   select array_agg(u.id) into matches from public.users u join public.roles r on r.id=u.role_id where u.status='aktif' and r.level>=2 and (lower(u.name)=lower(btrim(d->>'pic')) or lower(u.email)=lower(btrim(d->>'pic')));
   if coalesce(cardinality(matches),0)<>1 then d:=d-'pic';field:='pic';question:='PIC belum cocok dengan satu akun aktif. Siapa PIC-nya? Sebutkan nama lengkap atau email.';exit guided;end if;
   owner_id:=matches[1];
  end if;
  if p_op in ('task_create','task_duplicate','template_create') then
   if actor_level=2 and owner_id<>p_actor then result:=jsonb_build_object('ok',false,'message','Role PIC hanya dapat membuat pekerjaan untuk dirinya sendiri.');exit guided;end if;
   select org_unit_id into owner_org from public.users where id=owner_id;
   if (spec->'fields')?'seksi' and not d?'seksi' and exists(select 1 from public.org_units where id=owner_org and type='section') then d:=d||jsonb_build_object('seksi',owner_org::text);end if;
  end if;
  if p_op='template_create' and d?'judul' and not d?'nama' then d:=d||jsonb_build_object('nama',d->>'judul');end if;
  if d?'seksi' then
   select min(o.id) into section_id from public.org_units o where o.type='section' and (o.id::text=d->>'seksi' or lower(o.name)=lower(btrim(d->>'seksi'))) having count(*)=1;
   if section_id is null then d:=d-'seksi';
   elsif not public.can_manage_org_unit(section_id) then result:=jsonb_build_object('ok',false,'message','Seksi atau PIC berada di luar cakupan pengelolaan akun Anda.');exit guided;end if;
  end if;
  if p_op='template_create' and d?'kategori' and section_id is not null and not exists(select 1 from public.task_categories where org_unit_id=section_id and is_active and lower(name)=lower(btrim(d->>'kategori'))) then d:=d-'kategori';end if;
  select key into field from (select x.value as key,x.n from jsonb_array_elements_text(spec->'required') with ordinality x(value,n)) required where coalesce(btrim(d->>key),'')='' order by n limit 1;
  if p_op='template_create' then
   select key into field from unnest(array['judul','seksi','kategori','frekuensi','hari','mulai','tenggat']) with ordinality x(key,n) where coalesce(btrim(d->>key),'')='' order by n limit 1;
  end if;
  if p_op in ('task_update','category_update','template_update','org_update') and d='{}'::jsonb then field:='update';end if;
  if p_op='org_create' and d->>'tipe' in ('unit','section') and coalesce(d->>'induk','')='' then field:='induk';end if;
  if p_op='task_create' and field is null and section_id is null then field:='seksi';end if;
  if p_op='task_deadline' and actor_level=2 and coalesce(d->>'alasan','')='' then field:='alasan';end if;
  if p_op='task_review' and lower(d->>'keputusan')='revisi' and coalesce(d->>'komentar','')='' then field:='komentar';end if;
  if p_op like 'template_%' then
   if d?'frekuensi' and d->>'frekuensi' not in ('weekly','monthly') then field:='frekuensi';d:=d-'frekuensi';end if;
   for value in select key from jsonb_each_text(d) where key in ('hari','mulai','tenggat') loop
    if d->>value !~ '^[0-9]+$' then field:=value;d:=d-value;exit;end if;
   end loop;
   if d?'hari' and ((d->>'hari')::integer<1 or (d->>'hari')::integer>case when d->>'frekuensi'='weekly' then 7 else 31 end) then d:=d-'hari';field:='hari';end if;
   if d?'mulai' and (d->>'mulai')::integer not between 0 and 365 then d:=d-'mulai';field:='mulai';end if;
   if d?'tenggat' and ((d->>'tenggat')::integer not between 1 and 366 or (d?'mulai' and (d->>'tenggat')::integer<=(d->>'mulai')::integer)) then d:=d-'tenggat';field:='tenggat';end if;
  end if;
 end guided;
 if result is null then
  if field='induk' and p_op like 'org_%' then
   select coalesce(jsonb_agg(jsonb_build_object('label',o.name,'value',o.id::text) order by o.id),'[]') into options from public.org_units o where o.type=case when d->>'tipe'='section' then 'unit'::public.org_unit_type else 'department'::public.org_unit_type end and public.can_manage_org_unit(o.id);
  elsif field='seksi' then
   select coalesce(jsonb_agg(jsonb_build_object('label',o.name,'value',o.id::text) order by o.id),'[]') into options from public.org_units o where o.type='section' and public.can_manage_org_unit(o.id);
  elsif field='kategori' and section_id is not null then
   select coalesce(jsonb_agg(jsonb_build_object('label',c.name,'value',c.name) order by c.name),'[]') into options from public.task_categories c where c.org_unit_id=section_id and c.is_active;
  elsif field='frekuensi' then options:='[{"label":"Mingguan","value":"weekly"},{"label":"Bulanan","value":"monthly"}]';end if;
  question:=coalesce(question,case field
   when 'induk' then 'Di bawah organisasi mana? Sebutkan ID induk atau pilih nomor.'
   when 'judul' then 'Apa judul tugasnya? Balas dengan judul saja.' when 'nama' then 'Apa nama yang ingin digunakan?'
   when 'pic' then 'Siapa PIC tujuannya? Sebutkan nama atau email.' when 'alasan' then 'Apa alasan pemindahan atau perubahan ini?'
   when 'seksi' then 'Tugas ini untuk seksi mana? Sebutkan nama seksi atau pilih nomor di bawah.'
   when 'kategori' then case when jsonb_array_length(options)=0 then 'Belum ada kategori aktif pada seksi ini. Sebutkan kategori yang sudah tersedia, atau buat kategori melalui halaman Kategori Tasks.' else 'Kategori tugasnya yang mana? Pilih nomor atau sebutkan namanya.' end
   when 'frekuensi' then 'Tugas ini berulang mingguan atau bulanan?'
   when 'hari' then case when d->>'frekuensi'='weekly' then 'Setiap hari apa? Misalnya “setiap Senin”.' else 'Setiap tanggal berapa dalam sebulan? Misalnya “tanggal 5”.' end
   when 'mulai' then case when p_op like 'template_%' then 'Mulai berapa hari setelah jadwal? Misalnya “hari yang sama” atau “satu hari setelah jadwal”.' else 'Kapan mulai? Misalnya “besok jam 8 pagi”.' end
   when 'tenggat' then case when p_op like 'template_%' then 'Tenggat berapa hari setelah jadwal? Misalnya “dua hari setelah jadwal”.' else 'Kapan tenggatnya? Misalnya “lusa jam 4 sore”.' end
   when 'update' then 'Bagian mana yang ingin diubah? Misalnya “ganti PIC-nya menjadi Nata”, “ganti judul jadi ...”, atau prioritas/tenggat.'
   when 'status' then 'Status apa yang diinginkan? Balas Belum Dimulai, Berjalan, Terhambat, Menunggu Review, atau Selesai.' when 'progres' then 'Berapa persen progresnya sekarang?' when 'komentar' then 'Apa isi komentar atau alasan revisinya?'
   when 'deskripsi' then 'Apa deskripsi yang ingin dicatat?' when 'penerima' then 'Siapa yang dimintai bantuan? Sebutkan nama atau email.'
   else 'Mohon lengkapi '||coalesce(spec->'fields'->>field,field)||'.' end);
  if field is not null and jsonb_array_length(options)>0 then select question||E'\n'||string_agg(x.n||'. '||(x.value->>'label'),E'\n' order by x.n) into question from jsonb_array_elements(options) with ordinality x(value,n);end if;
  result:=jsonb_build_object('ok',true,'data',d,'field',field,'question',question,'options',options);
 end if;
 perform set_config('role',old_role,true);perform set_config('request.jwt.claims',coalesce(old_claims,''),true);perform set_config('request.jwt.claim.sub',coalesce(old_sub,''),true);
 return result;
end $function$
;


-- Native Fonnte form shares the same explicit clarification for 1–5 malam.
CREATE OR REPLACE FUNCTION public.wa_task_create_draft(p_actor uuid, p_previous jsonb, p_text text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'pg_catalog', 'public'
AS $function$
declare
 d jsonb:=coalesce(p_previous,'{}'); incoming jsonb; step text; field text; value text;
 owner_id uuid:=p_actor; owner_org integer; actor_org integer; actor_level integer; choices text;
begin
 if coalesce(d->>'judul','')='' then step:='judul';
 elsif coalesce(d->>'mulai','')='' then step:='mulai';
 elsif coalesce(d->>'tenggat','')='' then step:='tenggat';
 else step:='seksi'; end if;
 if btrim(coalesce(p_text,''))<>'' then
  if p_text ~* '^\s*(judul|mulai|tenggat|pic|seksi|kategori|prioritas|evidence|wbs)\s*:' then incoming:=public.wa_parse_form(p_text);
  else incoming:=jsonb_build_object(step,btrim(p_text)); end if;
  for field,value in select f.key,f.value from jsonb_each_text(incoming) f loop
   if not ((public.wa_operation_catalog()->'task_create'->'fields')?field) then
    return jsonb_build_object('data',d,'prompt','Field tidak dikenal: '||field||'. Kirim ulang dengan field yang tersedia.');
   end if;
   if field in ('mulai','tenggat') then
    value:=public.wa_natural_timestamp(value);
    if value is null or value !~ '^\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}$' then
     if coalesce(incoming->>field,'') ~* '(jam|pukul)[[:space:]]*[1-9]([:.][0-9]{2})?([[:space:]]|$)'
        and coalesce(incoming->>field,'') !~* '(pagi|siang|sore|malam|dini[[:space:]]+hari)' then
      return jsonb_build_object('data',d,'prompt','Jam tersebut masih ambigu: apakah pagi atau sore? Balas dengan penanda yang jelas, misalnya “besok jam 4.30 sore” atau “besok jam 16.30”.');
     elsif coalesce(incoming->>field,'') ~* '(jam|pukul)[[:space:]]*[1-5]([:.][0-9]{2})?[[:space:]]*malam' then
      return jsonb_build_object('data',d,'prompt','Jam malam tersebut masih ambigu: apakah dini hari atau sore? Balas misalnya “besok jam 04.30 dini hari” atau “besok jam 16.30”.');
     end if;
     return jsonb_build_object('data',d,'prompt','Tanggal/jam belum terbaca. Gunakan contoh “besok jam 8 pagi”, “senin depan jam 16.30”, atau tanggal dan jam WIB (YYYY-MM-DD HH:MM).');
    end if;
    begin perform value::timestamp;
    exception when invalid_datetime_format or datetime_field_overflow then
     return jsonb_build_object('data',d,'prompt','Tanggal '||field||' tidak valid. Kirim ulang tanggal yang benar.');
    end;
    incoming:=incoming||jsonb_build_object(field,replace(value,'T',' '));
   end if;
  end loop;
  d:=d||incoming;
 end if;
 if coalesce(d->>'judul','')='' then
  return jsonb_build_object('data',d,'prompt',E'✍️ *Buat tugas — 1/3*\nApa judul tugasnya? Balas judul saja.\n\nKirim field sekaligus juga boleh: judul, mulai, tenggat (satu field: isi per baris).\nKetik BATAL untuk membatalkan.');
 elsif length(d->>'judul')>200 then
  return jsonb_build_object('data',d-'judul','prompt','Judul maksimal 200 karakter. Kirim judul yang lebih singkat.');
 elsif coalesce(d->>'mulai','')='' then
  return jsonb_build_object('data',d,'prompt',E'📅 *Buat tugas — 2/3*\nKapan mulai? Balas misalnya “besok jam 8 pagi” atau tanggal dan jam WIB: '||to_char(now() at time zone 'Asia/Jakarta','YYYY-MM-DD')||' 08:00');
 elsif coalesce(d->>'tenggat','')='' then
  return jsonb_build_object('data',d,'prompt',E'⏰ *Buat tugas — 3/3*\nKapan tenggatnya? Balas misalnya “lusa jam 4 sore” atau tanggal dan jam WIB. Harus setelah waktu mulai.');
 end if;
 if (d->>'tenggat')::timestamp<=(d->>'mulai')::timestamp then
  return jsonb_build_object('data',d-'tenggat','prompt',
   'Waktu mulai tercatat '||to_char((d->>'mulai')::timestamp,'DD-MM-YYYY HH24:MI')||
   ' WIB, sedangkan tenggat yang Anda kirim '||to_char((d->>'tenggat')::timestamp,'DD-MM-YYYY HH24:MI')||
   ' WIB (lebih awal atau sama). Tenggat harus setelah waktu mulai. Kirim tanggal/jam yang lebih akhir, misalnya “besok jam 17.00” atau “lusa jam 15.30”.');
 end if;
 if d?'pic' and lower(d->>'pic')<>'saya' then select id into owner_id from public.users where lower(email)=lower(d->>'pic') and status='aktif'; end if;
 select org_unit_id into owner_org from public.users where id=owner_id;
 if coalesce(d->>'seksi','')='' and not exists(select 1 from public.org_units where id=owner_org and type='section') then
  select u.org_unit_id,r.level into actor_org,actor_level from public.users u join public.roles r on r.id=u.role_id where u.id=p_actor and u.status='aktif';
  select string_agg(id||' — '||name,E'\n' order by id) into choices from
   (select id,name from public.org_units where type='section' and (actor_level>=5 or id=actor_org or (actor_level=4 and parent_id=actor_org)) order by id limit 20) sections;
  return jsonb_build_object('data',d,'prompt',E'🏢 Pilih seksi untuk tugas ini. Balas ID atau nama seksi:\n'||coalesce(choices,'Tidak ada seksi dalam cakupan Anda.')||E'\n\nPIC tetap akun Anda jika tidak diisi. Pilihan tambahan dapat dikirim sebagai pic: email, kategori: nama, atau prioritas: rendah/sedang/tinggi.\n🔗 https://atm-sig.vercel.app/organizations');
 end if;
 return jsonb_build_object('data',d);
end $function$
;

commit;
