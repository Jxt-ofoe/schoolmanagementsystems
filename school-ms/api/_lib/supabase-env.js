import { createClient } from '@supabase/supabase-js';

export function getSupabaseUrl() {
  return (
    process.env.SUPABASE_URL ||
    process.env.VITE_SUPABASE_URL ||
    process.env.NEXT_PUBLIC_SUPABASE_URL
  );
}

export function getSupabasePublishableKey() {
  return (
    process.env.SUPABASE_PUBLISHABLE_KEY ||
    process.env.VITE_SUPABASE_PUBLISHABLE_KEY ||
    process.env.VITE_SUPABASE_ANON_KEY ||
    process.env.SUPABASE_ANON_KEY ||
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY
  );
}

export function getSupabaseSecretKey() {
  return (
    process.env.SUPABASE_SECRET_KEY ||
    process.env.SUPABASE_SERVICE_ROLE_KEY ||
    process.env.SUPABASE_SERVICE_KEY
  );
}

export function getSupabaseEnv() {
  const url = getSupabaseUrl();
  const anonKey = getSupabasePublishableKey();
  const serviceKey = getSupabaseSecretKey();

  if (!url || !anonKey || !serviceKey) {
    const missing = [];
    if (!url) missing.push('SUPABASE_URL');
    if (!anonKey) missing.push('SUPABASE_PUBLISHABLE_KEY (or VITE_SUPABASE_PUBLISHABLE_KEY)');
    if (!serviceKey) missing.push('SUPABASE_SECRET_KEY (legacy: SUPABASE_SERVICE_ROLE_KEY)');
    throw new Error(`Server configuration error: missing ${missing.join(', ')}`);
  }

  return { url, anonKey, serviceKey };
}

export function createSupabaseClient(url, apiKey, options = {}) {
  const isNewApiKey = apiKey.startsWith('sb_publishable_') || apiKey.startsWith('sb_secret_');
  if (!isNewApiKey) return createClient(url, apiKey, options);

  const requestFetch = options.global?.fetch || globalThis.fetch;
  return createClient(url, apiKey, {
    ...options,
    global: {
      ...options.global,
      fetch: async (input, init) => {
        const headers = new Headers(init?.headers);
        if (headers.get('Authorization') === `Bearer ${apiKey}`) {
          headers.delete('Authorization');
        }
        return requestFetch(input, { ...init, headers });
      },
    },
  });
}

