'use client';
import dynamic from 'next/dynamic';

// The whole provider tree (Supabase session, contexts, toasts) is browser-only, as in the original SPA.
const AppProviders = dynamic(() => import('@/components/AppProviders'), { ssr: false });

export default function ClientProviders({ children }) {
  return <AppProviders>{children}</AppProviders>;
}
