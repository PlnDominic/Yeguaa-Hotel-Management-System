'use client';
import { clientView } from '@/lib/clientView';

// Loaded client-side only: the ported UI reads window/localStorage (Supabase session) at import time.
const View = clientView(() => import('@/views/ResetPasswordPage'));

export default function Page() {
  return <View />;
}
