-- =====================================================================
-- FOOD RESCUE MALANG: export basis data (struktur + data contoh)
-- Dibuat dengan pg_dump dari PostgreSQL 18, database food_rescue.
-- Isi: 11 tabel, 4 view, 5 function aplikasi, 6 trigger, index, dan data contoh.
--
-- Cara memulihkan: buat database kosong, lalu jalankan file ini
--   psql    : psql -d food_rescue -f food_rescue_export.sql
--   pgAdmin : buka Query Tool pada database kosong, buka file ini, lalu Execute
--
-- Catatan: batas ambil memakai waktu saat export, jadi status makanan akan
-- menjadi "Kedaluwarsa" setelah lewat. Untuk menyegarkan etalase contoh:
--   update makanan_sisa set batas_ambil = now() + interval '5 hours',
--                           waktu_kadaluarsa = now() + interval '9 hours';
-- =====================================================================

--
-- PostgreSQL database dump
--


-- Dumped from database version 18.6
-- Dumped by pg_dump version 18.6

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: fn_setujui_permintaan(integer, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fn_setujui_permintaan(p_id_permintaan integer, p_jumlah jsonb DEFAULT NULL::jsonb) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
declare
  d record; v_mau integer; v_setuju integer;
  v_total integer := 0; v_porsi integer := 0;
  v_jadwal timestamptz; v_pengambil varchar(255);
begin
  perform 1 from permintaan
   where id_permintaan = p_id_permintaan and status_permintaan = 'Menunggu' for update;
  if not found then
    raise exception 'Permintaan % tidak ada atau sudah diproses', p_id_permintaan;
  end if;

  for d in
    select dp.id_detail, dp.id_makanan, dp.jumlah_diminta, dp.harga_satuan,
           ms.stok_tersedia, ms.batas_ambil
      from detail_permintaan dp join makanan_sisa ms on ms.id_makanan = dp.id_makanan
     where dp.id_permintaan = p_id_permintaan
     order by dp.id_makanan          -- urutan kunci konsisten -> mencegah deadlock
       for update of ms              -- kunci stok -> mencegah race condition
  loop
    v_mau    := greatest(0, least(coalesce((p_jumlah ->> d.id_detail::text)::int, d.jumlah_diminta), d.jumlah_diminta));
    v_setuju := case when now() > d.batas_ambil then 0 else least(v_mau, d.stok_tersedia) end;
    update makanan_sisa      set stok_tersedia    = stok_tersedia - v_setuju where id_makanan = d.id_makanan;
    update detail_permintaan set jumlah_disetujui = v_setuju                 where id_detail  = d.id_detail;
    v_total := v_total + v_setuju * d.harga_satuan;
    v_porsi := v_porsi + v_setuju;
  end loop;

  if v_porsi = 0 then
    raise exception 'Tidak ada porsi yang bisa disetujui (stok habis atau batas ambil lewat)';
  end if;

  select min(ms.batas_ambil) into v_jadwal
    from detail_permintaan dp join makanan_sisa ms using (id_makanan)
   where dp.id_permintaan = p_id_permintaan and dp.jumlah_disetujui > 0;
  select coalesce(fs.penanggung_jawab, pb.nama_pembeli) into v_pengambil
    from permintaan p
    left join food_shelter fs on fs.id_shelter = p.id_shelter
    left join pembeli      pb on pb.id_pembeli = p.id_pembeli
   where p.id_permintaan = p_id_permintaan;

  update permintaan set status_permintaan = 'Disetujui', diproses_pada = now()
   where id_permintaan = p_id_permintaan;
  insert into pembayaran (id_permintaan, metode_pembayaran, status_pembayaran, total_bayar)
  values (p_id_permintaan, 'QRIS', 'Menunggu', v_total);
  insert into pengambilan (id_permintaan, waktu_dijadwalkan, nama_pengambil)
  values (p_id_permintaan, v_jadwal, v_pengambil);

  return jsonb_build_object('total', v_total, 'porsi', v_porsi);
end $$;


--
-- Name: fn_tolak_permintaan(integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fn_tolak_permintaan(p_id_permintaan integer, p_alasan text) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  if coalesce(trim(p_alasan), '') = '' then raise exception 'Alasan penolakan wajib diisi'; end if;
  update permintaan set status_permintaan = 'Ditolak', alasan_tolak = trim(p_alasan), diproses_pada = now()
   where id_permintaan = p_id_permintaan and status_permintaan = 'Menunggu';
  if not found then raise exception 'Permintaan % tidak ada atau sudah diproses', p_id_permintaan; end if;
end $$;


--
-- Name: fr_aturan_batas(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fr_aturan_batas() RETURNS jsonb
    LANGUAGE sql IMMUTABLE
    AS $$
  select jsonb_build_object(
    'Pembeli', jsonb_build_object('per_permintaan', 5,  'per_hari', 10),
    'Shelter', jsonb_build_object('per_permintaan', 50, 'per_hari', 50))
$$;


--
-- Name: fr_jarak_km(numeric, numeric, numeric, numeric); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fr_jarak_km(lat1 numeric, lon1 numeric, lat2 numeric, lon2 numeric) RETURNS numeric
    LANGUAGE sql IMMUTABLE
    AS $$
  select case when lat1 is null or lon1 is null or lat2 is null or lon2 is null then null
         else round((6371 * 2 * asin(sqrt(
                power(sin(radians(lat2 - lat1) / 2), 2)
              + cos(radians(lat1)) * cos(radians(lat2)) * power(sin(radians(lon2 - lon1) / 2), 2))))::numeric, 2)
         end
$$;


--
-- Name: fr_porsi_hari(integer, integer, date, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fr_porsi_hari(p_shelter integer, p_pembeli integer, p_hari date, p_kecuali_detail integer DEFAULT NULL::integer) RETURNS integer
    LANGUAGE sql STABLE
    SET search_path TO 'public'
    AS $$
  select coalesce(sum(dp.jumlah_diminta), 0)::int
    from detail_permintaan dp join permintaan p using (id_permintaan)
   where ((p_shelter is not null and p.id_shelter = p_shelter)
       or (p_pembeli is not null and p.id_pembeli = p_pembeli))
     and p.status_permintaan not in ('Ditolak','Dibatalkan','Kedaluwarsa')
     and (p.tgl_permintaan at time zone 'Asia/Jakarta')::date = p_hari
     and dp.id_detail is distinct from p_kecuali_detail
$$;


--
-- Name: trg_batas_distribusi(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_batas_distribusi() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
declare v_ambil int; v_sudah int;
begin
  if not exists (select 1 from pengambilan
                  where id_pengambilan = new.id_pengambilan and status_pengambilan = 'Selesai') then
    raise exception 'Distribusi hanya bisa dicatat setelah makanan diambil';
  end if;
  select coalesce(sum(dp.jumlah_disetujui), 0) into v_ambil
    from pengambilan ag join detail_permintaan dp using (id_permintaan)
   where ag.id_pengambilan = new.id_pengambilan;
  select coalesce(sum(jumlah_porsi), 0) into v_sudah from riwayat_distribusi
   where id_pengambilan = new.id_pengambilan and id_riwayat is distinct from new.id_riwayat;
  if v_sudah + new.jumlah_porsi > v_ambil then
    raise exception 'Porsi dibagikan (%) melebihi sisa porsi yang diambil (%)', new.jumlah_porsi, v_ambil - v_sudah;
  end if;
  return new;
end $$;


--
-- Name: trg_cek_detail(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_cek_detail() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
declare p record; m record; v_peran text; v_batas jsonb; v_di_ini int; v_hari int;
begin
  select id_shelter, id_pembeli, status_permintaan,
         (tgl_permintaan at time zone 'Asia/Jakarta')::date as hari
    into p from permintaan where id_permintaan = new.id_permintaan;
  if p.status_permintaan <> 'Menunggu' then return new; end if;   -- data riwayat tidak dicek ulang

  select nama_makanan, stok_tersedia, batas_ambil into m from makanan_sisa where id_makanan = new.id_makanan;
  if m.batas_ambil <= now() then
    raise exception 'ATURAN: Batas ambil % sudah lewat.', m.nama_makanan;
  elsif new.jumlah_diminta > m.stok_tersedia then
    raise exception 'ATURAN: Stok % tinggal % porsi.', m.nama_makanan, m.stok_tersedia;
  end if;

  v_peran := case when p.id_pembeli is not null then 'Pembeli' else 'Shelter' end;
  v_batas := fr_aturan_batas() -> v_peran;
  select coalesce(sum(jumlah_diminta), 0) into v_di_ini from detail_permintaan
   where id_permintaan = new.id_permintaan and id_detail is distinct from new.id_detail;
  if v_di_ini + new.jumlah_diminta > (v_batas->>'per_permintaan')::int then
    raise exception 'ATURAN: % maksimal % porsi per permintaan.', v_peran, v_batas->>'per_permintaan';
  end if;
  v_hari := fr_porsi_hari(p.id_shelter, p.id_pembeli, p.hari, new.id_detail);
  if v_hari + new.jumlah_diminta > (v_batas->>'per_hari')::int then
    raise exception 'ATURAN: % maksimal % porsi per hari.', v_peran, v_batas->>'per_hari';
  end if;
  return new;
end $$;


--
-- Name: trg_cek_permintaan(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_cek_permintaan() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
declare v record;
begin
  if new.id_shelter is not null then
    select aktif, status_verifikasi into v from food_shelter where id_shelter = new.id_shelter;
    if not v.aktif or v.status_verifikasi <> 'Terverifikasi' then
      raise exception 'ATURAN: Shelter belum terverifikasi atau sedang nonaktif, belum bisa memesan.';
    end if;
  else
    select aktif into v from pembeli where id_pembeli = new.id_pembeli;
    if not v.aktif then raise exception 'ATURAN: Akun pembeli sedang dinonaktifkan.'; end if;
  end if;
  select aktif, status_verifikasi into v from penyedia_makanan where id_penyedia = new.id_penyedia;
  if not v.aktif or v.status_verifikasi <> 'Terverifikasi' then
    raise exception 'ATURAN: Penyedia ini sedang tidak menerima pesanan.';
  end if;
  return new;
end $$;


--
-- Name: trg_kunci_status_permintaan(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_kunci_status_permintaan() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
begin
  if old.status_permintaan in ('Ditolak','Dibatalkan','Selesai','Kedaluwarsa')
     and new.status_permintaan <> old.status_permintaan then
    raise exception 'Status % bersifat final', old.status_permintaan;
  end if;
  return new;
end $$;


--
-- Name: trg_selesaikan_pengambilan(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_selesaikan_pengambilan() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  if new.status_pengambilan = 'Selesai' and old.status_pengambilan <> 'Selesai' then
    if not exists (select 1 from pembayaran
                    where id_permintaan = new.id_permintaan and status_pembayaran = 'Lunas') then
      raise exception 'Pembayaran permintaan % belum lunas', new.id_permintaan;
    end if;
    new.waktu_selesai := coalesce(new.waktu_selesai, now());
    update permintaan set status_permintaan = 'Selesai' where id_permintaan = new.id_permintaan;
  end if;
  return new;
end $$;


--
-- Name: trg_ulasan_hanya_selesai(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_ulasan_hanya_selesai() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  if not exists (select 1 from permintaan
                  where id_permintaan = new.id_permintaan and status_permintaan = 'Selesai') then
    raise exception 'Ulasan hanya bisa diberikan untuk permintaan yang sudah selesai';
  end if;
  return new;
end $$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: detail_permintaan; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.detail_permintaan (
    id_detail integer NOT NULL,
    id_permintaan integer NOT NULL,
    id_penyedia integer NOT NULL,
    id_makanan integer NOT NULL,
    jumlah_diminta integer NOT NULL,
    jumlah_disetujui integer DEFAULT 0 NOT NULL,
    harga_satuan integer NOT NULL,
    subtotal integer GENERATED ALWAYS AS ((jumlah_disetujui * harga_satuan)) STORED,
    CONSTRAINT ck_disetujui_wajar CHECK ((jumlah_disetujui <= jumlah_diminta)),
    CONSTRAINT detail_permintaan_harga_satuan_check CHECK ((harga_satuan >= 0)),
    CONSTRAINT detail_permintaan_jumlah_diminta_check CHECK ((jumlah_diminta > 0)),
    CONSTRAINT detail_permintaan_jumlah_disetujui_check CHECK ((jumlah_disetujui >= 0))
);


--
-- Name: detail_permintaan_id_detail_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.detail_permintaan ALTER COLUMN id_detail ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.detail_permintaan_id_detail_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: food_shelter; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.food_shelter (
    id_shelter integer NOT NULL,
    nama_shelter character varying(255) NOT NULL,
    alamat character varying(255) NOT NULL,
    telp_shelter character varying(30) NOT NULL,
    penanggung_jawab character varying(255) NOT NULL,
    latitude numeric(9,6),
    longitude numeric(9,6),
    status_verifikasi character varying(20) DEFAULT 'Menunggu'::character varying NOT NULL,
    catatan_verifikasi character varying(255),
    diverifikasi_pada timestamp with time zone,
    aktif boolean DEFAULT true NOT NULL,
    dibuat_pada timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT ck_shelter_koordinat CHECK ((((latitude IS NULL) = (longitude IS NULL)) AND ((latitude IS NULL) OR (((latitude >= ('-90'::integer)::numeric) AND (latitude <= (90)::numeric)) AND ((longitude >= ('-180'::integer)::numeric) AND (longitude <= (180)::numeric)))))),
    CONSTRAINT ck_shelter_telp CHECK (((telp_shelter)::text ~ '^[0-9+][0-9]{7,}$'::text)),
    CONSTRAINT ck_shelter_verifikasi CHECK (((status_verifikasi)::text = ANY ((ARRAY['Menunggu'::character varying, 'Terverifikasi'::character varying, 'Ditolak'::character varying])::text[])))
);


--
-- Name: food_shelter_id_shelter_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.food_shelter ALTER COLUMN id_shelter ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.food_shelter_id_shelter_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: makanan_sisa; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.makanan_sisa (
    id_makanan integer NOT NULL,
    id_penyedia integer NOT NULL,
    nama_makanan character varying(255) NOT NULL,
    satuan_makanan character varying(50) NOT NULL,
    stok_awal integer NOT NULL,
    stok_tersedia integer NOT NULL,
    harga_normal integer NOT NULL,
    harga_diskon integer NOT NULL,
    harga_shelter integer NOT NULL,
    batas_ambil timestamp with time zone NOT NULL,
    waktu_kadaluarsa timestamp with time zone NOT NULL,
    foto_url character varying(500),
    dibuat_pada timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT ck_batas_sebelum_kadaluarsa CHECK ((batas_ambil <= waktu_kadaluarsa)),
    CONSTRAINT ck_foto_url CHECK (((foto_url IS NULL) OR ((foto_url)::text ~ '^https://'::text))),
    CONSTRAINT ck_harga_shelter CHECK (((harga_shelter >= 0) AND (harga_shelter <= harga_diskon))),
    CONSTRAINT ck_harga_wajar CHECK ((harga_diskon <= harga_normal)),
    CONSTRAINT ck_stok_wajar CHECK ((stok_tersedia <= stok_awal)),
    CONSTRAINT makanan_sisa_harga_diskon_check CHECK ((harga_diskon >= 0)),
    CONSTRAINT makanan_sisa_harga_normal_check CHECK ((harga_normal >= 0)),
    CONSTRAINT makanan_sisa_stok_awal_check CHECK ((stok_awal > 0)),
    CONSTRAINT makanan_sisa_stok_tersedia_check CHECK ((stok_tersedia >= 0))
);


--
-- Name: makanan_sisa_id_makanan_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.makanan_sisa ALTER COLUMN id_makanan ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.makanan_sisa_id_makanan_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: pembayaran; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.pembayaran (
    id_pembayaran integer NOT NULL,
    id_permintaan integer NOT NULL,
    metode_pembayaran character varying(30) NOT NULL,
    status_pembayaran character varying(20) DEFAULT 'Menunggu'::character varying NOT NULL,
    total_bayar integer NOT NULL,
    referensi_bayar character varying(100),
    diajukan_pada timestamp with time zone,
    tgl_pembayaran timestamp with time zone,
    CONSTRAINT ck_metode_bayar CHECK (((metode_pembayaran)::text = ANY ((ARRAY['QRIS'::character varying, 'Transfer Bank'::character varying, 'Tunai'::character varying, 'Donasi'::character varying])::text[]))),
    CONSTRAINT ck_status_bayar CHECK (((status_pembayaran)::text = ANY ((ARRAY['Menunggu'::character varying, 'Lunas'::character varying, 'Gagal'::character varying, 'Refund'::character varying])::text[]))),
    CONSTRAINT ck_tgl_bayar CHECK ((((status_pembayaran)::text = 'Lunas'::text) = (tgl_pembayaran IS NOT NULL))),
    CONSTRAINT pembayaran_total_bayar_check CHECK ((total_bayar >= 0))
);


--
-- Name: pembayaran_id_pembayaran_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.pembayaran ALTER COLUMN id_pembayaran ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.pembayaran_id_pembayaran_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: pembeli; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.pembeli (
    id_pembeli integer NOT NULL,
    nama_pembeli character varying(255) NOT NULL,
    telp_pembeli character varying(30) NOT NULL,
    alamat character varying(255),
    latitude numeric(9,6),
    longitude numeric(9,6),
    aktif boolean DEFAULT true NOT NULL,
    dibuat_pada timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT ck_pembeli_koordinat CHECK ((((latitude IS NULL) = (longitude IS NULL)) AND ((latitude IS NULL) OR (((latitude >= ('-90'::integer)::numeric) AND (latitude <= (90)::numeric)) AND ((longitude >= ('-180'::integer)::numeric) AND (longitude <= (180)::numeric)))))),
    CONSTRAINT ck_pembeli_telp CHECK (((telp_pembeli)::text ~ '^[0-9+][0-9]{7,}$'::text))
);


--
-- Name: pembeli_id_pembeli_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.pembeli ALTER COLUMN id_pembeli ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.pembeli_id_pembeli_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: pengambilan; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.pengambilan (
    id_pengambilan integer NOT NULL,
    id_permintaan integer NOT NULL,
    waktu_dijadwalkan timestamp with time zone NOT NULL,
    nama_pengambil character varying(255) NOT NULL,
    jadwal_dikonfirmasi boolean DEFAULT false NOT NULL,
    status_pengambilan character varying(20) DEFAULT 'Dijadwalkan'::character varying NOT NULL,
    waktu_selesai timestamp with time zone,
    CONSTRAINT ck_status_ambil CHECK (((status_pengambilan)::text = ANY ((ARRAY['Dijadwalkan'::character varying, 'Selesai'::character varying, 'Batal'::character varying])::text[]))),
    CONSTRAINT ck_waktu_selesai CHECK ((((status_pengambilan)::text = 'Selesai'::text) = (waktu_selesai IS NOT NULL)))
);


--
-- Name: pengambilan_id_pengambilan_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.pengambilan ALTER COLUMN id_pengambilan ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.pengambilan_id_pengambilan_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: pengguna; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.pengguna (
    id_pengguna integer NOT NULL,
    user_id uuid,
    peran character varying(20) NOT NULL,
    id_penyedia integer,
    id_shelter integer,
    id_pembeli integer,
    nama_lengkap character varying(255) NOT NULL,
    email character varying(255) NOT NULL,
    dibuat_pada timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT ck_peran CHECK (((peran)::text = ANY ((ARRAY['Penyedia'::character varying, 'Shelter'::character varying, 'Pembeli'::character varying, 'Admin'::character varying])::text[]))),
    CONSTRAINT ck_peran_terikat CHECK (((((peran)::text = 'Penyedia'::text) AND (id_penyedia IS NOT NULL) AND (id_shelter IS NULL) AND (id_pembeli IS NULL)) OR (((peran)::text = 'Shelter'::text) AND (id_shelter IS NOT NULL) AND (id_penyedia IS NULL) AND (id_pembeli IS NULL)) OR (((peran)::text = 'Pembeli'::text) AND (id_pembeli IS NOT NULL) AND (id_penyedia IS NULL) AND (id_shelter IS NULL)) OR (((peran)::text = 'Admin'::text) AND (id_penyedia IS NULL) AND (id_shelter IS NULL) AND (id_pembeli IS NULL))))
);


--
-- Name: pengguna_id_pengguna_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.pengguna ALTER COLUMN id_pengguna ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.pengguna_id_pengguna_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: penyedia_makanan; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.penyedia_makanan (
    id_penyedia integer NOT NULL,
    nama_usaha character varying(255) NOT NULL,
    jenis_usaha character varying(100) NOT NULL,
    alamat character varying(255) NOT NULL,
    no_telp character varying(30) NOT NULL,
    email_penyedia character varying(255) NOT NULL,
    latitude numeric(9,6),
    longitude numeric(9,6),
    status_verifikasi character varying(20) DEFAULT 'Menunggu'::character varying NOT NULL,
    catatan_verifikasi character varying(255),
    diverifikasi_pada timestamp with time zone,
    aktif boolean DEFAULT true NOT NULL,
    dibuat_pada timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT ck_penyedia_email CHECK (((email_penyedia)::text ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'::text)),
    CONSTRAINT ck_penyedia_koordinat CHECK ((((latitude IS NULL) = (longitude IS NULL)) AND ((latitude IS NULL) OR (((latitude >= ('-90'::integer)::numeric) AND (latitude <= (90)::numeric)) AND ((longitude >= ('-180'::integer)::numeric) AND (longitude <= (180)::numeric)))))),
    CONSTRAINT ck_penyedia_telp CHECK (((no_telp)::text ~ '^[0-9+][0-9]{7,}$'::text)),
    CONSTRAINT ck_penyedia_verifikasi CHECK (((status_verifikasi)::text = ANY ((ARRAY['Menunggu'::character varying, 'Terverifikasi'::character varying, 'Ditolak'::character varying])::text[])))
);


--
-- Name: penyedia_makanan_id_penyedia_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.penyedia_makanan ALTER COLUMN id_penyedia ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.penyedia_makanan_id_penyedia_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: permintaan; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.permintaan (
    id_permintaan integer NOT NULL,
    id_shelter integer,
    id_pembeli integer,
    id_penyedia integer NOT NULL,
    tgl_permintaan timestamp with time zone DEFAULT now() NOT NULL,
    status_permintaan character varying(20) DEFAULT 'Menunggu'::character varying NOT NULL,
    catatan_permintaan character varying(255),
    alasan_tolak character varying(255),
    diproses_pada timestamp with time zone,
    CONSTRAINT ck_alasan_tolak CHECK ((((status_permintaan)::text = 'Ditolak'::text) = (alasan_tolak IS NOT NULL))),
    CONSTRAINT ck_pemesan_tunggal CHECK ((num_nonnulls(id_shelter, id_pembeli) = 1)),
    CONSTRAINT ck_status_permintaan CHECK (((status_permintaan)::text = ANY ((ARRAY['Menunggu'::character varying, 'Disetujui'::character varying, 'Ditolak'::character varying, 'Dibatalkan'::character varying, 'Selesai'::character varying, 'Kedaluwarsa'::character varying])::text[])))
);


--
-- Name: permintaan_id_permintaan_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.permintaan ALTER COLUMN id_permintaan ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.permintaan_id_permintaan_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: riwayat_distribusi; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.riwayat_distribusi (
    id_riwayat integer NOT NULL,
    id_pengambilan integer NOT NULL,
    tgl_distribusi timestamp with time zone DEFAULT now() NOT NULL,
    jumlah_porsi integer NOT NULL,
    jumlah_penerima integer NOT NULL,
    lokasi_distribusi character varying(255),
    keterangan character varying(255),
    CONSTRAINT riwayat_distribusi_jumlah_penerima_check CHECK ((jumlah_penerima > 0)),
    CONSTRAINT riwayat_distribusi_jumlah_porsi_check CHECK ((jumlah_porsi > 0))
);


--
-- Name: riwayat_distribusi_id_riwayat_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.riwayat_distribusi ALTER COLUMN id_riwayat ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.riwayat_distribusi_id_riwayat_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: ulasan; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ulasan (
    id_ulasan integer NOT NULL,
    id_permintaan integer NOT NULL,
    rating smallint NOT NULL,
    komentar character varying(500),
    dibuat_pada timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT ulasan_rating_check CHECK (((rating >= 1) AND (rating <= 5)))
);


--
-- Name: ulasan_id_ulasan_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.ulasan ALTER COLUMN id_ulasan ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.ulasan_id_ulasan_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: v_dampak_rescue; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_dampak_rescue AS
 SELECT count(DISTINCT p.id_permintaan) AS total_permintaan_selesai,
    COALESCE(sum(dp.jumlah_disetujui), (0)::bigint) AS porsi_diselamatkan,
    COALESCE(sum((dp.jumlah_disetujui * ms.harga_normal)), (0)::bigint) AS nilai_pasar_rupiah,
    COALESCE(sum((dp.jumlah_disetujui * (ms.harga_normal - dp.harga_satuan))), (0)::bigint) AS penghematan_pemesan,
    ( SELECT COALESCE(sum(riwayat_distribusi.jumlah_penerima), (0)::bigint) AS "coalesce"
           FROM public.riwayat_distribusi) AS penerima_manfaat,
    (( SELECT count(*) AS count
           FROM public.penyedia_makanan
          WHERE (penyedia_makanan.aktif AND ((penyedia_makanan.status_verifikasi)::text = 'Terverifikasi'::text))) + ( SELECT count(*) AS count
           FROM public.food_shelter
          WHERE (food_shelter.aktif AND ((food_shelter.status_verifikasi)::text = 'Terverifikasi'::text)))) AS mitra_aktif
   FROM ((public.permintaan p
     JOIN public.detail_permintaan dp ON ((dp.id_permintaan = p.id_permintaan)))
     JOIN public.makanan_sisa ms ON ((ms.id_makanan = dp.id_makanan)))
  WHERE ((p.status_permintaan)::text = ANY ((ARRAY['Disetujui'::character varying, 'Selesai'::character varying])::text[]));


--
-- Name: v_makanan_tersedia; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_makanan_tersedia AS
 SELECT ms.id_makanan,
    ms.id_penyedia,
    pm.nama_usaha,
    pm.jenis_usaha,
    pm.alamat,
    ms.nama_makanan,
    ms.satuan_makanan,
    ms.stok_awal,
    ms.stok_tersedia,
    ms.harga_normal,
    ms.harga_diskon,
    ms.harga_shelter,
    ms.batas_ambil,
    ms.waktu_kadaluarsa,
        CASE
            WHEN (ms.stok_tersedia = 0) THEN 'Habis'::text
            WHEN (now() > ms.batas_ambil) THEN 'Kedaluwarsa'::text
            ELSE 'Tersedia'::text
        END AS status_makanan,
    pm.aktif AS penyedia_aktif,
    ((pm.status_verifikasi)::text = 'Terverifikasi'::text) AS penyedia_terverifikasi,
    pm.latitude AS penyedia_latitude,
    pm.longitude AS penyedia_longitude
   FROM (public.makanan_sisa ms
     JOIN public.penyedia_makanan pm USING (id_penyedia));


--
-- Name: v_permintaan_ringkas; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_permintaan_ringkas AS
SELECT
    NULL::integer AS id_permintaan,
    NULL::timestamp with time zone AS tgl_permintaan,
    NULL::character varying(20) AS status_permintaan,
    NULL::text AS jenis_pemesan,
    NULL::character varying(255) AS nama_pemesan,
    NULL::character varying(255) AS nama_usaha,
    NULL::bigint AS total_porsi_diminta,
    NULL::bigint AS total_porsi,
    NULL::bigint AS total_diminta,
    NULL::bigint AS total_harga,
    NULL::character varying(20) AS status_pembayaran,
    NULL::integer AS total_bayar,
    NULL::character varying(20) AS status_pengambilan,
    NULL::timestamp with time zone AS waktu_dijadwalkan;


--
-- Name: v_rating_penyedia; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_rating_penyedia AS
 SELECT p.id_penyedia,
    round(avg(u.rating), 1) AS rata_rating,
    (count(*))::integer AS jumlah_ulasan
   FROM (public.ulasan u
     JOIN public.permintaan p ON ((p.id_permintaan = u.id_permintaan)))
  GROUP BY p.id_penyedia;


--
-- Data for Name: detail_permintaan; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.detail_permintaan (id_detail, id_permintaan, id_penyedia, id_makanan, jumlah_diminta, jumlah_disetujui, harga_satuan) VALUES (1, 1, 1, 1, 3, 3, 7500);
INSERT INTO public.detail_permintaan (id_detail, id_permintaan, id_penyedia, id_makanan, jumlah_diminta, jumlah_disetujui, harga_satuan) VALUES (2, 2, 2, 3, 2, 2, 5000);
INSERT INTO public.detail_permintaan (id_detail, id_permintaan, id_penyedia, id_makanan, jumlah_diminta, jumlah_disetujui, harga_satuan) VALUES (3, 3, 3, 5, 2, 0, 5000);
INSERT INTO public.detail_permintaan (id_detail, id_permintaan, id_penyedia, id_makanan, jumlah_diminta, jumlah_disetujui, harga_satuan) VALUES (4, 4, 3, 5, 2, 2, 10000);
INSERT INTO public.detail_permintaan (id_detail, id_permintaan, id_penyedia, id_makanan, jumlah_diminta, jumlah_disetujui, harga_satuan) VALUES (5, 5, 3, 6, 6, 6, 5500);
INSERT INTO public.detail_permintaan (id_detail, id_permintaan, id_penyedia, id_makanan, jumlah_diminta, jumlah_disetujui, harga_satuan) VALUES (6, 6, 1, 2, 1, 0, 14000);
INSERT INTO public.detail_permintaan (id_detail, id_permintaan, id_penyedia, id_makanan, jumlah_diminta, jumlah_disetujui, harga_satuan) VALUES (8, 5, 3, 5, 2, 2, 5000);
INSERT INTO public.detail_permintaan (id_detail, id_permintaan, id_penyedia, id_makanan, jumlah_diminta, jumlah_disetujui, harga_satuan) VALUES (9, 8, 1, 2, 2, 2, 14000);
INSERT INTO public.detail_permintaan (id_detail, id_permintaan, id_penyedia, id_makanan, jumlah_diminta, jumlah_disetujui, harga_satuan) VALUES (10, 9, 2, 4, 4, 4, 6000);
INSERT INTO public.detail_permintaan (id_detail, id_permintaan, id_penyedia, id_makanan, jumlah_diminta, jumlah_disetujui, harga_satuan) VALUES (11, 10, 1, 2, 3, 3, 7000);


--
-- Data for Name: food_shelter; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.food_shelter (id_shelter, nama_shelter, alamat, telp_shelter, penanggung_jawab, latitude, longitude, status_verifikasi, catatan_verifikasi, diverifikasi_pada, aktif, dibuat_pada) VALUES (1, 'Food Shelter Malang 1', 'Jl. Veteran, Malang', '081234568001', 'Bima', -7.957000, 112.615500, 'Terverifikasi', NULL, '2026-11-29 18:20:15.589186+08', true, '2026-12-19 18:20:15.589186+08');
INSERT INTO public.food_shelter (id_shelter, nama_shelter, alamat, telp_shelter, penanggung_jawab, latitude, longitude, status_verifikasi, catatan_verifikasi, diverifikasi_pada, aktif, dibuat_pada) VALUES (2, 'Food Shelter Malang 2', 'Jl. Sumbersari, Malang', '081234568002', 'Enzo', -7.953600, 112.609400, 'Terverifikasi', NULL, '2026-11-29 18:20:15.589186+08', true, '2026-12-19 18:20:15.589186+08');
INSERT INTO public.food_shelter (id_shelter, nama_shelter, alamat, telp_shelter, penanggung_jawab, latitude, longitude, status_verifikasi, catatan_verifikasi, diverifikasi_pada, aktif, dibuat_pada) VALUES (3, 'Food Shelter Malang 3', 'Jl. Dinoyo, Malang', '081234568003', 'Anggie', -7.941100, 112.610700, 'Terverifikasi', NULL, '2026-11-29 18:20:15.589186+08', true, '2026-12-19 18:20:15.589186+08');
INSERT INTO public.food_shelter (id_shelter, nama_shelter, alamat, telp_shelter, penanggung_jawab, latitude, longitude, status_verifikasi, catatan_verifikasi, diverifikasi_pada, aktif, dibuat_pada) VALUES (4, 'Rumah Singgah Harapan', 'Jl. Gajayana No.50, Malang', '081234568004', 'Sari', -7.946000, 112.607000, 'Ditolak', 'Mohon lampirkan nomor telepon penanggung jawab yang aktif', '2026-12-19 18:20:15.64358+08', true, '2026-12-19 18:20:15.589186+08');
INSERT INTO public.food_shelter (id_shelter, nama_shelter, alamat, telp_shelter, penanggung_jawab, latitude, longitude, status_verifikasi, catatan_verifikasi, diverifikasi_pada, aktif, dibuat_pada) VALUES (5, 'Panti Asuhan Kasih Bunda', 'Jl. Candi Panggung No.7, Malang', '081234568005', 'Lestari', -7.938500, 112.625800, 'Terverifikasi', NULL, '2026-12-09 18:20:15.64797+08', true, '2026-12-19 18:20:15.64797+08');


--
-- Data for Name: makanan_sisa; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.makanan_sisa (id_makanan, id_penyedia, nama_makanan, satuan_makanan, stok_awal, stok_tersedia, harga_normal, harga_diskon, harga_shelter, batas_ambil, waktu_kadaluarsa, foto_url, dibuat_pada) VALUES (1, 1, 'Beefumo Pizza', 'slice', 10, 7, 30000, 15000, 7500, '2026-12-19 21:20:15.600803+08', '2026-12-20 02:20:15.600803+08', NULL, '2026-12-19 18:20:15.600803+08');
INSERT INTO public.makanan_sisa (id_makanan, id_penyedia, nama_makanan, satuan_makanan, stok_awal, stok_tersedia, harga_normal, harga_diskon, harga_shelter, batas_ambil, waktu_kadaluarsa, foto_url, dibuat_pada) VALUES (3, 2, 'Ayam Lado', 'porsi', 8, 6, 20000, 10000, 5000, '2026-12-19 22:20:15.600803+08', '2026-12-20 03:20:15.600803+08', NULL, '2026-12-19 18:20:15.600803+08');
INSERT INTO public.makanan_sisa (id_makanan, id_penyedia, nama_makanan, satuan_makanan, stok_awal, stok_tersedia, harga_normal, harga_diskon, harga_shelter, batas_ambil, waktu_kadaluarsa, foto_url, dibuat_pada) VALUES (6, 3, 'Chicken Katsu', 'porsi', 6, 0, 22000, 11000, 5500, '2026-12-19 21:20:15.600803+08', '2026-12-20 01:20:15.600803+08', NULL, '2026-12-19 18:20:15.600803+08');
INSERT INTO public.makanan_sisa (id_makanan, id_penyedia, nama_makanan, satuan_makanan, stok_awal, stok_tersedia, harga_normal, harga_diskon, harga_shelter, batas_ambil, waktu_kadaluarsa, foto_url, dibuat_pada) VALUES (5, 3, 'Nashville Chicken', 'porsi', 12, 8, 19000, 8000, 5000, '2026-12-19 20:20:15.600803+08', '2026-12-20 00:20:15.600803+08', NULL, '2026-12-19 18:20:15.600803+08');
INSERT INTO public.makanan_sisa (id_makanan, id_penyedia, nama_makanan, satuan_makanan, stok_awal, stok_tersedia, harga_normal, harga_diskon, harga_shelter, batas_ambil, waktu_kadaluarsa, foto_url, dibuat_pada) VALUES (8, 5, 'Nasi Campur', 'box', 10, 10, 18000, 9000, 4500, '2026-12-19 23:20:15.649015+08', '2026-12-20 03:20:15.649015+08', NULL, '2026-12-19 18:20:15.649015+08');
INSERT INTO public.makanan_sisa (id_makanan, id_penyedia, nama_makanan, satuan_makanan, stok_awal, stok_tersedia, harga_normal, harga_diskon, harga_shelter, batas_ambil, waktu_kadaluarsa, foto_url, dibuat_pada) VALUES (4, 2, 'Nasi Ayam Rempah', 'box', 10, 6, 25000, 12500, 6000, '2026-12-20 00:20:15.600803+08', '2026-12-20 06:20:15.600803+08', NULL, '2026-12-19 18:20:15.600803+08');
INSERT INTO public.makanan_sisa (id_makanan, id_penyedia, nama_makanan, satuan_makanan, stok_awal, stok_tersedia, harga_normal, harga_diskon, harga_shelter, batas_ambil, waktu_kadaluarsa, foto_url, dibuat_pada) VALUES (2, 1, 'Pepperoni Slice', 'slice', 12, 7, 28000, 14000, 7000, '2026-12-19 23:20:15.600803+08', '2026-12-20 04:20:15.600803+08', NULL, '2026-12-19 18:20:15.600803+08');


--
-- Data for Name: pembayaran; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.pembayaran (id_pembayaran, id_permintaan, metode_pembayaran, status_pembayaran, total_bayar, referensi_bayar, diajukan_pada, tgl_pembayaran) VALUES (1, 1, 'QRIS', 'Lunas', 22500, 'QRIS-260001', '2026-12-18 18:20:15.619295+08', '2026-12-18 19:20:15.619295+08');
INSERT INTO public.pembayaran (id_pembayaran, id_permintaan, metode_pembayaran, status_pembayaran, total_bayar, referensi_bayar, diajukan_pada, tgl_pembayaran) VALUES (2, 2, 'Transfer Bank', 'Lunas', 10000, 'TRF-778812', '2026-12-18 19:20:15.619295+08', '2026-12-18 20:20:15.619295+08');
INSERT INTO public.pembayaran (id_pembayaran, id_permintaan, metode_pembayaran, status_pembayaran, total_bayar, referensi_bayar, diajukan_pada, tgl_pembayaran) VALUES (3, 4, 'QRIS', 'Menunggu', 20000, 'QRIS-260007', '2026-12-19 16:20:15.619295+08', NULL);
INSERT INTO public.pembayaran (id_pembayaran, id_permintaan, metode_pembayaran, status_pembayaran, total_bayar, referensi_bayar, diajukan_pada, tgl_pembayaran) VALUES (4, 5, 'QRIS', 'Lunas', 43000, 'QRIS-260005', '2026-12-19 14:20:15.619295+08', '2026-12-19 14:30:15.619295+08');
INSERT INTO public.pembayaran (id_pembayaran, id_permintaan, metode_pembayaran, status_pembayaran, total_bayar, referensi_bayar, diajukan_pada, tgl_pembayaran) VALUES (5, 8, 'QRIS', 'Lunas', 28000, 'QRIS-260010', '2026-12-19 18:20:15.64133+08', '2026-12-19 18:20:15.6418+08');
INSERT INTO public.pembayaran (id_pembayaran, id_permintaan, metode_pembayaran, status_pembayaran, total_bayar, referensi_bayar, diajukan_pada, tgl_pembayaran) VALUES (6, 9, 'Transfer Bank', 'Lunas', 24000, 'TRF-778840', '2026-12-19 18:20:15.649346+08', '2026-12-19 18:20:15.649346+08');
INSERT INTO public.pembayaran (id_pembayaran, id_permintaan, metode_pembayaran, status_pembayaran, total_bayar, referensi_bayar, diajukan_pada, tgl_pembayaran) VALUES (7, 10, 'QRIS', 'Lunas', 21000, 'QRIS-260021', '2026-12-19 18:20:15.649346+08', '2026-12-19 18:20:15.649346+08');


--
-- Data for Name: pembeli; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.pembeli (id_pembeli, nama_pembeli, telp_pembeli, alamat, latitude, longitude, aktif, dibuat_pada) VALUES (1, 'Rina Pratiwi', '081234569001', 'Jl. Ijen No.25, Klojen, Malang', -7.973500, 112.622600, true, '2026-12-19 18:20:15.591798+08');
INSERT INTO public.pembeli (id_pembeli, nama_pembeli, telp_pembeli, alamat, latitude, longitude, aktif, dibuat_pada) VALUES (2, 'Dimas Saputra', '081234569002', 'Jl. Sigura-gura No.5, Lowokwaru, Malang', -7.953000, 112.614000, false, '2026-12-19 18:20:15.591798+08');
INSERT INTO public.pembeli (id_pembeli, nama_pembeli, telp_pembeli, alamat, latitude, longitude, aktif, dibuat_pada) VALUES (3, 'Nadia Putri', '081234569003', 'Jl. Soekarno Hatta No.15, Malang', -7.944200, 112.619800, true, '2026-12-19 18:20:15.648291+08');
INSERT INTO public.pembeli (id_pembeli, nama_pembeli, telp_pembeli, alamat, latitude, longitude, aktif, dibuat_pada) VALUES (4, 'Fajar Nugroho', '081234569004', 'Jl. MT Haryono No.88, Malang', -7.941800, 112.612500, true, '2026-12-19 18:20:15.648291+08');
INSERT INTO public.pembeli (id_pembeli, nama_pembeli, telp_pembeli, alamat, latitude, longitude, aktif, dibuat_pada) VALUES (5, 'Wulan Sari', '081234569005', 'Jl. Bandung No.3, Klojen, Malang', -7.961900, 112.623900, true, '2026-12-19 18:20:15.648291+08');


--
-- Data for Name: pengambilan; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.pengambilan (id_pengambilan, id_permintaan, waktu_dijadwalkan, nama_pengambil, jadwal_dikonfirmasi, status_pengambilan, waktu_selesai) VALUES (1, 1, '2026-12-18 21:20:15.622322+08', 'Bima', true, 'Selesai', '2026-12-18 21:20:15.622322+08');
INSERT INTO public.pengambilan (id_pengambilan, id_permintaan, waktu_dijadwalkan, nama_pengambil, jadwal_dikonfirmasi, status_pengambilan, waktu_selesai) VALUES (2, 2, '2026-12-18 22:20:15.622322+08', 'Enzo', true, 'Selesai', '2026-12-18 22:20:15.622322+08');
INSERT INTO public.pengambilan (id_pengambilan, id_permintaan, waktu_dijadwalkan, nama_pengambil, jadwal_dikonfirmasi, status_pengambilan, waktu_selesai) VALUES (3, 4, '2026-12-19 20:20:15.622322+08', 'Rina Pratiwi', false, 'Dijadwalkan', NULL);
INSERT INTO public.pengambilan (id_pengambilan, id_permintaan, waktu_dijadwalkan, nama_pengambil, jadwal_dikonfirmasi, status_pengambilan, waktu_selesai) VALUES (4, 5, '2026-12-19 19:20:15.622322+08', 'Bima', true, 'Dijadwalkan', NULL);
INSERT INTO public.pengambilan (id_pengambilan, id_permintaan, waktu_dijadwalkan, nama_pengambil, jadwal_dikonfirmasi, status_pengambilan, waktu_selesai) VALUES (5, 8, '2026-12-19 23:20:15.600803+08', 'Rina Pratiwi', false, 'Selesai', '2026-12-19 18:20:15.642101+08');
INSERT INTO public.pengambilan (id_pengambilan, id_permintaan, waktu_dijadwalkan, nama_pengambil, jadwal_dikonfirmasi, status_pengambilan, waktu_selesai) VALUES (6, 9, '2026-12-20 00:20:15.600803+08', 'Enzo', true, 'Selesai', '2026-12-19 18:20:15.649346+08');
INSERT INTO public.pengambilan (id_pengambilan, id_permintaan, waktu_dijadwalkan, nama_pengambil, jadwal_dikonfirmasi, status_pengambilan, waktu_selesai) VALUES (7, 10, '2026-12-19 23:20:15.600803+08', 'Lestari', true, 'Selesai', '2026-12-19 18:20:15.649346+08');


--
-- Data for Name: pengguna; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.pengguna (id_pengguna, user_id, peran, id_penyedia, id_shelter, id_pembeli, nama_lengkap, email, dibuat_pada) VALUES (1, NULL, 'Penyedia', 1, NULL, NULL, 'Pengelola Cota Slice', 'cotaslice@example.com', '2026-12-19 18:20:15.594378+08');
INSERT INTO public.pengguna (id_pengguna, user_id, peran, id_penyedia, id_shelter, id_pembeli, nama_lengkap, email, dibuat_pada) VALUES (2, NULL, 'Penyedia', 2, NULL, NULL, 'Pengelola Ayam Rempah Lado', 'ayamrempahlado@example.com', '2026-12-19 18:20:15.594378+08');
INSERT INTO public.pengguna (id_pengguna, user_id, peran, id_penyedia, id_shelter, id_pembeli, nama_lengkap, email, dibuat_pada) VALUES (3, NULL, 'Penyedia', 3, NULL, NULL, 'Pengelola Dikichi', 'officialdikichi@example.com', '2026-12-19 18:20:15.594378+08');
INSERT INTO public.pengguna (id_pengguna, user_id, peran, id_penyedia, id_shelter, id_pembeli, nama_lengkap, email, dibuat_pada) VALUES (4, NULL, 'Penyedia', 4, NULL, NULL, 'Sri Wahyuni', 'rotibusri@foodrescue.id', '2026-12-19 18:20:15.594378+08');
INSERT INTO public.pengguna (id_pengguna, user_id, peran, id_penyedia, id_shelter, id_pembeli, nama_lengkap, email, dibuat_pada) VALUES (5, NULL, 'Shelter', NULL, 1, NULL, 'Bima', 'bima.shelter1@foodrescue.id', '2026-12-19 18:20:15.594378+08');
INSERT INTO public.pengguna (id_pengguna, user_id, peran, id_penyedia, id_shelter, id_pembeli, nama_lengkap, email, dibuat_pada) VALUES (6, NULL, 'Shelter', NULL, 2, NULL, 'Enzo', 'enzo.shelter2@foodrescue.id', '2026-12-19 18:20:15.594378+08');
INSERT INTO public.pengguna (id_pengguna, user_id, peran, id_penyedia, id_shelter, id_pembeli, nama_lengkap, email, dibuat_pada) VALUES (7, NULL, 'Shelter', NULL, 3, NULL, 'Anggie', 'anggie.shelter3@foodrescue.id', '2026-12-19 18:20:15.594378+08');
INSERT INTO public.pengguna (id_pengguna, user_id, peran, id_penyedia, id_shelter, id_pembeli, nama_lengkap, email, dibuat_pada) VALUES (8, NULL, 'Shelter', NULL, 4, NULL, 'Sari', 'sari.shelter4@foodrescue.id', '2026-12-19 18:20:15.594378+08');
INSERT INTO public.pengguna (id_pengguna, user_id, peran, id_penyedia, id_shelter, id_pembeli, nama_lengkap, email, dibuat_pada) VALUES (9, NULL, 'Pembeli', NULL, NULL, 1, 'Rina Pratiwi', 'demo.pembeli@foodrescue.id', '2026-12-19 18:20:15.594378+08');
INSERT INTO public.pengguna (id_pengguna, user_id, peran, id_penyedia, id_shelter, id_pembeli, nama_lengkap, email, dibuat_pada) VALUES (10, NULL, 'Pembeli', NULL, NULL, 2, 'Dimas Saputra', 'dimas.pembeli@foodrescue.id', '2026-12-19 18:20:15.594378+08');
INSERT INTO public.pengguna (id_pengguna, user_id, peran, id_penyedia, id_shelter, id_pembeli, nama_lengkap, email, dibuat_pada) VALUES (11, NULL, 'Admin', NULL, NULL, NULL, 'Admin Food Rescue', 'admin@foodrescue.id', '2026-12-19 18:20:15.594378+08');
INSERT INTO public.pengguna (id_pengguna, user_id, peran, id_penyedia, id_shelter, id_pembeli, nama_lengkap, email, dibuat_pada) VALUES (12, NULL, 'Penyedia', 5, NULL, NULL, 'Tini Hartati', 'warungbutini@foodrescue.id', '2026-12-19 18:20:15.648513+08');
INSERT INTO public.pengguna (id_pengguna, user_id, peran, id_penyedia, id_shelter, id_pembeli, nama_lengkap, email, dibuat_pada) VALUES (13, NULL, 'Shelter', NULL, 5, NULL, 'Lestari', 'lestari.shelter5@foodrescue.id', '2026-12-19 18:20:15.648513+08');
INSERT INTO public.pengguna (id_pengguna, user_id, peran, id_penyedia, id_shelter, id_pembeli, nama_lengkap, email, dibuat_pada) VALUES (14, NULL, 'Pembeli', NULL, NULL, 3, 'Nadia Putri', 'nadia.pembeli@foodrescue.id', '2026-12-19 18:20:15.648513+08');
INSERT INTO public.pengguna (id_pengguna, user_id, peran, id_penyedia, id_shelter, id_pembeli, nama_lengkap, email, dibuat_pada) VALUES (15, NULL, 'Pembeli', NULL, NULL, 4, 'Fajar Nugroho', 'fajar.pembeli@foodrescue.id', '2026-12-19 18:20:15.648513+08');
INSERT INTO public.pengguna (id_pengguna, user_id, peran, id_penyedia, id_shelter, id_pembeli, nama_lengkap, email, dibuat_pada) VALUES (16, NULL, 'Pembeli', NULL, NULL, 5, 'Wulan Sari', 'wulan.pembeli@foodrescue.id', '2026-12-19 18:20:15.648513+08');


--
-- Data for Name: penyedia_makanan; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.penyedia_makanan (id_penyedia, nama_usaha, jenis_usaha, alamat, no_telp, email_penyedia, latitude, longitude, status_verifikasi, catatan_verifikasi, diverifikasi_pada, aktif, dibuat_pada) VALUES (1, 'Cota Slice', 'Pizza', 'Jl. Brigjend Slamet Riadi No.19A, Malang', '081234567801', 'cotaslice@example.com', -7.973800, 112.633100, 'Terverifikasi', NULL, '2026-11-19 18:20:15.583082+08', true, '2026-12-19 18:20:15.583082+08');
INSERT INTO public.penyedia_makanan (id_penyedia, nama_usaha, jenis_usaha, alamat, no_telp, email_penyedia, latitude, longitude, status_verifikasi, catatan_verifikasi, diverifikasi_pada, aktif, dibuat_pada) VALUES (2, 'Ayam Rempah Lado Malang', 'Ayam Rempah', 'Jl. Bogor No.30, Klojen, Malang', '081234567802', 'ayamrempahlado@example.com', -7.960400, 112.622600, 'Terverifikasi', NULL, '2026-11-19 18:20:15.583082+08', true, '2026-12-19 18:20:15.583082+08');
INSERT INTO public.penyedia_makanan (id_penyedia, nama_usaha, jenis_usaha, alamat, no_telp, email_penyedia, latitude, longitude, status_verifikasi, catatan_verifikasi, diverifikasi_pada, aktif, dibuat_pada) VALUES (3, 'Dikichi', 'Fried Chicken', 'Jl. Soekarno Hatta No.82C, Malang', '081234567803', 'officialdikichi@example.com', -7.940700, 112.621300, 'Terverifikasi', NULL, '2026-11-19 18:20:15.583082+08', true, '2026-12-19 18:20:15.583082+08');
INSERT INTO public.penyedia_makanan (id_penyedia, nama_usaha, jenis_usaha, alamat, no_telp, email_penyedia, latitude, longitude, status_verifikasi, catatan_verifikasi, diverifikasi_pada, aktif, dibuat_pada) VALUES (4, 'Roti Bu Sri', 'Bakery', 'Jl. Kawi No.9, Malang', '081234567804', 'rotibusri@foodrescue.id', -7.977500, 112.626000, 'Terverifikasi', NULL, '2026-12-19 18:20:15.643172+08', true, '2026-12-19 18:20:15.583082+08');
INSERT INTO public.penyedia_makanan (id_penyedia, nama_usaha, jenis_usaha, alamat, no_telp, email_penyedia, latitude, longitude, status_verifikasi, catatan_verifikasi, diverifikasi_pada, aktif, dibuat_pada) VALUES (5, 'Warung Bu Tini', 'Masakan Rumahan', 'Jl. Danau Toba No.12, Malang', '081234567805', 'warungbutini@foodrescue.id', -7.976200, 112.661300, 'Terverifikasi', NULL, '2026-12-09 18:20:15.647546+08', true, '2026-12-19 18:20:15.647546+08');


--
-- Data for Name: permintaan; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.permintaan (id_permintaan, id_shelter, id_pembeli, id_penyedia, tgl_permintaan, status_permintaan, catatan_permintaan, alasan_tolak, diproses_pada) VALUES (1, 1, NULL, 1, '2026-12-18 16:20:15.605323+08', 'Selesai', 'Untuk distribusi makanan sore', NULL, '2026-12-18 17:20:15.605323+08');
INSERT INTO public.permintaan (id_permintaan, id_shelter, id_pembeli, id_penyedia, tgl_permintaan, status_permintaan, catatan_permintaan, alasan_tolak, diproses_pada) VALUES (2, 2, NULL, 2, '2026-12-18 17:20:15.605323+08', 'Selesai', 'Makanan untuk lansia binaan', NULL, '2026-12-18 18:20:15.605323+08');
INSERT INTO public.permintaan (id_permintaan, id_shelter, id_pembeli, id_penyedia, tgl_permintaan, status_permintaan, catatan_permintaan, alasan_tolak, diproses_pada) VALUES (3, 3, NULL, 3, '2026-12-19 17:20:15.605323+08', 'Menunggu', 'Untuk distribusi malam', NULL, NULL);
INSERT INTO public.permintaan (id_permintaan, id_shelter, id_pembeli, id_penyedia, tgl_permintaan, status_permintaan, catatan_permintaan, alasan_tolak, diproses_pada) VALUES (4, NULL, 1, 3, '2026-12-19 15:20:15.605323+08', 'Disetujui', NULL, NULL, '2026-12-19 15:50:15.605323+08');
INSERT INTO public.permintaan (id_permintaan, id_shelter, id_pembeli, id_penyedia, tgl_permintaan, status_permintaan, catatan_permintaan, alasan_tolak, diproses_pada) VALUES (5, 1, NULL, 3, '2026-12-19 13:20:15.605323+08', 'Disetujui', 'Makan malam anak panti', NULL, '2026-12-19 13:50:15.605323+08');
INSERT INTO public.permintaan (id_permintaan, id_shelter, id_pembeli, id_penyedia, tgl_permintaan, status_permintaan, catatan_permintaan, alasan_tolak, diproses_pada) VALUES (6, NULL, 2, 1, '2026-12-19 16:20:15.605323+08', 'Ditolak', NULL, 'Stok sudah dipakai untuk acara internal', '2026-12-19 16:40:15.605323+08');
INSERT INTO public.permintaan (id_permintaan, id_shelter, id_pembeli, id_penyedia, tgl_permintaan, status_permintaan, catatan_permintaan, alasan_tolak, diproses_pada) VALUES (8, NULL, 1, 1, '2026-12-19 18:20:15.637683+08', 'Selesai', 'Ambil sepulang kerja', NULL, '2026-12-19 18:20:15.639084+08');
INSERT INTO public.permintaan (id_permintaan, id_shelter, id_pembeli, id_penyedia, tgl_permintaan, status_permintaan, catatan_permintaan, alasan_tolak, diproses_pada) VALUES (9, 2, NULL, 2, '2026-12-19 18:20:15.649346+08', 'Selesai', 'Untuk penerima manfaat binaan', NULL, '2026-12-19 18:20:15.649346+08');
INSERT INTO public.permintaan (id_permintaan, id_shelter, id_pembeli, id_penyedia, tgl_permintaan, status_permintaan, catatan_permintaan, alasan_tolak, diproses_pada) VALUES (10, 5, NULL, 1, '2026-12-19 18:20:15.649346+08', 'Selesai', 'Untuk penerima manfaat binaan', NULL, '2026-12-19 18:20:15.649346+08');


--
-- Data for Name: riwayat_distribusi; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.riwayat_distribusi (id_riwayat, id_pengambilan, tgl_distribusi, jumlah_porsi, jumlah_penerima, lokasi_distribusi, keterangan) VALUES (1, 1, '2026-12-18 22:20:15.624718+08', 2, 2, 'Jl. Veteran, Malang', 'Dibagikan ke pemulung sekitar shelter');
INSERT INTO public.riwayat_distribusi (id_riwayat, id_pengambilan, tgl_distribusi, jumlah_porsi, jumlah_penerima, lokasi_distribusi, keterangan) VALUES (2, 2, '2026-12-18 23:20:15.624718+08', 2, 2, 'Jl. Sumbersari, Malang', 'Dibagikan ke lansia binaan shelter');
INSERT INTO public.riwayat_distribusi (id_riwayat, id_pengambilan, tgl_distribusi, jumlah_porsi, jumlah_penerima, lokasi_distribusi, keterangan) VALUES (3, 1, '2026-12-19 18:20:15.644777+08', 1, 1, 'Jl. Veteran, Malang', 'Porsi terakhir untuk penjaga malam');
INSERT INTO public.riwayat_distribusi (id_riwayat, id_pengambilan, tgl_distribusi, jumlah_porsi, jumlah_penerima, lokasi_distribusi, keterangan) VALUES (4, 6, '2026-12-19 18:20:15.649346+08', 4, 4, 'Jl. Sumbersari, Malang', 'Dibagikan ke mahasiswa rantau dan lansia');
INSERT INTO public.riwayat_distribusi (id_riwayat, id_pengambilan, tgl_distribusi, jumlah_porsi, jumlah_penerima, lokasi_distribusi, keterangan) VALUES (5, 7, '2026-12-19 18:20:15.649346+08', 3, 3, 'Jl. Candi Panggung No.7, Malang', 'Camilan sore anak panti');


--
-- Data for Name: ulasan; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.ulasan (id_ulasan, id_permintaan, rating, komentar, dibuat_pada) VALUES (1, 1, 5, 'Makanan masih layak dan porsinya pas untuk distribusi sore.', '2026-12-19 18:20:15.628215+08');
INSERT INTO public.ulasan (id_ulasan, id_permintaan, rating, komentar, dibuat_pada) VALUES (2, 2, 4, 'Ayam tiba tepat waktu, penerima manfaat senang.', '2026-12-19 18:20:15.628215+08');
INSERT INTO public.ulasan (id_ulasan, id_permintaan, rating, komentar, dibuat_pada) VALUES (3, 8, 5, 'Pizzanya masih hangat!', '2026-12-19 18:20:15.642682+08');
INSERT INTO public.ulasan (id_ulasan, id_permintaan, rating, komentar, dibuat_pada) VALUES (4, 9, 4, 'Nasinya banyak dan masih hangat.', '2026-12-19 18:20:15.649346+08');
INSERT INTO public.ulasan (id_ulasan, id_permintaan, rating, komentar, dibuat_pada) VALUES (5, 10, 5, 'Anak-anak suka, proses ambil cepat.', '2026-12-19 18:20:15.649346+08');


--
-- Name: detail_permintaan_id_detail_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.detail_permintaan_id_detail_seq', 11, true);


--
-- Name: food_shelter_id_shelter_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.food_shelter_id_shelter_seq', 5, true);


--
-- Name: makanan_sisa_id_makanan_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.makanan_sisa_id_makanan_seq', 8, true);


--
-- Name: pembayaran_id_pembayaran_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.pembayaran_id_pembayaran_seq', 13, true);


--
-- Name: pembeli_id_pembeli_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.pembeli_id_pembeli_seq', 5, true);


--
-- Name: pengambilan_id_pengambilan_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.pengambilan_id_pengambilan_seq', 13, true);


--
-- Name: pengguna_id_pengguna_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.pengguna_id_pengguna_seq', 16, true);


--
-- Name: penyedia_makanan_id_penyedia_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.penyedia_makanan_id_penyedia_seq', 5, true);


--
-- Name: permintaan_id_permintaan_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.permintaan_id_permintaan_seq', 10, true);


--
-- Name: riwayat_distribusi_id_riwayat_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.riwayat_distribusi_id_riwayat_seq', 5, true);


--
-- Name: ulasan_id_ulasan_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.ulasan_id_ulasan_seq', 5, true);


--
-- Name: detail_permintaan detail_permintaan_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.detail_permintaan
    ADD CONSTRAINT detail_permintaan_pkey PRIMARY KEY (id_detail);


--
-- Name: food_shelter food_shelter_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.food_shelter
    ADD CONSTRAINT food_shelter_pkey PRIMARY KEY (id_shelter);


--
-- Name: food_shelter food_shelter_telp_shelter_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.food_shelter
    ADD CONSTRAINT food_shelter_telp_shelter_key UNIQUE (telp_shelter);


--
-- Name: makanan_sisa makanan_sisa_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.makanan_sisa
    ADD CONSTRAINT makanan_sisa_pkey PRIMARY KEY (id_makanan);


--
-- Name: pembayaran pembayaran_id_permintaan_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pembayaran
    ADD CONSTRAINT pembayaran_id_permintaan_key UNIQUE (id_permintaan);


--
-- Name: pembayaran pembayaran_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pembayaran
    ADD CONSTRAINT pembayaran_pkey PRIMARY KEY (id_pembayaran);


--
-- Name: pembeli pembeli_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pembeli
    ADD CONSTRAINT pembeli_pkey PRIMARY KEY (id_pembeli);


--
-- Name: pembeli pembeli_telp_pembeli_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pembeli
    ADD CONSTRAINT pembeli_telp_pembeli_key UNIQUE (telp_pembeli);


--
-- Name: pengambilan pengambilan_id_permintaan_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pengambilan
    ADD CONSTRAINT pengambilan_id_permintaan_key UNIQUE (id_permintaan);


--
-- Name: pengambilan pengambilan_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pengambilan
    ADD CONSTRAINT pengambilan_pkey PRIMARY KEY (id_pengambilan);


--
-- Name: pengguna pengguna_email_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pengguna
    ADD CONSTRAINT pengguna_email_key UNIQUE (email);


--
-- Name: pengguna pengguna_id_pembeli_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pengguna
    ADD CONSTRAINT pengguna_id_pembeli_key UNIQUE (id_pembeli);


--
-- Name: pengguna pengguna_id_penyedia_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pengguna
    ADD CONSTRAINT pengguna_id_penyedia_key UNIQUE (id_penyedia);


--
-- Name: pengguna pengguna_id_shelter_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pengguna
    ADD CONSTRAINT pengguna_id_shelter_key UNIQUE (id_shelter);


--
-- Name: pengguna pengguna_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pengguna
    ADD CONSTRAINT pengguna_pkey PRIMARY KEY (id_pengguna);


--
-- Name: pengguna pengguna_user_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pengguna
    ADD CONSTRAINT pengguna_user_id_key UNIQUE (user_id);


--
-- Name: penyedia_makanan penyedia_makanan_email_penyedia_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.penyedia_makanan
    ADD CONSTRAINT penyedia_makanan_email_penyedia_key UNIQUE (email_penyedia);


--
-- Name: penyedia_makanan penyedia_makanan_no_telp_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.penyedia_makanan
    ADD CONSTRAINT penyedia_makanan_no_telp_key UNIQUE (no_telp);


--
-- Name: penyedia_makanan penyedia_makanan_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.penyedia_makanan
    ADD CONSTRAINT penyedia_makanan_pkey PRIMARY KEY (id_penyedia);


--
-- Name: permintaan permintaan_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.permintaan
    ADD CONSTRAINT permintaan_pkey PRIMARY KEY (id_permintaan);


--
-- Name: riwayat_distribusi riwayat_distribusi_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.riwayat_distribusi
    ADD CONSTRAINT riwayat_distribusi_pkey PRIMARY KEY (id_riwayat);


--
-- Name: ulasan ulasan_id_permintaan_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ulasan
    ADD CONSTRAINT ulasan_id_permintaan_key UNIQUE (id_permintaan);


--
-- Name: ulasan ulasan_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ulasan
    ADD CONSTRAINT ulasan_pkey PRIMARY KEY (id_ulasan);


--
-- Name: detail_permintaan uq_detail_unik; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.detail_permintaan
    ADD CONSTRAINT uq_detail_unik UNIQUE (id_permintaan, id_makanan);


--
-- Name: makanan_sisa uq_makanan_penyedia; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.makanan_sisa
    ADD CONSTRAINT uq_makanan_penyedia UNIQUE (id_makanan, id_penyedia);


--
-- Name: permintaan uq_permintaan_penyedia; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.permintaan
    ADD CONSTRAINT uq_permintaan_penyedia UNIQUE (id_permintaan, id_penyedia);


--
-- Name: idx_detail_makanan; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_detail_makanan ON public.detail_permintaan USING btree (id_makanan);


--
-- Name: idx_detail_permintaan; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_detail_permintaan ON public.detail_permintaan USING btree (id_permintaan);


--
-- Name: idx_distribusi_ambil; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_distribusi_ambil ON public.riwayat_distribusi USING btree (id_pengambilan);


--
-- Name: idx_makanan_etalase; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_makanan_etalase ON public.makanan_sisa USING btree (batas_ambil) WHERE (stok_tersedia > 0);


--
-- Name: idx_makanan_penyedia; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_makanan_penyedia ON public.makanan_sisa USING btree (id_penyedia);


--
-- Name: idx_permintaan_pembeli; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_permintaan_pembeli ON public.permintaan USING btree (id_pembeli, tgl_permintaan DESC);


--
-- Name: idx_permintaan_penyedia; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_permintaan_penyedia ON public.permintaan USING btree (id_penyedia, status_permintaan);


--
-- Name: idx_permintaan_shelter; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_permintaan_shelter ON public.permintaan USING btree (id_shelter, tgl_permintaan DESC);


--
-- Name: v_permintaan_ringkas _RETURN; Type: RULE; Schema: public; Owner: -
--

CREATE OR REPLACE VIEW public.v_permintaan_ringkas AS
 SELECT p.id_permintaan,
    p.tgl_permintaan,
    p.status_permintaan,
        CASE
            WHEN (p.id_pembeli IS NOT NULL) THEN 'Pembeli'::text
            ELSE 'Shelter'::text
        END AS jenis_pemesan,
    COALESCE(fs.nama_shelter, pb.nama_pembeli) AS nama_pemesan,
    pm.nama_usaha,
    COALESCE(sum(dp.jumlah_diminta), (0)::bigint) AS total_porsi_diminta,
    COALESCE(sum(dp.jumlah_disetujui), (0)::bigint) AS total_porsi,
    COALESCE(sum((dp.jumlah_diminta * dp.harga_satuan)), (0)::bigint) AS total_diminta,
    COALESCE(sum(dp.subtotal), (0)::bigint) AS total_harga,
    by_.status_pembayaran,
    by_.total_bayar,
    ag.status_pengambilan,
    ag.waktu_dijadwalkan
   FROM ((((((public.permintaan p
     LEFT JOIN public.food_shelter fs ON ((fs.id_shelter = p.id_shelter)))
     LEFT JOIN public.pembeli pb ON ((pb.id_pembeli = p.id_pembeli)))
     JOIN public.penyedia_makanan pm ON ((pm.id_penyedia = p.id_penyedia)))
     LEFT JOIN public.detail_permintaan dp ON ((dp.id_permintaan = p.id_permintaan)))
     LEFT JOIN public.pembayaran by_ ON ((by_.id_permintaan = p.id_permintaan)))
     LEFT JOIN public.pengambilan ag ON ((ag.id_permintaan = p.id_permintaan)))
  GROUP BY p.id_permintaan, fs.id_shelter, pb.id_pembeli, pm.id_penyedia, by_.id_pembayaran, ag.id_pengambilan;


--
-- Name: riwayat_distribusi tg_batas_distribusi; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER tg_batas_distribusi BEFORE INSERT OR UPDATE ON public.riwayat_distribusi FOR EACH ROW EXECUTE FUNCTION public.trg_batas_distribusi();


--
-- Name: detail_permintaan tg_cek_detail; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER tg_cek_detail BEFORE INSERT OR UPDATE OF jumlah_diminta, id_makanan ON public.detail_permintaan FOR EACH ROW EXECUTE FUNCTION public.trg_cek_detail();


--
-- Name: permintaan tg_cek_permintaan; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER tg_cek_permintaan BEFORE INSERT ON public.permintaan FOR EACH ROW EXECUTE FUNCTION public.trg_cek_permintaan();


--
-- Name: permintaan tg_kunci_status; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER tg_kunci_status BEFORE UPDATE ON public.permintaan FOR EACH ROW EXECUTE FUNCTION public.trg_kunci_status_permintaan();


--
-- Name: pengambilan tg_selesaikan_pengambilan; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER tg_selesaikan_pengambilan BEFORE UPDATE ON public.pengambilan FOR EACH ROW EXECUTE FUNCTION public.trg_selesaikan_pengambilan();


--
-- Name: ulasan tg_ulasan_hanya_selesai; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER tg_ulasan_hanya_selesai BEFORE INSERT ON public.ulasan FOR EACH ROW EXECUTE FUNCTION public.trg_ulasan_hanya_selesai();


--
-- Name: detail_permintaan fk_detail_makanan; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.detail_permintaan
    ADD CONSTRAINT fk_detail_makanan FOREIGN KEY (id_makanan, id_penyedia) REFERENCES public.makanan_sisa(id_makanan, id_penyedia) ON DELETE RESTRICT;


--
-- Name: detail_permintaan fk_detail_permintaan; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.detail_permintaan
    ADD CONSTRAINT fk_detail_permintaan FOREIGN KEY (id_permintaan, id_penyedia) REFERENCES public.permintaan(id_permintaan, id_penyedia) ON DELETE CASCADE;


--
-- Name: makanan_sisa makanan_sisa_id_penyedia_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.makanan_sisa
    ADD CONSTRAINT makanan_sisa_id_penyedia_fkey FOREIGN KEY (id_penyedia) REFERENCES public.penyedia_makanan(id_penyedia) ON DELETE RESTRICT;


--
-- Name: pembayaran pembayaran_id_permintaan_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pembayaran
    ADD CONSTRAINT pembayaran_id_permintaan_fkey FOREIGN KEY (id_permintaan) REFERENCES public.permintaan(id_permintaan) ON DELETE CASCADE;


--
-- Name: pengambilan pengambilan_id_permintaan_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pengambilan
    ADD CONSTRAINT pengambilan_id_permintaan_fkey FOREIGN KEY (id_permintaan) REFERENCES public.permintaan(id_permintaan) ON DELETE CASCADE;


--
-- Name: pengguna pengguna_id_pembeli_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pengguna
    ADD CONSTRAINT pengguna_id_pembeli_fkey FOREIGN KEY (id_pembeli) REFERENCES public.pembeli(id_pembeli) ON DELETE RESTRICT;


--
-- Name: pengguna pengguna_id_penyedia_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pengguna
    ADD CONSTRAINT pengguna_id_penyedia_fkey FOREIGN KEY (id_penyedia) REFERENCES public.penyedia_makanan(id_penyedia) ON DELETE RESTRICT;


--
-- Name: pengguna pengguna_id_shelter_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pengguna
    ADD CONSTRAINT pengguna_id_shelter_fkey FOREIGN KEY (id_shelter) REFERENCES public.food_shelter(id_shelter) ON DELETE RESTRICT;


--
-- Name: permintaan permintaan_id_pembeli_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.permintaan
    ADD CONSTRAINT permintaan_id_pembeli_fkey FOREIGN KEY (id_pembeli) REFERENCES public.pembeli(id_pembeli) ON DELETE RESTRICT;


--
-- Name: permintaan permintaan_id_penyedia_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.permintaan
    ADD CONSTRAINT permintaan_id_penyedia_fkey FOREIGN KEY (id_penyedia) REFERENCES public.penyedia_makanan(id_penyedia) ON DELETE RESTRICT;


--
-- Name: permintaan permintaan_id_shelter_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.permintaan
    ADD CONSTRAINT permintaan_id_shelter_fkey FOREIGN KEY (id_shelter) REFERENCES public.food_shelter(id_shelter) ON DELETE RESTRICT;


--
-- Name: riwayat_distribusi riwayat_distribusi_id_pengambilan_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.riwayat_distribusi
    ADD CONSTRAINT riwayat_distribusi_id_pengambilan_fkey FOREIGN KEY (id_pengambilan) REFERENCES public.pengambilan(id_pengambilan) ON DELETE CASCADE;


--
-- Name: ulasan ulasan_id_permintaan_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ulasan
    ADD CONSTRAINT ulasan_id_permintaan_fkey FOREIGN KEY (id_permintaan) REFERENCES public.permintaan(id_permintaan) ON DELETE CASCADE;


--
-- PostgreSQL database dump complete
--

SELECT pg_catalog.set_config('search_path', 'public', false);
