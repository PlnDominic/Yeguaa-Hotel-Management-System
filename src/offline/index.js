// Offline mode (service worker + local queue) from the Yeguaa build is not ported yet.
// These no-op stubs keep the call sites in the ported code working; replace them when
// offline support is added to Yeguaa HMS.
export const getOfflineState = () => ({ queued: 0 });
export const clearOfflineData = () => {};
export const enqueueSms = async () => ({ queued: false });
export const listNeedsAttention = async () => [];
export const discardEntry = async () => {};
export const retryEntry = async () => {};
