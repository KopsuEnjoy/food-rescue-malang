# Food Rescue Malang

Aplikasi web yang mempertemukan penyedia makanan surplus di Malang dengan food shelter dan pembeli umum. Proyek AOL Database Technology (COMP6852004), BINUS @Malang.

## Fitur

- **Penyedia**: memasang makanan surplus, memproses permintaan, memverifikasi pembayaran, menyelesaikan pengambilan.
- **Shelter**: memesan dengan harga khusus dan mencatat distribusi ke penerima manfaat.
- **Pembeli**: memesan dengan harga rescue dan menjemput sendiri.
- **Admin**: memverifikasi mitra, mengelola data, dan memantau dampak (SDG 2 dan SDG 12).

Pembayaran disimulasikan, tidak ada transaksi uang sungguhan.

## Teknologi

- Tampilan: satu file `index.html` (HTML, Tailwind CSS, JavaScript)
- Basis data: PostgreSQL di Supabase (11 tabel, view, function, trigger, Row Level Security)

## Isi folder

| Lokasi | Isi |
| --- | --- |
| `index.html` | Aplikasi web |
| `database/food_rescue_export.sql` | Export basis data contoh untuk PostgreSQL biasa (struktur dan data) |
| `database/supabase/` | Skrip basis data aplikasi untuk Supabase |
| `database/laporan_query_postgresql.sql` | Kumpulan query dan uji aturan |
| `docs/` | Conceptual ERD, Logical ERD, dan skema fisik |

## Memulihkan export di PostgreSQL

```bash
createdb food_rescue
psql -d food_rescue -f database/food_rescue_export.sql
```

File yang sama juga bisa dijalankan lewat Query Tool di pgAdmin pada database kosong.

## Menjalankan aplikasi

1. Buat proyek Supabase, lalu jalankan file di `database/supabase/` sesuai urutan nomornya.
2. Isi `SUPABASE_URL` dan `SUPABASE_ANON_KEY` (kunci publishable/anon) di `index.html`.
3. Buka `index.html` di browser.

Jangan pernah menaruh kunci `service_role` atau `sb_secret` di `index.html`.

Tombol akun demo disembunyikan karena kata sandinya tidak disimpan di repositori. Untuk memakainya di proyek sendiri, isi `SANDI_DEMO` di `index.html`, lalu ikuti petunjuk di akhir `database/supabase/2_food_rescue_security_auth.sql`.
