import React, { useState } from 'react';
import authService from '../../services/auth';
import { apiErrors } from '../../services/admin';

// Change your own password; the current one is required.
const ChangePasswordModal: React.FC<{ onClose: () => void }> = ({ onClose }) => {
  const [current, setCurrent] = useState('');
  const [next, setNext] = useState('');
  const [confirm, setConfirm] = useState('');
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const [done, setDone] = useState(false);

  const submit = async (e: React.FormEvent) => {
    e.preventDefault();
    setError(null);
    if (next !== confirm) {
      setError('The new passwords don’t match.');
      return;
    }
    setSaving(true);
    try {
      await authService.changePassword(current, next);
      setDone(true);
    } catch (err) {
      setError(apiErrors(err, 'Couldn’t change the password. Try again.'));
    } finally {
      setSaving(false);
    }
  };

  const label = { fontSize: '0.875rem', fontWeight: 500, color: '#18181b' } as const;

  return (
    <>
      <div className="modal fade show" style={{ display: 'block' }} tabIndex={-1} aria-modal="true" role="dialog" aria-labelledby="change-password-title">
        <div className="modal-dialog modal-dialog-centered">
          <div className="modal-content" style={{ border: '1px solid #f4f4f5' }}>
            <div className="modal-header" style={{ borderBottom: '1px solid #f4f4f5', padding: '20px 24px 16px' }}>
              <h5 id="change-password-title" className="modal-title fw-semibold" style={{ color: '#000537', fontSize: '1rem' }}>Change password</h5>
              <button type="button" className="btn-close" onClick={onClose} aria-label="Close"></button>
            </div>
            {done ? (
              <>
                <div className="modal-body" style={{ padding: '20px 24px', fontSize: '0.9rem', color: '#3f3f46' }}>
                  Your password is changed. Use the new one next time you sign in.
                </div>
                <div className="modal-footer" style={{ borderTop: '1px solid #f4f4f5', padding: '12px 24px' }}>
                  <button type="button" className="btn btn-primary btn-sm" onClick={onClose}>Done</button>
                </div>
              </>
            ) : (
              <form onSubmit={submit}>
                <div className="modal-body" style={{ padding: '20px 24px' }}>
                  <label htmlFor="pw-current" className="form-label" style={label}>Current password</label>
                  <input id="pw-current" type="password" className="form-control mb-3" autoComplete="current-password"
                         value={current} onChange={(e) => setCurrent(e.target.value)} required autoFocus />
                  <label htmlFor="pw-new" className="form-label" style={label}>New password</label>
                  <input id="pw-new" type="password" className="form-control mb-3" autoComplete="new-password" minLength={6}
                         value={next} onChange={(e) => setNext(e.target.value)} required />
                  <label htmlFor="pw-confirm" className="form-label" style={label}>Repeat new password</label>
                  <input id="pw-confirm" type="password" className="form-control" autoComplete="new-password" minLength={6}
                         value={confirm} onChange={(e) => setConfirm(e.target.value)} required />
                  {error && <div className="mt-3" role="alert" style={{ fontSize: '0.85rem', color: '#b91c1c' }}>{error}</div>}
                </div>
                <div className="modal-footer" style={{ borderTop: '1px solid #f4f4f5', padding: '12px 24px' }}>
                  <button type="button" className="btn btn-outline-secondary btn-sm" onClick={onClose}>Cancel</button>
                  <button type="submit" className="btn btn-primary btn-sm" disabled={saving}>
                    {saving ? 'Changing…' : 'Change password'}
                  </button>
                </div>
              </form>
            )}
          </div>
        </div>
      </div>
      <div className="modal-backdrop fade show"></div>
    </>
  );
};

export default ChangePasswordModal;
