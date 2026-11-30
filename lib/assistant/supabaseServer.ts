import { createClient, type SupabaseClient } from '@supabase/supabase-js';

function supabaseUrl(): string {
  // Isolate Next must not depend on the optional :54332 facade. Phone auth/REST
  // already go through LAN 3081 /__sb → GoTrue :54341 / PostgREST :54331.
  if (process.env.LAN_OPS_E2E_WEB === '1') {
    return (process.env.SUPABASE_URL || process.env.LAN_OPS_E2E_SB_URL || 'http://127.0.0.1:54352').replace(/\/$/, '');
  }
  if (process.env.LAN_OPS_ISOLATE === '1') {
    const proxyPort = process.env.LAN_PROXY_PORT || '3081';
    const viaProxy = `http://127.0.0.1:${proxyPort}/__sb`;
    return (process.env.SUPABASE_URL || viaProxy).replace(/\/$/, '');
  }
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL || process.env.SUPABASE_URL;
  if (!url) throw new Error('missing_supabase_url');
  return url;
}

export function createUserClient(accessToken: string): SupabaseClient {
  const anon = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!anon) throw new Error('missing_supabase_anon');
  return createClient(supabaseUrl(), anon, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: `Bearer ${accessToken}` } },
  });
}

export function createServiceClient(): SupabaseClient {
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!key) throw new Error('missing_service_role');
  return createClient(supabaseUrl(), key, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

export function readBearerToken(req: Request): string | null {
  const header = req.headers.get('authorization') || req.headers.get('Authorization');
  if (!header) return null;
  const match = /^Bearer\s+(.+)$/i.exec(header.trim());
  return match?.[1]?.trim() || null;
}
