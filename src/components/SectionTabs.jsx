import React from 'react';
import { useNavigate, useLocation } from 'react-router-dom';
import { useUser } from '../context/UserContext';

// Pages that used to be separate sidebar entries now live under one entry as tabs.
const GROUPS = {
  guests: [
    { label: 'Guests', path: '/guests' },
    { label: 'Profiles', path: '/guest-profiles' },
  ],
  billing: [
    { label: 'Invoices', path: '/billing' },
    { label: 'Revenue', path: '/revenue', managersOnly: true },
  ],
};

export default function SectionTabs({ group }) {
  const navigate = useNavigate();
  const { pathname } = useLocation();
  const { user } = useUser();
  const manager = user?.role === 'admin' || user?.role === 'manager';
  const tabs = (GROUPS[group] || []).filter((t) => !t.managersOnly || manager);
  if (tabs.length < 2) return null;
  return (
    <div className="am-tabs" role="tablist">
      {tabs.map((t) => (
        <button key={t.path} type="button" role="tab" aria-selected={pathname === t.path}
          className={pathname === t.path ? 'active' : ''} onClick={() => pathname !== t.path && navigate(t.path)}>
          {t.label}
        </button>
      ))}
    </div>
  );
}
