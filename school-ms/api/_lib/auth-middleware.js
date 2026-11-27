import crypto from 'node:crypto';
import { createClient } from '@supabase/supabase-js';

// =============================================================================
// Security Constants & Timeouts
// =============================================================================
export const ACCESS_TTL_SECONDS = 15 * 60; // 15-minute access token lifetime
export const ABSOLUTE_TIMEOUT_MS = 8 * 60 * 60 * 1000; // 8-hour absolute session ceiling
export const ADMIN_IDLE_TIMEOUT_MS = 30 * 60 * 1000; // 30-minute idle timeout for admin roles
export const REAUTH_TTL_MS = 5 * 60 * 1000; // 5-minute single-use re-auth token window

export const LOGIN_MAX_FAILURES = 5; // Lock account after 5 consecutive failed attempts
export const LOGIN_LOCK_DURATION_MS = 15 * 60 * 1000; // 15-minute account lockout
export const IP_RATE_LIMIT_MAX = 20; // Max login attempts per IP in 15 minutes
export const IP_RATE_LIMIT_WINDOW_MS = 15 * 60 * 1000;

export const COOKIE_ACCESS = 'sms_access';
export const COOKIE_REFRESH = 'sms_refresh';
export const COOKIE_CSRF = 'sms_csrf';

export function getSupabaseEnv() {
  const url =
    process.env.VITE_SUPABASE_URL ||
    process.env.SUPABASE_URL ||
    process.env.NEXT_PUBLIC_SUPABASE_URL;
  const anonKey =
    process.env.VITE_SUPABASE_ANON_KEY ||
    process.env.SUPABASE_ANON_KEY ||
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY ||
    process.env.SUPABASE_PUBLISHABLE_KEY ||
    process.env.VITE_SUPABASE_PUBLISHABLE_KEY;
  const serviceKey =
    process.env.SUPABASE_SERVICE_ROLE_KEY ||
    process.env.SUPABASE_SERVICE_KEY;

  if (!url || !anonKey || !serviceKey) {
    const missing = [];
    if (!url) missing.push('VITE_SUPABASE_URL');
    if (!anonKey) missing.push('VITE_SUPABASE_ANON_KEY');
    if (!serviceKey) missing.push('SUPABASE_SERVICE_ROLE_KEY');
    throw new Error(`Server configuration error: missing ${missing.join(', ')}`);
  }
  return { url, anonKey, serviceKey };
}

export function createAdminClient() {
  const { url, serviceKey } = getSupabaseEnv();
  return createClient(url, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

export function createAnonClient() {
  const { url, anonKey } = getSupabaseEnv();
  return createClient(url, anonKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

/**
 * Derives the HMAC signing key for short-lived access JWTs.
 * Security decision: never fall back to a hardcoded string secret; derive from
 * AUTH_JWT_SECRET or hash the server-only SUPABASE_SERVICE_ROLE_KEY.
 */
function getJwtSigningKey() {
  if (process.env.AUTH_JWT_SECRET && process.env.AUTH_JWT_SECRET.length >= 32) {
    return process.env.AUTH_JWT_SECRET;
  }
  const { serviceKey } = getSupabaseEnv();
  return crypto.createHash('sha256').update(`sms-access-jwt:${serviceKey}`).digest('hex');
}

export function sha256Hex(value) {
  return crypto.createHash('sha256').update(String(value)).digest('hex');
}

export function generateOpaqueToken(bytes = 32) {
  return crypto.randomBytes(bytes).toString('base64url');
}

export function timingSafeEqualHex(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string' || a.length !== b.length) return false;
  return crypto.timingSafeEqual(Buffer.from(a, 'utf8'), Buffer.from(b, 'utf8'));
}

// =============================================================================
// Minimal HS256 JWT Sign & Verify (Zero external JWT dependency)
// =============================================================================
function b64urlEncode(obj) {
  return Buffer.from(JSON.stringify(obj), 'utf8').toString('base64url');
}

export function signAccessJwt(payload) {
  const now = Math.floor(Date.now() / 1000);
  const header = b64urlEncode({ alg: 'HS256', typ: 'JWT' });
  const claims = b64urlEncode({ ...payload, iat: now, exp: now + ACCESS_TTL_SECONDS });
  const input = `${header}.${claims}`;
  const sig = crypto.createHmac('sha256', getJwtSigningKey()).update(input).digest('base64url');
  return `${input}.${sig}`;
}

export function verifyAccessJwt(token) {
  if (!token || typeof token !== 'string') return null;
  const parts = token.split('.');
  if (parts.length !== 3) return null;
  const [header, claims, sig] = parts;
  const expectedSig = crypto
    .createHmac('sha256', getJwtSigningKey())
    .update(`${header}.${claims}`)
    .digest('base64url');
  if (!timingSafeEqualHex(sig, expectedSig)) return null;
  try {
    const decoded = JSON.parse(Buffer.from(claims, 'base64url').toString('utf8'));
    if (!decoded.exp || decoded.exp < Math.floor(Date.now() / 1000)) return null;
    return decoded;
  } catch {
    return null;
  }
}

// =============================================================================
// Cookie Parsing & Host-Scoped Cookie Serialization
// =============================================================================
export function parseCookies(req) {
  const raw = req.headers?.cookie || '';
  const out = {};
  for (const part of raw.split(';')) {
    const idx = part.indexOf('=');
    if (idx <= 0) continue;
    const key = part.slice(0, idx).trim();
    const val = part.slice(idx + 1).trim();
    try {
      out[key] = decodeURIComponent(val);
    } catch {
      out[key] = val;
    }
  }
  return out;
}

function isSecureRequest(req) {
  const proto = req.headers?.['x-forwarded-proto'];
  if (proto) return proto.split(',')[0].trim() === 'https';
  return process.env.NODE_ENV === 'production';
}

/**
 * Security decision: Omit the `Domain` attribute so cookies are strictly
 * host-only (scoped to the exact origin/subdomain, never shared with parent
 * domains or sibling tenants).
 */
function serializeCookie(name, value, opts = {}) {
  const parts = [`${name}=${encodeURIComponent(value)}`];
  parts.push(`Path=${opts.path || '/'}`);
  parts.push(`SameSite=${opts.sameSite || 'Lax'}`);
  if (opts.httpOnly) parts.push('HttpOnly');
  if (opts.secure) parts.push('Secure');
  if (typeof opts.maxAge === 'number') parts.push(`Max-Age=${opts.maxAge}`);
  return parts.join('; ');
}

export function setAuthCookies(req, res, { accessToken, refreshToken, csrfToken }) {
  const secure = isSecureRequest(req);
  const absSeconds = Math.floor(ABSOLUTE_TIMEOUT_MS / 1000);
  res.setHeader('Set-Cookie', [
    serializeCookie(COOKIE_ACCESS, accessToken, {
      httpOnly: true,
      secure,
      sameSite: 'Lax',
      path: '/',
      maxAge: ACCESS_TTL_SECONDS,
    }),
    // Refresh token is scoped strictly to /api/auth so it is never sent to
    // unrelated endpoints or static asset requests.
    serializeCookie(COOKIE_REFRESH, refreshToken, {
      httpOnly: true,
      secure,
      sameSite: 'Lax',
      path: '/api/auth',
      maxAge: absSeconds,
    }),
    // Double-submit CSRF cookie: readable by same-origin JS to echo in X-CSRF-Token.
    serializeCookie(COOKIE_CSRF, csrfToken, {
      httpOnly: false,
      secure,
      sameSite: 'Lax',
      path: '/',
      maxAge: absSeconds,
    }),
  ]);
}

export function clearAuthCookies(req, res) {
  const secure = isSecureRequest(req);
  res.setHeader('Set-Cookie', [
    serializeCookie(COOKIE_ACCESS, '', { httpOnly: true, secure, sameSite: 'Lax', path: '/', maxAge: 0 }),
    serializeCookie(COOKIE_REFRESH, '', { httpOnly: true, secure, sameSite: 'Lax', path: '/api/auth', maxAge: 0 }),
    serializeCookie(COOKIE_CSRF, '', { httpOnly: false, secure, sameSite: 'Lax', path: '/', maxAge: 0 }),
  ]);
}

// =============================================================================
// Client IP, User Agent, Body Reader & Event Auditing
// =============================================================================
export function getClientMeta(req) {
  const fwd = req.headers?.['x-forwarded-for'];
  const ip = typeof fwd === 'string' && fwd ? fwd.split(',')[0].trim() : (req.socket?.remoteAddress || 'unknown');
  const userAgent = String(req.headers?.['user-agent'] || '').slice(0, 300);
  return { ip, userAgent };
}

export async function readJsonBody(req, maxBytes = 100_000) {
  if (req.body !== undefined) {
    if (typeof req.body === 'string') return req.body ? JSON.parse(req.body) : {};
    return req.body || {};
  }
  return new Promise((resolve, reject) => {
    let raw = '';
    req.on('data', (chunk) => {
      raw += chunk;
      if (raw.length > maxBytes) {
        req.destroy();
        reject(new Error('Invalid input: Request body too large'));
      }
    });
    req.on('end', () => {
      try {
        resolve(raw ? JSON.parse(raw) : {});
      } catch {
        reject(new Error('Invalid input: Malformed JSON body'));
      }
    });
    req.on('error', reject);
  });
}

export async function logAuthEvent(adminClient, {
  userId = null,
  email = null,
  tenantId = null,
  sessionId = null,
  eventType,
  ip,
  userAgent,
  metadata = {},
}) {
  try {
    await adminClient.from('auth_events').insert({
      user_id: userId,
      email,
      tenant_id: tenantId,
      session_id: sessionId,
      event_type: eventType,
      ip_address: ip,
      user_agent: userAgent,
      metadata,
    });
  } catch (err) {
    console.error('Failed to log auth_event:', err?.message);
  }
}

// =============================================================================
// Auth, CSRF, Timeout & Multi-Tenant Middleware
// =============================================================================
export function verifyCsrf(req, session) {
  const method = (req.method || 'GET').toUpperCase();
  if (['GET', 'HEAD', 'OPTIONS'].includes(method)) return true;
  const headerToken = req.headers?.['x-csrf-token'];
  if (!headerToken || typeof headerToken !== 'string') return false;
  return timingSafeEqualHex(sha256Hex(headerToken), session.csrf_token_hash);
}

/**
 * Validates the HttpOnly access cookie, enforces absolute (8h) and admin idle
 * (30m) timeouts, enforces CSRF on state-changing requests, and verifies
 * multi-tenant isolation (session tenant_id === requested tenant_id -> else 403).
 */
export async function requireAuthSession(req, res, opts = {}) {
  const { requireCsrf = true, requestedTenantId = null, allowedRoles = null } = opts;
  const { ip, userAgent } = getClientMeta(req);
  const cookies = parseCookies(req);
  const accessToken = cookies[COOKIE_ACCESS];

  if (!accessToken) {
    return { ok: false, status: 401, error: 'Authentication required' };
  }

  const claims = verifyAccessJwt(accessToken);
  if (!claims || !claims.sid || !claims.sub) {
    return { ok: false, status: 401, error: 'Session expired or invalid' };
  }

  const adminClient = createAdminClient();
  const { data: session, error } = await adminClient
    .from('auth_sessions')
    .select('*')
    .eq('id', claims.sid)
    .maybeSingle();

  if (error || !session || session.revoked_at || session.rotated_at) {
    return { ok: false, status: 401, error: 'Session has been revoked' };
  }

  const now = Date.now();
  // 1. Absolute 8-hour timeout check
  if (new Date(session.expires_at).getTime() <= now) {
    await adminClient
      .from('auth_sessions')
      .update({ revoked_at: new Date().toISOString(), revoke_reason: 'absolute_timeout' })
      .eq('id', session.id);
    await logAuthEvent(adminClient, {
      userId: session.user_id,
      tenantId: session.tenant_id,
      sessionId: session.id,
      eventType: 'absolute_timeout',
      ip,
      userAgent,
    });
    clearAuthCookies(req, res);
    return { ok: false, status: 401, error: 'Session expired (8-hour maximum lifetime reached)' };
  }

  // 2. 30-minute idle timeout for admin roles (super_admin & headmaster)
  const isAdminRole = session.role === 'super_admin' || session.role === 'headmaster';
  if (isAdminRole && now - new Date(session.last_activity_at).getTime() > ADMIN_IDLE_TIMEOUT_MS) {
    await adminClient
      .from('auth_sessions')
      .update({ revoked_at: new Date().toISOString(), revoke_reason: 'idle_timeout' })
      .eq('id', session.id);
    await logAuthEvent(adminClient, {
      userId: session.user_id,
      tenantId: session.tenant_id,
      sessionId: session.id,
      eventType: 'idle_timeout',
      ip,
      userAgent,
    });
    clearAuthCookies(req, res);
    return { ok: false, status: 401, error: 'Session expired due to 30 minutes of inactivity' };
  }

  // 3. CSRF protection on state-changing requests
  if (requireCsrf && !verifyCsrf(req, session)) {
    return { ok: false, status: 403, error: 'Invalid or missing CSRF token' };
  }

  // 4. Role authorization check
  if (allowedRoles && !allowedRoles.includes(session.role)) {
    return { ok: false, status: 403, error: 'Insufficient role permissions' };
  }

  // 5. Multi-tenant isolation: reject tenant mismatches with 403
  const headerTenant = req.headers?.['x-tenant-id'];
  const effectiveRequestedTenant = requestedTenantId || (typeof headerTenant === 'string' && headerTenant ? headerTenant : null);
  if (session.role !== 'super_admin' && effectiveRequestedTenant && effectiveRequestedTenant !== session.tenant_id) {
    await logAuthEvent(adminClient, {
      userId: session.user_id,
      tenantId: session.tenant_id,
      sessionId: session.id,
      eventType: 'tenant_mismatch',
      ip,
      userAgent,
      metadata: { requested_tenant_id: effectiveRequestedTenant, session_tenant_id: session.tenant_id },
    });
    return { ok: false, status: 403, error: 'Forbidden: tenant mismatch' };
  }

  // 6. Slide last_activity_at for idle-timeout tracking
  await adminClient
    .from('auth_sessions')
    .update({ last_activity_at: new Date().toISOString() })
    .eq('id', session.id);

  return { ok: true, session, claims, adminClient };
}

/**
 * Verifies a single-use X-Reauth-Token for sensitive actions:
 * 'delete_record', 'change_fees', 'export_students', 'manage_users'.
 */
export async function requireReauth(req, adminClient, session, action) {
  const rawToken = req.headers?.['x-reauth-token'];
  if (!rawToken || typeof rawToken !== 'string') {
    return { ok: false, status: 403, code: 'REAUTH_REQUIRED', error: 'Re-authentication required for this sensitive action' };
  }
  const tokenHash = sha256Hex(rawToken);
  const { data: challenge } = await adminClient
    .from('reauth_challenges')
    .select('*')
    .eq('token_hash', tokenHash)
    .eq('session_id', session.id)
    .eq('user_id', session.user_id)
    .eq('action', action)
    .is('used_at', null)
    .maybeSingle();

  if (!challenge || new Date(challenge.expires_at).getTime() <= Date.now()) {
    return { ok: false, status: 403, code: 'REAUTH_REQUIRED', error: 'Re-authentication token is invalid or expired' };
  }

  await adminClient
    .from('reauth_challenges')
    .update({ used_at: new Date().toISOString() })
    .eq('id', challenge.id);

  return { ok: true };
}
