import React, { createContext, useState, useContext, useEffect, useRef } from 'react';
import { useNavigate } from 'react-router-dom';
import { toast } from 'react-hot-toast';
import { clearOfflineData, readStoredAuthUser } from '../offline';
import supabase, { clearSessionReadCache } from '../supabaseClient';
import { loadStaffUser } from '../services/staffSession';

const UserContext = createContext();

export const UserProvider = ({ children }) => {
    const navigate = useNavigate();
    const [user, setUser] = useState(null);
    const [permissions, setPermissions] = useState([]); // New state for user permissions
    const [loading, setLoading] = useState(true); // Start with loading true
    const [error, setError] = useState(null);
    const userRevision = useRef(0);
    const signingOut = useRef(false);

    // Simulate fetching permissions based on user role
    const fetchPermissionsForRole = async (role) => {
        // In a real application, this would be an API call to fetch permissions
        // based on the user's role or specific user ID.
        return new Promise(resolve => {
            setTimeout(() => {
                switch (role) {
                    case 'admin':
                        resolve(['manage_users', 'manage_settings', 'view_reports', 'edit_content', 'access_admin_dashboard']);
                        break;
                    case 'staff':
                        resolve(['view_reports', 'edit_content', 'access_staff_dashboard']);
                        break;
                    case 'guest':
                        resolve(['view_content']);
                        break;
                    default:
                        resolve([]);
                }
            }, 100); // Simulate network delay
        });
    };

    const setCurrentUser = async (userData) => {
        const revision = ++userRevision.current;
        setUser(userData);

        if (userData) {
            // If userData already contains permissions, use them. Otherwise, fetch.
            let userPermissions = userData.permissions || [];
            if (!userData.permissions && userData.role) {
                userPermissions = await fetchPermissionsForRole(userData.role);
            }
            if (userRevision.current === revision) setPermissions(userPermissions);
        } else {
            setPermissions([]);
            localStorage.removeItem('currentUser');
            clearSessionReadCache();
            clearOfflineData();
        }
    };

    // Simple navigation helper
    const navigateTo = (path) => {
        navigate(path);
    };

    // Logout user
    const logoutUser = async (destination = '/landing') => {
        if (signingOut.current) return;
        signingOut.current = true;
        try {
            const { error: signOutError } = await supabase.auth.signOut({ scope: 'local' });
            if (signOutError) throw signOutError;
            await setCurrentUser(null);
            navigate(destination, { replace: true });
        } catch (signOutError) {
            console.error('Sign-out failed:', signOutError);
            const { data: { session }, error: sessionError } = await supabase.auth.getSession();
            if (!session && !sessionError) {
                await setCurrentUser(null);
                navigate(destination, { replace: true });
                toast.error('Signed out on this device. The server could not confirm sign-out.');
            } else {
                toast.error('Could not sign out. Check your connection and try again.');
            }
        } finally {
            signingOut.current = false;
        }
    };

    // Helper function to determine redirect path based on role and department
    const getRedirectPath = (userData) => {
        return userData.passwordChangeRequired ? '/change-password' : '/time-attendance';
    };

    // Login user
    const loginUser = async (userData) => {
        console.log('Logging in user:', userData);
        setLoading(true);
        setError(null);
        try {
            await setCurrentUser(userData); // setCurrentUser now handles permission fetching
            const redirectPath = getRedirectPath(userData);
            navigate(redirectPath);
        } catch (err) {
            console.error('Login error:', err);
            setError('Failed to log in. Please try again.');
            setCurrentUser(null);
        } finally {
            setLoading(false);
        }
    };

    // Error during login
    const loginError = (err) => {
        setError(err);
        setCurrentUser(null);
    };

    // Function to refresh current user data and permissions
    const refreshCurrentUser = async () => {
        if (user && user.id) {
            setLoading(true);
            setError(null);
            try {
                const revision = userRevision.current;
                const { data, error: authError } = await supabase.auth.getUser();
                if (authError) throw authError;
                clearSessionReadCache();
                const updatedUser = await loadStaffUser(data.user);
                if (userRevision.current === revision) await setCurrentUser(updatedUser);
            } catch (err) {
                console.error('Error refreshing user:', err);
                setError('Failed to refresh user data.');
                // Optionally, log out if refresh fails critically
                // logoutUser();
            } finally {
                setLoading(false);
            }
        }
    };

    useEffect(() => {
        let disposed = false;
        const revision = userRevision.current;
        const isCurrent = () => !disposed && revision === userRevision.current;
        const { data: { subscription } } = supabase.auth.onAuthStateChange((event) => {
            if (event === 'SIGNED_OUT') void setCurrentUser(null);
        });

        const restoreUser = async () => {
            try {
                localStorage.removeItem('currentUser');
                // Offline (or the network drops mid-start): trust the session kept on this device and load the
                // staff profile from the saved copy. It is re-checked with the server as soon as we are back online.
                const offlineNow = typeof navigator !== 'undefined' && navigator.onLine === false;
                let authUser = null;
                if (offlineNow) {
                    authUser = readStoredAuthUser();
                    if (!authUser) return;
                } else {
                    try {
                        const { data: { session }, error: sessionError } = await supabase.auth.getSession();
                        if (sessionError) throw sessionError;
                        if (!session || !isCurrent()) return;
                        const { data, error: authError } = await supabase.auth.getUser();
                        if (authError) throw authError;
                        authUser = data.user;
                    } catch (netErr) {
                        const networkProblem = /fetch|network|retry|retries|timeout/i.test(`${netErr?.name} ${netErr?.message}`);
                        authUser = networkProblem ? readStoredAuthUser() : null;
                        if (!authUser) throw netErr;
                    }
                }
                const restoredUser = await loadStaffUser(authUser);
                if (isCurrent()) await setCurrentUser(restoredUser);
            } catch (err) {
                if (isCurrent()) {
                    console.error('Error validating the saved session:', err);
                    await setCurrentUser(null);
                    setError('Failed to restore session.');
                }
            } finally {
                if (!disposed) setLoading(false);
            }
        };

        restoreUser();
        return () => {
            disposed = true;
            subscription.unsubscribe();
        };
    // eslint-disable-next-line react-hooks/exhaustive-deps -- intentional: runs on the listed triggers only
    }, []);

    return (
        <UserContext.Provider value={{
            user,
            currentUser: user, // Add currentUser alias for backward compatibility
            permissions, // Provide permissions
            loading,
            setLoading,
            setCurrentUser,
            navigateTo,
            logoutUser,
            loginUser,
            loginError,
            refreshCurrentUser, // Provide refresh function
            error
        }}>
            {children}
        </UserContext.Provider>
    );
};

export const useUser = () => {
    const context = useContext(UserContext);
    if (!context) {
        throw new Error('useUser must be used within a UserProvider');
    }
    return context;
};
