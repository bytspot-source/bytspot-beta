export type PromoKind = 'dj' | 'live_music' | 'food' | 'game_night' | 'theme_night' | 'event';
export const PROMO_KIND_LABELS: Record<PromoKind, string> = {
  dj: 'DJ', live_music: 'Live music', food: 'Food special', game_night: 'Game night', theme_night: 'Theme night', event: 'Event',
};
export const promoKindLabel = (kind: string): string => PROMO_KIND_LABELS[kind as PromoKind] ?? 'Tonight';

/** The id in /promo/<id>, or null. */
export function promoIdFromPath(pathname: string): string | null {
  const match = /^\/promo\/([A-Za-z0-9_-]{1,64})\/?$/.exec(pathname);
  return match ? match[1] : null;
}

/** "10 PM" or "9:30 PM", at the venue. */
export function promoTime(iso: string, timeZone: string): string {
  return new Intl.DateTimeFormat('en-US', { timeZone, hour: 'numeric', minute: '2-digit' }).format(new Date(iso))
    .replace(':00', '').replace(/\s/g, ' ');
}

export const dayKey = (date: Date, timeZone: string) => new Intl.DateTimeFormat('en-CA', { timeZone }).format(date);

/** "Today · 10 PM–2 AM" or "Fri, Jan 15 · 10 PM–2 AM", at the venue. */
export function promoWhen(promo: { startsAt: string; endsAt: string; timeZone: string }, now: Date): string {
  const { startsAt, endsAt, timeZone } = promo;
  const start = new Date(startsAt);
  const day = start <= now ? 'On now' : dayKey(start, timeZone) === dayKey(now, timeZone) ? 'Today'
    : new Intl.DateTimeFormat('en-US', { timeZone, weekday: 'short', month: 'short', day: 'numeric' }).format(start);
  return `${day} · ${promoTime(startsAt, timeZone)}–${promoTime(endsAt, timeZone)}`;
}

/** "Every Friday until May 21", at the venue. A weekly one stops when its last time is over. */
export function promoWeekly(promo: { startsAt: string; endsAt: string; timeZone: string }, repeatsUntil: string): string {
  const { startsAt, endsAt, timeZone } = promo;
  const last = new Date(new Date(repeatsUntil).getTime() - (new Date(endsAt).getTime() - new Date(startsAt).getTime()));
  const say = (at: Date, options: Intl.DateTimeFormatOptions) => new Intl.DateTimeFormat('en-US', { timeZone, ...options }).format(at);
  return `Every ${say(new Date(startsAt), { weekday: 'long' })} until ${say(last, { month: 'short', day: 'numeric' })}`;
}

/** Apple Maps on an Apple phone, Google Maps anywhere else. */
export function directionsUrl(place: { name: string; address: string | null; lat: number; lng: number }, isApple: boolean): string {
  const query = encodeURIComponent([place.name, place.address].filter(Boolean).join(', '));
  return isApple ? `https://maps.apple.com/?q=${query}&ll=${place.lat},${place.lng}` : `https://www.google.com/maps/search/?api=1&query=${query}`;
}
