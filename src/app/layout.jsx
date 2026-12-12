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

export default function RootLayout({ children }) {
  return (
    <html lang="en" suppressHydrationWarning>
      <head>
        {SUPABASE_ORIGIN && <link rel="preconnect" href={SUPABASE_ORIGIN} crossOrigin="anonymous" />}
        {SUPABASE_ORIGIN && <link rel="dns-prefetch" href={SUPABASE_ORIGIN} />}
      </head>
      <body>
        <ClientProviders>{children}</ClientProviders>
      </body>
    </html>
  );
}
