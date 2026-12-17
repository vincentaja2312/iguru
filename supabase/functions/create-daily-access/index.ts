import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-supabase-api-version",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: cors });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  try {
    const authHeader = req.headers.get("Authorization") || "";
    const userToken = authHeader.replace(/^Bearer\s+/i, "").trim();
    if (!userToken) return json({ error: "Sesi login tidak ditemukan." }, 401);

    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    const dailyKey = Deno.env.get("DAILY_API_KEY");
    if (!supabaseUrl || !anonKey || !serviceKey) {
      console.error("Supabase environment is incomplete");
      return json({ error: "Konfigurasi backend TemanLes belum lengkap." }, 503);
    }
    if (!dailyKey) return json({ error: "DAILY_API_KEY belum tersedia di Supabase Secrets." }, 503);

    const authClient = createClient(supabaseUrl, anonKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: authData, error: authError } = await authClient.auth.getUser(userToken);
    const user = authData.user;
    if (authError || !user) return json({ error: "Sesi login tidak valid. Silakan login ulang." }, 401);

    const body = await req.json().catch(() => ({}));
    const bookingId = String(body.booking_id || "");
    if (!bookingId) return json({ error: "booking_id wajib diisi." }, 400);

    const admin = createClient(supabaseUrl, serviceKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });

    const { data: booking, error: bookingError } = await admin
      .from("bookings")
      .select("id,student_user_id,tutor_user_id,start_at,duration_minutes,learning_mode,status,payment_required,payment_status,daily_room_name,daily_room_url")
      .eq("id", bookingId)
      .maybeSingle();

    if (bookingError) {
      console.error("Booking lookup failed", bookingError.message);
      return json({ error: "Gagal memeriksa booking." }, 500);
    }
    if (!booking) return json({ error: "Booking tidak ditemukan." }, 404);
    if (user.id !== booking.student_user_id && user.id !== booking.tutor_user_id) {
      return json({ error: "Kamu tidak terdaftar pada kelas ini." }, 403);
    }
    if (booking.status !== "accepted" || booking.learning_mode !== "online") {
      return json({ error: "Ruang kelas hanya tersedia untuk booking online yang sudah diterima." }, 409);
    }
    if (booking.payment_required && booking.payment_status !== "paid") {
      return json({ error: "Kelas baru bisa diakses setelah pembayaran siswa terverifikasi.", code: "PAYMENT_REQUIRED" }, 402);
    }

    const { data: profile } = await admin
      .from("profiles")
      .select("full_name,account_type")
      .eq("id", user.id)
      .maybeSingle();
    const isTutor = user.id === booking.tutor_user_id;
    if (isTutor && profile?.account_type !== "tutor") {
      return json({ error: "Akun pengajar tidak valid untuk booking ini." }, 403);
    }

    const startMs = new Date(booking.start_at).getTime();
    const durationMs = Number(booking.duration_minutes) * 60_000;
    const endMs = startMs + durationMs;
    if (!Number.isFinite(startMs) || !Number.isFinite(durationMs) || durationMs <= 0 || !Number.isFinite(endMs)) {
      return json({ error: "Jadwal booking tidak valid." }, 400);
    }

    // All comparisons here use milliseconds. Daily API room properties use Unix seconds.
    const nowMs = Date.now();
    const roomNbf = Math.floor((startMs - 15 * 60_000) / 1000);
    if (nowMs < roomNbf * 1000) {
      const opensAt = new Date(roomNbf * 1000).toISOString();
      return json({
        error: "Kelas virtual baru bisa diakses 15 menit sebelum jadwal.",
        code: "CLASS_ACCESS_NOT_OPEN",
        opens_at: opensAt,
      }, 403);
    }
    const roomExp = Math.floor((endMs + 30 * 60_000) / 1000);
    if (nowMs > roomExp * 1000) {
      console.warn("Class access expired", {
        booking_id: booking.id,
        now: new Date(nowMs).toISOString(),
        start_at: new Date(startMs).toISOString(),
        end_at: new Date(endMs).toISOString(),
        access_expires_at: new Date(roomExp * 1000).toISOString(),
      });
      return json({ error: "Masa akses kelas ini sudah berakhir." }, 410);
    }

    let roomName = booking.daily_room_name as string | null;
    let roomUrl = booking.daily_room_url as string | null;

    if (!roomName || !roomUrl) {
      roomName = "temanles-" + booking.id.replace(/-/g, "").toLowerCase();
      const createRoom = await fetch("https://api.daily.co/v1/rooms", {
        method: "POST",
        headers: {
          Authorization: "Bearer " + dailyKey,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          name: roomName,
          privacy: "private",
          properties: {
            nbf: roomNbf,
            exp: roomExp,
            max_participants: 3,
            enable_prejoin_ui: true,
            enable_screenshare: true,
            enable_chat: true,
            enable_shared_chat_history: true,
            eject_at_room_exp: true,
            lang: "en",
          },
        }),
      });

      const roomData = await createRoom.json().catch(() => ({}));
      if (!createRoom.ok) {
        if (createRoom.status === 409) {
          const getRoom = await fetch("https://api.daily.co/v1/rooms/" + encodeURIComponent(roomName), {
            headers: { Authorization: "Bearer " + dailyKey },
          });
          const existingRoom = await getRoom.json().catch(() => ({}));
          if (getRoom.ok && existingRoom.url) {
            roomUrl = existingRoom.url;
          } else {
            console.error("Daily room create conflict", roomData);
            return json({ error: "Ruang kelas sedang dibuat. Coba masuk kembali sebentar lagi." }, 503);
          }
        } else {
          console.error("Daily room creation failed", { status: createRoom.status, error: roomData?.info || roomData?.error || "unknown" });
          return json({ error: "Daily gagal membuat ruang kelas. Periksa API key dan kuota akun." }, 502);
        }
      } else {
        roomUrl = roomData.url;
      }

      if (!roomUrl) return json({ error: "Daily tidak mengembalikan alamat ruang kelas." }, 502);

      const { error: saveRoomError } = await admin
        .from("bookings")
        .update({
          daily_room_name: roomName,
          daily_room_url: roomUrl,
          daily_room_created_at: new Date().toISOString(),
          daily_status: "ready",
        })
        .eq("id", booking.id);
      if (saveRoomError) {
        console.error("Could not save Daily room", saveRoomError.message);
        return json({ error: "Ruang kelas dibuat, tetapi gagal menyimpan data kelas." }, 500);
      }
    }

    // Keep existing Daily room access synchronized with the booking schedule.
    // Allow entry from 15 minutes before class; expire 30 minutes after class ends.
    const updateRoom = await fetch("https://api.daily.co/v1/rooms/" + encodeURIComponent(roomName), {
      method: "POST",
      headers: {
        Authorization: "Bearer " + dailyKey,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ properties: { nbf: roomNbf, exp: roomExp } }),
    });
    const updatedRoomData = await updateRoom.json().catch(() => ({}));
    if (!updateRoom.ok) {
      console.error("Daily room access window update failed", { status: updateRoom.status, error: updatedRoomData?.info || updatedRoomData?.error || "unknown" });
      return json({ error: "Jadwal akses ruang video gagal diperbarui. Coba beberapa saat lagi." }, 502);
    }

    const displayName = String(profile?.full_name || user.email || (isTutor ? "Pengajar" : "Siswa"))
      .replace(/[<>\r\n]/g, " ")
      .slice(0, 80);

    const tokenResponse = await fetch("https://api.daily.co/v1/meeting-tokens", {
      method: "POST",
      headers: {
        Authorization: "Bearer " + dailyKey,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        properties: {
          room_name: roomName,
          user_id: user.id,
          user_name: displayName,
          is_owner: isTutor,
          nbf: roomNbf,
          exp: roomExp,
          eject_at_token_exp: true,
          enable_screenshare: true,
          enable_prejoin_ui: true,
          start_video_off: false,
          start_audio_off: false,
          lang: "en",
        },
      }),
    });
    const tokenData = await tokenResponse.json().catch(() => ({}));
    if (!tokenResponse.ok || !tokenData.token) {
      console.error("Daily token creation failed", { status: tokenResponse.status, error: tokenData?.info || tokenData?.error || "unknown" });
      return json({ error: "Daily gagal membuat token akses kelas." }, 502);
    }

    return json({
      room_url: roomUrl,
      room_name: roomName,
      token: tokenData.token,
      user_name: displayName,
      role: isTutor ? "tutor" : "student",
      expires_at: new Date(roomExp * 1000).toISOString(),
    });
  } catch (error) {
    console.error("create-daily-access error", error);
    return json({ error: error instanceof Error ? error.message : "Internal server error" }, 500);
  }
});