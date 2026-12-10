import crypto from 'crypto';
import { SupabaseClient } from '@supabase/supabase-js';
import { supabaseAdmin } from '../config/supabase';
import { EmailService } from './email.service';

const TOKEN_EXPIRY_HOURS = 24;
const TOKEN_PATTERN = /^[A-Za-z0-9_-]{43}$/;
export const GENERIC_RESEND_MESSAGE = 'If an eligible account exists, an activation link will be sent to that email address.';

interface VerificationDependencies {
  getAdminClient: () => SupabaseClient | null;
  sendActivationEmail: typeof EmailService.sendCustomerActivationEmail;
}

const defaultDependencies: VerificationDependencies = {
  getAdminClient: () => supabaseAdmin,
  sendActivationEmail: (email, token, name) =>
    EmailService.sendCustomerActivationEmail(email, token, name),
};

export class MobileVerificationError extends Error {
  constructor(
    public readonly statusCode: number,
    public readonly code: string,
    message: string
  ) {
    super(message);
    this.name = 'MobileVerificationError';
  }
}

interface IssueResult {
  result: string;
  recipient_email: string | null;
  display_name: string | null;
}

export class MobileCustomerVerificationService {
  constructor(private readonly dependencies: VerificationDependencies = defaultDependencies) {}

  private getAdminClient() {
    const client = this.dependencies.getAdminClient();
    if (!client) {
      throw new MobileVerificationError(
        503,
        'VERIFICATION_UNAVAILABLE',
        'Customer verification is temporarily unavailable.'
      );
    }
    return client;
  }

  public async resend(email: string): Promise<{ rateLimited: boolean }> {
    const normalizedEmail = email.trim().toLowerCase();
    const token = crypto.randomBytes(32).toString('base64url');
    const tokenHash = crypto.createHash('sha256').update(token).digest('hex');
    const emailKeyHash = crypto.createHash('sha256').update(normalizedEmail).digest('hex');
    const expiresAt = new Date(Date.now() + TOKEN_EXPIRY_HOURS * 60 * 60 * 1000).toISOString();
    const client = this.getAdminClient();

    const { data, error } = await client.rpc('mobile_customer_issue_verification', {
      p_email: normalizedEmail,
      p_email_key_hash: emailKeyHash,
      p_token_hash: tokenHash,
      p_expires_at: expiresAt,
    });

    if (error) {
      throw new MobileVerificationError(
        503,
        'VERIFICATION_UNAVAILABLE',
        'Customer verification is temporarily unavailable.'
      );
    }

    const result = Array.isArray(data) ? (data[0] as IssueResult | undefined) : (data as IssueResult | null);
    if (result?.result === 'rate_limited') {
      return { rateLimited: true };
    }
    if (result?.result !== 'issued' || !result.recipient_email) {
      return { rateLimited: false };
    }

    try {
      await this.dependencies.sendActivationEmail(
        result.recipient_email,
        token,
        result.display_name || 'CarCare customer'
      );
    } catch {
      console.error('[MobileCustomerVerification] Customer activation email delivery failed.');
      const { error: invalidateError } = await client.rpc('mobile_customer_invalidate_verification', {
        p_token_hash: tokenHash,
      });
      if (invalidateError) {
        console.error('[MobileCustomerVerification] Failed to invalidate an undelivered activation token.');
        throw new MobileVerificationError(
          503,
          'VERIFICATION_UNAVAILABLE',
          'Customer verification is temporarily unavailable.'
        );
      }
      throw new MobileVerificationError(
        503,
        'EMAIL_DELIVERY_FAILED',
        'The activation email could not be sent. Please try again later.'
      );
    }

    return { rateLimited: false };
  }

  public async activate(token: string): Promise<void> {
    if (!TOKEN_PATTERN.test(token)) {
      throw new MobileVerificationError(400, 'INVALID_TOKEN', 'The activation link is invalid.');
    }

    const client = this.getAdminClient();
    const tokenHash = crypto.createHash('sha256').update(token).digest('hex');
    const { data, error } = await client.rpc('mobile_customer_consume_verification', {
      p_token_hash: tokenHash,
    });

    if (error) {
      throw new MobileVerificationError(
        503,
        'VERIFICATION_UNAVAILABLE',
        'Customer verification is temporarily unavailable.'
      );
    }

    const result = Array.isArray(data) ? data[0]?.result : data?.result;
    switch (result) {
      case 'success':
        return;
      case 'expired':
        throw new MobileVerificationError(410, 'TOKEN_EXPIRED', 'This activation link has expired.');
      case 'already_used':
        throw new MobileVerificationError(409, 'TOKEN_ALREADY_USED', 'This activation link has already been used.');
      case 'account_inactive':
        throw new MobileVerificationError(403, 'ACCOUNT_NOT_ELIGIBLE', 'This account cannot be activated.');
      default:
        throw new MobileVerificationError(400, 'INVALID_TOKEN', 'The activation link is invalid.');
    }
  }

}

export const mobileCustomerVerificationService = new MobileCustomerVerificationService();
