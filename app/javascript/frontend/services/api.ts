import axios, { AxiosResponse, AxiosError } from 'axios';

// Set while the browser holds a public demo session, so an expired one can
// restart the demo instead of sending the visitor to the login page.
export const DEMO_SESSION_KEY = 'aumora_demo_session';

// Define the base URL for our API
// Automatically detect if we're accessing from the network IP or localhost
const getApiUrl = () => {
  const hostname = window.location.hostname;
  const protocol = window.location.protocol;
  
  // For production (when not localhost), use the same protocol and domain without port
  if (hostname !== 'localhost' && hostname !== '127.0.0.1') {
    return `${protocol}//${hostname}/api/v1`;
  }
  
  // Default to localhost for local development
  return import.meta.env.VITE_API_URL || 'http://localhost:3000/api/v1';
};

const API_URL = getApiUrl();

// Exported for non-axios callers (e.g. the chat streaming fetch, which needs the
// raw ReadableStream body axios doesn't expose in the browser).
export const API_BASE = API_URL;

// Fired (detail: message) when the public demo refuses a request.
export const DEMO_BLOCKED_EVENT = 'aumora:demo-blocked';

// Create an axios instance with default config
const api = axios.create({
  baseURL: API_URL,
  headers: {
    'Content-Type': 'application/json',
    'Accept': 'application/json'
  },
  withCredentials: true, // Send cookies with cross-origin requests
});

// Request interceptor to add auth token to requests
api.interceptors.request.use(
  (config) => {
    const token = localStorage.getItem('auth_token');
    if (token && config.headers) {
      config.headers.Authorization = `Bearer ${token}`;
    }
    return config;
  },
  (error) => {
    return Promise.reject(error);
  }
);

// Response interceptor to handle common errors
api.interceptors.response.use(
  (response: AxiosResponse) => response,
  (error: AxiosError) => {
    console.error('API Error:', error.response?.data || error.message);

    // Public demo: a refused write (or the demo's rate limit) is announced in a
    // toast (DemoNotice) instead of failing silently.
    const data = error.response?.data as { demo?: boolean; error?: string } | undefined;
    if (data?.demo) {
      window.dispatchEvent(new CustomEvent(DEMO_BLOCKED_EVENT, { detail: data.error }));
    }
    
    // Handle authentication errors
    if (error.response?.status === 401) {
      localStorage.removeItem('auth_token');
      // Redirect to login — but not if we're already on a public auth page,
      // otherwise the hard navigation just re-triggers the same 401 and the
      // page reloads in an infinite loop.
      const publicAuthPaths = [
        '/',
        '/demo',
        '/login',
        '/register',
        '/confirmation-info',
        '/confirm-email',
        '/forgot-password',
        '/password-reset-sent',
        '/reset-password',
      ];
      if (!publicAuthPaths.includes(window.location.pathname)) {
        window.location.href = localStorage.getItem(DEMO_SESSION_KEY) === '1' ? '/demo' : '/login';
      }
    }
    return Promise.reject(error);
  }
);

export default api; 