import { supabase } from './supabase';

export type SensitiveAction = 'delete_record' | 'change_fees' | 'export_students' | 'manage_users';

// In-memory CSRF fallback if document.cookie hasn't updated yet
let memoryCsrfToken: string | null = null;
let activeTenantId: string | null = null;
let sessionExpiredHandler: (() => void) | null = null;

// Single-flight refresh lock: prevents concurrent 401s from triggering
// parallel refresh requests (which would look like refresh token reuse).
let inflightRefresh: Promise<boolean> | null = null;

export function setApiClientContext(opts: {
  csrfToken?: string | null;
  tenantId?: string | null;
  onSessionExpired?: () => void;
}) {
  if (opts.csrfToken !== undefined) memoryCsrfToken = opts.csrfToken;
  if (opts.tenantId !== undefined) activeTenantId = opts.tenantId;
  if (opts.onSessionExpired) sessionExpiredHandler = opts.onSessionExpired;
}

export function getCsrfToken(): string | null {
  if (typeof document !== 'undefined') {
    const match = document.cookie.match(/(?:^|;\s*)sms_csrf=([^;]+)/);
    if (match) {
      try {
        return decodeURIComponent(match[1]);
      } catch {
        return match[1];
      }
    }
  }
  return memoryCsrfToken;
}

/**
 * Attempts a silent refresh using the HttpOnly sms_refresh cookie.
 * Updates the in-memory Supabase session if successful.
 */
export async function silentRefresh(): Promise<boolean> {
  if (inflightRefresh) return inflightRefresh;

  inflightRefresh = (async () => {
    try {
      const res = await fetch('/api/auth/refresh', {
        method: 'POST',
        credentials: 'include',
        headers: { 'Content-Type': 'application/json' },
      });
      if (!res.ok) return false;
      const data = await res.json();
      if (data?.csrf_token) memoryCsrfToken = data.csrf_token;
      if (data?.tenant_id !== undefined) activeTenantId = data.tenant_id;
      if (data?.supabase_session?.access_token && data?.supabase_session?.refresh_token) {
        await supabase.auth.setSession(data.supabase_session);
      }
      return true;
    } catch {
      return false;
    } finally {
      inflightRefresh = null;
    }
  })();

  return inflightRefresh;
}

/**
 * Authenticated fetch wrapper:
 * 1. Always sends HttpOnly cookies (`credentials: 'include'`).
 * 2. Attaches `X-CSRF-Token` on state-changing requests.
 * 3. Attaches `X-Tenant-ID` for server-side tenant isolation verification.
 * 4. On 401, attempts one silent refresh; if that fails, redirects to /login.
 */
export async function apiFetch(input: string, init: RequestInit = {}): Promise<Response> {
  const method = (init.method || 'GET').toUpperCase();
  const buildHeaders = () => {
    const h = new Headers(init.headers);
    if (!h.has('Content-Type') && init.body && typeof init.body === 'string') {
      h.set('Content-Type', 'application/json');
    }
    if (!['GET', 'HEAD', 'OPTIONS'].includes(method)) {
      const csrf = getCsrfToken();
      if (csrf) h.set('X-CSRF-Token', csrf);
    }
    if (activeTenantId && !h.has('X-Tenant-ID')) {
      h.set('X-Tenant-ID', activeTenantId);
    }
    return h;
  };

  let res = await fetch(input, {
    ...init,
    credentials: 'include',
    headers: buildHeaders(),
  });

  if (res.status === 401 && !input.startsWith('/api/auth/')) {
    const refreshed = await silentRefresh();
    if (refreshed) {
      res = await fetch(input, {
        ...init,
        credentials: 'include',
        headers: buildHeaders(),
      });
    } else {
      sessionExpiredHandler?.();
    }
  }

  return res;
}

/**
 * Step-up re-authentication for sensitive actions (deleting records,
 * changing fees, exporting student data, managing users/roles).
 */
export async function requestReauthToken(password: string, action: SensitiveAction): Promise<string> {
  const res = await apiFetch('/api/auth/reauth', {
    method: 'POST',
    body: JSON.stringify({ password, action }),
  });
  const data = await res.json();
  if (!res.ok) {
    throw new Error(data?.error || 'Re-authentication failed');
  }
  return data.reauth_token as string;
}
