import { defineConfig, loadEnv } from 'vite';
import react from '@vitejs/plugin-react';

function adminApiPlugin() {
  const handler = async (req: any, res: any) => {
    if (req.method === 'POST') {
      let body = '';
      req.on('data', (chunk: any) => { body += chunk; });
      req.on('end', async () => {
        try {
          const data = JSON.parse(body);
          const authHeader = req.headers['authorization'];
          const { handleCreateStaff } = await import('./api/staff/create.js');
          const result = await handleCreateStaff(data, authHeader);
          res.setHeader('Content-Type', 'application/json');
          res.end(JSON.stringify(result));
        } catch (err: any) {
          res.statusCode = 400;
          res.setHeader('Content-Type', 'application/json');
          res.end(JSON.stringify({ error: err.message || 'Failed to create staff account' }));
        }
      });
    } else {
      res.statusCode = 405;
      res.end(JSON.stringify({ error: 'Method not allowed' }));
    }
  };

  const logoHandler = async (req: any, res: any) => {
    if (req.method === 'GET') {
      try {
        const url = new URL(req.url, 'http://localhost');
        const schoolId = url.searchParams.get('school_id');
        const authHeader = req.headers['authorization'];
        const { handleGetSchoolLogo } = await import('./api/school/logo.js');
        const result = await handleGetSchoolLogo(schoolId, authHeader);
        res.setHeader('Content-Type', 'application/json');
        res.end(JSON.stringify(result));
      } catch (err: any) {
        res.statusCode = 400;
        res.setHeader('Content-Type', 'application/json');
        res.end(JSON.stringify({ error: err.message || 'Failed to get school logo' }));
      }
      return;
    }

    if (req.method === 'POST') {
      let body = '';
      req.on('data', (chunk: any) => { body += chunk; });
      req.on('end', async () => {
        try {
          const data = JSON.parse(body);
          const authHeader = req.headers['authorization'];
          const { handleSchoolLogo } = await import('./api/school/logo.js');
          const result = await handleSchoolLogo(data, authHeader);
          res.setHeader('Content-Type', 'application/json');
          res.end(JSON.stringify(result));
        } catch (err: any) {
          res.statusCode = 400;
          res.setHeader('Content-Type', 'application/json');
          res.end(JSON.stringify({ error: err.message || 'Failed to update school logo' }));
        }
      });
    } else {
      res.statusCode = 405;
      res.end(JSON.stringify({ error: 'Method not allowed' }));
    }
  };

  const smsHandler = async (req: any, res: any) => {
    if (req.method === 'POST') {
      let body = '';
      req.on('data', (chunk: any) => { body += chunk; });
      req.on('end', async () => {
        try {
          const data = JSON.parse(body);
          const authHeader = req.headers['authorization'];
          const { handleSendSMS } = await import('./api/communication/send-sms.js');
          const result = await handleSendSMS(data, authHeader);
          res.setHeader('Content-Type', 'application/json');
          res.end(JSON.stringify(result));
        } catch (err: any) {
          res.statusCode = 400;
          res.setHeader('Content-Type', 'application/json');
          res.end(JSON.stringify({ error: err.message || 'Failed to dispatch SMS' }));
        }
      });
    } else {
      res.statusCode = 405;
      res.end(JSON.stringify({ error: 'Method not allowed' }));
    }
  };

  const reportViewHandler = async (req: any, res: any) => {
    if (req.method === 'GET') {
      try {
        const url = new URL(req.url, 'http://localhost');
        const shareId = url.searchParams.get('id') || url.searchParams.get('shareId');
        const { handleReportView } = await import('./api/report/view.js');
        const result = await handleReportView(shareId);
        res.setHeader('Content-Type', 'application/json');
        res.end(JSON.stringify(result));
      } catch (err: any) {
        res.statusCode = 400;
        res.setHeader('Content-Type', 'application/json');
        res.end(JSON.stringify({ error: err.message || 'Failed to load report card' }));
      }
      return;
    }
    res.statusCode = 405;
    res.end(JSON.stringify({ error: 'Method not allowed' }));
  };

  const paystackInitHandler = async (req: any, res: any) => {
    if (req.method === 'POST') {
      let body = '';
      req.on('data', (chunk: any) => { body += chunk; });
      req.on('end', async () => {
        try {
          const data = JSON.parse(body);
          const authHeader = req.headers['authorization'];
          const { handlePaystackInit } = await import('./api/billing/paystack-init.js');
          const result = await handlePaystackInit(data, authHeader);
          res.setHeader('Content-Type', 'application/json');
          res.end(JSON.stringify(result));
        } catch (err: any) {
          res.statusCode = 400;
          res.setHeader('Content-Type', 'application/json');
          res.end(JSON.stringify({ error: err.message || 'Failed to init Paystack checkout' }));
        }
      });
    } else {
      res.statusCode = 405;
      res.end(JSON.stringify({ error: 'Method not allowed' }));
    }
  };

  const paystackVerifyHandler = async (req: any, res: any) => {
    if (req.method === 'POST') {
      let body = '';
      req.on('data', (chunk: any) => { body += chunk; });
      req.on('end', async () => {
        try {
          const data = JSON.parse(body);
          const authHeader = req.headers['authorization'];
          const { handlePaystackVerify } = await import('./api/billing/paystack-verify.js');
          const result = await handlePaystackVerify(data, authHeader);
          res.setHeader('Content-Type', 'application/json');
          res.end(JSON.stringify(result));
        } catch (err: any) {
          res.statusCode = 400;
          res.setHeader('Content-Type', 'application/json');
          res.end(JSON.stringify({ error: err.message || 'Payment verification failed' }));
        }
      });
    } else {
      res.statusCode = 405;
      res.end(JSON.stringify({ error: 'Method not allowed' }));
    }
  };

  const paystackWebhookHandler = async (req: any, res: any) => {
    if (req.method === 'POST') {
      let body = '';
      req.on('data', (chunk: any) => { body += chunk; });
      req.on('end', async () => {
        try {
          const sig = req.headers['x-paystack-signature'];
          const { handlePaystackWebhook } = await import('./api/billing/paystack-webhook.js');
          const result = await handlePaystackWebhook(body, sig);
          res.setHeader('Content-Type', 'application/json');
          res.end(JSON.stringify(result));
        } catch (err: any) {
          res.statusCode = 400;
          res.setHeader('Content-Type', 'application/json');
          res.end(JSON.stringify({ error: err.message || 'Webhook failed' }));
        }
      });
    } else {
      res.statusCode = 405;
      res.end(JSON.stringify({ error: 'Method not allowed' }));
    }
  };

  const chargeRecurringHandler = async (req: any, res: any) => {
    if (req.method === 'POST') {
      let body = '';
      req.on('data', (chunk: any) => { body += chunk; });
      req.on('end', async () => {
        try {
          const data = JSON.parse(body);
          const authHeader = req.headers['authorization'];
          const { handleChargeRecurring } = await import('./api/billing/charge-recurring.js');
          const result = await handleChargeRecurring(data, authHeader);
          res.setHeader('Content-Type', 'application/json');
          res.end(JSON.stringify(result));
        } catch (err: any) {
          res.statusCode = 400;
          res.setHeader('Content-Type', 'application/json');
          res.end(JSON.stringify({ error: err.message || 'Recurring charge failed' }));
        }
      });
    } else {
      res.statusCode = 405;
      res.end(JSON.stringify({ error: 'Method not allowed' }));
    }
  };

  const sendReminderHandler = async (req: any, res: any) => {
    if (req.method === 'POST') {
      let body = '';
      req.on('data', (chunk: any) => { body += chunk; });
      req.on('end', async () => {
        try {
          const data = JSON.parse(body);
          const authHeader = req.headers['authorization'];
          const { handleSendReminder } = await import('./api/billing/send-reminder.js');
          const result = await handleSendReminder(data, authHeader);
          res.setHeader('Content-Type', 'application/json');
          res.end(JSON.stringify(result));
        } catch (err: any) {
          res.statusCode = 400;
          res.setHeader('Content-Type', 'application/json');
          res.end(JSON.stringify({ error: err.message || 'Failed to dispatch reminder' }));
        }
      });
    } else {
      res.statusCode = 405;
      res.end(JSON.stringify({ error: 'Method not allowed' }));
    }
  };

  const syncTopupHandler = async (req: any, res: any) => {
    if (req.method === 'POST') {
      let body = '';
      req.on('data', (chunk: any) => { body += chunk; });
      req.on('end', async () => {
        try {
          const data = JSON.parse(body);
          const authHeader = req.headers['authorization'];
          const { handleSyncTopup } = await import('./api/billing/sync-topup.js');
          const result = await handleSyncTopup(data, authHeader);
          res.setHeader('Content-Type', 'application/json');
          res.end(JSON.stringify(result));
        } catch (err: any) {
          res.statusCode = 400;
          res.setHeader('Content-Type', 'application/json');
          res.end(JSON.stringify({ error: err.message || 'Failed to sync topup' }));
        }
      });
    } else {
      res.statusCode = 405;
      res.end(JSON.stringify({ error: 'Method not allowed' }));
    }
  };

  const authApiHandler = async (req: any, res: any) => {
    const url = new URL(req.url, 'http://localhost');
    const action = url.pathname.replace(/^\/+|\/+$/g, '').split('/').pop() || '';
    const { handleAuthAction } = await import('./api/auth/[action].js');
    return handleAuthAction(action, req, res);
  };

  return {
    name: 'admin-api-plugin',
    configureServer(server: any) {
      server.middlewares.use('/api/auth', authApiHandler);
      server.middlewares.use('/api/staff/create', handler);
      server.middlewares.use('/api/school/logo', logoHandler);
      server.middlewares.use('/api/communication/send-sms', smsHandler);
      server.middlewares.use('/api/report/view', reportViewHandler);
      server.middlewares.use('/api/billing/paystack-init', paystackInitHandler);
      server.middlewares.use('/api/billing/paystack-verify', paystackVerifyHandler);
      server.middlewares.use('/api/billing/paystack-webhook', paystackWebhookHandler);
      server.middlewares.use('/api/billing/charge-recurring', chargeRecurringHandler);
      server.middlewares.use('/api/billing/send-reminder', sendReminderHandler);
      server.middlewares.use('/api/billing/sync-topup', syncTopupHandler);
    },
    configurePreviewServer(server: any) {
      server.middlewares.use('/api/auth', authApiHandler);
      server.middlewares.use('/api/staff/create', handler);
      server.middlewares.use('/api/school/logo', logoHandler);
      server.middlewares.use('/api/communication/send-sms', smsHandler);
      server.middlewares.use('/api/report/view', reportViewHandler);
      server.middlewares.use('/api/billing/paystack-init', paystackInitHandler);
      server.middlewares.use('/api/billing/paystack-verify', paystackVerifyHandler);
      server.middlewares.use('/api/billing/paystack-webhook', paystackWebhookHandler);
      server.middlewares.use('/api/billing/charge-recurring', chargeRecurringHandler);
      server.middlewares.use('/api/billing/send-reminder', sendReminderHandler);
      server.middlewares.use('/api/billing/sync-topup', syncTopupHandler);
    },
  };
}

// Local stack only: proxy Supabase-style paths to locally running services.
const localProxy = {
  '/auth/v1': {
    target: 'http://127.0.0.1:9999',
    changeOrigin: true,
    rewrite: (p: string) => p.replace(/^\/auth\/v1/, ''),
    bypass: (req: any, res: any) => {
      if (req.url && req.url.startsWith('/auth/v1/admin')) {
        res.statusCode = 403;
        res.end('Access to admin auth via dev proxy is forbidden');
        return true;
      }
    },
  },
  '/rest/v1': { target: 'http://127.0.0.1:3000', changeOrigin: true, rewrite: (p: string) => p.replace(/^\/rest\/v1/, '') },
  '/functions/v1': { target: 'http://127.0.0.1:8000', changeOrigin: true },
  '/_dev/mail': { target: 'http://127.0.0.1:8025', changeOrigin: true, rewrite: (p: string) => p.replace(/^\/_dev\/mail/, '') || '/' },
};

export default defineConfig(({ mode }) => {
  const env = loadEnv(mode, process.cwd(), '');
  Object.assign(process.env, env);

  const supabaseUrl = (
    env.VITE_SUPABASE_URL ||
    env.SUPABASE_URL ||
    env.NEXT_PUBLIC_SUPABASE_URL ||
    process.env.VITE_SUPABASE_URL ||
    process.env.SUPABASE_URL ||
    ''
  ).trim();

  const supabasePublishableKey = (
    env.VITE_SUPABASE_PUBLISHABLE_KEY ||
    env.SUPABASE_PUBLISHABLE_KEY ||
    env.VITE_SUPABASE_ANON_KEY ||
    env.SUPABASE_ANON_KEY ||
    env.NEXT_PUBLIC_SUPABASE_ANON_KEY ||
    env.SUPABASE_KEY ||
    process.env.VITE_SUPABASE_PUBLISHABLE_KEY ||
    process.env.VITE_SUPABASE_ANON_KEY ||
    process.env.SUPABASE_ANON_KEY ||
    ''
  ).trim();

  const isLocalStack = env.VITE_LOCAL_STACK === 'true';

  let serverHost: string | undefined = undefined;
  if (isLocalStack) {
    serverHost = env.HOST || '127.0.0.1';
    if (serverHost === '0.0.0.0' || serverHost === '::') {
      if (env.LOCAL_STACK_ALLOW_PUBLIC !== '1') {
        throw new Error(
          'Refusing to bind local stack to public host 0.0.0.0 without LOCAL_STACK_ALLOW_PUBLIC=1'
        );
      }
      console.warn(
        '⚠️ WARNING: LOCAL STACK BOUND TO PUBLIC INTERFACE. Local dev services and proxies are exposed!'
      );
    }
  } else {
    serverHost = env.HOST || undefined;
  }

  const allowedHosts = env.ALLOWED_HOSTS
    ? env.ALLOWED_HOSTS.split(',').map((h) => h.trim())
    : ['localhost', '127.0.0.1'];

  const proxy = isLocalStack ? localProxy : {};

  return {
    define: {
      'import.meta.env.VITE_SUPABASE_URL': JSON.stringify(supabaseUrl),
      'import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY': JSON.stringify(supabasePublishableKey),
      'import.meta.env.VITE_SUPABASE_ANON_KEY': JSON.stringify(supabasePublishableKey),
    },
    envPrefix: 'VITE_',
    plugins: [react(), adminApiPlugin()],
    server: { host: serverHost, port: 5173, allowedHosts, proxy },
    preview: { host: serverHost, port: 5173, allowedHosts, proxy },
    build: { sourcemap: false, chunkSizeWarningLimit: 900 },
  };
});

