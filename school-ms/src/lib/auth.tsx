import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from 'react';
import type { Session } from '@supabase/supabase-js';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { supabase } from './supabase';
import { apiFetch, setApiClientContext, silentRefresh } from './apiClient';
import type { Membership, MyContext } from './types';
import { friendlyError } from './errors';

interface AuthState {
  session: Session | null;
  loading: boolean;
  ctx: MyContext | null;
  ctxLoading: boolean;
  ctxError: string | null;
  active: Membership | null;
  recovery: boolean;
  setActiveSchool: (schoolId: string) => void;
  refreshContext: () => Promise<void>;
  signIn: (email: string, password: string) => Promise<void>;
  signOut: () => Promise<void>;
  signOutAllDevices: () => Promise<void>;
}

const AuthContext = createContext<AuthState | null>(null);
const ACTIVE_KEY = 'sms.activeSchool';

export function AuthProvider({ children }: { children: ReactNode }) {
  const [session, setSession] = useState<Session | null>(null);
  const [loading, setLoading] = useState(true);
  const [recovery, setRecovery] = useState(false);
  const [activeId, setActiveId] = useState<string | null>(() => localStorage.getItem(ACTIVE_KEY));
  const qc = useQueryClient();

  const forceLocalClear = useCallback(async () => {
    await supabase.auth.signOut();
    setSession(null);
    setApiClientContext({ csrfToken: null, tenantId: null });
    qc.clear();
  }, [qc]);

  useEffect(() => {
    setApiClientContext({
      onSessionExpired: () => {
        void forceLocalClear().then(() => {
          if (typeof window !== 'undefined' && !window.location.pathname.startsWith('/login')) {
            window.location.assign('/login?expired=1');
          }
        });
      },
    });
  }, [forceLocalClear]);

  useEffect(() => {
    let mounted = true;
    (async () => {
      const { data } = await supabase.auth.getSession();
      if (!mounted) return;
      if (data.session) {
        setSession(data.session);
        setLoading(false);
        return;
      }
      // Restore session silently from HttpOnly sms_refresh cookie (no localStorage)
      await silentRefresh();
      if (!mounted) return;
      const { data: refreshed } = await supabase.auth.getSession();
      setSession(refreshed.session);
      setLoading(false);
    })();

    const { data: sub } = supabase.auth.onAuthStateChange((event, s) => {
      setSession(s);
      setLoading(false);
      if (event === 'PASSWORD_RECOVERY') setRecovery(true);
      if (event === 'SIGNED_OUT') {
        setRecovery(false);
        qc.clear();
      }
    });
    return () => {
      mounted = false;
      sub.subscription.unsubscribe();
    };
  }, [qc]);

  // Proactive silent refresh every 12 minutes (before 15-minute access token expires)
  useEffect(() => {
    if (!session) return;
    const timer = window.setInterval(async () => {
      const ok = await silentRefresh();
      if (!ok) {
        await forceLocalClear();
        if (!window.location.pathname.startsWith('/login')) {
          window.location.assign('/login?expired=1');
        }
      }
    }, 12 * 60 * 1000);
    return () => window.clearInterval(timer);
  }, [session, forceLocalClear]);

  const userId = session?.user.id ?? null;
  const ctxQuery = useQuery({
    queryKey: ['my_context', userId],
    enabled: !!userId,
    staleTime: 60_000,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('my_context');
      if (error) throw error;
      return data as MyContext;
    },
  });

  const ctx = ctxQuery.data ?? null;
  const active = useMemo(() => {
    const list = ctx?.memberships ?? [];
    return list.find((m) => m.school_id === activeId) ?? list[0] ?? null;
  }, [ctx, activeId]);

  useEffect(() => {
    setApiClientContext({ tenantId: active?.school_id ?? null });
  }, [active?.school_id]);

  const setActiveSchool = useCallback((id: string) => {
    localStorage.setItem(ACTIVE_KEY, id);
    setActiveId(id);
    setApiClientContext({ tenantId: id });
    void apiFetch('/api/auth/switch-tenant', {
      method: 'POST',
      body: JSON.stringify({ school_id: id }),
    });
    qc.invalidateQueries();
  }, [qc]);

  const refreshContext = useCallback(async () => {
    await qc.invalidateQueries({ queryKey: ['my_context'] });
  }, [qc]);

  const signIn = useCallback(async (email: string, password: string) => {
    const res = await fetch('/api/auth/login', {
      method: 'POST',
      credentials: 'include',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email, password, school_id: activeId || null }),
    });
    const data = await res.json();
    if (!res.ok) {
      throw new Error(data?.error || 'Incorrect email or password.');
    }
    if (data?.csrf_token) {
      setApiClientContext({ csrfToken: data.csrf_token, tenantId: data.tenant_id ?? null });
    }
    if (data?.supabase_session?.access_token && data?.supabase_session?.refresh_token) {
      const { error } = await supabase.auth.setSession(data.supabase_session);
      if (error) throw error;
    }
  }, [activeId]);

  const signOut = useCallback(async () => {
    try {
      await apiFetch('/api/auth/logout', { method: 'POST' });
    } catch {
      // ignore network error on logout
    }
    await forceLocalClear();
  }, [forceLocalClear]);

  const signOutAllDevices = useCallback(async () => {
    const res = await apiFetch('/api/auth/logout-all', { method: 'POST' });
    if (!res.ok) {
      const data = await res.json().catch(() => ({}));
      throw new Error(data?.error || 'Failed to log out of all devices');
    }
    await forceLocalClear();
  }, [forceLocalClear]);

  const value: AuthState = {
    session,
    loading,
    ctx,
    ctxLoading: !!userId && ctxQuery.isLoading,
    ctxError: ctxQuery.error ? friendlyError(ctxQuery.error) : null,
    active,
    recovery,
    setActiveSchool,
    refreshContext,
    signIn,
    signOut,
    signOutAllDevices,
  };
  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
}

export function useAuth(): AuthState {
  const v = useContext(AuthContext);
  if (!v) throw new Error('useAuth must be used inside AuthProvider');
  return v;
}

export function useSchool() {
  const { active, ctx } = useAuth();
  if (active) {
    return { schoolId: active.school_id, role: active.role, schoolName: active.school_name, membership: active };
  }
  const firstMembership = ctx?.memberships?.[0];
  if (firstMembership) {
    return { schoolId: firstMembership.school_id, role: firstMembership.role, schoolName: firstMembership.school_name, membership: firstMembership };
  }
  if (ctx?.is_super_admin) {
    const activeStoredId = typeof window !== 'undefined' ? localStorage.getItem('sms.activeSchool') : null;
    return { schoolId: activeStoredId || '', role: 'super_admin' as const, schoolName: 'Platform Administrator', membership: null };
  }
  throw new Error('No active school membership');
}
