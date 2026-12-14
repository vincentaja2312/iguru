# TemanLes.com — paket adaptasi cPanel

## Yang sudah disiapkan
- `.htaccess`: URL artikel `/blog/slug` diarahkan ke PHP dan sitemap ke `sitemap.php`.
- `temanles-config.example.php`: konfigurasi koneksi ke project Supabase TemanLes yang sudah ada.
- `blog-post.php`: renderer artikel dinamis dari tabel `blog_posts` melalui Supabase REST API.
- `sitemap.php`: sitemap XML dinamis dari artikel berstatus published.

## Sebelum upload
1. Pastikan hosting memakai PHP 8.1+ dan ekstensi cURL aktif.
2. Upload file website dari branch `main` ke `public_html`, pertahankan folder `assets`, `admin`, dan `blog`.
3. Upload file adaptasi dari folder `cpanel-migration` ke root `public_html`.
4. Salin `temanles-config.example.php` menjadi `temanles-config.php`.
5. Isi `TL_SUPABASE_ANON_KEY` dengan Supabase publishable key yang sama seperti konfigurasi frontend saat ini. Jangan pernah memasukkan service_role key ke file publik.
6. Pastikan HTTPS aktif sebelum menguji login dan callback.

## Perubahan URL yang wajib
Ganti semua canonical, og:url, schema URL, emailRedirectTo, calendar UID, dan URL sitemap dari `https://temanles.pages.dev` menjadi `https://temanles.com` pada file website. Jangan mengganti URL project Supabase.

## Supabase Auth
Tambahkan `https://temanles.com` ke Site URL / Redirect URLs di Supabase Auth. Pertahankan URL lama sementara masa transisi.

## Jangan pindahkan
Database, Auth users, Storage, Edge Functions, Secrets, dan pg_cron tetap di project Supabase yang sekarang. Fungsi generate-blog tetap dipanggil dari admin dengan endpoint Supabase yang sudah ada.

## Penting sebelum DNS diarahkan
- Tes homepage, daftar blog, detail artikel, gambar, login, registrasi, email confirmation, dashboard, admin, dan sitemap.
- Uji bahwa artikel baru masih dapat dibuat oleh scheduler.
- Pertahankan Cloudflare Pages sebagai fallback sampai domain baru lolos tes.
- Jangan upload file rahasia atau service_role key ke GitHub.
