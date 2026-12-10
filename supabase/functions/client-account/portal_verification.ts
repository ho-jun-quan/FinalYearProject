import { BackendFailure } from './handler.ts';

/** Public portal resend transport. Never forwards Supabase or caller credentials. */
export class PortalVerificationSender {
  private readonly apiBase: string | undefined;
  private readonly send: typeof fetch;

  constructor(apiBase?: string, send: typeof fetch = fetch) {
    this.apiBase = apiBase;
    this.send = send;
  }

  private endpoint(): URL {
    try {
      const base = new URL(this.apiBase ?? '');
      if (base.protocol !== 'https:' || base.username || base.password ||
          base.search || base.hash || !/^\/api\/?$/.test(base.pathname)) {
        throw new Error();
      }
      return new URL('/api/mobile/customer-verification/resend', base);
    } catch {
      throw new BackendFailure('VERIFICATION_UNAVAILABLE', 503);
    }
  }

  assertConfigured(): void { this.endpoint(); }

  async resend(email: string): Promise<void> {
    const endpoint = this.endpoint();

    try {
      const result = await this.send(new Request(endpoint, {
        method: 'POST',
        redirect: 'error',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ email }),
        signal: AbortSignal.timeout(10_000),
      }));
      if (result.status === 429) {
        await result.body?.cancel();
        throw new BackendFailure('RESEND_RATE_LIMITED', 429);
      }
      // Parse only a bounded response and whitelist codes; never expose text.
      const reader = result.body?.getReader();
      let length = 0; const chunks: Uint8Array[] = [];
      if (reader) {
        try {
          while (true) {
            const {done, value} = await reader.read();
            if (done) break;
            length += value.byteLength;
            if (length > 16_384) throw new Error();
            chunks.push(value);
          }
        } finally { await reader.cancel(); }
      }
      const bytes = new Uint8Array(length);let offset=0;
      for(const chunk of chunks){bytes.set(chunk,offset);offset+=chunk.byteLength;}
      const data = JSON.parse(new TextDecoder().decode(bytes));
      if (result.status === 202 && data?.success === true) return;
      if (result.status === 503 && data?.code === 'EMAIL_DELIVERY_FAILED') {
        throw new BackendFailure('EMAIL_DELIVERY_FAILED',503);
      }
    } catch (error) {
      if (error instanceof BackendFailure) throw error;
    }
    throw new BackendFailure('VERIFICATION_UNAVAILABLE', 503);
  }
}
