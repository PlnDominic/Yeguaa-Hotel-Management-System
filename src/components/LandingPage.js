import React from 'react';
import { Link } from 'react-router-dom';
import HotelWordmark from './HotelWordmark';
import './LandingPage.css';

function LandingPage() {
  return (
    <div className="lp">
      <main className="lp-main">
        <section className="lp-copy">
          <h1 className="lp-title"><HotelWordmark className="lp-mark" /></h1>
          <p className="lp-lede">Rooms, restaurant, bar, supermarket and accounts, all in one place for the Yeguaa team.</p>
          <div className="lp-actions">
            <Link to="/login" className="lp-btn">Log in</Link>
            <Link to="/request-access" className="lp-link">Request access</Link>
          </div>
        </section>

        <div className="lp-arch" role="img" aria-label="The Yeguaa Hotel courtyard with its fountain, seen from above" />
      </main>

      <footer className="lp-foot">Powered by <a href="https://www.ecstasytechnologies.com" target="_blank" rel="noopener noreferrer">Ecstasy Technologies</a></footer>
    </div>
  );
}

export default LandingPage;
