export const PROMO_ACTION_LABELS = { none: 'No button', rsvp: 'RSVP', tickets: 'Get tickets', table: 'Request a table' } as const;
export type PromoAction = keyof typeof PROMO_ACTION_LABELS;
export type PromoDraft = {
  id?: string; venueId: string; venueName: string; kind: string; title: string; details: string;
  /** datetime-local values, in this computer's time. */
  starts: string; ends: string; action: PromoAction; actionUrl: string; repeats: boolean;
};
export type PromoSave = {
  id?: string; venueId: string; kind: string; title: string; details?: string; startsAt: string; endsAt: string; action: PromoAction; actionUrl?: string; repeats: boolean;
};

/** An ISO time as a datetime-local value. */
export function localInput(iso: string): string {
  const date = new Date(iso);
  return new Date(date.getTime() - date.getTimezoneOffset() * 60_000).toISOString().slice(0, 16);
}

/** What to send, or the first thing to fix. The API checks the same rules, and drink deals. */
export function promoSave(draft: PromoDraft, now: Date): { value: PromoSave } | { problem: string } {
  const start = new Date(draft.starts);
  const end = new Date(draft.ends);
  const needsLink = draft.action === 'rsvp' || draft.action === 'tickets';
  if (!draft.venueId) return { problem: 'Pick the place.' };
  if (draft.title.trim().length < 3) return { problem: 'Enter a title.' };
  if (!draft.starts || Number.isNaN(start.getTime())) return { problem: 'Enter the start time.' };
  if (!draft.ends || Number.isNaN(end.getTime())) return { problem: 'Enter the end time.' };
  if (end <= start) return { problem: 'The end must be after the start.' };
  if (end <= now) return { problem: 'That end time has passed.' };
  if (end.getTime() - start.getTime() > 16 * 3_600_000) return { problem: 'A promo can run up to 16 hours. Add one for each night.' };
  if (needsLink && !/^https:\/\/\S+\.\S+/.test(draft.actionUrl.trim())) return { problem: 'Paste the full https link this button opens.' };
  return { value: {
    ...(draft.id ? { id: draft.id } : {}), venueId: draft.venueId, kind: draft.kind, title: draft.title.trim(),
    ...(draft.details.trim() ? { details: draft.details.trim() } : {}),
    startsAt: start.toISOString(), endsAt: end.toISOString(), action: draft.action, repeats: draft.repeats,
    ...(needsLink ? { actionUrl: draft.actionUrl.trim() } : {}),
  } };
}
