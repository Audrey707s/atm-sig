begin;

-- Make task-creation date prompts actionable: distinguish ambiguous 1–11 hour
-- inputs from invalid dates, and explain the exact start/deadline conflict.
create or replace function public.wa_task_create_draft(p_actor uuid,p_previous jsonb,p_text text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,public as $$
declare
 d jsonb:=coalesce(p_previous,'{}');
 incoming jsonb;
 step text;
 field text;
 value text;
 owner_id uuid:=p_actor;
 owner_org integer;
 actor_org integer;
 actor_level integer;
 choices text;
begin
 if coalesce(d->>'judul','')='' then step:='judul';
 elsif coalesce(d->>'mulai','')='' then step:='mulai';
 elsif coalesce(d->>'tenggat','')='' then step:='tenggat';
 else step:='seksi'; end if;

 if btrim(coalesce(p_text,''))<>'' then
  if p_text ~* '^\s*(judul|mulai|tenggat|pic|seksi|kategori|prioritas|evidence|wbs)\s*:' then
   incoming:=public.wa_parse_form(p_text);
  else
   incoming:=jsonb_build_object(step,btrim(p_text));
  end if;

  for field,value in select f.key,f.value from jsonb_each_text(incoming) f loop
   if not ((public.wa_operation_catalog()->'task_create'->'fields')?field) then
    return jsonb_build_object('data',d,'prompt','Field tidak dikenal: '||field||'. Kirim ulang dengan field yang tersedia.');
   end if;
   if field in ('mulai','tenggat') then
    value:=public.wa_natural_timestamp(value);
    if value is null or value !~ '^\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}$' then
     if coalesce(incoming->>field,'') ~* '(jam|pukul)[[:space:]]*[1-9]([:.][0-9]{2})?([[:space:]]|$)'
        and coalesce(incoming->>field,'') !~* '(pagi|siang|sore|malam)' then
      return jsonb_build_object(
       'data',d,
       'prompt','Jam tersebut masih ambigu: apakah pagi atau sore? Balas dengan penanda yang jelas, misalnya “besok jam 4.30 sore” atau “besok jam 16.30”.'
      );
     end if;
     return jsonb_build_object(
      'data',d,
      'prompt','Tanggal/jam belum terbaca. Gunakan contoh “besok jam 8 pagi”, “senin depan jam 16.30”, atau tanggal dan jam WIB (YYYY-MM-DD HH:MM).'
     );
    end if;
    begin
     perform value::timestamp;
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
  return jsonb_build_object(
   'data',d-'tenggat',
   'prompt',
    'Waktu mulai tercatat '||to_char((d->>'mulai')::timestamp,'DD-MM-YYYY HH24:MI')||
    ' WIB, sedangkan tenggat yang Anda kirim '||to_char((d->>'tenggat')::timestamp,'DD-MM-YYYY HH24:MI')||
    ' WIB (lebih awal atau sama). Tenggat harus setelah waktu mulai. Kirim tanggal/jam yang lebih akhir, misalnya “besok jam 17.00” atau “lusa jam 15.30”.'
  );
 end if;

 if d?'pic' and lower(d->>'pic')<>'saya' then
  select id into owner_id from public.users where lower(email)=lower(d->>'pic') and status='aktif';
 end if;
 select org_unit_id into owner_org from public.users where id=owner_id;

 if coalesce(d->>'seksi','')='' and not exists(select 1 from public.org_units where id=owner_org and type='section') then
  select u.org_unit_id,r.level into actor_org,actor_level from public.users u join public.roles r on r.id=u.role_id where u.id=p_actor and u.status='aktif';
  select string_agg(id||' — '||name,E'\n' order by id) into choices
  from (select id,name from public.org_units where type='section' and (actor_level>=5 or id=actor_org or (actor_level=4 and parent_id=actor_org)) order by id limit 20) sections;
  return jsonb_build_object('data',d,'prompt',E'🏢 Pilih seksi untuk tugas ini. Balas ID atau nama seksi:\n'||coalesce(choices,'Tidak ada seksi dalam cakupan Anda.')||E'\n\nPIC tetap akun Anda jika tidak diisi. Pilihan tambahan dapat dikirim sebagai pic: email, kategori: nama, atau prioritas: rendah/sedang/tinggi.\n🔗 https://atm-sig.vercel.app/organizations');
 end if;
 return jsonb_build_object('data',d);
end $$;

revoke all on function public.wa_task_create_draft(uuid,jsonb,text) from public,anon,authenticated;
grant execute on function public.wa_task_create_draft(uuid,jsonb,text) to service_role;

commit;
