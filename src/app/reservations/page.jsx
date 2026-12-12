'use client';
import { Navigate } from '@/lib/router-compat';

// Reservations, guests and guest profiles now live on one Bookings page. Old links and bookmarks land here.
export default function Page() {
  return <Navigate to="/bookings?tab=reservations" replace />;
}
