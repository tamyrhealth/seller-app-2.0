import type { NextConfig } from "next";

/** Isolate Next :3003 must never inherit Production from .env.local. */
if (process.env.LAN_OPS_E2E_WEB === '1') {
  process.env.SUPABASE_URL = process.env.LAN_OPS_E2E_SB_URL || 'http://127.0.0.1:54352';
  process.env.NEXT_PUBLIC_SUPABASE_URL = process.env.LAN_OPS_E2E_SB_URL || 'http://127.0.0.1:54352';
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZS1kZW1vIiwicm9sZSI6ImFub24iLCJleHAiOjE5ODM4MTI5OTZ9.CRXP1A7WOeoJeXxjNni43kdQwgnWNReilDMblYTn_I0';
  process.env.SUPABASE_SERVICE_ROLE_KEY =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZS1kZW1vIiwicm9sZSI6InNlcnZpY2Vfcm9sZSIsImV4cCI6MTk4MzgxMjk5Nn0.EGIM96RAZx35lJzdJsyH-qQwv8Hdp7fsn3W0YpN81IU';
  delete process.env.NEXT_PUBLIC_OPENAI_API_KEY;
}
if (process.env.LAN_OPS_ISOLATE === '1' && process.env.LAN_OPS_E2E_WEB !== '1') {
  process.env.NEXT_PUBLIC_SUPABASE_URL = 'http://127.0.0.1:54332';
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZS1kZW1vIiwicm9sZSI6ImFub24iLCJleHAiOjE5ODM4MTI5OTZ9.CRXP1A7WOeoJeXxjNni43kdQwgnWNReilDMblYTn_I0';
  process.env.SUPABASE_SERVICE_ROLE_KEY =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZS1kZW1vIiwicm9sZSI6InNlcnZpY2Vfcm9sZSIsImV4cCI6MTk4MzgxMjk5Nn0.EGIM96RAZx35lJzdJsyH-qQwv8Hdp7fsn3W0YpN81IU';
  delete process.env.NEXT_PUBLIC_OPENAI_API_KEY;
  // Server-only. Prefer LAN_OPS_OPENAI_API_KEY from PowerShell so .env.local cannot leak a key.
  // If that is empty, keep a shell-provided OPENAI_API_KEY (Next already prefers process over files).
  // Never blank a live process key here.
  const sanitizeKey = (raw: string) => String(raw || '').replace(/[\u0000-\u001F\u007F]/g, '').trim();
  const lanOpsKey = sanitizeKey(process.env.LAN_OPS_OPENAI_API_KEY || '');
  if (lanOpsKey) process.env.OPENAI_API_KEY = lanOpsKey;
  else if (process.env.OPENAI_API_KEY) {
    process.env.OPENAI_API_KEY = sanitizeKey(process.env.OPENAI_API_KEY);
  }
  // Never assign OPENAI_API_KEY = '' here.
}

const nextConfig: NextConfig = {
  distDir: process.env.NEXT_DIST_DIR || '.next',
  allowedDevOrigins: Array.from(
    new Set(
      ['127.0.0.1', 'localhost', '192.168.10.2', '172.20.10.3', process.env.LAN_IP].filter(Boolean) as string[]
    )
  ),
};

export default nextConfig;
