// Sends red-flag alerts by SMS or email and records every delivery, so a flag reaches each person once.
// `supabase` must be a service-role client (alert_digest is not open to signed-in users).
const SEVERITY_LABEL = { high: 'HIGH', medium: 'MEDIUM', low: 'LOW' };

const money = (n) => (n === null || n === undefined ? '' : ` (GH₵${Number(n).toFixed(2)})`);

const buildDigest = (flags, hotelName) => {
  const lines = flags.map((f) => `- [${SEVERITY_LABEL[f.severity] || f.severity}] ${f.summary}${money(f.amount)}`);
  const head = `${hotelName}: ${flags.length} red flag${flags.length === 1 ? '' : 's'} need your attention.`;
  return {
    subject: `${hotelName}: ${flags.length} red flag${flags.length === 1 ? '' : 's'}`,
    email: `${head}\n\n${lines.join('\n')}\n\nOpen the Control Centre to review and resolve them.`,
    // SMS stays short: the count plus the first few lines.
    sms: `${head} ${lines.slice(0, 3).join(' ')}${flags.length > 3 ? ` +${flags.length - 3} more in the app.` : ''}`.slice(0, 600),
  };
};

/**
 * Run detection, then send each active recipient the flags they have not been told about.
 * Returns { detected, sent, failed, skipped, recipients }.
 */
const dispatchAlerts = async ({ supabase, sendSms, sendAlertEmail, hotelName = 'Yeguaa Hotel', days = 2 }) => {
  // Only one run at a time, so the cron and a manual press cannot message the same flags twice.
  const claim = await supabase.rpc('claim_alert_dispatch', { p_seconds: 300 });
  if (claim.error) throw new Error(`Could not start alert run: ${claim.error.message}`);
  if (!claim.data) return { detected: 0, sent: 0, failed: 0, skipped: 0, recipients: 0, busy: true };
  try {
    return await runDispatch({ supabase, sendSms, sendAlertEmail, hotelName, days });
  } finally {
    await supabase.rpc('release_alert_dispatch');
  }
};

const runDispatch = async ({ supabase, sendSms, sendAlertEmail, hotelName, days }) => {
  const summary = { detected: 0, sent: 0, failed: 0, skipped: 0, recipients: 0 };

  const detection = await supabase.rpc('detect_red_flags', { p_days: days });
  if (detection.error) throw new Error(`Detection failed: ${detection.error.message}`);
  summary.detected = Number(detection.data) || 0;

  const { data: recipients, error } = await supabase.from('alert_recipients').select('*').eq('active', true);
  if (error) throw new Error(`Could not load recipients: ${error.message}`);
  summary.recipients = recipients.length;

  for (const recipient of recipients) {
    const { data: flags, error: digestError } = await supabase.rpc('alert_digest', { p_recipient: recipient.id });
    if (digestError) throw new Error(`Could not build the digest: ${digestError.message}`);
    if (!flags || flags.length === 0) continue;

    const digest = buildDigest(flags, hotelName);
    const result = recipient.channel === 'sms'
      ? await sendSms({ phone: recipient.destination, message: digest.sms })
      : await sendAlertEmail({ to: recipient.destination, subject: digest.subject, text: digest.email });

    if (result.skipped) { summary.skipped += flags.length; continue; }   // channel not configured: try again later, log nothing
    const status = result.success ? 'sent' : 'failed';
    const rows = flags.map((f) => ({
      flag_id: f.flag_id, recipient_id: recipient.id, channel: recipient.channel, status, error: result.success ? null : String(result.error || 'unknown'),
    }));
    const { error: logError } = await supabase.from('red_flag_alerts').insert(rows);
    if (logError && logError.code !== '23505') throw new Error(`Sent but could not log the delivery: ${logError.message}`);
    if (result.success) summary.sent += flags.length; else summary.failed += flags.length;
  }
  return summary;
};

module.exports = { dispatchAlerts, buildDigest };
