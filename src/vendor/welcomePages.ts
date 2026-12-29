/** A host's welcome page, and the Wi-Fi code printed beside it. */

export interface Favorite {
  name: string;
  note: string;
}

export interface WelcomeDraft {
  locationId: string;
  title: string;
  welcome: string;
  checkIn: string;
  houseRules: string;
  checkOut: string;
  phone: string;
  favorites: Favorite[];
  published: boolean;
}

export interface WelcomePage extends WelcomeDraft {
  url: string;
  views: number;
}

export interface WelcomePages {
  pages: WelcomePage[];
  /** Guests can open a page only once Bytspot has approved the business. */
  approved: boolean;
}

export const FAVORITE_LIMIT = 8;

type Json = Record<string, unknown>;
const str = (value: unknown): string => (typeof value === 'string' ? value : '');

export function blankWelcomeDraft(place: { id: string; label: string; phone?: string }): WelcomeDraft {
  return {
    locationId: place.id, title: place.label, welcome: '', checkIn: '', houseRules: '', checkOut: '',
    phone: place.phone ?? '', favorites: [], published: true,
  };
}

/** Undefined without a link to print, rather than a card with a dead code. */
export function reviveWelcomePage(json: Json): WelcomePage | undefined {
  if (!str(json.locationId) || !/^https:\/\//.test(str(json.url))) return undefined;
  const favorites = Array.isArray(json.favorites) ? (json.favorites as Json[]) : [];
  return {
    locationId: str(json.locationId),
    url: str(json.url),
    title: str(json.title),
    welcome: str(json.welcome),
    checkIn: str(json.checkIn),
    houseRules: str(json.houseRules),
    checkOut: str(json.checkOut),
    phone: str(json.phone),
    favorites: favorites.map((item) => ({ name: str(item?.name), note: str(item?.note) })).filter((item) => item.name),
    published: json.published === true,
    views: Number(json.views) || 0,
  };
}

export function reviveWelcomePages(json: Json): WelcomePages {
  const pages = Array.isArray(json.pages) ? (json.pages as Json[]) : [];
  return {
    pages: pages.map(reviveWelcomePage).filter((page): page is WelcomePage => Boolean(page)),
    approved: json.approved === true,
  };
}

/** Only what the API stores, named one by one, so nothing typed for the Wi-Fi code can travel with it. */
export function welcomeBody(draft: WelcomeDraft): WelcomeDraft {
  return {
    locationId: draft.locationId,
    title: draft.title.trim(),
    welcome: draft.welcome.trim(),
    checkIn: draft.checkIn.trim(),
    houseRules: draft.houseRules.trim(),
    checkOut: draft.checkOut.trim(),
    phone: draft.phone.trim(),
    favorites: draft.favorites
      .map((item) => ({ name: item.name.trim(), note: item.note.trim() }))
      .filter((item) => item.name),
    published: draft.published,
  };
}

export function welcomeDraftProblems(draft: WelcomeDraft): string[] {
  const problems: string[] = [];
  if (!draft.title.trim()) problems.push('Give the page a name');
  if (draft.favorites.some((item) => !item.name.trim() && item.note.trim())) problems.push('Name each favorite place');
  return problems;
}

export interface WifiDetails {
  name: string;
  /** Empty for a network with no password. */
  password: string;
}

const escapeWifi = (value: string) => value.replace(/([\\;,":])/g, '\\$1');

/** What a phone camera reads to join the network. Undefined until there is a name. */
export function wifiCode({ name, password }: WifiDetails): string | undefined {
  if (!name.trim()) return undefined;
  return password
    ? `WIFI:T:WPA;S:${escapeWifi(name)};P:${escapeWifi(password)};;`
    : `WIFI:T:nopass;S:${escapeWifi(name)};;`;
}

export function wifiProblems({ name, password }: WifiDetails): string[] {
  if (!name.trim()) return password ? ['Enter the Wi-Fi name too'] : [];
  return password && password.length < 8 ? ['A Wi-Fi password has at least 8 characters'] : [];
}
