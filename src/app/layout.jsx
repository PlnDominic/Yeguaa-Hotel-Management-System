import '@fortawesome/fontawesome-free/css/all.min.css';
import './globals.css';
import '../styles/apple.css';
import ClientProviders from './providers';

export const metadata = {
  title: 'Yeguaa Hotel Management System',
  description: 'Rooms, reservations, guests, billing, restaurant, inventory and reporting for Yeguaa Hotel.',
  manifest: '/manifest.json',
  icons: { icon: '/favicon.ico', apple: '/apple-touch-icon.png' },
};
export const viewport = { themeColor: '#000000' };

const SUPABASE_ORIGIN = (() => { try { return new URL(process.env.NEXT_PUBLIC_SUPABASE_URL).origin; } catch (e) { return null; } })();

// Runs before first paint: picks the boot-screen colours (white for the first-visit splash, otherwise the saved theme).
const BOOT_SCRIPT = `try{var d=document.documentElement,t=localStorage.getItem('color-theme')||'dark';d.dataset.boot=sessionStorage.getItem('hasSeenSplash')?t:'splash'}catch(e){}`;

export default function RootLayout({ children }) {
  return (
    <html lang="en" suppressHydrationWarning>
      <head>
        {SUPABASE_ORIGIN && <link rel="preconnect" href={SUPABASE_ORIGIN} crossOrigin="anonymous" />}
        {SUPABASE_ORIGIN && <link rel="dns-prefetch" href={SUPABASE_ORIGIN} />}
        <script dangerouslySetInnerHTML={{ __html: BOOT_SCRIPT }} />
      </head>
      <body>
        {/* Server-rendered, so something branded paints before any JavaScript arrives (slow phones, weak signal).
            Hidden by CSS as soon as the app mounts: html.hms-ready (see AppProviders). */}
        <div id="boot-shell" aria-hidden="true">
          <img src="/hotel-wordmark.png" alt="" width="1600" height="143" />
          <span className="boot-bar" />
        </div>
        <ClientProviders>{children}</ClientProviders>
      </body>
    </html>
  );
}
