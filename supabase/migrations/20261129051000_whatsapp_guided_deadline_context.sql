begin;
-- Show both timestamps when an AI-guided deadline is earlier than its start.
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
    question:='Waktu mulai tercatat '||to_char((d->>'mulai')::timestamp,'DD-MM-YYYY HH24:MI')||
      ' WIB, sedangkan tenggat yang Anda kirim '||to_char((d->>'tenggat')::timestamp,'DD-MM-YYYY HH24:MI')||
      ' WIB (lebih awal atau sama). Tenggat harus setelah waktu mulai. Kirim tanggal/jam yang lebih akhir.';
    d:=d-'tenggat';field:='tenggat';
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
commit;
