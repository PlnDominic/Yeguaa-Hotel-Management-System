'use client';
import { clientView } from '@/lib/clientView';
import ProtectedRoute from '@/components/ProtectedRoute';

// Loaded client-side only: the ported UI reads window/localStorage (Supabase session) at import time.
const View = clientView(() => import('@/components/staff/StaffTimeAttendancePage'));

export default function Page() {
  return <ProtectedRoute><View /></ProtectedRoute>;
}
