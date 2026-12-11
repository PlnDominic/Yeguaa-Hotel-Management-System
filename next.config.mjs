import { fileURLToPath } from 'node:url';

/** @type {import('next').NextConfig} */
const nextConfig = {
  reactStrictMode: true,
  // The ported UI is plain JS/JSX; lint noise should not block production builds.
  eslint: { ignoreDuringBuilds: true },
  // The Rooms page was removed; old bookmarks land on the dashboard.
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
