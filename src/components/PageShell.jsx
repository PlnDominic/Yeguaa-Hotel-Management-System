import React, { createContext, useContext } from 'react';
import DashboardLayout from './DashboardLayout';

const EmbeddedContext = createContext(false);

/** Wrap pages shown inside another page (the Bookings tabs) so they do not draw a second sidebar and navbar. */
export const EmbeddedPages = ({ children }) => <EmbeddedContext.Provider value>{children}</EmbeddedContext.Provider>;

/** A page's layout: the full dashboard shell on its own, just its content when embedded. */
const PageShell = (props) => (useContext(EmbeddedContext) ? <>{props.children}</> : <DashboardLayout {...props} />);

export default PageShell;
