'use client';
import dynamic from 'next/dynamic';
import ProtectedRoute from '@/components/ProtectedRoute';

// Loaded client-side only: the ported UI reads window/localStorage (Supabase session) at import time.
const View = dynamic(() => import('@/components/supermarket/SupermarketPage'), { ssr: false });

export default function Page() {
  return <ProtectedRoute><View /></ProtectedRoute>;
}
