-- =============================================================================
-- Migration 20: Secure Auth Sessions, Rotation, Reuse Detection, Lockout & Audit
-- =============================================================================
-- Security decisions:
--  * Refresh tokens are NEVER stored in plaintext; only SHA-256 hex digests
--    are persisted so a database read leak cannot be used to mint sessions.
--  * Each session is bound to a single tenant_id (school_id), or NULL only for
--    platform super_admin sessions.
--  * family_id links all rotated refresh tokens originating from one login so
--    reuse of an already-rotated token revokes the entire family immediately.
--  * All tables are locked down behind RLS; only service_role (server-side
--    Vercel API handlers) can read or write session/lockout state.
-- =============================================================================

-- 1. Server-side sessions & rotating refresh token families
create table if not exists public.auth_sessions (
  id                 uuid primary key default gen_random_uuid(),
  family_id          uuid not null default gen_random_uuid(),
  user_id            uuid not null references auth.users(id) on delete cascade,
  tenant_id          uuid references public.schools(id) on delete cascade,
  role               text not null check (role in ('super_admin', 'headmaster', 'teacher')),
  refresh_token_hash text not null unique,
  csrf_token_hash    text not null,
  ip_address         text,
  user_agent         text,
  last_activity_at   timestamptz not null default now(),
  expires_at         timestamptz not null, -- 8-hour absolute session ceiling
  rotated_at         timestamptz,          -- non-null once this refresh token has been rotated
  revoked_at         timestamptz,
  revoke_reason      text,
  created_at         timestamptz not null default now()
);

create index if not exists auth_sessions_user_active_idx
  on public.auth_sessions (user_id, revoked_at)
  where revoked_at is null;

create index if not exists auth_sessions_family_idx
  on public.auth_sessions (family_id);

create index if not exists auth_sessions_expires_idx
  on public.auth_sessions (expires_at);

-- 2. Rate limiting log for login attempts (per email + per IP)
create table if not exists public.auth_login_attempts (
  id           bigint generated always as identity primary key,
  email        text not null,
  ip_address   text not null,
  succeeded    boolean not null default false,
  attempted_at timestamptz not null default now()
);

create index if not exists auth_login_attempts_email_idx
  on public.auth_login_attempts (lower(email), attempted_at desc);

create index if not exists auth_login_attempts_ip_idx
  on public.auth_login_attempts (ip_address, attempted_at desc);

-- 3. Account lockout state after repeated failed login attempts
create table if not exists public.auth_account_locks (
  email        text primary key,
  failed_count integer not null default 0,
  locked_until timestamptz,
  updated_at   timestamptz not null default now()
);

-- 4. Security event log (login, logout, failed-auth, reuse, timeout, tenant mismatch)
create table if not exists public.auth_events (
  id         bigint generated always as identity primary key,
  user_id    uuid references auth.users(id) on delete set null,
  email      text,
  tenant_id  uuid,
  session_id uuid,
  event_type text not null,
  ip_address text,
  user_agent text,
  metadata   jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists auth_events_user_idx
  on public.auth_events (user_id, created_at desc);

create index if not exists auth_events_type_idx
  on public.auth_events (event_type, created_at desc);

-- 5. Short-lived single-use re-authentication challenges for sensitive actions
create table if not exists public.reauth_challenges (
  id         uuid primary key default gen_random_uuid(),
  session_id uuid not null references public.auth_sessions(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  action     text not null check (action in ('delete_record', 'change_fees', 'export_students', 'manage_users')),
  token_hash text not null unique,
  expires_at timestamptz not null,
  used_at    timestamptz,
  created_at timestamptz not null default now()
);

create index if not exists reauth_challenges_session_idx
  on public.reauth_challenges (session_id, action, expires_at);

-- 6. Strict Row-Level Security: lock down all auth tables from anon/authenticated
alter table public.auth_sessions enable row level security;
alter table public.auth_login_attempts enable row level security;
alter table public.auth_account_locks enable row level security;
alter table public.auth_events enable row level security;
alter table public.reauth_challenges enable row level security;

revoke all on public.auth_sessions from anon, authenticated;
revoke all on public.auth_login_attempts from anon, authenticated;
revoke all on public.auth_account_locks from anon, authenticated;
revoke all on public.auth_events from anon, authenticated;
revoke all on public.reauth_challenges from anon, authenticated;

-- Allow platform super admins to read auth_events for security auditing
drop policy if exists "super_admin_read_auth_events" on public.auth_events;
create policy "super_admin_read_auth_events"
  on public.auth_events
  for select
  to authenticated
  using (private.is_super_admin());

grant select on public.auth_events to authenticated;
