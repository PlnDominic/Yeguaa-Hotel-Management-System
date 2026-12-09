'use client';
import { usePathname, useRouter } from 'next/navigation';
import { useEffect, useRef } from 'react';
import { markNavigation } from '../supabaseClient';

// Opens a short "stale data is fine" window whenever the route changes. It renders before the new
// page's effects run, so the page's first queries can be answered from cache while a fresh copy loads.
export default function NavigationMarker() {
  const pathname = usePathname();
  const router = useRouter();
  // Fetch every route's payload once the app is idle so clicking a menu item never waits on the network
  useEffect(() => {
    const routes = ['dashboard','rooms','reservations','guests','guest-profiles','billing','revenue','restaurant','pool','pool-checkin','inventory','supermarket','staff','time-attendance','tasks','services','communications','reports','accounting','cash','reconciliation','procurement','recipes','owner','controls','operations','settings','profile','manager'];
    const run = () => routes.forEach((r, i) => setTimeout(() => { try { router.prefetch('/' + r); } catch (e) {} }, i * 40));
    const id = ('requestIdleCallback' in window) ? window.requestIdleCallback(run, { timeout: 2000 }) : setTimeout(run, 1000);
    return () => { if ('cancelIdleCallback' in window && typeof id === 'number') window.cancelIdleCallback(id); };
  }, [router]);
  const last = useRef(null);
  if (last.current !== pathname) { last.current = pathname; markNavigation(); }
  return null;
}
