import React, { useEffect } from 'react';
import DashboardLayout from './DashboardLayout';
import { EmbeddedPages } from './PageShell';
import ReservationsPage from './ReservationsPage';
import GuestsPage from './GuestsPage';
import GuestProfilesPage from './GuestProfilesPage';
import { useSearchParams } from '../lib/router-compat';
import usePermission from '../hooks/usePermission';

const TABS = [
  { id: 'reservations', label: 'Reservations', page: 'reservations', View: ReservationsPage },
  { id: 'guests', label: 'In-house guests', page: 'guests', View: GuestsPage },
  { id: 'profiles', label: 'Guest profiles', page: 'guests', View: GuestProfilesPage },
];

/** Reservations, in-house guests and guest profiles in one place: book, check in and look up a guest without changing page. */
const BookingsPage = () => {
  const [params, setParams] = useSearchParams();
  const { pageDecision } = usePermission();
  const tabs = TABS.filter((t) => pageDecision(t.page, 'view') !== false);
  const requested = params.get('tab');
  const active = tabs.find((t) => t.id === requested) || tabs[0];

  useEffect(() => { window.scrollTo?.(0, 0); }, [active?.id]);
  if (!active) return <DashboardLayout title="Bookings" activeLink="Reservations"><p>You do not have access to any booking pages.</p></DashboardLayout>;
  const View = active.View;
  return (
    <DashboardLayout title="Bookings" activeLink="Reservations">
      <div className="space-y-4">
        {tabs.length > 1 && (
          <div className="am-tabs" role="tablist">
            {tabs.map((t) => (
              <button key={t.id} type="button" role="tab" aria-selected={active.id === t.id} className={active.id === t.id ? 'active' : ''}
                onClick={() => active.id !== t.id && setParams({ tab: t.id })}>{t.label}</button>
            ))}
          </div>
        )}
        <EmbeddedPages><View key={active.id} /></EmbeddedPages>
      </div>
    </DashboardLayout>
  );
};

export default BookingsPage;
