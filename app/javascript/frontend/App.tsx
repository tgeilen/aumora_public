import React from 'react'
import { BrowserRouter as Router, Routes, Route, Navigate } from 'react-router-dom'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { AuthProvider, useAuth } from './hooks/useAuth'
import { PrivacyProvider } from './contexts/PrivacyContext'
import { CurrencyProvider } from './contexts/CurrencyContext'
import MainLayout from './components/layout/MainLayout'

// Pages
import Login from './pages/Login'
import Register from './pages/Register'
import ConfirmEmail from './pages/ConfirmEmail'
import ConfirmationInfo from './pages/ConfirmationInfo'
import ForgotPassword from './pages/ForgotPassword'
import PasswordResetSent from './pages/PasswordResetSent'
import ResetPassword from './pages/ResetPassword'
import Dashboard from './pages/Dashboard'
import ETFList from './pages/ETFList'
import ETFDetail from './pages/ETFDetail'
import PortfolioList from './pages/PortfolioList'
import PortfolioDetail from './pages/PortfolioDetail'
import DemoStart from './pages/DemoStart'
import Admin from './pages/Admin'
import authService from './services/auth'
import Landing from './pages/Landing'

// Create a query client
const queryClient = new QueryClient({
  defaultOptions: {
    queries: {
      staleTime: 5 * 60 * 1000, // 5 minutes
      retry: 1,
    },
  },
})

// Protected Route component
const ProtectedRoute = ({ children }: { children: React.ReactNode }) => {
  const { isAuthenticated, loading } = useAuth()
  
  if (loading) {
    return (
      <div className="d-flex justify-content-center align-items-center min-vh-100">
        <div className="spinner-border text-primary" role="status">
          <span className="visually-hidden">Loading...</span>
        </div>
      </div>
    )
  }
  
  if (isAuthenticated) return <>{children}</>
  // An expired demo session restarts the demo rather than asking a visitor to log in.
  return <Navigate to={authService.wasDemoSession() ? '/demo' : '/login'} replace />
}

// Public Route component (redirects to the dashboard when signed in to a real
// account; a demo visitor may still sign in or sign up from here)
const PublicRoute = ({ children }: { children: React.ReactNode }) => {
  const { isAuthenticated, isGuest, loading } = useAuth()
  
  if (loading) {
    return (
      <div className="d-flex justify-content-center align-items-center min-vh-100">
        <div className="spinner-border text-primary" role="status">
          <span className="visually-hidden">Loading...</span>
        </div>
      </div>
    )
  }
  
  return isAuthenticated && !isGuest ? <Navigate to="/dashboard" replace /> : <>{children}</>
}

// "/": the dashboard for an account, the landing page for everyone else,
// demo visitors included (it offers them the way back into the demo).
const Home = () => {
  const { isAuthenticated, isGuest, loading } = useAuth()
  if (loading) return null
  return isAuthenticated && !isGuest ? <Navigate to="/dashboard" replace /> : <Landing />
}

// App Routes component
const AppRoutes = () => {
  return (
    <Routes>
      {/* Public routes */}
      <Route path="/login" element={
        <PublicRoute>
          <Login />
        </PublicRoute>
      } />
      <Route path="/register" element={
        <PublicRoute>
          <Register />
        </PublicRoute>
      } />
      <Route path="/confirmation-info" element={
        <PublicRoute>
          <ConfirmationInfo />
        </PublicRoute>
      } />
      <Route path="/confirm-email" element={
        <PublicRoute>
          <ConfirmEmail />
        </PublicRoute>
      } />
      <Route path="/forgot-password" element={
        <PublicRoute>
          <ForgotPassword />
        </PublicRoute>
      } />
      <Route path="/password-reset-sent" element={
        <PublicRoute>
          <PasswordResetSent />
        </PublicRoute>
      } />
      <Route path="/reset-password" element={
        <PublicRoute>
          <ResetPassword />
        </PublicRoute>
      } />
      
      {/* Public demo (no login): signs in as the shared read-only demo account */}
      <Route path="/demo" element={<DemoStart />} />

      <Route path="/" element={<Home />} />

      {/* Protected routes with layout */}
      <Route element={
        <ProtectedRoute>
          <MainLayout />
        </ProtectedRoute>
      }>
        <Route path="dashboard" element={<Dashboard />} />
        <Route path="etfs" element={<ETFList />} />
        <Route path="admin" element={<Admin />} />
        <Route path="etfs/:id" element={<ETFDetail />} />
        <Route path="portfolios" element={<PortfolioList />} />
        <Route path="portfolios/:id" element={<PortfolioDetail />} />
      </Route>
      
      {/* Catch all route */}
      <Route path="*" element={<Navigate to="/" replace />} />
    </Routes>
  )
}

// Main App component
const App = () => {
  return (
    <QueryClientProvider client={queryClient}>
      <AuthProvider>
        <PrivacyProvider>
          <CurrencyProvider>
            <Router>
              <AppRoutes />
            </Router>
          </CurrencyProvider>
        </PrivacyProvider>
      </AuthProvider>
    </QueryClientProvider>
  )
}

export default App
