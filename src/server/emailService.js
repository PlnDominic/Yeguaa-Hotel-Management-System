// Email service using nodemailer
// Sends approval emails to staff when their access request is approved

const nodemailer = require('nodemailer');

// Credit line added to the footer of the reservation emails.
const DEVELOPER_NAME = 'Ecstasy Technologies';
const DEVELOPER_URL = 'https://www.ecstasytechnologies.com';
const developerLineHtml = `<div style="margin-top:6px">Developed by: <a href="${DEVELOPER_URL}" style="color:#9a9aa0;text-decoration:underline">${DEVELOPER_NAME}</a></div>`;
const withDeveloperCredit = (html) => (String(html).includes(DEVELOPER_URL) ? String(html)
  : String(html).includes('</body>') ? String(html).replace('</body>', `<div style="margin:12px 24px;font-size:12px;color:#9a9aa0">Developed by: <a href="${DEVELOPER_URL}" style="color:#9a9aa0;text-decoration:underline">${DEVELOPER_NAME}</a></div></body>`)
    : `${html}<div style="margin-top:12px;font-size:12px;color:#9a9aa0">Developed by: <a href="${DEVELOPER_URL}" style="color:#9a9aa0;text-decoration:underline">${DEVELOPER_NAME}</a></div>`);
const developerLineText = `Developed by: ${DEVELOPER_NAME} (${DEVELOPER_URL})`;

// Create reusable transporter
const createTransporter = () => {
  // Check if email credentials are configured
  const emailUser = process.env.EMAIL_USER;
  const emailPass = process.env.EMAIL_PASSWORD;
  const emailService = process.env.EMAIL_SERVICE || 'gmail';

  if (!emailUser || !emailPass) {
    console.warn('⚠️ Email credentials not configured. Set EMAIL_USER and EMAIL_PASSWORD in .env file');
    return null;
  }

  return nodemailer.createTransport({
    service: emailService, // 'gmail', 'outlook', 'yahoo', etc.
    auth: {
      user: emailUser,
      pass: emailPass
    }
  });
};

/**
 * Send approval email to staff member
 * @param {Object} options - Email options
 * @param {string} options.email - Recipient email
 * @param {string} options.fullName - Recipient full name
 * @param {string} options.setupLink - One-time link for choosing a password (never send passwords by email)
 * @param {string} options.hotelName - Hotel name (optional)
 * @returns {Promise<Object>} - Result with success status
 */
const sendApprovalEmail = async ({ email, fullName, setupLink, hotelName = 'Yeguaa Hotel Management System' }) => {
  try {
    const transporter = createTransporter();
    
    if (!transporter) {
      console.log('📧 Email service not configured, skipping email send');
      return {
        success: false,
        error: 'Email service not configured',
        skipped: true
      };
    }

    // Email HTML template
    const emailHtml = `
      <!DOCTYPE html>
      <html>
        <head>
          <meta charset="utf-8">
          <style>
            body {
              font-family: 'Segoe UI', Tahoma, Geneva, Verdana, sans-serif;
              line-height: 1.6;
              color: #333;
              max-width: 600px;
              margin: 0 auto;
              padding: 20px;
              background-color: #f5f5f5;
            }
            .container {
              background: white;
              border-radius: 10px;
              overflow: hidden;
              box-shadow: 0 2px 4px rgba(0,0,0,0.1);
            }
            .header {
              background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
              color: white;
              padding: 30px;
              text-align: center;
            }
            .header h1 {
              margin: 0;
              font-size: 24px;
            }
            .content {
              padding: 30px;
            }
            .credentials-box {
              background: #f8f9fa;
              border: 2px solid #667eea;
              border-radius: 8px;
              padding: 20px;
              margin: 20px 0;
            }
            .credential-item {
              margin: 15px 0;
              padding: 12px;
              background: white;
              border-radius: 5px;
              border-left: 4px solid #667eea;
            }
            .credential-label {
              font-weight: bold;
              color: #667eea;
              display: block;
              margin-bottom: 5px;
              font-size: 12px;
              text-transform: uppercase;
            }
            .credential-value {
              font-family: 'Courier New', monospace;
              font-size: 16px;
              color: #1C1C1E;
              word-break: break-all;
            }
            .button {
              display: inline-block;
              background: #667eea;
              color: white;
              padding: 14px 35px;
              text-decoration: none;
              border-radius: 5px;
              margin: 20px 0;
              font-weight: bold;
            }
            .warning {
              background: #fff3cd;
              border-left: 4px solid #ffc107;
              padding: 15px;
              margin: 20px 0;
              border-radius: 5px;
            }
            .warning strong {
              color: #856404;
            }
            .warning ul {
              margin: 10px 0 0 0;
              padding-left: 20px;
            }
            .footer {
              background: #1C1C1E;
              color: #9ca3af;
              padding: 20px;
              text-align: center;
              font-size: 12px;
            }
            .footer p {
              margin: 5px 0;
            }
          </style>
        </head>
        <body>
          <div class="container">
            <div class="header">
              <h1>🎉 Access Request Approved!</h1>
            </div>
            
            <div class="content">
              <p>Dear <strong>${fullName}</strong>,</p>
              
              <p>Great news! Your access request to <strong>${hotelName}</strong> has been approved by the administrator.</p>
              
              <p>Use the button below to choose your password and sign in. The link is single-use and expires, so open it soon.</p>
              
              <div class="credentials-box">
                <div class="credential-item">
                  <span class="credential-label">📧 Your login email</span>
                  <span class="credential-value">${email}</span>
                </div>
              </div>

              <div class="warning">
                <strong>⚠️ Important Security Notice:</strong>
                <ul>
                  <li>Choose a strong password you do not use anywhere else</li>
                  <li>Never share your password or this link with anyone</li>
                  <li>Delete this email once you have signed in</li>
                  <li>Contact your administrator if you notice any suspicious activity</li>
                </ul>
              </div>
              
              <div style="text-align: center;">
                <a href="${setupLink}" class="button">
                  Set your password →
                </a>
              </div>
              
              <p style="margin-top: 30px;">If you have any questions or need assistance, please contact your system administrator.</p>
              
              <p style="margin-top: 20px;">
                Best regards,<br>
                <strong>${hotelName} Administration Team</strong>
              </p>
            </div>
            
            <div class="footer">
              <p><strong>This is an automated email. Please do not reply to this message.</strong></p>
              <p>&copy; ${new Date().getFullYear()} ${hotelName}. All rights reserved.</p>
              <p>Developed by: <a href="${DEVELOPER_URL}" style="color:inherit;text-decoration:underline">${DEVELOPER_NAME}</a></p>
            </div>
          </div>
        </body>
      </html>
    `;

    // Plain text version for email clients that don't support HTML
    const emailText = `
Dear ${fullName},

Great news! Your access request to ${hotelName} has been approved.

Your login email: ${email}

Choose your password using this single-use link:
${setupLink}

IMPORTANT SECURITY NOTICE:
- Choose a strong password you do not use anywhere else
- Never share your password or this link with anyone
- Delete this email once you have signed in

If you have any questions, please contact your system administrator.

Best regards,
${hotelName} Administration Team

---
This is an automated email. Please do not reply to this message.
© ${new Date().getFullYear()} ${hotelName}. All rights reserved.
${developerLineText}
    `;

    // Send email
    const info = await transporter.sendMail({
      from: `"${hotelName}" <${process.env.EMAIL_USER}>`,
      to: email,
      subject: `✅ Access Approved - ${hotelName}`,
      text: emailText,
      html: emailHtml
    });

    console.log('✅ Email sent successfully:', info.messageId);

    return {
      success: true,
      messageId: info.messageId,
      recipient: email
    };

  } catch (error) {
    console.error('❌ Error sending email:', error);
    return {
      success: false,
      error: error.message
    };
  }
};

/**
 * Test email configuration
 * @returns {Promise<boolean>} - True if configured correctly
 */
const testEmailConfig = async () => {
  try {
    const transporter = createTransporter();
    
    if (!transporter) {
      return false;
    }

    await transporter.verify();
    console.log('✅ Email service is ready to send emails');
    return true;
  } catch (error) {
    console.error('❌ Email service configuration error:', error.message);
    return false;
  }
};

/** Plain alert email (red-flag digest). Returns { success, skipped?, error? } and never throws. */
const sendAlertEmail = async ({ to, subject, text, html }) => {
  try {
    const transporter = createTransporter();
    if (!transporter) return { success: false, skipped: true, error: 'Email service not configured' };
    const info = await transporter.sendMail({
      from: `"Yeguaa Hotel Management System" <${process.env.EMAIL_USER}>`,
      to, subject,
      text: String(text || '').includes(DEVELOPER_URL) ? text : `${text || ''}\n\n${developerLineText}`,
      ...(html ? { html: withDeveloperCredit(html) } : {}),
    });
    return { success: true, messageId: info.messageId };
  } catch (error) {
    return { success: false, error: error.message };
  }
};

/** Owner and directors who receive board reports: REPORT_RECIPIENTS (comma separated emails). */
const reportRecipientsFromEnv = () => String(process.env.REPORT_RECIPIENTS || '')
  .split(/[,;\s]+/).map((e) => e.trim()).filter((e) => /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(e));

/** Email a report (PDF attached) to one or more recipients. Never throws. */
const sendReportEmail = async ({ to, reportName, filename, pdfBase64, note, sentBy }) => {
  try {
    const transporter = createTransporter();
    if (!transporter) return { success: false, skipped: true, error: 'Email service not configured' };
    const hotel = process.env.HOTEL_NAME || 'Yeguaa Hotel';
    const name = reportName || 'Report';
    const text = `${hotel} - ${name}\n\n${note ? note + '\n\n' : ''}The report is attached as a PDF.${sentBy ? `\n\nShared by ${sentBy}.` : ''}\n\n${developerLineText}`;
    const html = `<!DOCTYPE html><html><body style="margin:0;padding:24px;background:#f5f5f7;font-family:-apple-system,'Segoe UI',Arial,sans-serif;color:#1c1c1e">
<div style="max-width:560px;margin:0 auto;background:#fff;border-radius:14px;overflow:hidden">
<div style="background:#FA243C;color:#fff;padding:28px 30px"><div style="font-size:13px;letter-spacing:.08em;text-transform:uppercase;opacity:.85">${esc(hotel)}</div><h1 style="margin:6px 0 0;font-size:24px">${esc(name)}</h1></div>
<div style="padding:28px 30px"><p style="margin:0 0 14px">Please find the report attached as a PDF.</p>${note ? `<p style="margin:0 0 14px;white-space:pre-wrap">${esc(note)}</p>` : ''}${sentBy ? `<p style="margin:0;color:#6b6b70">Shared by ${esc(sentBy)}</p>` : ''}</div>
<div style="background:#1c1c1e;color:#9a9aa0;padding:16px 30px;font-size:12px">&copy; ${new Date().getFullYear()} ${esc(hotel)} &middot; Confidential${developerLineHtml}</div></div></body></html>`;
    const info = await transporter.sendMail({
      from: `"Yeguaa Hotel Management System" <${process.env.EMAIL_USER}>`,
      to, subject: `${hotel} report: ${name}`, text, html,
      attachments: pdfBase64 ? [{ filename: filename || 'report.pdf', content: Buffer.from(pdfBase64, 'base64'), contentType: 'application/pdf' }] : [],
    });
    return { success: true, messageId: info.messageId };
  } catch (error) {
    return { success: false, error: error.message };
  }
};

const esc = (v) => String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const fmtDay = (d) => {
  const t = new Date(d);
  return Number.isNaN(t.getTime()) ? String(d || '') : t.toLocaleDateString('en-GB', { weekday: 'short', day: 'numeric', month: 'short', year: 'numeric' });
};

const KINDS = {
  reservation: { subject: (h) => `Reservation confirmed - ${h}`, title: 'Your reservation is confirmed', intro: (h) => `Thank you for choosing ${h}. Here are your booking details.`, text: 'Your reservation is confirmed.' },
  checked_in: { subject: (h) => `Welcome to ${h}`, title: 'Welcome - you are checked in', intro: (h) => `Welcome to ${h}. We hope you enjoy your stay. Here are your stay details.`, text: 'You are checked in.' },
  checked_out: { subject: (h) => `Thank you for staying with ${h}`, title: 'Thank you for your stay', intro: (h) => `Thank you for staying at ${h}. We hope to welcome you again. Here is a summary of your stay.`, text: 'You have checked out.' },
};

/** Guest email for a booking, check-in or check-out (kind). Returns { success, skipped?, error? } and never throws. */
const sendReservationConfirmation = async ({ kind = 'reservation', email, guestName, roomNumber, roomType, checkInDate, checkOutDate, adults, children, roomPrice, nights, reference, totalCharges, balance }) => {
  try {
    const mail = KINDS[kind];
    if (!mail) return { success: false, error: 'Unknown email type' };
    const transporter = createTransporter();
    if (!transporter) return { success: false, skipped: true, error: 'Email service not configured' };

    const hotel = process.env.HOTEL_NAME || 'Yeguaa Hotel';
    const checkout = process.env.CHECKOUT_TIME || '10:30 AM';
    const money = (n) => `GH₵${Number(n).toLocaleString('en-GB', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
    const total = Number(roomPrice) > 0 && Number(nights) > 0 ? Number(roomPrice) * Number(nights) : null;
    const outRow = kind === 'checked_out' ? fmtDay(checkOutDate) : `${fmtDay(checkOutDate)} (by ${checkout})`;
    const rows = [
      ['Reference', reference],
      ['Room', [roomNumber && `Room ${roomNumber}`, roomType].filter(Boolean).join(' · ')],
      ['Check-in', fmtDay(checkInDate)],
      ['Check-out', outRow],
      ['Nights', nights],
      ...(kind === 'checked_out' ? [
        ['Total charges', totalCharges != null && totalCharges !== '' ? money(totalCharges) : ''],
        ['Balance due', Number(balance) > 0 ? money(balance) : ''],
      ] : [
        ['Guests', `${adults || 1} adult${Number(adults || 1) !== 1 ? 's' : ''}${Number(children) ? `, ${children} child${Number(children) !== 1 ? 'ren' : ''}` : ''}`],
        ['Rate', Number(roomPrice) > 0 ? `${money(roomPrice)} per night` : ''],
        ['Estimated total', total ? money(total) : ''],
      ]),
    ].filter(([, v]) => v !== '' && v != null && v !== undefined);
    const footer = {
      reservation: 'Need to change or cancel? Reply to your hotel contact or call the front desk with your reference.',
      checked_in: 'Need anything during your stay? Contact the front desk.',
      checked_out: 'Questions about your bill? Contact the front desk with your reference.',
    }[kind];

    const html = `<!DOCTYPE html><html><body style="margin:0;padding:24px;background:#f5f5f7;font-family:-apple-system,'Segoe UI',Arial,sans-serif;color:#1c1c1e">
<div style="max-width:560px;margin:0 auto;background:#fff;border-radius:14px;overflow:hidden">
<div style="background:#FA243C;color:#fff;padding:28px 30px"><div style="font-size:13px;letter-spacing:.08em;text-transform:uppercase;opacity:.85">${esc(hotel)}</div><h1 style="margin:6px 0 0;font-size:24px">${esc(mail.title)}</h1></div>
<div style="padding:28px 30px"><p style="margin:0 0 18px">Dear ${esc(guestName)},</p>
<p style="margin:0 0 20px">${esc(mail.intro(hotel))}</p>
<table style="width:100%;border-collapse:collapse">${rows.map(([k, v]) => `<tr><td style="padding:10px 0;border-bottom:1px solid #eee;color:#6b6b70;width:38%">${esc(k)}</td><td style="padding:10px 0;border-bottom:1px solid #eee;font-weight:600">${esc(v)}</td></tr>`).join('')}</table>
<p style="margin:22px 0 0;color:#6b6b70;font-size:14px">${esc(footer)}</p></div>
<div style="background:#1c1c1e;color:#9a9aa0;padding:16px 30px;font-size:12px">&copy; ${new Date().getFullYear()} ${esc(hotel)}${developerLineHtml}</div></div></body></html>`;
    const text = `Dear ${guestName},\n\n${mail.text} (${hotel})\n\n${rows.map(([k, v]) => `${k}: ${v}`).join('\n')}\n\n${footer}\n\n${hotel}\n${developerLineText}`;

    const info = await transporter.sendMail({
      from: `"${hotel}" <${process.env.EMAIL_USER}>`,
      to: email,
      subject: mail.subject(hotel),
      text, html,
    });
    return { success: true, messageId: info.messageId };
  } catch (error) {
    return { success: false, error: error.message };
  }
};

// A short, safe hint for staff about why a notification email failed (never includes passwords).
const emailFailureHint = (message) => {
  const m = String(message || '');
  if (/not configured|credentials/i.test(m)) return 'Email is not set up: add EMAIL_USER and EMAIL_PASSWORD on the server.';
  if (/invalid login|username and password not accepted|535|authentication/i.test(m)) return 'The email account rejected the login. For Gmail use an App Password, not the normal password.';
  if (/ENOTFOUND|ECONN|ETIMEDOUT|timeout/i.test(m)) return 'The email server could not be reached. Try again shortly.';
  return 'The email service refused the message. Check the server log for details.';
};

const sendStayNotifications = async (details, sendGuest = sendReservationConfirmation, sendHotel = sendAlertEmail) => {
  const kind = details.kind || 'reservation';
  const guestEmail = String(details.email || '').trim();
  const hotelEmail = String(process.env.HOTEL_NOTIFICATION_EMAIL || process.env.EMAIL_USER || '').trim();
  const guest = guestEmail ? await sendGuest(details) : { success: true, skipped: true };
  let hotel = { success: true, skipped: true };
  if (kind === 'reservation' || kind === 'checked_in') {
    if (!hotelEmail) hotel = { success: false, skipped: true, error: 'Hotel notification email is not configured' };
    else {
      const label = kind === 'reservation' ? 'New reservation' : 'Guest checked in';
      const text = [label, '', `Guest: ${details.guestName}`, `Room: ${details.roomNumber || 'Not assigned'}`,
        `Check-in: ${fmtDay(details.checkInDate)}`, `Check-out: ${fmtDay(details.checkOutDate)}`,
        `Reference: ${details.reference || 'Not provided'}`, `Guest email: ${guestEmail || 'Not provided'}`, '', developerLineText].join('\n');
      const hotelName = process.env.HOTEL_NAME || 'Yeguaa Hotel';
      const rows = [
        ['Guest', details.guestName], ['Room', details.roomNumber || 'Not assigned'],
        ['Check-in', fmtDay(details.checkInDate)], ['Check-out', fmtDay(details.checkOutDate)],
        ['Reference', details.reference || 'Not provided'], ['Guest email', guestEmail || 'Not provided'],
      ];
      const html = `<!DOCTYPE html><html><body style="margin:0;padding:24px;background:#f5f5f7;font-family:-apple-system,'Segoe UI',Arial,sans-serif;color:#1c1c1e">
<div style="max-width:560px;margin:0 auto;background:#fff;border-radius:14px;overflow:hidden">
<div style="background:#FA243C;color:#fff;padding:28px 30px"><div style="font-size:13px;letter-spacing:.08em;text-transform:uppercase;opacity:.85">${esc(hotelName)}</div><h1 style="margin:6px 0 0;font-size:24px">${esc(label)}</h1></div>
<div style="padding:28px 30px"><p style="margin:0 0 20px">${kind === 'checked_in' ? 'A guest has checked in. Here are the stay details.' : 'A new reservation has been made. Here are the booking details.'}</p>
<table style="width:100%;border-collapse:collapse">${rows.map(([key, value]) => `<tr><td style="padding:10px 0;border-bottom:1px solid #eee;color:#6b6b70;width:38%">${esc(key)}</td><td style="padding:10px 0;border-bottom:1px solid #eee;font-weight:600">${esc(value)}</td></tr>`).join('')}</table></div>
<div style="background:#1c1c1e;color:#9a9aa0;padding:16px 30px;font-size:12px">&copy; ${new Date().getFullYear()} ${esc(hotelName)}${developerLineHtml}</div></div></body></html>`;
      hotel = await sendHotel({ to: hotelEmail, subject: `${label} - ${hotelName}`, text, html });
    }
  }
  return { guest, hotel };
};

module.exports = {
  emailFailureHint,
  sendApprovalEmail,
  sendAlertEmail,
  sendReportEmail,
  reportRecipientsFromEnv,
  sendReservationConfirmation,
  sendStayNotifications,
  testEmailConfig
};
