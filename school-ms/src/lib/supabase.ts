import { createClient } from '@supabase/supabase-js';

const rawUrl =
  import.meta.env.VITE_SUPABASE_URL;

const rawPublishableKey =
  import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY ||
  import.meta.env.VITE_SUPABASE_ANON_KEY;

const trimmedUrl = typeof rawUrl === 'string' ? rawUrl.trim() : '';
const trimmedPublishableKey = typeof rawPublishableKey === 'string' ? rawPublishableKey.trim() : rawPublishableKey;

// "same-origin" is used only by the local development stack (services proxied by Vite).
const resolvedUrl = trimmedUrl === 'same-origin' ? window.location.origin : trimmedUrl;
const url = /^https?:\/\//i.test(resolvedUrl) ? resolvedUrl : '';

/** Shown on screen instead of a blank page when env vars are missing or invalid. */
export const configError =
  !url || !trimmedPublishableKey
    ? 'Missing or invalid Supabase credentials (VITE_SUPABASE_URL / VITE_SUPABASE_PUBLISHABLE_KEY). Please ensure they are configured in Vercel Environment Variables (or .env.local locally) and redeploy.'
    : null;

/**
 * Security decision: Never store auth tokens in localStorage (XSS protection).
 * Persistent sessions are stored exclusively in HttpOnly, Secure, SameSite=Lax
 * cookies managed by /api/auth/*. Supabase-js uses memory-only storage here.
 */
const memoryStorage = (() => {
  const store = new Map<string, string>();
  return {
    getItem: (key: string) => store.get(key) ?? null,
    setItem: (key: string, value: string) => { store.set(key, value); },
    removeItem: (key: string) => { store.delete(key); },
  };
})();

const supabaseFetch: typeof fetch = async (input, init) => {
  const headers = new Headers(init?.headers);
  if (
    trimmedPublishableKey?.startsWith('sb_publishable_') &&
    headers.get('Authorization') === `Bearer ${trimmedPublishableKey}`
  ) {
    headers.delete('Authorization');
  }
  return fetch(input, { ...init, headers });
};

export const supabase = createClient(url || 'http://localhost:54321', trimmedPublishableKey || 'missing-publishable-key', {
  global: { fetch: supabaseFetch },
  auth: {
    persistSession: false,
    autoRefreshToken: false,
    detectSessionInUrl: true,
    storage: memoryStorage,
  },
});

export const isLocalStack = import.meta.env.VITE_LOCAL_STACK === 'true';
