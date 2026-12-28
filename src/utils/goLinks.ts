/**
 * Printed and on-screen codes use this address, not bytspot.app. An iPhone
 * that scans a bytspot.app code opens the App Clip, which only knows party,
 * sale and business links and says "Link not in use" for anything else.
 */
export const GO_ORIGIN = 'https://go.bytspot.app';

/** The page a traveler plate's code opens. */
export const stayLink = (code: string): string => `${GO_ORIGIN}/stay/${code}`;
