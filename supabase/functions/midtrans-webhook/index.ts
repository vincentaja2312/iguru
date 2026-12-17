import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
async function sha512(value: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-512", new TextEncoder().encode(value));
  return Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, "0")).join("");
}
Deno.serve(async (req: Request) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  try {
    const serverKey = Deno.env.get("MIDTRANS_SERVER_KEY") || "";
    const signatureSecret = Deno.env.get("MIDTRANS_SIGNATURE_KEY") || "";
    const production = Deno.env.get("MIDTRANS_IS_PRODUCTION") === "true";
    const supabaseUrl = Deno.env.get("SUPABASE_URL") || "";
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
    if (!serverKey || !signatureSecret || !supabaseUrl || !serviceKey) return json({ error: "Webhook configuration incomplete" }, 503);
    const payload = await req.json();
    const orderId = String(payload.order_id || ""), statusCode = String(payload.status_code || ""), grossAmount = String(payload.gross_amount || "");
    const received = String(payload.signature_key || "").toLowerCase();
    if (!orderId || !statusCode || !grossAmount || !received) return json({ error: "Invalid notification payload" }, 400);
    if (await sha512(orderId + statusCode + grossAmount + signatureSecret) !== received) return json({ error: "Invalid signature" }, 401);
    const admin = createClient(supabaseUrl, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data: payment, error: paymentError } = await admin.from("finance_payments").select("id,booking_id,gross_amount,status").eq("gateway_order_id", orderId).maybeSingle();
    if (paymentError) throw paymentError;
    if (!payment) return json({ error: "Order not found" }, 404);
    const statusBase = production ? "https://api.midtrans.com" : "https://api.sandbox.midtrans.com";
    const verifyRes = await fetch(statusBase + "/v2/" + encodeURIComponent(orderId) + "/status", {
      headers: { Authorization: "Basic " + btoa(serverKey + ":"), Accept: "application/json" },
    });
    const verified = await verifyRes.json().catch(() => ({}));
    if (!verifyRes.ok) return json({ error: "Could not verify transaction status with Midtrans" }, 502);
    if (Math.abs(Number(verified.gross_amount) - Number(payment.gross_amount)) > 0.01) return json({ error: "Amount mismatch" }, 409);
    const txStatus = String(verified.transaction_status || payload.transaction_status || "");
    const fraud = String(verified.fraud_status || payload.fraud_status || "").toLowerCase();
    let mapped = "pending";
    if ((txStatus === "settlement" || txStatus === "capture") && (!fraud || fraud === "accept")) mapped = "paid";
    else if (txStatus === "expire") mapped = "expired";
    else if (["cancel", "deny", "failure"].includes(txStatus) || fraud === "deny") mapped = "failed";
    else if (["refund", "partial_refund"].includes(txStatus)) mapped = "refunded";
    if (payment.status === "paid" && mapped !== "refunded") return json({ ok: true, duplicate: true });
    const paymentType = String(verified.payment_type || payload.payment_type || "");
    const gross = Number(payment.gross_amount);
    let gatewayFee = 0;
    if (paymentType === "bank_transfer") gatewayFee = 4000;
    else if (paymentType === "gopay") gatewayFee = Math.round(gross * 0.02);
    else if (paymentType === "qris") gatewayFee = Math.round(gross * 0.007);
    const { error: updateError } = await admin.from("finance_payments").update({
      status: mapped, gateway_transaction_id: verified.transaction_id || payload.transaction_id || null,
      payment_method: paymentType || null, gateway_fee: mapped === "paid" ? gatewayFee : 0,
      paid_at: mapped === "paid" ? (verified.transaction_time || new Date().toISOString()) : null,
      settled_at: mapped === "paid" && txStatus === "settlement" ? (verified.settlement_time || new Date().toISOString()) : null,
      metadata: { verified_by: "midtrans_get_status", environment: production ? "production" : "sandbox", transaction_status: txStatus, fraud_status: fraud },
      updated_at: new Date().toISOString(),
    }).eq("id", payment.id);
    if (updateError) throw updateError;
    await admin.from("bookings").update({ payment_status: mapped }).eq("id", payment.booking_id);
    return json({ ok: true });
  } catch (error) {
    console.error("midtrans-webhook error", error);
    return json({ error: error instanceof Error ? error.message : "Internal server error" }, 500);
  }
});