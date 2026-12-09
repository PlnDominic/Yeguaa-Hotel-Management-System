'use client';
import dynamic from 'next/dynamic';
import { notFound } from 'next/navigation';

// Loaded client-side only: the ported UI reads window/localStorage (Supabase session) at import time.
const View = dynamic(() => import('@/components/DebugUserContext'), { ssr: false });

export default function Page() {
  if (process.env.NODE_ENV === 'production') notFound();
  return <View />;
}
