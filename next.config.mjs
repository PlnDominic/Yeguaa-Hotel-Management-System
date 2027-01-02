import { fileURLToPath } from 'node:url';

// Security headers for every page and API route.
// The Supabase origin is baked in at build time (same moment NEXT_PUBLIC_* values are read). If it is not set the
// connection rule falls back to any https/wss host rather than blocking the app.
const supabaseOrigin = (() => { try { return new URL(process.env.NEXT_PUBLIC_SUPABASE_URL).origin; } catch (e) { return null; } })();
const isDev = process.env.NODE_ENV !== 'production';
const contentSecurityPolicy = [
  "default-src 'self'",
  // Next.js needs inline scripts to start the app; no third-party script origins are allowed.
  `script-src 'self' 'unsafe-inline'${isDev ? " 'unsafe-eval'" : ''}`,
  "style-src 'self' 'unsafe-inline'",
  `img-src 'self' data: blob: https://images.unsplash.com${supabaseOrigin ? ` ${supabaseOrigin}` : ' https:'}`,
  "font-src 'self' data:",
  `connect-src 'self'${supabaseOrigin ? ` ${supabaseOrigin} ${supabaseOrigin.replace(/^http/, 'ws')}` : ' https: wss:'}${isDev ? ' ws: http:' : ''}`,
  "worker-src 'self'",
  "manifest-src 'self'",
  // The Reports page prints its PDF from a hidden frame that holds the file itself (a blob: address).
  "frame-src 'self' blob:",
  "object-src 'none'",
  "base-uri 'self'",
  "form-action 'self'",
  "frame-ancestors 'none'",
].join('; ');

const securityHeaders = [
  { key: 'Content-Security-Policy', value: contentSecurityPolicy },
  { key: 'X-Frame-Options', value: 'DENY' },
  { key: 'X-Content-Type-Options', value: 'nosniff' },
  { key: 'Referrer-Policy', value: 'strict-origin-when-cross-origin' },
  { key: 'Permissions-Policy', value: 'camera=(), microphone=(), geolocation=(), payment=(), usb=()' },
  { key: 'Strict-Transport-Security', value: 'max-age=63072000; includeSubDomains' },
];

/** @type {import('next').NextConfig} */
const nextConfig = {
  reactStrictMode: true,
  // Drop console.log/debug from production bundles (console.error/warn are kept).
  compiler: { removeConsole: process.env.NODE_ENV === 'production' ? { exclude: ['error', 'warn'] } : false },
  // Lint errors fail the build (warnings do not): see .eslintrc.json.
  eslint: { ignoreDuringBuilds: false },
  // The Rooms page was removed; old bookmarks land on the dashboard.
  async headers() {
    return [
      { source: '/:path*', headers: securityHeaders },
      // The service worker must always be re-checked, or a bad version could stay on phones for a day.
      { source: '/service-worker.js', headers: [{ key: 'Cache-Control', value: 'no-cache, max-age=0' }] },
      { source: '/api/:path*', headers: [{ key: 'Cache-Control', value: 'no-store' }] },
    ];
  },
  async redirects() { return [{ source: '/rooms', destination: '/dashboard', permanent: false }]; },
  webpack: (config) => {
    // Browser-only code paths guard their own use of these Node modules.
    config.resolve.fallback = { ...config.resolve.fallback, fs: false, path: false, crypto: false };
    // Keep the existing `react-router-dom` imports working on top of next/navigation.
    config.resolve.alias = {
      ...config.resolve.alias,
      'react-router-dom': fileURLToPath(new URL('./src/lib/router-compat.jsx', import.meta.url)),
    };
    return config;
  },
};
export default nextConfig;
