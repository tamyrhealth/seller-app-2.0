import https from 'node:https';
import { URL } from 'node:url';

async function bodyToBuffer(body: BodyInit | null | undefined): Promise<Buffer | undefined> {
  if (body == null) return undefined;
  if (typeof body === 'string') return Buffer.from(body);
  if (Buffer.isBuffer(body)) return body;
  if (body instanceof Uint8Array) return Buffer.from(body);
  if (body instanceof ArrayBuffer) return Buffer.from(body);
  if (typeof Blob !== 'undefined' && body instanceof Blob) {
    return Buffer.from(await body.arrayBuffer());
  }
  if (typeof body === 'object' && 'getReader' in body) {
    const reader = (body as ReadableStream<Uint8Array>).getReader();
    const chunks: Buffer[] = [];
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      if (value) chunks.push(Buffer.from(value));
    }
    return Buffer.concat(chunks);
  }
  return Buffer.from(String(body));
}

/** Bypass Next.js patched fetch; force IPv4 to api.openai.com. */
export async function openaiNodeFetch(input: RequestInfo | URL, init?: RequestInit): Promise<Response> {
  const rawUrl =
    typeof input === 'string'
      ? input
      : input instanceof URL
        ? input.toString()
        : input.url;
  const url = new URL(rawUrl);
  const method = (init?.method || 'GET').toUpperCase();
  const headers: Record<string, string> = {};
  new Headers(init?.headers).forEach((value, key) => {
    if (key.toLowerCase() === 'content-length') return;
    headers[key] = value;
  });
  const payload = await bodyToBuffer(init?.body ?? null);
  if (payload) headers['content-length'] = String(payload.length);

  return new Promise((resolve, reject) => {
    const req = https.request(
      {
        protocol: 'https:',
        hostname: url.hostname,
        port: url.port || 443,
        path: `${url.pathname}${url.search}`,
        method,
        headers,
        family: 4,
      },
      (res) => {
        const chunks: Buffer[] = [];
        res.on('data', (chunk) => chunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk)));
        res.on('end', () => {
          const buf = Buffer.concat(chunks);
          const outHeaders = new Headers();
          for (const [key, value] of Object.entries(res.headers)) {
            if (value == null) continue;
            outHeaders.set(key, Array.isArray(value) ? value.join(', ') : value);
          }
          resolve(
            new Response(buf, {
              status: res.statusCode || 502,
              statusText: res.statusMessage || '',
              headers: outHeaders,
            })
          );
        });
      }
    );
    const abort = () => {
      req.destroy();
      reject(new Error('timed out'));
    };
    if (init?.signal) {
      if (init.signal.aborted) {
        abort();
        return;
      }
      init.signal.addEventListener('abort', abort, { once: true });
    }
    req.on('error', (err) => reject(err));
    if (payload) req.write(payload);
    req.end();
  });
}
