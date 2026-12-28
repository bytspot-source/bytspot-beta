import { GO_ORIGIN } from '../utils/goLinks.ts';

export type TvPromo = {
  id: string; kind: string; title: string; details: string | null; startsAt: string; endsAt: string; timeZone: string;
  photoUrl: string | null; actionLabel: string | null;
};
export type TvPlay = { playId: string; promoId: string; startedAt: string; durationMs: number };
export type TvSlide = { key: string; type: 'promo'; promo: TvPromo } | { key: 'coming-up'; type: 'coming-up'; promos: TvPromo[] } | { key: 'bytspot'; type: 'bytspot' };

export const SLIDE_MS = 15_000;
export const SYNC_MS = 60_000;
/** Waiting for its code to be typed in, a TV asks more often. */
export const PAIRING_SYNC_MS = 10_000;
/** The most plays the API takes in one call. */
export const PLAYS_PER_SYNC = 100;
/** About a day of slides, so a TV that is offline for long can't fill its storage. */
export const PLAYS_KEPT = 6_000;

/** The loop: each promo that has not ended, what is coming up, then Bytspot. */
export function slidesFor(promos: TvPromo[], now: Date): TvSlide[] {
  const on = promos.filter((promo) => new Date(promo.endsAt) > now);
  const later = on.filter((promo) => new Date(promo.startsAt) > now);
  return [
    ...on.map((promo): TvSlide => ({ key: promo.id, type: 'promo', promo })),
    ...(later.length > 1 ? [{ key: 'coming-up', type: 'coming-up', promos: later.slice(0, 5) } as const] : []),
    { key: 'bytspot', type: 'bytspot' },
  ];
}

/** The slide after `key`. One that has gone, because its promo ended, starts the loop again. */
export function slideAfter(slides: TvSlide[], key: string | null): TvSlide {
  const at = slides.findIndex((slide) => slide.key === key);
  return slides[(at + 1) % slides.length];
}

/** Adds a play, dropping the oldest once the queue is full. */
export function queuePlay(queue: TvPlay[], play: TvPlay): TvPlay[] {
  return [...queue, play].slice(-PLAYS_KEPT);
}

/** What is left once the API has taken `sent`. Plays added meanwhile stay. */
export function withoutSent(queue: TvPlay[], sent: TvPlay[]): TvPlay[] {
  const done = new Set(sent.map((play) => play.playId));
  return queue.filter((play) => !done.has(play.playId));
}

export const promoLink = (id: string): string => `${GO_ORIGIN}/promo/${encodeURIComponent(id)}?s=tv`;
