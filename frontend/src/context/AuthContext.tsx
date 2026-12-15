import React, { createContext, useContext, useEffect, useState } from 'react';
import { apiFetch, getToken, setToken } from '../api/client';
import { Institution, InstitutionType, User } from '../types';

interface AuthState {
  tenantUsername: string | null;
  institution: Institution | null;
  user: User | null;
  loading: boolean;
  login: (institutionUsername: string, username: string, password: string) => Promise<void>;
  registerInstitution: (payload: {
    institution_username: string;
    display_name: string;
    institution_type: InstitutionType;
    admin_full_name: string;
    admin_password: string;
  }) => Promise<void>;
  refreshAuth: () => Promise<void>;
  hasPerm: (key: string) => boolean;
  logout: () => void;
}

const AuthContext = createContext<AuthState | null>(null);

interface AuthMeResponse {
  tenant_username: string;
  profile_completed: boolean;
  institution: Institution;
  user: User;
}

interface TokenResponse extends AuthMeResponse {
  access_token: string;
}

export const AuthProvider: React.FC<{ children: React.ReactNode }> = ({ children }) => {
  const [tenantUsername, setTenantUsername] = useState<string | null>(null);
  const [institution, setInstitution] = useState<Institution | null>(null);
  const [user, setUser] = useState<User | null>(null);
  const [loading, setLoading] = useState(true);

  const applySession = (data: AuthMeResponse) => {
    setTenantUsername(data.tenant_username);
    setInstitution(data.institution);
    setUser(data.user);
  };

  const refreshAuth = async () => {
    const token = getToken();
    if (!token) {
      setUser(null);
      setInstitution(null);
      setTenantUsername(null);
      return;
    }
    const me = await apiFetch<AuthMeResponse>('/api/auth/me');
    applySession(me);
  };

  useEffect(() => {
    refreshAuth()
      .catch(() => {
        setToken(null);
        setUser(null);
        setInstitution(null);
        setTenantUsername(null);
      })
      .finally(() => setLoading(false));
  }, []);

  const login = async (institutionUsername: string, username: string, password: string) => {
    const res = await apiFetch<TokenResponse>('/api/auth/login', {
      method: 'POST',
      body: JSON.stringify({
        institution_username: institutionUsername.trim(),
        username: username.trim() || undefined,
        password,
      }),
    });
    setToken(res.access_token);
    applySession(res);
  };

  const registerInstitution = async (payload: {
    institution_username: string;
    display_name: string;
    institution_type: InstitutionType;
    admin_full_name: string;
    admin_password: string;
  }) => {
    const res = await apiFetch<TokenResponse>('/api/tenants/register', {
      method: 'POST',
      body: JSON.stringify(payload),
    });
    setToken(res.access_token);
    applySession(res);
  };

  const hasPerm = (key: string) => {
    if (!user) return false;
    if (user.role === 'ADMIN') return true;
    return Boolean(user.permissions?.[key]);
  };

  const logout = () => {
    setToken(null);
    setUser(null);
    setInstitution(null);
    setTenantUsername(null);
  };

  return (
    <AuthContext.Provider
      value={{
        tenantUsername,
        institution,
        user,
        loading,
        login,
        registerInstitution,
        refreshAuth,
        hasPerm,
        logout,
      }}
    >
      {children}
    </AuthContext.Provider>
  );
};

export function useAuth(): AuthState {
  const ctx = useContext(AuthContext);
  if (!ctx) throw new Error('useAuth must be used inside AuthProvider');
  return ctx;
}
