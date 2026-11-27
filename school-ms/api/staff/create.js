import { z } from 'zod';
import { createClient } from '@supabase/supabase-js';
import {
  COOKIE_ACCESS,
  parseCookies,
  requireAuthSession,
  requireReauth,
} from '../_lib/auth-middleware.js';

const SUPABASE_URL =
  process.env.VITE_SUPABASE_URL ||
  process.env.SUPABASE_URL ||
  process.env.NEXT_PUBLIC_SUPABASE_URL;
const ANON_KEY =
  process.env.VITE_SUPABASE_ANON_KEY ||
  process.env.SUPABASE_ANON_KEY ||
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY ||
  process.env.SUPABASE_PUBLISHABLE_KEY ||
  process.env.VITE_SUPABASE_PUBLISHABLE_KEY;
const SERVICE_KEY =
  process.env.SUPABASE_SERVICE_ROLE_KEY ||
  process.env.SUPABASE_SERVICE_KEY;

const createStaffSchema = z.object({
  email: z.string().trim().toLowerCase().email('Invalid email address').max(150),
  password: z
    .string()
    .min(8, 'Password must be at least 8 characters long')
    .max(72, 'Password must be at most 72 characters')
    .regex(/[A-Za-z]/, 'Password must contain at least one letter')
    .regex(/[0-9]/, 'Password must contain at least one number'),
  full_name: z.string().trim().min(2, 'Full name must be at least 2 characters').max(120),
  role: z.enum(['headmaster', 'teacher'], { error: 'Role must be headmaster or teacher' }),
  school_id: z.string().uuid('Invalid school ID format'),
});

export async function handleCreateStaff(rawBody, authHeader) {
  const missing = [];
  if (!SUPABASE_URL) missing.push('VITE_SUPABASE_URL');
  if (!ANON_KEY) missing.push('VITE_SUPABASE_ANON_KEY');
  if (!SERVICE_KEY) missing.push('SUPABASE_SERVICE_ROLE_KEY');
  if (missing.length > 0) {
    throw new Error(`Server configuration error: missing ${missing.join(', ')} in environment variables`);
  }

  // 1. Zod input validation
  const parseResult = createStaffSchema.safeParse(rawBody);
  if (!parseResult.success) {
    const errorMsg = parseResult.error.issues.map((i) => i.message).join('; ');
    throw new Error(`Invalid input: ${errorMsg}`);
  }

  const { email: normEmail, password, full_name: normName, role, school_id } = parseResult.data;

  // Additional email hygiene: reject pattern wildcards
  if (normEmail.includes('%') || normEmail.includes('_')) {
    throw new Error('A valid email address is required');
  }

  // 2. Verify caller is authorized
  const token = (authHeader || '').replace(/^Bearer\s+/i, '');
  if (!token) {
    throw new Error('Unauthorized: please sign in again');
  }

  const callerClient = createClient(SUPABASE_URL, ANON_KEY, {
    global: { headers: { Authorization: `Bearer ${token}` } },
    auth: { persistSession: false },
  });
  const { data: userData, error: userErr } = await callerClient.auth.getUser(token);
  if (userErr || !userData?.user) {
    throw new Error('Unauthorized: please sign in again');
  }
  const callerId = userData.user.id;

  const adminClient = createClient(SUPABASE_URL, SERVICE_KEY, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  // Verify caller is super_admin or headmaster of this school
  const { data: sa } = await adminClient.from('platform_admins').select('user_id').eq('user_id', callerId).maybeSingle();
  const isSuperAdmin = !!sa;

  const { data: school } = await adminClient.from('schools').select('id, name, status').eq('id', school_id).maybeSingle();
  if (!school) {
    throw new Error('School not found');
  }

  if (!isSuperAdmin) {
    if (role !== 'teacher') {
      throw new Error('Only Platform Super Admins can create Headmasters');
    }
    const { data: m } = await adminClient
      .from('school_memberships')
      .select('role, status')
      .eq('school_id', school_id)
      .eq('user_id', callerId)
      .maybeSingle();
    if (!m || m.role !== 'headmaster' || m.status !== 'active' || school.status !== 'active') {
      throw new Error('Unauthorized to add staff to this school');
    }
  }

  // 3. Search for existing user safely via direct indexed lookup (Finding L-7)
  const { data: existingProfile } = await adminClient
    .from('profiles')
    .select('id, email')
    .ilike('email', normEmail)
    .maybeSingle();

  let userId = existingProfile?.id;
  let outcome = 'created';

  if (!userId) {
    // Create new user account with initial password
    const { data: created, error: createErr } = await adminClient.auth.admin.createUser({
      email: normEmail,
      password,
      email_confirm: true,
      user_metadata: { full_name: normName },
    });

    if (createErr) {
      if (createErr.message?.toLowerCase().includes('already') || createErr.status === 422) {
        const { data: retryProfile } = await adminClient
          .from('profiles')
          .select('id, email')
          .ilike('email', normEmail)
          .maybeSingle();
        if (retryProfile?.id) {
          userId = retryProfile.id;
          outcome = 'added_existing';
        } else {
          throw createErr;
        }
      } else {
        throw createErr;
      }
    } else {
      userId = created.user.id;
    }
  } else {
    outcome = 'added_existing';

    // Security Check: Target user cannot be a platform administrator
    const { data: targetAdmin } = await adminClient.from('platform_admins').select('user_id').eq('user_id', userId).maybeSingle();
    if (targetAdmin) {
      throw new Error('Platform Super Admin accounts cannot be added or modified through staff creation');
    }

    // Security Check: Non-super-admins cannot reassign active headmasters from other schools
    if (!isSuperAdmin) {
      const { data: targetHeadmaster } = await adminClient
        .from('school_memberships')
        .select('school_id, role, status')
        .eq('user_id', userId)
        .eq('role', 'headmaster')
        .eq('status', 'active')
        .maybeSingle();
      if (targetHeadmaster && targetHeadmaster.school_id !== school_id) {
        throw new Error('Cannot add an active Headmaster from another school as a teacher');
      }
    }
  }

  // 4. Upsert profile (only create if new to avoid cross-tenant name tampering)
  if (outcome === 'created') {
    await adminClient.from('profiles').upsert({
      id: userId,
      email: normEmail,
      full_name: normName,
    });
  }

  // 5. Verify membership doesn't already exist in this school
  const { data: existingMem } = await adminClient
    .from('school_memberships')
    .select('id, role, status')
    .eq('school_id', school_id)
    .eq('user_id', userId)
    .maybeSingle();

  if (existingMem) {
    throw new Error(`This person is already a ${existingMem.role} at ${school.name} (${existingMem.status})`);
  }

  const { error: memErr } = await adminClient.from('school_memberships').insert({
    school_id,
    user_id: userId,
    role,
    status: 'active',
  });
  if (memErr) throw memErr;

  // 6. Audit log
  await adminClient.from('audit_logs').insert({
    school_id,
    actor_id: callerId,
    actor_role: isSuperAdmin ? 'super_admin' : 'headmaster',
    action: `${role}.created`,
    entity_type: 'membership',
    entity_id: userId,
    metadata: { role, email: normEmail, full_name: normName, outcome },
  });

  return { success: true, user_id: userId, outcome };
}

async function readRequestBody(req) {
  if (req.body !== undefined) {
    if (typeof req.body === 'string') return req.body ? JSON.parse(req.body) : {};
    return req.body || {};
  }
  return new Promise((resolve, reject) => {
    let body = '';
    req.on('data', (chunk) => {
      body += chunk;
      if (body.length > 50000) {
        req.destroy();
        reject(new Error('Invalid input: Request payload too large'));
      }
    });
    req.on('end', () => {
      try {
        resolve(body ? JSON.parse(body) : {});
      } catch {
        reject(new Error('Invalid input: Malformed JSON body'));
      }
    });
    req.on('error', reject);
  });
}

export default async function handler(req, res) {
  if (req.method !== 'POST') {
    res.statusCode = 405;
    return res.end(JSON.stringify({ error: 'Method not allowed' }));
  }
  try {
    const data = await readRequestBody(req);
    const cookies = parseCookies(req);
    let authHeader = req.headers['authorization'];

    // Enforce HttpOnly cookie session + CSRF + timeouts + tenant isolation when cookie session is active
    if (cookies[COOKIE_ACCESS]) {
      const auth = await requireAuthSession(req, res, {
        requireCsrf: true,
        requestedTenantId: data?.school_id || null,
        allowedRoles: ['super_admin', 'headmaster'],
      });
      if (!auth.ok) {
        res.statusCode = auth.status;
        res.setHeader('Content-Type', 'application/json');
        return res.end(JSON.stringify({ error: auth.error }));
      }
      // Optional step-up re-authentication if X-Reauth-Token is supplied or enforced
      if (req.headers['x-reauth-token'] || process.env.ENFORCE_SENSITIVE_REAUTH === 'true') {
        const reauth = await requireReauth(req, auth.adminClient, auth.session, 'manage_users');
        if (!reauth.ok) {
          res.statusCode = reauth.status;
          res.setHeader('Content-Type', 'application/json');
          return res.end(JSON.stringify({ error: reauth.error, code: reauth.code }));
        }
      }
    }

    const result = await handleCreateStaff(data, authHeader);
    res.setHeader('Content-Type', 'application/json');
    res.end(JSON.stringify(result));
  } catch (err) {
    console.error('Create staff error:', err);
    const msg = err?.message || '';
    const isClientErr =
      msg.startsWith('Unauthorized') ||
      msg.startsWith('Invalid input') ||
      msg.startsWith('A valid') ||
      msg.startsWith('Only Platform') ||
      msg.startsWith('Platform Super Admin') ||
      msg.startsWith('Cannot add') ||
      msg.startsWith('School not found') ||
      msg.startsWith('This person is already');
    const isConfigErr = msg.startsWith('Server configuration error');
    res.statusCode = isClientErr ? 400 : 500;
    res.setHeader('Content-Type', 'application/json');
    res.end(JSON.stringify({ error: (isClientErr || isConfigErr) ? msg : 'Internal server error' }));
  }
}
