import api from './api';

// The owner's user management (admin accounts only; see Api::V1::Admin::UsersController).
export interface AdminUser {
  id: number;
  email: string;
  admin: boolean;
  demo_account: boolean;
  created_at: string;
  portfolios_count: number;
}

// A password is returned only by the call that set it.
export interface AdminPasswordResult {
  user: AdminUser;
  password: string;
}

const adminService = {
  listUsers: async (): Promise<AdminUser[]> => (await api.get<AdminUser[]>('/admin/users')).data,

  // Leave password empty to have one generated.
  createUser: async (email: string, password?: string): Promise<AdminPasswordResult> =>
    (await api.post<AdminPasswordResult>('/admin/users', { user: { email, password: password || undefined } })).data,

  resetPassword: async (id: number): Promise<AdminPasswordResult> =>
    (await api.post<AdminPasswordResult>(`/admin/users/${id}/password`)).data,

  deleteUser: async (id: number): Promise<void> => {
    await api.delete(`/admin/users/${id}`);
  },
};

// The API's validation messages, or a fallback.
export const apiErrors = (err: any, fallback: string): string => {
  const data = err?.response?.data;
  if (Array.isArray(data?.errors) && data.errors.length) return data.errors.join(' ');
  return data?.error || fallback;
};

export default adminService;
