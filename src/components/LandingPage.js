import React from 'react';
import { Link } from 'react-router-dom';
import { useUser } from '../context/UserContext';
import HotelWordmark from './HotelWordmark';
import './LandingPage.css';

function LandingPage() {
  const { user } = useUser();
  // Already signed in: go straight to the first screen instead of bouncing through /login (a blank flash)
  const loginTo = user ? (user.passwordChangeRequired ? '/change-password' : '/time-attendance') : '/login';
  return (
    <div className="lp">
      <img className="lp-bg" src="/hotel-hero.webp" width={1039} height={1280} alt="" fetchPriority="high" />
      <div className="lp-shade" aria-hidden="true" />

      <main className="lp-main">
        <h1 className="lp-title"><HotelWordmark className="lp-mark" /></h1>
        <div className="lp-actions">
          <Link to={loginTo} className="lp-btn">Log in</Link>
          <Link to="/request-access" className="lp-link">Request access</Link>
        </div>
      </main>

      <footer className="lp-foot">Powered by <a href="https://www.ecstasytechnologies.com" target="_blank" rel="noopener noreferrer">Ecstasy Technologies</a></footer>
    </div>
  );
}

export default LandingPage;
