const { createClient } = require('@supabase/supabase-js');

function createSupabaseClient(url, apiKey, options = {}) {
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

module.exports = { createSupabaseClient };
