import nodemailer, { Transporter } from 'nodemailer';
import { config } from '../config/env';

export class EmailService {
  private static transporter: Transporter | null = null;

  private static getTransporter(): Transporter | null {
    // Only configure transporter if real credentials exist (not placeholder test-user)
    if (!config.smtp.user || config.smtp.user === 'test-user' || !config.smtp.pass || config.smtp.pass === 'test-pass') {
      return null;
    }

    if (!this.transporter) {
      const isGmail = config.smtp.host.includes('gmail.com');

      if (isGmail) {
        this.transporter = nodemailer.createTransport({
          service: 'gmail',
          auth: {
            user: config.smtp.user,
            pass: config.smtp.pass,
          },
        });
      } else {
        this.transporter = nodemailer.createTransport({
          host: config.smtp.host,
          port: config.smtp.port,
          secure: config.smtp.port === 465,
          auth: {
            user: config.smtp.user,
            pass: config.smtp.pass,
          },
        });
      }
    }

    return this.transporter;
  }

  /**
   * Sends the workshop admin registration email verification link.
   * Generates a styled HTML email pointing to frontend /verify-email?token=...
   */
  public static async sendVerificationEmail(email: string, token: string, name: string): Promise<boolean> {
    const verificationUrl = `${config.frontendUrl}/verify-email?token=${token}`;
    const transporter = this.getTransporter();

    // If real SMTP is not configured, fallback to console log
    if (!transporter) {
      console.log('----------------------------------------------------');
      console.log(`📧 [EMAIL GATEWAY SIMULATOR - NO SMTP CREDENTIALS SET]`);
      console.log(`To: ${email}`);
      console.log(`Subject: Verify Your CarCare Workshop Account`);
      console.log(`Dear ${name},`);
      console.log(`Please click the link below to verify your account (valid for 24 hours):`);
      console.log(`👉 ${verificationUrl}`);
      console.log('----------------------------------------------------');
      return true;
    }

    const htmlContent = `
      <div style="font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif; max-width: 600px; margin: 0 auto; background-color: #0b132b; color: #ffffff; border-radius: 12px; overflow: hidden; border: 1px solid #1c2541;">
        <div style="background-color: #1c2541; padding: 24px; text-align: center; border-bottom: 2px solid #3a86ff;">
          <h1 style="margin: 0; color: #3a86ff; font-size: 26px; font-weight: 700; letter-spacing: -0.5px;">CarCare Workshop Portal</h1>
          <p style="margin: 6px 0 0; color: #94a3b8; font-size: 14px;">Automotive Management & Telemetry Intelligence</p>
        </div>
        
        <div style="padding: 32px 28px;">
          <h2 style="color: #ffffff; font-size: 20px; margin-top: 0;">Welcome aboard, ${name}! 👋</h2>
          <p style="color: #cbd5e1; font-size: 15px; line-height: 1.6;">
            Thank you for registering your workshop with CarCare. To activate your workshop management access and start managing appointments, staff, and telemetry diagnostics, please verify your email address.
          </p>

          <div style="text-align: center; margin: 32px 0;">
            <a href="${verificationUrl}" style="background-color: #2563eb; color: #ffffff; text-decoration: none; padding: 14px 32px; border-radius: 8px; font-weight: 600; font-size: 16px; display: inline-block; box-shadow: 0 4px 14px rgba(37, 99, 235, 0.4);">
              Verify Email Address
            </a>
          </div>

          <p style="color: #94a3b8; font-size: 13px; line-height: 1.5;">
            If the button above does not work, copy and paste this link into your web browser:<br/>
            <a href="${verificationUrl}" style="color: #60a5fa; word-break: break-all;">${verificationUrl}</a>
          </p>

          <div style="margin-top: 24px; padding: 12px 16px; background-color: rgba(239, 68, 68, 0.1); border-left: 4px solid #ef4444; border-radius: 4px;">
            <p style="margin: 0; color: #fca5a5; font-size: 13px;">
              ⏱️ <strong>Note:</strong> This verification link will expire in 24 hours. If you did not create this account, you can safely ignore this email.
            </p>
          </div>
        </div>

        <div style="background-color: #0d1b2a; padding: 16px; text-align: center; border-top: 1px solid #1c2541;">
          <p style="margin: 0; color: #64748b; font-size: 12px;">
            &copy; ${new Date().getFullYear()} CarCare Workshop Platform. All rights reserved.
          </p>
        </div>
      </div>
    `;

    try {
      const info = await transporter.sendMail({
        from: config.smtp.from,
        to: email,
        subject: 'Verify Your CarCare Workshop Account',
        text: `Hello ${name},\n\nPlease verify your email by clicking the link:\n${verificationUrl}\n\nThis link expires in 24 hours.`,
        html: htmlContent,
      });

      console.log(`📨 Real verification email sent successfully to ${email} (Message ID: ${info.messageId})`);
      return true;
    } catch (error) {
      console.error(`❌ Failed to send verification email via SMTP to ${email}:`, error);
      // Fallback log to console so admin is never locked out even if SMTP network error occurs
      console.log(`👉 Fallback verification link: ${verificationUrl}`);
      return false;
    }
  }

  public static async sendCustomerActivationEmail(email: string, token: string, name: string): Promise<void> {
    const frontendUrl = new URL(config.frontendUrl);
    const isLocalDevelopment =
      config.env === 'development' &&
      ['localhost', '127.0.0.1'].includes(frontendUrl.hostname);
    if (frontendUrl.protocol !== 'https:' && !isLocalDevelopment) {
      throw new Error('Customer activation links require an HTTPS frontend URL.');
    }

    const verificationUrl = `${frontendUrl.origin}/verify-customer-email#token=${encodeURIComponent(token)}`;
    const transporter = this.getTransporter();
    if (!transporter) {
      throw new Error('Customer verification email delivery is not configured.');
    }

    const safeName = name.replace(/[&<>"']/g, (character) => {
      const entities: Record<string, string> = {
        '&': '&amp;',
        '<': '&lt;',
        '>': '&gt;',
        '"': '&quot;',
        "'": '&#39;',
      };
      return entities[character];
    });

    await transporter.sendMail({
      from: config.smtp.from,
      to: email,
      subject: 'Activate your CarCare customer account',
      text: `Hello ${name},\n\nActivate your CarCare customer account using this link:\n${verificationUrl}\n\nThis link expires in 24 hours. If you did not create this account, you can ignore this email.`,
      html: `
        <div style="font-family: Arial, sans-serif; max-width: 560px; margin: 0 auto; color: #172033;">
          <h1>Activate your CarCare account</h1>
          <p>Hello ${safeName},</p>
          <p>Confirm your email address to activate your CarCare customer account.</p>
          <p><a href="${verificationUrl}">Activate account</a></p>
          <p>If the button does not work, open this link in your browser:</p>
          <p><a href="${verificationUrl}">${verificationUrl}</a></p>
          <p>This link expires in 24 hours. If you did not create this account, you can ignore this email.</p>
        </div>
      `,
    });
  }
}
