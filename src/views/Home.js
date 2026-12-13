import React, { useEffect } from 'react';
import { useNavigate } from 'react-router-dom';
import { useUser } from '../context/UserContext';

const Home = () => {
    const navigate = useNavigate();
    const { user } = useUser();

    useEffect(() => {
        console.log('Home component: checking user state:', user ? 'authenticated' : 'not authenticated');
        
        // If user is already logged in, redirect to dashboard
        if (user) {
            console.log('User is authenticated, redirecting to dashboard');
            navigate(user.role === 'accountant' ? '/accounting' : '/dashboard');
        } else {
            // Otherwise redirect to landing page
            console.log('User is not authenticated, redirecting to landing page');
            navigate('/landing');
        }
    }, [user, navigate]);

    // Nothing to show: this route only forwards to the dashboard or landing page.
    return <div className="min-h-screen bg-gray-100 dark:bg-gray-900" aria-hidden="true" />;
};

export default Home;
