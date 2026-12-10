'use client';
import dynamic from 'next/dynamic';
import { useRouter } from 'next/navigation';
import ProtectedRoute from '@/components/ProtectedRoute';

// Loaded client-side only: the ported UI reads window/localStorage (Supabase session) at import time.
const View = dynamic(() => import('@/components/ConditionalProfileModal'), { ssr: false });

export default function Page() {
  const router = useRouter();
  return <ProtectedRoute><View isOpen onClose={() => router.replace('/dashboard')} /></ProtectedRoute>;
}
