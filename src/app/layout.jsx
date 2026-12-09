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

export default function RootLayout({ children }) {
  return (
    <html lang="en" suppressHydrationWarning>
      <body><ClientProviders>{children}</ClientProviders></body>
    </html>
  );
}
