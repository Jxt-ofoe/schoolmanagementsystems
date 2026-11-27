import { z } from 'zod';
import {
  ABSOLUTE_TIMEOUT_MS,
  ADMIN_IDLE_TIMEOUT_MS,
  COOKIE_REFRESH,
  IP_RATE_LIMIT_MAX,
  IP_RATE_LIMIT_WINDOW_MS,
  LOGIN_LOCK_DURATION_MS,
  LOGIN_MAX_FAILURES,
  REAUTH_TTL_MS,
  clearAuthCookies,
  createAdminClient,
  createAnonClient,
  generateOpaqueToken,
  getClientMeta,
  logAuthEvent,
  parseCookies,
  readJsonBody,
  requireAuthSession,
  setAuthCookies,
  sha256Hex,
  signAccessJwt,
} from '../_lib/auth-middleware.js';

const loginSchema = z.object({
  email: z.string().trim().toLowerCase().email().max(150),
  password: z.string().min(1).max(128),
  school_id: z.string().uuid().optional().nullable(),
});

const reauthSchema = z.object({
  password: z.string().min(1).max(128),
  action: z.enum(['delete_record', 'change_fees', 'export_students', 'manage_users']),
});

const changePasswordSchema = z.object({
  current_password: z.string().min(1).max(128),
  new_password: z
    .string()
    .min(8, 'Use at least 8 characters')
    .max(72, 'Use at most 72 characters')
    .regex(/[A-Za-z]/, 'Include at least one letter')
    .regex(/[0-9]/, 'Include at least one number'),
});

const switchTenantSchema = z.object({
  school_id: z.string().uuid(),
});

function sendJson(res, status, payload) {
  res.statusCode = status;
  res.setHeader('Content-Type', 'application/json');
  res.setHeader('Cache-Control', 'no-store');
  res.end(JSON.stringify(payload));
}

async function resolveUserRoleAndTenant(adminClient, userId, requestedSchoolId = null) {
  const { data: sa } = await adminClient
    .from('platform_admins')
    .select('user_id')
    .eq('user_id', userId)
    .maybeSingle();

  if (sa) {
    return { role: 'super_admin', tenantId: null };
  }

  const { data: memberships } = await adminClient
    .from('school_memberships')
    .select('school_id, role, status')
    .eq('user_id', userId)
    .eq('status', 'active');

  const list = memberships || [];
  if (list.length === 0) {
    return { role: null, tenantId: null };
  }

  const chosen = requestedSchoolId
    ? list.find((m) => m.school_id === requestedSchoolId)
    : list[0];

  if (!chosen) {
    return { role: 'forbidden_tenant', tenantId: null };
  }
  return { role: chosen.role, tenantId: chosen.school_id };
}

/**
 * Mints a short-lived Supabase PostgREST JWT for in-memory use only (never
 * stored in localStorage) so existing RLS queries work seamlessly without
 * exposing a persistent Supabase refresh token to browser storage.
 */
async function mintSupabaseAccessSession(adminClient, anonClient, email) {
  const { data: linkData, error: linkErr } = await adminClient.auth.admin.generateLink({
    type: 'magiclink',
    email,
  });
  if (linkErr || !linkData?.properties?.hashed_token) return null;

  const { data: verified, error: verifyErr } = await anonClient.auth.verifyOtp({
    token_hash: linkData.properties.hashed_token,
    type: 'magiclink',
  });
  if (verifyErr || !verified?.session) return null;

  return {
    access_token: verified.session.access_token,
    refresh_token: verified.session.refresh_token,
  };
}

// =============================================================================
// POST /api/auth/login
// =============================================================================
async function handleLogin(req, res) {
  const body = await readJsonBody(req);
  const parsed = loginSchema.safeParse(body);
  if (!parsed.success) {
    return sendJson(res, 400, { error: 'Enter a valid email and password.' });
  }

  const { email, password, school_id: requestedSchoolId } = parsed.data;
  const { ip, userAgent } = getClientMeta(req);
  const adminClient = createAdminClient();
  const anonClient = createAnonClient();

  // 1. IP-based rate limit check (20 failed attempts in 15 minutes)
  const windowStart = new Date(Date.now() - IP_RATE_LIMIT_WINDOW_MS).toISOString();
  const { count: ipFailures } = await adminClient
    .from('auth_login_attempts')
    .select('id', { count: 'exact', head: true })
    .eq('ip_address', ip)
    .eq('succeeded', false)
    .gte('attempted_at', windowStart);

  if ((ipFailures || 0) >= IP_RATE_LIMIT_MAX) {
    return sendJson(res, 429, { error: 'Too many login attempts from your network. Please try again in 15 minutes.' });
  }

  // 2. Account lockout check
  const { data: lockRow } = await adminClient
    .from('auth_account_locks')
    .select('*')
    .eq('email', email)
    .maybeSingle();

  if (lockRow?.locked_until && new Date(lockRow.locked_until).getTime() > Date.now()) {
    const mins = Math.ceil((new Date(lockRow.locked_until).getTime() - Date.now()) / 60_000);
    return sendJson(res, 429, { error: `Account temporarily locked due to repeated failed attempts. Try again in ${mins} minute(s).` });
  }

  // 3. Verify credentials against Supabase Auth
  const { data: authData, error: authErr } = await anonClient.auth.signInWithPassword({
    email,
    password,
  });

  if (authErr || !authData?.user || !authData?.session) {
    const nextFailures = (lockRow?.failed_count || 0) + 1;
    const shouldLock = nextFailures >= LOGIN_MAX_FAILURES;
    const lockedUntil = shouldLock ? new Date(Date.now() + LOGIN_LOCK_DURATION_MS).toISOString() : null;

    await adminClient.from('auth_login_attempts').insert({
      email,
      ip_address: ip,
      succeeded: false,
    });
    await adminClient.from('auth_account_locks').upsert({
      email,
      failed_count: nextFailures,
      locked_until: lockedUntil,
      updated_at: new Date().toISOString(),
    });
    await logAuthEvent(adminClient, {
      email,
      eventType: shouldLock ? 'account_locked' : 'login_failed',
      ip,
      userAgent,
      metadata: { failed_count: nextFailures, reason: authErr?.message || 'invalid_credentials' },
    });

    return sendJson(res, shouldLock ? 429 : 401, {
      error: shouldLock
        ? 'Too many failed login attempts. Account locked for 15 minutes.'
        : 'Incorrect email or password.',
    });
  }

  const user = authData.user;

  // 4. Clear lockout & log success
  await adminClient.from('auth_login_attempts').insert({ email, ip_address: ip, succeeded: true });
  await adminClient.from('auth_account_locks').delete().eq('email', email);

  // 5. Resolve role & bind session to a single tenant_id
  const { role, tenantId } = await resolveUserRoleAndTenant(adminClient, user.id, requestedSchoolId);
  if (role === 'forbidden_tenant') {
    await logAuthEvent(adminClient, {
      userId: user.id,
      email,
      eventType: 'tenant_mismatch',
      ip,
      userAgent,
      metadata: { requested_school_id: requestedSchoolId },
    });
    return sendJson(res, 403, { error: 'Forbidden: you do not have active access to that school.' });
  }

  if (!role) {
    // User authenticated validly, has no school/platform role yet
    await logAuthEvent(adminClient, {
      userId: user.id,
      email,
      eventType: 'login_success',
      ip,
      userAgent,
      metadata: { role: 'none' },
    });
    return sendJson(res, 200, {
      user: { id: user.id, email: user.email },
      role: null,
      tenant_id: null,
      supabase_session: {
        access_token: authData.session.access_token,
        refresh_token: authData.session.refresh_token,
      },
    });
  }

  // 6. Create server-side session with hashed refresh token & hashed CSRF token
  const refreshToken = generateOpaqueToken(32);
  const csrfToken = generateOpaqueToken(24);
  const expiresAt = new Date(Date.now() + ABSOLUTE_TIMEOUT_MS).toISOString();

  const { data: sessionRow, error: sessErr } = await adminClient
    .from('auth_sessions')
    .insert({
      user_id: user.id,
      tenant_id: tenantId,
      role,
      refresh_token_hash: sha256Hex(refreshToken),
      csrf_token_hash: sha256Hex(csrfToken),
      ip_address: ip,
      user_agent: userAgent,
      expires_at: expiresAt,
    })
    .select()
    .single();

  if (sessErr) throw sessErr;

  const accessToken = signAccessJwt({
    sub: user.id,
    sid: sessionRow.id,
    fid: sessionRow.family_id,
    tid: tenantId,
    role,
    email: user.email,
  });

  setAuthCookies(req, res, { accessToken, refreshToken, csrfToken });

  await logAuthEvent(adminClient, {
    userId: user.id,
    email: user.email,
    tenantId,
    sessionId: sessionRow.id,
    eventType: 'login_success',
    ip,
    userAgent,
    metadata: { role },
  });

  return sendJson(res, 200, {
    user: { id: user.id, email: user.email },
    role,
    tenant_id: tenantId,
    csrf_token: csrfToken,
    expires_at: expiresAt,
    supabase_session: {
      access_token: authData.session.access_token,
      refresh_token: authData.session.refresh_token,
    },
  });
}

// =============================================================================
// POST /api/auth/refresh (Rotating Refresh Token + Reuse Detection)
// =============================================================================
async function handleRefresh(req, res) {
  const cookies = parseCookies(req);
  const rawRefresh = cookies[COOKIE_REFRESH];
  const { ip, userAgent } = getClientMeta(req);

  if (!rawRefresh) {
    clearAuthCookies(req, res);
    return sendJson(res, 401, { error: 'No refresh token' });
  }

  const adminClient = createAdminClient();
  const anonClient = createAnonClient();
  const refreshHash = sha256Hex(rawRefresh);

  const { data: session } = await adminClient
    .from('auth_sessions')
    .select('*')
    .eq('refresh_token_hash', refreshHash)
    .maybeSingle();

  if (!session) {
    clearAuthCookies(req, res);
    return sendJson(res, 401, { error: 'Invalid refresh token' });
  }

  // SECURITY DECISION: Refresh token reuse detection.
  // If this token was ALREADY rotated or explicitly revoked, an attacker or
  // cloned client replayed a stale token -> revoke the entire token family.
  if (session.rotated_at || session.revoked_at) {
    await adminClient
      .from('auth_sessions')
      .update({
        revoked_at: new Date().toISOString(),
        revoke_reason: 'refresh_token_reuse_detected',
      })
      .eq('family_id', session.family_id)
      .is('revoked_at', null);

    await logAuthEvent(adminClient, {
      userId: session.user_id,
      tenantId: session.tenant_id,
      sessionId: session.id,
      eventType: 'refresh_reuse_detected',
      ip,
      userAgent,
      metadata: { family_id: session.family_id },
    });

    clearAuthCookies(req, res);
    return sendJson(res, 401, { error: 'Session compromised. Please sign in again.' });
  }

  const now = Date.now();
  // Absolute 8-hour timeout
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
    return sendJson(res, 401, { error: 'Session expired (8-hour limit)' });
  }

  // 30-minute idle timeout for admin roles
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
    return sendJson(res, 401, { error: 'Session timed out due to inactivity' });
  }

  // Mark old refresh token as rotated (keep row for reuse detection!)
  await adminClient
    .from('auth_sessions')
    .update({ rotated_at: new Date().toISOString() })
    .eq('id', session.id);

  const newRefreshToken = generateOpaqueToken(32);
  const newCsrfToken = generateOpaqueToken(24);

  const { data: nextSession, error: insertErr } = await adminClient
    .from('auth_sessions')
    .insert({
      family_id: session.family_id,
      user_id: session.user_id,
      tenant_id: session.tenant_id,
      role: session.role,
      refresh_token_hash: sha256Hex(newRefreshToken),
      csrf_token_hash: sha256Hex(newCsrfToken),
      ip_address: ip,
      user_agent: userAgent,
      last_activity_at: new Date().toISOString(),
      expires_at: session.expires_at, // Preserve original 8-hour ceiling
    })
    .select()
    .single();

  if (insertErr) throw insertErr;

  const { data: userLookup } = await adminClient.auth.admin.getUserById(session.user_id);
  const email = userLookup?.user?.email;

  const accessToken = signAccessJwt({
    sub: session.user_id,
    sid: nextSession.id,
    fid: nextSession.family_id,
    tid: nextSession.tenant_id,
    role: nextSession.role,
    email,
  });

  setAuthCookies(req, res, { accessToken, refreshToken: newRefreshToken, csrfToken: newCsrfToken });

  const supabaseSession = email
    ? await mintSupabaseAccessSession(adminClient, anonClient, email)
    : null;

  await logAuthEvent(adminClient, {
    userId: session.user_id,
    email,
    tenantId: session.tenant_id,
    sessionId: nextSession.id,
    eventType: 'refresh_rotated',
    ip,
    userAgent,
  });

  return sendJson(res, 200, {
    user: { id: session.user_id, email },
    role: nextSession.role,
    tenant_id: nextSession.tenant_id,
    csrf_token: newCsrfToken,
    expires_at: nextSession.expires_at,
    supabase_session: supabaseSession,
  });
}

// =============================================================================
// POST /api/auth/logout
// =============================================================================
async function handleLogout(req, res) {
  const { ip, userAgent } = getClientMeta(req);
  const cookies = parseCookies(req);
  const adminClient = createAdminClient();

  const auth = await requireAuthSession(req, res, { requireCsrf: false });
  if (auth.ok) {
    await adminClient
      .from('auth_sessions')
      .update({ revoked_at: new Date().toISOString(), revoke_reason: 'user_logout' })
      .eq('id', auth.session.id);

    await logAuthEvent(adminClient, {
      userId: auth.session.user_id,
      tenantId: auth.session.tenant_id,
      sessionId: auth.session.id,
      eventType: 'logout',
      ip,
      userAgent,
    });
  } else if (cookies[COOKIE_REFRESH]) {
    await adminClient
      .from('auth_sessions')
      .update({ revoked_at: new Date().toISOString(), revoke_reason: 'user_logout' })
      .eq('refresh_token_hash', sha256Hex(cookies[COOKIE_REFRESH]));
  }

  clearAuthCookies(req, res);
  return sendJson(res, 200, { success: true });
}

// =============================================================================
// POST /api/auth/logout-all (Revoke all devices/sessions for this user)
// =============================================================================
async function handleLogoutAll(req, res) {
  const auth = await requireAuthSession(req, res, { requireCsrf: true });
  if (!auth.ok) return sendJson(res, auth.status, { error: auth.error });

  const { ip, userAgent } = getClientMeta(req);
  await auth.adminClient
    .from('auth_sessions')
    .update({ revoked_at: new Date().toISOString(), revoke_reason: 'logout_all_devices' })
    .eq('user_id', auth.session.user_id)
    .is('revoked_at', null);

  await logAuthEvent(auth.adminClient, {
    userId: auth.session.user_id,
    tenantId: auth.session.tenant_id,
    sessionId: auth.session.id,
    eventType: 'logout_all',
    ip,
    userAgent,
  });

  clearAuthCookies(req, res);
  return sendJson(res, 200, { success: true });
}

// =============================================================================
// POST /api/auth/reauth (Step-up re-authentication for sensitive actions)
// =============================================================================
async function handleReauth(req, res) {
  const auth = await requireAuthSession(req, res, { requireCsrf: true });
  if (!auth.ok) return sendJson(res, auth.status, { error: auth.error });

  const body = await readJsonBody(req);
  const parsed = reauthSchema.safeParse(body);
  if (!parsed.success) {
    return sendJson(res, 400, { error: 'Password and valid action are required.' });
  }

  const { ip, userAgent } = getClientMeta(req);
  const { data: userLookup } = await auth.adminClient.auth.admin.getUserById(auth.session.user_id);
  const email = userLookup?.user?.email;
  if (!email) return sendJson(res, 400, { error: 'User email not found' });

  const anonClient = createAnonClient();
  const { error: verifyErr } = await anonClient.auth.signInWithPassword({
    email,
    password: parsed.data.password,
  });

  if (verifyErr) {
    await logAuthEvent(auth.adminClient, {
      userId: auth.session.user_id,
      email,
      tenantId: auth.session.tenant_id,
      sessionId: auth.session.id,
      eventType: 'reauth_failed',
      ip,
      userAgent,
      metadata: { action: parsed.data.action },
    });
    return sendJson(res, 401, { error: 'Incorrect password.' });
  }

  const rawToken = generateOpaqueToken(24);
  const expiresAt = new Date(Date.now() + REAUTH_TTL_MS).toISOString();

  await auth.adminClient.from('reauth_challenges').insert({
    session_id: auth.session.id,
    user_id: auth.session.user_id,
    action: parsed.data.action,
    token_hash: sha256Hex(rawToken),
    expires_at: expiresAt,
  });

  await logAuthEvent(auth.adminClient, {
    userId: auth.session.user_id,
    email,
    tenantId: auth.session.tenant_id,
    sessionId: auth.session.id,
    eventType: 'reauth_success',
    ip,
    userAgent,
    metadata: { action: parsed.data.action },
  });

  return sendJson(res, 200, { reauth_token: rawToken, expires_at: expiresAt });
}

// =============================================================================
// POST /api/auth/change-password (Auto-revokes ALL active sessions)
// =============================================================================
async function handleChangePassword(req, res) {
  const auth = await requireAuthSession(req, res, { requireCsrf: true });
  if (!auth.ok) return sendJson(res, auth.status, { error: auth.error });

  const body = await readJsonBody(req);
  const parsed = changePasswordSchema.safeParse(body);
  if (!parsed.success) {
    return sendJson(res, 400, { error: parsed.error.issues[0].message });
  }

  const { ip, userAgent } = getClientMeta(req);
  const { data: userLookup } = await auth.adminClient.auth.admin.getUserById(auth.session.user_id);
  const email = userLookup?.user?.email;
  if (!email) return sendJson(res, 400, { error: 'User email not found' });

  const anonClient = createAnonClient();
  const { error: reauthErr } = await anonClient.auth.signInWithPassword({
    email,
    password: parsed.data.current_password,
  });
  if (reauthErr) {
    return sendJson(res, 401, { error: 'Your current password is incorrect.' });
  }

  const { error: updateErr } = await auth.adminClient.auth.admin.updateUserById(auth.session.user_id, {
    password: parsed.data.new_password,
  });
  if (updateErr) {
    return sendJson(res, 400, { error: updateErr.message });
  }

  // SECURITY DECISION: Automatically revoke ALL sessions for this user on password change
  await auth.adminClient
    .from('auth_sessions')
    .update({ revoked_at: new Date().toISOString(), revoke_reason: 'password_changed' })
    .eq('user_id', auth.session.user_id)
    .is('revoked_at', null);

  await logAuthEvent(auth.adminClient, {
    userId: auth.session.user_id,
    email,
    tenantId: auth.session.tenant_id,
    sessionId: auth.session.id,
    eventType: 'password_changed_revoked',
    ip,
    userAgent,
  });

  clearAuthCookies(req, res);
  return sendJson(res, 200, { success: true, revoked_all: true });
}

// =============================================================================
// POST /api/auth/switch-tenant (Bind session to a new school tenant)
// =============================================================================
async function handleSwitchTenant(req, res) {
  const auth = await requireAuthSession(req, res, { requireCsrf: true });
  if (!auth.ok) return sendJson(res, auth.status, { error: auth.error });

  const body = await readJsonBody(req);
  const parsed = switchTenantSchema.safeParse(body);
  if (!parsed.success) return sendJson(res, 400, { error: 'Invalid school_id' });

  const { role, tenantId } = await resolveUserRoleAndTenant(
    auth.adminClient,
    auth.session.user_id,
    parsed.data.school_id,
  );
  if (role === 'forbidden_tenant' || !role) {
    return sendJson(res, 403, { error: 'Forbidden: no active membership in that school' });
  }

  const { ip, userAgent } = getClientMeta(req);
  await auth.adminClient
    .from('auth_sessions')
    .update({ revoked_at: new Date().toISOString(), revoke_reason: 'tenant_switched' })
    .eq('id', auth.session.id);

  const refreshToken = generateOpaqueToken(32);
  const csrfToken = generateOpaqueToken(24);

  const { data: nextSession, error: insertErr } = await auth.adminClient
    .from('auth_sessions')
    .insert({
      user_id: auth.session.user_id,
      tenant_id: tenantId,
      role,
      refresh_token_hash: sha256Hex(refreshToken),
      csrf_token_hash: sha256Hex(csrfToken),
      ip_address: ip,
      user_agent: userAgent,
      expires_at: auth.session.expires_at,
    })
    .select()
    .single();
  if (insertErr) throw insertErr;

  const accessToken = signAccessJwt({
    sub: auth.session.user_id,
    sid: nextSession.id,
    fid: nextSession.family_id,
    tid: tenantId,
    role,
    email: auth.claims.email,
  });

  setAuthCookies(req, res, { accessToken, refreshToken, csrfToken });
  return sendJson(res, 200, { role, tenant_id: tenantId, csrf_token: csrfToken });
}

// =============================================================================
// GET /api/auth/session
// =============================================================================
async function handleGetSession(req, res) {
  const auth = await requireAuthSession(req, res, { requireCsrf: false });
  if (!auth.ok) return sendJson(res, auth.status, { error: auth.error });

  return sendJson(res, 200, {
    user_id: auth.session.user_id,
    email: auth.claims.email,
    role: auth.session.role,
    tenant_id: auth.session.tenant_id,
    expires_at: auth.session.expires_at,
    last_activity_at: auth.session.last_activity_at,
  });
}

// =============================================================================
// Unified Vercel + Vite Dev Router
// =============================================================================
export async function handleAuthAction(action, req, res) {
  try {
    const method = (req.method || 'GET').toUpperCase();
    if (action === 'login' && method === 'POST') return await handleLogin(req, res);
    if (action === 'refresh' && method === 'POST') return await handleRefresh(req, res);
    if (action === 'logout' && method === 'POST') return await handleLogout(req, res);
    if (action === 'logout-all' && method === 'POST') return await handleLogoutAll(req, res);
    if (action === 'reauth' && method === 'POST') return await handleReauth(req, res);
    if (action === 'change-password' && method === 'POST') return await handleChangePassword(req, res);
    if (action === 'switch-tenant' && method === 'POST') return await handleSwitchTenant(req, res);
    if (action === 'session' && method === 'GET') return await handleGetSession(req, res);
    return sendJson(res, 404, { error: 'Auth endpoint not found' });
  } catch (err) {
    console.error(`Auth [${action}] error:`, err);
    return sendJson(res, 500, {
      error: err?.message?.startsWith('Server configuration error') ? err.message : 'Internal server error',
    });
  }
}

export default async function handler(req, res) {
  const url = new URL(req.url, 'http://localhost');
  const segments = url.pathname.replace(/^\/+|\/+$/g, '').split('/');
  const action = req.query?.action || segments[segments.length - 1];
  return handleAuthAction(action, req, res);
}
