import { dayKey, promoKindLabel, promoTime } from '../promo/promoText.ts';

export type StayGroup = 'eat' | 'drinks' | 'events' | 'day' | 'night';
export type StayFilter = 'all' | StayGroup;
type Action = { label: string; url: string };
type Near = { address: string | null; lat: number; lng: number; miles: number; minutes: number; mode: 'walk' | 'drive'; groups: StayGroup[]; photoUrl: string | null; action: Action | null };
export type StayActivity = Near & {
  id: string; source: 'promo' | 'ticketmaster'; kind: string; title: string; details: string | null; venueName: string;
  startsAt: string; endsAt: string | null; timeKnown: boolean; timeZone: string; price: string | null; moreDates: number;
};
export type StayPlace = Near & { id: string; name: string; category: string };
export type Stay = { area: string; timeZone: string; activities: StayActivity[]; places: StayPlace[] };

export const STAY_FILTERS: [StayFilter, string][] = [
  ['all', 'All'], ['eat', 'Eat & Brunch'], ['drinks', 'Drinks & Lounges'], ['events', 'Parties & Events'], ['day', 'Day Spots'], ['night', 'Night Spots'],
];
/** How many activities to swipe through. The rest are under See all. */
export const SWIPE_LIMIT = 10;
export const PLACES_SHOWN = 5;

/** The code in /stay/<code>, or null. */
export function stayCodeFromPath(pathname: string): string | null {
  const match = /^\/stay\/([A-Za-z0-9]{1,40})\/?$/.exec(pathname);
  return match ? match[1].toUpperCase() : null;
}

export type Daypart = 'morning' | 'afternoon' | 'evening';
const hourAt = (at: Date, timeZone: string): number => Number(new Intl.DateTimeFormat('en-US', { timeZone, hour: 'numeric', hourCycle: 'h23' }).format(at));

export function daypart(now: Date, timeZone: string): Daypart {
  const hour = hourAt(now, timeZone);
  return hour >= 5 && hour < 11 ? 'morning' : hour >= 11 && hour < 17 ? 'afternoon' : 'evening';
}

const PART_WORDS: Record<Daypart, string> = { morning: 'This morning', afternoon: 'This afternoon', evening: 'Tonight' };
/** The time of day, unless the guest asked for the other half of it. */
export const stayHeading = (area: string, part: Daypart, filter: StayFilter = 'all'): string => (
  `${filter === 'day' ? 'Day spots' : filter === 'night' ? 'Night spots' : PART_WORDS[part]} in ${area}`
);

/** "On now · until 2 AM", "Tonight · 7 PM" or "Tue, Dec 29 · 7 PM", at the venue. */
export function stayWhen(activity: Pick<StayActivity, 'startsAt' | 'endsAt' | 'timeKnown' | 'timeZone'>, now: Date): string {
  const { startsAt, endsAt, timeKnown, timeZone } = activity;
  const start = new Date(startsAt);
  if (start <= now) return endsAt ? `On now · until ${promoTime(endsAt, timeZone)}` : 'On now';
  const day = dayKey(start, timeZone) !== dayKey(now, timeZone)
    ? new Intl.DateTimeFormat('en-US', { timeZone, weekday: 'short', month: 'short', day: 'numeric' }).format(start)
    : timeKnown && hourAt(start, timeZone) >= 17 ? 'Tonight' : 'Today';
  return timeKnown ? `${day} · ${promoTime(startsAt, timeZone)}` : day;
}

export const travelText = ({ miles, minutes, mode }: Pick<Near, 'miles' | 'minutes' | 'mode'>): string => `${miles < 0.1 ? 'Under 0.1' : miles} mi · about ${minutes} min ${mode}`;

const EVENT_LABELS: Record<string, string> = { concert: 'Concert', comedy: 'Comedy', art: 'Arts & theater', sports: 'Sports', food: 'Food' };
export const activityLabel = ({ source, kind }: Pick<StayActivity, 'source' | 'kind'>): string => (source === 'promo' ? promoKindLabel(kind) : EVENT_LABELS[kind] ?? 'Event');

const PLACE_LABELS: Record<string, string> = {
  restaurant: 'Restaurant', cafe: 'Café', coffee: 'Coffee', market: 'Food hall', bar: 'Bar', club: 'Club', music: 'Live music', entertainment: 'Theater & comedy',
  event: 'Event venue', attraction: 'Attraction', museum: 'Museum', tour: 'Tour', park: 'Park', outdoor: 'Outdoors', sports: 'Sports', retail: 'Shop',
};
export const placeLabel = (category: string): string => PLACE_LABELS[category] ?? 'Place';

const inFilter = (item: { groups: StayGroup[] }, filter: StayFilter): boolean => filter === 'all' || item.groups.includes(filter);

/** What is on under a filter, soonest first. A promo stays until it ends; a ticketed show goes once it starts. */
export function activitiesFor(activities: StayActivity[], filter: StayFilter, now: Date): StayActivity[] {
  return activities.filter((activity) => inFilter(activity, filter) && new Date(activity.endsAt ?? activity.startsAt) > now);
}

/** The few to swipe through: one for each venue, so no place fills the row. */
export function swipeable(activities: StayActivity[]): StayActivity[] {
  const venues = new Set<string>();
  return activities.filter(({ venueName }) => {
    const venue = venueName.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ').trim();
    return !venues.has(venue) && venues.add(venue);
  }).slice(0, SWIPE_LIMIT);
}

/** Opening hours aren't known, so what usually suits the time of day leads. */
const SUITS: Record<Daypart, string[]> = {
  morning: ['coffee', 'cafe', 'market', 'park', 'outdoor', 'museum', 'attraction'],
  afternoon: ['restaurant', 'coffee', 'cafe', 'market', 'park', 'outdoor', 'museum', 'attraction', 'tour', 'sports', 'retail'],
  evening: ['restaurant', 'bar', 'club', 'music', 'entertainment', 'event'],
};

/** Places under a filter: what suits the time of day first, then nearest. */
export function placesFor(places: StayPlace[], filter: StayFilter, part: Daypart): StayPlace[] {
  const later = (place: StayPlace) => (SUITS[part].includes(place.category) ? 0 : 1);
  return places.filter((place) => inFilter(place, filter)).sort((a, b) => later(a) - later(b) || a.miles - b.miles);
}

/** The lists of places to show. By day, All ends with somewhere for tonight, so a guest who scans over breakfast sees both. */
export function placeLists(places: StayPlace[], filter: StayFilter, part: Daypart): { title: string; places: StayPlace[] }[] {
  const found = placesFor(places, filter, part);
  if (filter !== 'all' || part === 'evening') return [{ title: 'Places nearby', places: found }];
  return [
    { title: 'Places nearby', places: found.filter((place) => !place.groups.includes('night')) },
    { title: 'For tonight', places: found.filter((place) => place.groups.includes('night')) },
  ];
}
