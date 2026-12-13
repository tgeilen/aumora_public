import React, { useState } from 'react';
import { Link, Navigate } from 'react-router-dom';
import useAuth from '../hooks/useAuth';
import logoDarkBlue from '../assets/logos/logo-darkblue-nobg.png';

const Login = () => {
  const { login, resendConfirmation, isAuthenticated, isGuest, loading, error } = useAuth();
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [submitError, setSubmitError] = useState<string | null>(null);
  const [showResendConfirmation, setShowResendConfirmation] = useState(false);
  const [resendMessage, setResendMessage] = useState<string | null>(null);

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setSubmitError(null);
    setShowResendConfirmation(false);
    setResendMessage(null);
    
    try {
      await login({ email, password });
    } catch (err: any) {
      if (err.response?.data?.confirmation_required) {
        setSubmitError('Please confirm your email address before signing in.');
        setShowResendConfirmation(true);
      } else {
        setSubmitError('Login failed. Please check your credentials.');
      }
    }
  };

  const handleResendConfirmation = async () => {
    try {
      const response = await resendConfirmation(email);
      setResendMessage(response.message);
      setSubmitError(null);
    } catch {
      setSubmitError('Failed to resend confirmation email. Please try again.');
    }
  };

  if (isAuthenticated && !isGuest) { // a demo visitor may still sign in or sign up
    return <Navigate to="/" />;
  }

  return (
    <div className="min-vh-100 d-flex align-items-center justify-content-center" style={{ backgroundColor: '#fafafa' }}>
      <div className="container">
        <div className="row justify-content-center">
          <div className="col-md-6 col-lg-5">
            <div className="card shadow border-0">
              <div className="card-body p-4 p-md-5">
                <div className="text-center mb-4">
                  <Link to="/" aria-label="Aumora home">
                    <img src={logoDarkBlue} alt="Aumora" className="img-fluid mb-4" style={{ maxHeight: '80px' }} />
                  </Link>
                  <h3 className="fw-semibold mb-3" style={{ color: '#000537' }}>Sign in to your account</h3>
                </div>
                
                <form className="mb-3" onSubmit={handleSubmit}>
                  <div className="mb-3">
                    <label htmlFor="email-address" className="form-label">Email address</label>
                    <input
                      id="email-address"
                      name="email"
                      type="email"
                      autoComplete="email"
                      required
                      className="form-control"
                      placeholder="Email address"
                      value={email}
                      onChange={(e) => setEmail(e.target.value)}
                    />
                  </div>
                  
                  <div className="mb-4">
                    <label htmlFor="password" className="form-label">Password</label>
                    <input
                      id="password"
                      name="password"
                      type="password"
                      autoComplete="current-password"
                      required
                      className="form-control"
                      placeholder="Password"
                      value={password}
                      onChange={(e) => setPassword(e.target.value)}
                    />
                  </div>

                  {resendMessage && (
                    <div className="alert alert-success py-2" role="alert">
                      {resendMessage}
                    </div>
                  )}

                  {(error || submitError) && (
                    <div className="alert alert-danger py-2" role="alert">
                      {error || submitError}
                      {showResendConfirmation && (
                        <div className="mt-2">
                          <button
                            type="button"
                            onClick={handleResendConfirmation}
                            className="btn btn-sm btn-outline-danger"
                            disabled={loading}
                          >
                            {loading ? 'Sending...' : 'Resend confirmation email'}
                          </button>
                        </div>
                      )}
                    </div>
                  )}

                  <div className="d-grid gap-2 mb-4">
                    <button
                      type="submit"
                      disabled={loading}
                      className="btn btn-primary py-2"
                    >
                      {loading ? 'Signing in...' : 'Sign in'}
                    </button>
                  </div>

                  <div className="text-center mb-3">
                    <Link to="/forgot-password" className="text-decoration-none text-muted">
                      Forgot your password?
                    </Link>
                  </div>

                  <div className="text-center">
                    <Link to="/register" className="text-decoration-none">
                      Don't have an account? <span className="fw-semibold" style={{ color: '#000537' }}>Sign up</span>
                    </Link>
                  </div>
                </form>

                <div className="text-center pt-3" style={{ borderTop: '1px solid #f4f4f5' }}>
                  <div style={{ fontSize: '0.85rem', color: '#71717a', marginBottom: 8 }}>Just looking around?</div>
                  <Link to="/demo" className="btn btn-outline-primary w-100 py-2">
                    Explore the demo — no account needed
                  </Link>
                </div>
              </div>
            </div>
          </div>
        </div>
      </div>
    </div>
  );
};

export default Login; 