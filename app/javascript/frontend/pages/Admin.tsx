import React, { useState } from 'react';
import { Navigate } from 'react-router-dom';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import useAuth from '../hooks/useAuth';
import adminService, { AdminPasswordResult, AdminUser, apiErrors } from '../services/admin';
import LoadingSpinner from '../components/ui/LoadingSpinner';

// /admin: the owner's user management. There is no public sign-up, so accounts
// are created here and the password is handed over by the admin.

const gridCols = 'minmax(0, 1fr) 110px 90px 110px 220px';

type Confirm = { kind: 'reset' | 'delete'; user: AdminUser } | null;

// The app theme leaves Bootstrap's secondary/danger buttons unstyled.
const quietButton: React.CSSProperties = { fontSize: '0.78rem', color: '#3f3f46', background: '#fff', border: '1px solid #e4e4e7' };
const dangerButton: React.CSSProperties = { fontSize: '0.78rem', color: '#b91c1c', background: '#fff', border: '1px solid #fecaca' };
const dangerSolid: React.CSSProperties = { color: '#fff', background: '#b91c1c', border: '1px solid #b91c1c' };

const Badge: React.FC<{ tone: 'navy' | 'amber' | 'grey'; children: React.ReactNode }> = ({ tone, children }) => {
  const colors = {
    navy: { background: '#000537', color: '#fff' },
    amber: { background: '#fef3c7', color: '#92400e' },
    grey: { background: '#f4f4f5', color: '#52525b' },
  }[tone];
  return (
    <span style={{ ...colors, fontSize: '0.7rem', fontWeight: 600, borderRadius: 999, padding: '2px 8px', whiteSpace: 'nowrap' }}>
      {children}
    </span>
  );
};

// A password shown once, right after it was set.
const PasswordNotice: React.FC<{ result: AdminPasswordResult; created: boolean; onDismiss: () => void }> = ({ result, created, onDismiss }) => {
  const [copied, setCopied] = useState(false);
  const copy = async () => {
    try {
      await navigator.clipboard.writeText(`${result.user.email}\n${result.password}`);
      setCopied(true);
    } catch {
      /* clipboard unavailable: the password is visible to copy by hand */
    }
  };
  return (
    <div role="status" className="mb-4" style={{ border: '1px solid #c7d2fe', background: '#f5f7ff', borderRadius: 12, padding: '16px 20px' }}>
      <div className="d-flex justify-content-between align-items-start gap-3 flex-wrap">
        <div>
          <div className="fw-semibold" style={{ color: '#000537', fontSize: '0.9rem' }}>
            {created ? `Account created for ${result.user.email}` : `New password for ${result.user.email}`}
          </div>
          <div style={{ fontSize: '0.8rem', color: '#52525b', marginTop: 2 }}>
            Shown only now. Send it to them; they can change it from the account menu after signing in.
          </div>
          <code style={{ display: 'inline-block', marginTop: 10, fontSize: '1rem', color: '#000537', background: '#fff', border: '1px solid #e4e4e7', borderRadius: 8, padding: '6px 12px' }}>
            {result.password}
          </code>
        </div>
        <div className="d-flex gap-2">
          <button type="button" className="btn btn-primary btn-sm" onClick={copy}>{copied ? 'Copied' : 'Copy email and password'}</button>
          <button type="button" className="btn btn-outline-secondary btn-sm" onClick={onDismiss}>Done</button>
        </div>
      </div>
    </div>
  );
};

const Admin: React.FC = () => {
  const { user } = useAuth();
  const queryClient = useQueryClient();
  const isAdmin = !!user?.admin && !user?.demo_account;

  const [showCreate, setShowCreate] = useState(false);
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [formError, setFormError] = useState<string | null>(null);
  const [notice, setNotice] = useState<{ result: AdminPasswordResult; created: boolean } | null>(null);
  const [confirm, setConfirm] = useState<Confirm>(null);
  const [actionError, setActionError] = useState<string | null>(null);

  const { data: users, isLoading, error } = useQuery({
    queryKey: ['admin-users'],
    queryFn: adminService.listUsers,
    enabled: isAdmin,
  });

  const create = useMutation({
    mutationFn: () => adminService.createUser(email.trim(), password),
    onSuccess: (result) => {
      setNotice({ result, created: true });
      setShowCreate(false);
      setEmail('');
      setPassword('');
      queryClient.invalidateQueries({ queryKey: ['admin-users'] });
    },
    onError: (err) => setFormError(apiErrors(err, 'Couldn’t create the account.')),
  });

  const runConfirmed = useMutation({
    mutationFn: async (c: NonNullable<Confirm>) => {
      if (c.kind === 'reset') return adminService.resetPassword(c.user.id);
      await adminService.deleteUser(c.user.id);
      return null;
    },
    onSuccess: (result, c) => {
      if (result) setNotice({ result, created: false });
      // A deleted user's password notice is no longer useful.
      else setNotice((n) => (n && n.result.user.id === c.user.id ? null : n));
      setConfirm(null);
      queryClient.invalidateQueries({ queryKey: ['admin-users'] });
    },
    onError: (err) => setActionError(apiErrors(err, 'That didn’t work. Try again.')),
  });

  if (!isAdmin) return <Navigate to="/dashboard" replace />;

  const openCreate = () => { setFormError(null); setShowCreate(true); };
  const submitCreate = (e: React.FormEvent) => { e.preventDefault(); setFormError(null); create.mutate(); };

  return (
    <div className="container-fluid py-4 px-0">
      <div className="d-flex justify-content-between align-items-start mb-4 gap-3">
        <div>
          <h1 className="fw-semibold mb-1" style={{ color: '#000537', letterSpacing: '-0.025em' }}>Users</h1>
          <p style={{ color: '#71717a', fontSize: '0.875rem', margin: 0 }}>
            There’s no public sign-up: create accounts here and send the person their password.
          </p>
        </div>
        <button type="button" onClick={openCreate} className="btn btn-primary btn-sm d-flex align-items-center gap-1" style={{ whiteSpace: 'nowrap' }}>
          <svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" fill="currentColor" viewBox="0 0 16 16" aria-hidden="true">
            <path fillRule="evenodd" d="M8 2a.5.5 0 0 1 .5.5v5h5a.5.5 0 0 1 0 1h-5v5a.5.5 0 0 1-1 0v-5h-5a.5.5 0 0 1 0-1h5v-5A.5.5 0 0 1 8 2Z"/>
          </svg>
          New user
        </button>
      </div>

      {notice && <PasswordNotice result={notice.result} created={notice.created} onDismiss={() => setNotice(null)} />}

      <div className="card" style={{ border: '1px solid #f4f4f5', borderRadius: 12, overflow: 'hidden' }}>
        {isLoading ? (
          <div className="d-flex justify-content-center" style={{ padding: 48 }}><LoadingSpinner size="md" text="Loading users..." /></div>
        ) : error ? (
          <div style={{ padding: 20, color: '#b91c1c', fontSize: '0.875rem' }}>Couldn’t load the users. Reload the page to try again.</div>
        ) : (
          <div style={{ overflowX: 'auto' }}><div style={{ minWidth: 720 }}>
            <div style={{ display: 'grid', gridTemplateColumns: gridCols, gap: 12, padding: '10px 20px', borderBottom: '1px solid #f4f4f5' }}>
              <span className="section-label">Email</span>
              <span className="section-label">Role</span>
              <span className="section-label">Portfolios</span>
              <span className="section-label">Created</span>
              <span />
            </div>
            {users?.map((u, i) => {
              const self = u.id === user?.id;
              const editable = !self && !u.demo_account;
              return (
                <div key={u.id} style={{
                  display: 'grid', gridTemplateColumns: gridCols, gap: 12, alignItems: 'center', padding: '12px 20px',
                  borderBottom: i < users.length - 1 ? '1px solid #f4f4f5' : 'none', fontSize: '0.875rem',
                }}>
                  <span style={{ color: '#18181b', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }} title={u.email}>
                    {u.email}{self && <span style={{ color: '#a1a1aa' }}> (you)</span>}
                  </span>
                  <span>
                    {u.admin ? <Badge tone="navy">Admin</Badge> : u.demo_account ? <Badge tone="amber">Public demo</Badge> : <Badge tone="grey">User</Badge>}
                  </span>
                  <span style={{ color: '#52525b', fontVariantNumeric: 'tabular-nums' }}>{u.portfolios_count}</span>
                  <span style={{ color: '#71717a', fontVariantNumeric: 'tabular-nums' }}>{new Date(u.created_at).toLocaleDateString()}</span>
                  <span className="d-flex justify-content-end gap-2">
                    {editable && (
                      <>
                        <button type="button" className="btn btn-sm" style={quietButton}
                                onClick={() => { setActionError(null); setConfirm({ kind: 'reset', user: u }); }}>
                          Reset password
                        </button>
                        <button type="button" className="btn btn-sm" style={dangerButton}
                                onClick={() => { setActionError(null); setConfirm({ kind: 'delete', user: u }); }}>
                          Delete
                        </button>
                      </>
                    )}
                  </span>
                </div>
              );
            })}
          </div></div>
        )}
      </div>

      {showCreate && (
        <>
          <div className="modal fade show" style={{ display: 'block' }} tabIndex={-1} aria-modal="true" role="dialog" aria-labelledby="new-user-title">
            <div className="modal-dialog modal-dialog-centered">
              <div className="modal-content" style={{ border: '1px solid #f4f4f5' }}>
                <div className="modal-header" style={{ borderBottom: '1px solid #f4f4f5', padding: '20px 24px 16px' }}>
                  <h5 id="new-user-title" className="modal-title fw-semibold" style={{ color: '#000537', fontSize: '1rem' }}>New user</h5>
                  <button type="button" className="btn-close" onClick={() => setShowCreate(false)} aria-label="Close"></button>
                </div>
                <form onSubmit={submitCreate}>
                  <div className="modal-body" style={{ padding: '20px 24px' }}>
                    <label htmlFor="new-user-email" className="form-label" style={{ fontSize: '0.875rem', fontWeight: 500, color: '#18181b' }}>Email</label>
                    <input id="new-user-email" type="email" className="form-control mb-3" value={email}
                           onChange={(e) => setEmail(e.target.value)} required autoFocus autoComplete="off" />
                    <label htmlFor="new-user-password" className="form-label" style={{ fontSize: '0.875rem', fontWeight: 500, color: '#18181b' }}>
                      Password <span style={{ color: '#a1a1aa', fontWeight: 400 }}>(optional)</span>
                    </label>
                    <input id="new-user-password" type="text" className="form-control" value={password} minLength={6}
                           onChange={(e) => setPassword(e.target.value)} autoComplete="new-password" placeholder="Leave empty to generate one" />
                    {formError && <div className="mt-3" role="alert" style={{ fontSize: '0.85rem', color: '#b91c1c' }}>{formError}</div>}
                  </div>
                  <div className="modal-footer" style={{ borderTop: '1px solid #f4f4f5', padding: '12px 24px' }}>
                    <button type="button" className="btn btn-outline-secondary btn-sm" onClick={() => setShowCreate(false)}>Cancel</button>
                    <button type="submit" className="btn btn-primary btn-sm" disabled={create.isPending}>
                      {create.isPending ? 'Creating…' : 'Create user'}
                    </button>
                  </div>
                </form>
              </div>
            </div>
          </div>
          <div className="modal-backdrop fade show"></div>
        </>
      )}

      {confirm && (
        <>
          <div className="modal fade show" style={{ display: 'block' }} tabIndex={-1} aria-modal="true" role="dialog" aria-labelledby="confirm-title">
            <div className="modal-dialog modal-dialog-centered">
              <div className="modal-content" style={{ border: '1px solid #f4f4f5' }}>
                <div className="modal-header" style={{ borderBottom: '1px solid #f4f4f5', padding: '20px 24px 16px' }}>
                  <h5 id="confirm-title" className="modal-title fw-semibold" style={{ color: '#000537', fontSize: '1rem' }}>
                    {confirm.kind === 'reset' ? 'Reset password?' : 'Delete user?'}
                  </h5>
                  <button type="button" className="btn-close" onClick={() => setConfirm(null)} aria-label="Close"></button>
                </div>
                <div className="modal-body" style={{ padding: '20px 24px', fontSize: '0.9rem', color: '#3f3f46' }}>
                  {confirm.kind === 'reset' ? (
                    <>A new password is generated for <strong>{confirm.user.email}</strong>. Their current password stops working.</>
                  ) : (
                    <>
                      <strong>{confirm.user.email}</strong> and their {confirm.user.portfolios_count} portfolio{confirm.user.portfolios_count === 1 ? '' : 's'} will
                      be deleted for good. This can’t be undone.
                    </>
                  )}
                  {actionError && <div className="mt-3" role="alert" style={{ fontSize: '0.85rem', color: '#b91c1c' }}>{actionError}</div>}
                </div>
                <div className="modal-footer" style={{ borderTop: '1px solid #f4f4f5', padding: '12px 24px' }}>
                  <button type="button" className="btn btn-outline-secondary btn-sm" onClick={() => setConfirm(null)}>Cancel</button>
                  <button type="button" disabled={runConfirmed.isPending} onClick={() => runConfirmed.mutate(confirm)}
                          className={confirm.kind === 'delete' ? 'btn btn-sm' : 'btn btn-primary btn-sm'}
                          style={confirm.kind === 'delete' ? dangerSolid : undefined}>
                    {runConfirmed.isPending ? 'Working…' : confirm.kind === 'reset' ? 'Reset password' : 'Delete user'}
                  </button>
                </div>
              </div>
            </div>
          </div>
          <div className="modal-backdrop fade show"></div>
        </>
      )}
    </div>
  );
};

export default Admin;
