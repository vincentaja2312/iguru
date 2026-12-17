import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-supabase-api-version",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: cors });

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  try {
    const token = (req.headers.get("Authorization") || "").replace(/^Bearer\\s+/i, "").trim();
    if (!token) return json({ error: "Silakan login ulang." }, 401);
    const supabaseUrl = Deno.env.get("SUPABASE_URL") || "";
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY") || "";
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
    const serverKey = Deno.env.get("MIDTRANS_SERVER_KEY") || "";
    const production = Deno.env.get("MIDTRANS_IS_PRODUCTION") === "true";
    if (!supabaseUrl || !anonKey || !serviceKey) return json({ error: "Konfigurasi Supabase belum lengkap." }, 503);
    if (!serverKey) return json({ error: "MIDTRANS_SERVER_KEY belum dipasang di Supabase Secrets." }, 503);
    const auth = createClient(supabaseUrl, anonKey, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data: authData, error: authError } = await auth.auth.getUser(token);
    const user = authData.user;
    if (authError || !user) return json({ error: "Sesi login tidak valid." }, 401);
    const body = await req.json().catch(() => ({}));
    const bookingId = String(body.booking_id || "");
    if (!/^[0-9a-f-]{36}$/i.test(bookingId)) return json({ error: "Booking tidak valid." }, 400);
    const admin = createClient(supabaseUrl, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data: booking, error: bookingError } = await admin.from("bookings")
      .select("id,booking_number,student_user_id,tutor_user_id,subject_id,start_at,status,payment_required,payment_status,quoted_total")
      .eq("id", bookingId).maybeSingle();
    if (bookingError) throw bookingError;
    if (!booking) return json({ error: "Booking tidak ditemukan." }, 404);
    if (booking.student_user_id !== user.id) return json({ error: "Hanya siswa pemesan yang dapat membayar booking ini." }, 403);
    if (booking.status !== "accepted" || !booking.payment_required) return json({ error: "Pembayaran tersedia setelah guru menerima booking." }, 409);
    if (new Date(booking.start_at).getTime() <= Date.now()) return json({ error: "Jadwal booking sudah dimulai atau lewat." }, 409);
    if (booking.payment_status === "paid") return json({ error: "Booking ini sudah dibayar." }, 409);
    const amount = Math.round(Number(booking.quoted_total || 0));
    if (!Number.isSafeInteger(amount) || amount < 1000) return json({ error: "Tarif booking belum valid. Hubungi Customer Service TemanLes." }, 422);
    const { data: existing } = await admin.from("finance_payments")
      .select("gateway_order_id,metadata,status,created_at")
      .eq("booking_id", booking.id).eq("status", "pending")
      .order("created_at", { ascending: false }).limit(1).maybeSingle();
    if (existing?.metadata?.redirect_url && Date.now() - new Date(existing.created_at).getTime() < 20 * 60 * 60 * 1000) {
      return json({ order_id: existing.gateway_order_id, redirect_url: existing.metadata.redirect_url, reused: true });
    }
    const orderId = "TL-" + booking.id.replace(/-/g, "").slice(0, 24) + "-" + Date.now().toString();
    const { data: payment, error: paymentError } = await admin.from("finance_payments").insert({
      booking_id: booking.id, student_user_id: booking.student_user_id, tutor_user_id: booking.tutor_user_id,
      gateway: "midtrans", gateway_order_id: orderId, gross_amount: amount, gateway_fee: 0,
      commission_rate: 0.15, commission_amount: 0, tutor_net_amount: 0, status: "pending",
      metadata: { environment: production ? "production" : "sandbox" },
    }).select("id").single();
    if (paymentError) throw paymentError;
    const base = production ? "https://app.midtrans.com" : "https://app.sandbox.midtrans.com";
    const profileRes = await admin.from("profiles").select("full_name").eq("id", user.id).maybeSingle();
    const subjectRes = await admin.from("subjects").select("name").eq("id", booking.subject_id).maybeSingle();
    const snapRes = await fetch(base + "/snap/v1/transactions", {
      method: "POST",
      headers: { Authorization: "Basic " + btoa(serverKey + ":"), "Content-Type": "application/json", Accept: "application/json" },
      body: JSON.stringify({
        transaction_details: { order_id: orderId, gross_amount: amount },
        item_details: [{ id: String(booking.booking_number || booking.id).slice(0, 50), price: amount, quantity: 1, name: ("Les " + (subjectRes.data?.name || "Privat TemanLes")).slice(0, 50) }],
        customer_details: { first_name: String(profileRes.data?.full_name || user.email || "Siswa").slice(0, 50), email: user.email || undefined },
        enabled_payments: ["bank_transfer", "gopay", "qris"],
        callbacks: { finish: "https://temanles.com/dashboard.html" },
      }),
    });
    const snap = await snapRes.json().catch(() => ({}));
    if (!snapRes.ok || !snap.redirect_url) {
      await admin.from("finance_payments").update({ status: "failed", metadata: { environment: production ? "production" : "sandbox", gateway_error: snap.error_messages || snap.status_message || "Snap request failed" } }).eq("id", payment.id);
      return json({ error: "Midtrans belum dapat membuat halaman pembayaran. Periksa status merchant dan kredensial.", details: snap.error_messages || snap.status_message || null }, 502);
    }
    await admin.from("finance_payments").update({ metadata: { environment: production ? "production" : "sandbox", redirect_url: snap.redirect_url, snap_token: snap.token } }).eq("id", payment.id);
    await admin.from("bookings").update({ payment_status: "pending" }).eq("id", booking.id);
    return json({ order_id: orderId, redirect_url: snap.redirect_url, reused: false });
  } catch (error) {
    console.error("create-midtrans-payment error", error);
    return json({ error: error instanceof Error ? error.message : "Terjadi kesalahan server." }, 500);
  }
});