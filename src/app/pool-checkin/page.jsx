'use client';
import dynamic from 'next/dynamic';

// Loaded client-side only: the ported UI reads window/localStorage (Supabase session) at import time.
const View = dynamic(() => import('@/components/pool/PoolCheckInForm'), { ssr: false });

export default function Page() {
  return <View />;
}
