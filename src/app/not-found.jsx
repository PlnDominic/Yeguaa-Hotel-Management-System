'use client';
import { clientView } from '@/lib/clientView';
const NotFound = clientView(() => import('@/components/NotFound'));
export default function NotFoundPage() { return <NotFound />; }
