-- =====================================================================
-- Food Rescue Malang: etalase demo yang selalu terisi (khusus prototipe)
--
-- Jalankan di Supabase SQL Editor SETELAH food_rescue_v2.sql dan
-- food_rescue_security_auth.sql (versi terbaru, yang menambah kolom
-- makanan_sisa.foto_url). Aman dijalankan ulang.
--
-- Isinya:
--   1. 16 menu untuk 3 penyedia demo (Cota Slice, Ayam Rempah Lado Malang,
--      Dikichi): 3 menu contoh bawaan + 13 menu tambahan, tersebar di semua
--      kategori. Menu yang sudah ada tidak diduplikasi.
--   2. Foto berbeda untuk setiap menu (kolom foto_url). Foto hanya diisi bila
--      masih kosong, jadi foto yang dipasang penyedia sendiri tidak ditimpa.
--   3. fn_segarkan_etalase_demo(): menu penyedia demo yang sudah lewat batas
--      ambil atau habis stoknya "dimasak ulang": stok penuh lagi, batas ambil
--      baru antara 1,5 jam dan 23 jam dari sekarang (bervariasi supaya ada yang
--      Segera Berakhir dan ada yang besok), kedaluwarsa 4 jam setelahnya
--      (tetap di dalam aturan batas ambil maksimal 24 jam). Menu yang masih aktif
--      tidak diubah, jadi permintaan yang sedang berjalan aman.
--   4. Menjadwalkan fungsi itu tiap 15 menit dengan pg_cron, bila tersedia.
--      Tanpa pg_cron, jalankan baris terakhir file ini sebelum demo.
--
-- Tidak menambah tabel.
-- =====================================================================

do $$ begin
  if not exists (select 1 from information_schema.columns
                  where table_schema = 'public' and table_name = 'makanan_sisa' and column_name = 'foto_url') then
    raise exception 'Kolom makanan_sisa.foto_url belum ada. Jalankan dulu food_rescue_security_auth.sql versi terbaru.';
  end if;
end $$;

-- ---------------------------------------------------------------------
-- 1 & 2. Menu contoh + foto (foto Unsplash, satu per menu)
-- ---------------------------------------------------------------------
drop table if exists pg_temp.menu_demo;
create temporary table menu_demo (usaha text, nama text, satuan text, stok int, jam numeric,
                                  normal int, diskon int, foto text);
insert into menu_demo values
  -- Cota Slice (Pizza)
  ('Cota Slice',              'Beefumo',                 'slice', 10, null, null, null, '1574071318508-1cdbab80d002'),
  ('Cota Slice',              'Pepperoni Slice',         'slice', 16,  1.5, 28000, 14000, '1628840042765-356cda07504e'),
  ('Cota Slice',              'Pizza Sayur Keju',        'slice', 12,    7, 26000, 13000, '1593560708920-61dd98c46a4e'),
  ('Cota Slice',              'Nasi Goreng Kampung',     'porsi', 10,   20, 25000, 15000, '1603133872878-684f208fb84b'),
  ('Cota Slice',              'Roti Bawang Keju',        'pcs',   12,    5, 18000,  9000, '1509440159596-0249088772ff'),
  ('Cota Slice',              'Es Kopi Susu Gula Aren',  'cup',   12,    9, 22000, 11000, '1461023058943-07fcbe16d735'),
  -- Ayam Rempah Lado Malang (Ayam Rempah)
  ('Ayam Rempah Lado Malang', 'Ayam Lado',               'porsi',  8, null, null, null, '1569058242253-92a9c755a0ec'),
  ('Ayam Rempah Lado Malang', 'Nasi Ayam Rempah',        'porsi', 10,    6, 25000, 15000, '1512058564366-18510be2db19'),
  ('Ayam Rempah Lado Malang', 'Ayam Bakar Rempah',       'porsi',  8,   18, 30000, 18000, '1532550907401-a500c9a57435'),
  ('Ayam Rempah Lado Malang', 'Sate Ayam',               'porsi', 12,  3.5, 24000, 12000, '1555939594-58d7cb561ad1'),
  ('Ayam Rempah Lado Malang', 'Es Teh Manis',            'gelas', 20,    2,  8000,  4000, '1556679343-c7306c1976bc'),
  -- Dikichi (Fried Chicken)
  ('Dikichi',                 'Nashville',               'porsi', 12, null, null, null, '1626645738196-c2a7c87a8f58'),
  ('Dikichi',                 'Chicken Wings 6 pcs',     'box',    8,   23, 40000, 20000, '1562967914-608f82629710'),
  ('Dikichi',                 'Ayam Panggang Madu',      'porsi',  6,  2.5, 45000, 25000, '1606728035253-49e8a23146de'),
  ('Dikichi',                 'Kentang Goreng',          'porsi', 15,   14, 15000,  7000, '1630384060421-cb20d0e0649d'),
  ('Dikichi',                 'Cupcake Vanila',          'pcs',   15,   12, 12000,  6000, '1612203985729-70726954388c');

-- Menu tambahan (baris dengan jam = menu baru; Beefumo, Ayam Lado, Nashville sudah ada di data contoh)
insert into makanan_sisa (id_penyedia, nama_makanan, satuan_makanan, stok_awal, stok_tersedia,
                          batas_ambil, waktu_kadaluarsa, harga_normal, harga_diskon, foto_url)
select p.id_penyedia, v.nama, v.satuan, v.stok, v.stok,
       now() + v.jam * interval '1 hour', now() + (v.jam + 4) * interval '1 hour',
       v.normal, v.diskon,
       'https://images.unsplash.com/photo-' || v.foto || '?auto=format&fit=crop&w=600&q=70'
from menu_demo v
join penyedia_makanan p on p.nama_usaha = v.usaha
where v.jam is not null
  and not exists (select 1 from makanan_sisa m
                  where m.id_penyedia = p.id_penyedia and m.nama_makanan = v.nama);

-- Foto untuk semua menu demo yang belum punya foto (termasuk 3 menu bawaan)
update makanan_sisa m
   set foto_url = 'https://images.unsplash.com/photo-' || v.foto || '?auto=format&fit=crop&w=600&q=70'
  from menu_demo v
  join penyedia_makanan p on p.nama_usaha = v.usaha
 where m.id_penyedia = p.id_penyedia and m.nama_makanan = v.nama and m.foto_url is null;

drop table menu_demo;

-- ---------------------------------------------------------------------
-- 3. Penyegar etalase demo
-- ---------------------------------------------------------------------
create or replace function fn_segarkan_etalase_demo()
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  -- jam batas ambil yang dipakai bergiliran: campuran < 3 jam, < 12 jam, sampai besok
  v_jam  numeric[] := array[1.5, 2.5, 4, 6, 9, 12, 14, 18, 23];
  v_ubah integer;
begin
  with antre as (
    select ms.id_makanan,
           row_number() over (order by ms.id_makanan) as urut
    from makanan_sisa ms
    join penyedia_makanan p on p.id_penyedia = ms.id_penyedia
    where p.nama_usaha in ('Cota Slice', 'Ayam Rempah Lado Malang', 'Dikichi')
      and (ms.batas_ambil < now() + interval '30 minutes' or ms.stok_tersedia = 0)
  )
  update makanan_sisa ms
     set stok_tersedia    = ms.stok_awal,
         batas_ambil      = now() + v_jam[1 + ((a.urut - 1) % array_length(v_jam, 1))::int] * interval '1 hour',
         waktu_kadaluarsa = least(now() + v_jam[1 + ((a.urut - 1) % array_length(v_jam, 1))::int] * interval '1 hour' + interval '4 hours',
                                  now() + interval '48 hours'),
         dibuat_pada      = now()
    from antre a
   where ms.id_makanan = a.id_makanan;

  get diagnostics v_ubah = row_count;
  return v_ubah;
end;
$$;

-- Hanya pemilik database (dan pg_cron) yang boleh menjalankannya.
revoke all on function fn_segarkan_etalase_demo() from public;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on function fn_segarkan_etalase_demo() from anon';
  end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute 'revoke all on function fn_segarkan_etalase_demo() from authenticated';
  end if;
end $$;

-- ---------------------------------------------------------------------
-- 4. Jadwal otomatis tiap 15 menit (pg_cron). Di Supabase, pg_cron bisa
--    diaktifkan lewat Database -> Extensions -> pg_cron.
-- ---------------------------------------------------------------------
do $$
begin
  begin
    create extension if not exists pg_cron;
  exception when others then
    raise notice 'pg_cron tidak tersedia (%). Jalankan "select fn_segarkan_etalase_demo();" sebelum demo.', sqlerrm;
    return;
  end;
  perform cron.schedule('segarkan-etalase-demo', '*/15 * * * *', 'select public.fn_segarkan_etalase_demo()');
  raise notice 'Jadwal pg_cron "segarkan-etalase-demo" aktif: tiap 15 menit.';
exception when others then
  raise notice 'Jadwal pg_cron gagal dibuat (%). Jalankan "select fn_segarkan_etalase_demo();" sebelum demo.', sqlerrm;
end $$;

-- ---------------------------------------------------------------------
-- Segarkan sekarang juga, lalu tampilkan hasilnya.
-- ---------------------------------------------------------------------
select fn_segarkan_etalase_demo() as menu_disegarkan;

select nama_usaha, nama_makanan, stok_tersedia, status_makanan,
       to_char(batas_ambil at time zone 'Asia/Jakarta', 'DD Mon HH24:MI') as batas_ambil_wib
from v_makanan_tersedia
order by batas_ambil;

-- Mematikan jadwal setelah demo:
--   select cron.unschedule('segarkan-etalase-demo');
