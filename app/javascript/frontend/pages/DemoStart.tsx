import React, { useEffect, useRef, useState } from 'react';
import { Link, Navigate, useNavigate, useSearchParams } from 'react-router-dom';
import useAuth from '../hooks/useAuth';
import portfolioService from '../services/portfolio';

// /demo — the public demo's entry point (shareable link). Signs the visitor in
// as the shared read-only demo account and opens the sample portfolio. A
// signed-in user is sent to their own dashboard instead.
const DemoStart = () => {
  const { isAuthenticated, isGuest, loading, startDemo } = useAuth();
  const navigate = useNavigate();
  // /demo?tab=chat opens a given tab of the portfolio (the landing page's example questions).
  const [params] = useSearchParams();
  const tab = params.get('tab');
  const [failed, setFailed] = useState(false);
  const started = useRef(false);
  const ownAccount = isAuthenticated && !isGuest;

  // A returning guest keeps their session; anyone else gets a new one.
  const start = () => {
    started.current = true;
    setFailed(false);
    const portfolioId = isGuest
      ? portfolioService.getPortfolios().then((ps) => ps[0]?.id ?? startDemo())
      : startDemo();
    portfolioId
      .then((id) => navigate(`/portfolios/${id}${tab ? `?tab=${encodeURIComponent(tab)}` : ''}`, { replace: true }))
      .catch(() => { setFailed(true); started.current = false; });
  };

  useEffect(() => {
    if (!loading && !ownAccount && !started.current) start();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [loading, ownAccount]);

  if (!loading && ownAccount) return <Navigate to="/dashboard" replace />;

  return (
    <div className="min-vh-100 d-flex flex-column align-items-center justify-content-center" style={{ backgroundColor: '#fafafa', gap: 14 }}>
      {failed ? (
        <>
          <div style={{ color: '#000537', fontWeight: 600 }}>The demo couldn't be opened right now.</div>
          <div className="d-flex gap-3" style={{ fontSize: '0.9rem' }}>
            <button type="button" className="btn btn-primary btn-sm" onClick={start}>Try again</button>
            <Link to="/login" className="btn btn-outline-secondary btn-sm">Sign in</Link>
          </div>
        </>
      ) : (
        <>
          <div className="spinner-border text-primary" role="status" />
          <div style={{ color: '#71717a', fontSize: '0.9rem' }}>Opening the demo portfolio…</div>
        </>
      )}
    </div>
  );
};

export default DemoStart;
