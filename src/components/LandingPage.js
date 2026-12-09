import React from 'react';
import { Link } from 'react-router-dom';
import './LandingPage.css';

function LandingPage() {
  return (
    <div className="lp">
      <div className="lp-bg" role="img" aria-label="Aerial view of Yeguaa Hotel and its courtyard" />

      <header className="lp-top">
        <img src="/logo256.png" alt="" className="lp-mark" />
        <span className="lp-name">Yeguaa</span>
      </header>

      <main className="lp-main">
        <p className="lp-kicker">Hotel Management System</p>
        <h1 className="lp-title">Yeguaa Hotel</h1>
        <div className="lp-actions">
          <Link to="/login" className="lp-btn">Log in <i className="fas fa-arrow-right" aria-hidden="true" /></Link>
          <Link to="/request-access" className="lp-link">Request access</Link>
        </div>
      </main>

      <footer className="lp-foot">Powered by Ecstasy Geospatial Services</footer>
    </div>
  );
}

export default LandingPage;
