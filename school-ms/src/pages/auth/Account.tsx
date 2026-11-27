import { useState, type FormEvent } from 'react';
import { useMutation } from '@tanstack/react-query';
import { useNavigate } from 'react-router-dom';
import { supabase } from '../../lib/supabase';
import { apiFetch } from '../../lib/apiClient';
import { useAuth } from '../../lib/auth';
import { useToast } from '../../lib/toast';
import { friendlyError } from '../../lib/errors';
import { passwordSchema } from '../../lib/validation';
import { Button, Card, Input, PageHeader, Alert, Badge } from '../../components/ui';
import { humanize } from '../../lib/format';

export default function AccountPage() {
  const { ctx, refreshContext, signOutAllDevices } = useAuth();
  const navigate = useNavigate();
  const toast = useToast();
  const [fullName, setFullName] = useState(ctx?.profile?.full_name ?? '');
  const [phone, setPhone] = useState(ctx?.profile?.phone ?? '');
  const [current, setCurrent] = useState('');
  const [next, setNext] = useState('');
  const [confirm, setConfirm] = useState('');
  const [pwError, setPwError] = useState<string | null>(null);

  const saveProfile = useMutation({
    mutationFn: async () => {
      if (fullName.trim().length < 2) throw new Error('Enter your full name');
      const { error } = await supabase.from('profiles').update({ full_name: fullName.trim(), phone: phone.trim() || null }).eq('id', ctx!.user_id);
      if (error) throw error;
    },
    onSuccess: async () => { toast('Profile saved'); await refreshContext(); },
    onError: (e) => toast(friendlyError(e), 'error'),
  });

  const changePassword = useMutation({
    mutationFn: async () => {
      const parsed = passwordSchema.safeParse(next);
      if (!parsed.success) throw new Error(parsed.error.issues[0].message);
      if (next !== confirm) throw new Error('New passwords do not match.');
      const res = await apiFetch('/api/auth/change-password', {
        method: 'POST',
        body: JSON.stringify({ current_password: current, new_password: next }),
      });
      const data = await res.json();
      if (!res.ok) throw new Error(data?.error || 'Failed to change password');
    },
    onSuccess: async () => {
      toast('Password changed. All sessions have been revoked.');
      await supabase.auth.signOut();
      navigate('/login?reset=done', { replace: true });
    },
    onError: (e) => setPwError(friendlyError(e)),
  });

  const logoutAll = useMutation({
    mutationFn: () => signOutAllDevices(),
    onSuccess: () => {
      toast('Signed out of all devices');
      navigate('/login', { replace: true });
    },
    onError: (e) => toast(friendlyError(e), 'error'),
  });

  return (
    <>
      <PageHeader title="My account" subtitle={ctx?.profile?.email} />
      <div className="grid-2">
        <Card title="Profile">
          <form onSubmit={(e: FormEvent) => { e.preventDefault(); saveProfile.mutate(); }}>
            <Input label="Full name" value={fullName} onChange={(e) => setFullName(e.target.value)} required />
            <Input label="Phone" value={phone} onChange={(e) => setPhone(e.target.value)} />
            <Button type="submit" loading={saveProfile.isPending}>Save profile</Button>
          </form>
          <h3 style={{ marginTop: 20 }}>Access</h3>
          <ul className="list-plain">
            {ctx?.is_super_admin && <li><Badge tone="info">Platform super admin</Badge></li>}
            {ctx?.memberships.map((m) => (
              <li key={m.school_id} className="row-between"><span>{m.school_name}</span><Badge value={m.role}>{humanize(m.role)}</Badge></li>
            ))}
          </ul>
        </Card>
        <Card title="Change password">
          <form onSubmit={(e: FormEvent) => { e.preventDefault(); changePassword.mutate(); }}>
            {pwError && <Alert tone="error">{pwError}</Alert>}
            <Input label="Current password" type="password" autoComplete="current-password" value={current} onChange={(e) => setCurrent(e.target.value)} required />
            <Input label="New password" type="password" autoComplete="new-password" value={next} onChange={(e) => setNext(e.target.value)}
              hint="At least 8 characters, with a letter and a number" required />
            <Input label="Confirm new password" type="password" autoComplete="new-password" value={confirm} onChange={(e) => setConfirm(e.target.value)} required />
            <Button type="submit" loading={changePassword.isPending}>Change password</Button>
          </form>
          <div style={{ marginTop: 24, paddingTop: 16, borderTop: '1px solid var(--line)' }}>
            <h3>Active Sessions</h3>
            <p className="muted small">Sign out from every browser and device where your account is logged in.</p>
            <Button variant="danger" loading={logoutAll.isPending} onClick={() => logoutAll.mutate()}>
              Log out of all devices
            </Button>
          </div>
        </Card>
      </div>
    </>
  );
}
