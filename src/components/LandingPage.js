import React from 'react';
import { Link } from 'react-router-dom';
import HotelWordmark from './HotelWordmark';
import './LandingPage.css';

function LandingPage() {
  return (
    <div className="lp">
      <main className="lp-main">
        <section className="lp-copy">
          <p className="lp-eyebrow">Hotel management system</p>
          <h1 className="lp-title"><HotelWordmark className="lp-mark" /></h1>
          <p className="lp-lede">Rooms, restaurant, bar, pool and accounts, all in one place for the Yeguaa team.</p>
          <div className="lp-actions">
            <Link to="/login" className="lp-btn">Log in</Link>
            <Link to="/request-access" className="lp-link">Request access</Link>
          </div>
          <ul className="lp-points" aria-label="What the system covers">
            <li>Front desk</li>
            <li>Restaurant &amp; bar</li>
            <li>Pool</li>
            <li>Accounts</li>
          </ul>
        </section>

        <figure className="lp-photo">
          <img src="/hotel-hero.webp" width={1039} height={1280} alt="The Yeguaa Hotel courtyard with its fountain, red roofs and gold trim, seen from above" fetchPriority="high" />
          <figcaption>The courtyard</figcaption>
        </figure>
      </main>

      <footer className="lp-foot">Powered by <a href="https://www.ecstasytechnologies.com" target="_blank" rel="noopener noreferrer">Ecstasy Technologies</a></footer>
    </div>
  );
}

export default LandingPage;
