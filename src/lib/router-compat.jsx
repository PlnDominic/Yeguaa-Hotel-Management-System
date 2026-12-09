'use client';
// Minimal react-router-dom compatibility layer on top of next/navigation, so the
// business-logic components ported from the original CRA app keep working unchanged.
import React, { useCallback, useEffect, useMemo } from 'react';
import NextLink from 'next/link';
import { useRouter, usePathname, useSearchParams as useNextSearchParams, useParams as useNextParams } from 'next/navigation';

export const Link = React.forwardRef(function Link({ to, replace, children, ...rest }, ref) {
  return <NextLink ref={ref} href={typeof to === 'string' ? to : to?.pathname || '/'} replace={replace} {...rest}>{children}</NextLink>;
});
export const NavLink = Link;

export function useNavigate() {
  const router = useRouter();
  return useCallback((to, opts = {}) => {
    if (typeof to === 'number') return to < 0 ? router.back() : router.forward();
    const href = typeof to === 'string' ? to : to?.pathname || '/';
    return opts.replace ? router.replace(href) : router.push(href);
  }, [router]);
}

export function useLocation() {
  const pathname = usePathname();
  const sp = useNextSearchParams();
  const search = sp?.toString() ? `?${sp.toString()}` : '';
  return useMemo(() => ({ pathname: pathname || '/', search, hash: '', state: null, key: pathname + search }), [pathname, search]);
}

export function useSearchParams() {
  const sp = useNextSearchParams();
  const router = useRouter();
  const pathname = usePathname();
  const setSp = useCallback((next) => {
    const params = new URLSearchParams(next);
    router.push(`${pathname}${params.toString() ? `?${params}` : ''}`);
  }, [router, pathname]);
  return [sp || new URLSearchParams(), setSp];
}

export const useParams = () => useNextParams() || {};

export function Navigate({ to, replace }) {
  const navigate = useNavigate();
  useEffect(() => { navigate(to, { replace: !!replace }); }, [navigate, to, replace]);
  return null;
}
