import type { BookableSlotState, BookableStaffRoleId, BookableSeatState } from '../utils/bookableTemplates.ts';
import type { PayoutAccount } from './profile.ts';
import type { AuthorizedFetch, SetupResult, VendorWindow } from './setupTransport.ts';
import { reviveWelcomePage, reviveWelcomePages, welcomeBody, type WelcomeDraft, type WelcomePage, type WelcomePages } from './welcomePages.ts';

/**
 * Home, Bookings, Pass scanner, QR / NFC patches, Bands, Tickets, Partnerships, Staff,
 * Availability, Analytics, Earnings, Payouts and Settings, against the API.
 *
 * Every screen gets a function, never the token, and every response is
 * revived field by field so a server that started sending more than this
 * console shows cannot put it into state.
 */

export interface TeamSeat {
  id: string;
  personId: string;
  email: string;
  name?: string;
  role: BookableStaffRoleId;
  state: BookableSeatState;
  locationIds: string[];
  bookableIds: string[];
  invitedAt?: Date;
  inviteExpired: boolean;
  you: boolean;
}

export interface Team {
  seats: TeamSeat[];
  canInvite: BookableStaffRoleId[];
}

export interface InviteDraft {
  email: string;
  role: BookableStaffRoleId;
  locationIds: string[];
  bookableIds: string[];
}

export type SeatMoveId = 'SUSPEND_SEAT' | 'RESTORE_SEAT' | 'REVOKE_SEAT';

export interface LiveSlot {
  startsAt: Date;
  startMins: number;
  weekday: number;
  state: BookableSlotState;
  quantity: number;
  committed: number;
  remaining: number;
}

export interface WindowSlots {
  window: VendorWindow;
  timezone?: string;
  slots: LiveSlot[];
}

export type SlotMoveId = 'OPEN_SLOT' | 'CLOSE_SLOT' | 'BLOCK_SLOT';

export interface ScheduleDraft {
  weekdays: number[];
  openMins: number;
  closeMins: number;
  quantity: number;
}

export interface Analytics {
  days: number;
  requests: number;
  offers: number;
  declined: number;
  booked: number;
  winRate: number | null;
  paidCents: number;
  netCents: number;
  refunds: number;
  payAtVenueCents: number;
  checkIns: number;
  checkInGuests: number;
  top: { windowId: string; title: string; booked: number; valueCents: number }[];
}

export interface PayoutLine {
  id: string;
  title: string;
  paidAt: Date;
  status: 'completed' | 'refunded';
  amountCents: number;
  feeCents: number;
  netCents: number;
  currency: string;
  refundReason?: string;
}

export interface Payouts {
  payout?: PayoutAccount;
  totals: { netCents: number; feeCents: number; bookings: number; refunds: number };
  lines: PayoutLine[];
}

export type BookingState = 'upcoming' | 'checked_in' | 'no_show' | 'past';
export type PassState = 'ISSUED' | 'ADMITTED' | 'EXPIRED' | 'REVOKED';
export type BookingMoveId = 'CHECK_IN' | 'NO_SHOW';
export type BookingsWhen = 'upcoming' | 'past';

export interface Booking {
  id: string;
  /** A ticket the guest bought for one of the business's dates, or an accepted offer. */
  kind: 'booking' | 'ticket';
  title: string;
  where: string;
  locationId: string;
  windowId?: string;
  startsAt: Date;
  durationMins: number;
  timezone?: string;
  partySize: number;
  guestName?: string;
  note?: string;
  priceCents: number;
  payAt: 'venue' | 'bytspot';
  paid: 'paid' | 'refunded' | 'at_venue';
  state: BookingState;
  pass: PassState;
  checkedInAt?: Date;
}

export interface EarningsDay {
  date: string;
  appNetCents: number;
  venueCents: number;
  bookings: number;
}

export interface Earnings {
  days: number;
  totals: {
    appGrossCents: number;
    feeCents: number;
    appNetCents: number;
    refundedCents: number;
    venueCents: number;
    bookings: number;
  };
  daily: EarningsDay[];
  upcomingVenueCents: number;
}

export type PatchKind = 'patch' | 'partner';

export interface Patch {
  id: string;
  kind: PatchKind;
  code: string;
  /** What the QR code and the NFC tag carry. Only an https link is kept. */
  url: string;
  label: string;
  partnerName?: string;
  locationId: string;
  place: string;
  windowId?: string;
  service?: string;
  scans: number;
  lastScannedAt?: Date;
  createdAt?: Date;
  asks: number;
  bookings: number;
  bookedCents: number;
}

export interface PatchDraft {
  kind: PatchKind;
  locationId: string;
  windowId?: string;
  label: string;
  partnerName?: string;
}

export type BandTier = 'green' | 'platinum' | 'black';
export type BandState = 'assigned' | 'active' | 'lost';

export const BAND_TIERS: { id: BandTier; label: string }[] = [
  { id: 'green', label: 'Green' },
  { id: 'platinum', label: 'Platinum' },
  { id: 'black', label: 'Black' },
];

export type BandForm = 'band' | 'card' | 'event_fob' | 'key_fob' | 'epoxy';

/** The five NFC items, each for its own Discover rail. Only a band has a tier. */
export const BAND_FORMS: { id: BandForm; label: string; hint: string }[] = [
  { id: 'band', label: 'Band', hint: 'Nights out. Stays linked to its guest.' },
  { id: 'card', label: 'Card', hint: 'Stays. Free again when the stay ends.' },
  { id: 'event_fob', label: 'Event fob', hint: 'Shows and events. Free again when the show ends.' },
  { id: 'key_fob', label: 'Key fob', hint: 'Regular members. Logs their visits.' },
  { id: 'epoxy', label: 'Table tag', hint: 'Fixed to a restaurant table. Diners tap it with their phone.' },
];

export function bandFormLabel(form: BandForm): string {
  return BAND_FORMS.find((entry) => entry.id === form)?.label ?? 'Band';
}

export interface Band {
  id: string;
  /** e.g. BYT424-0301, what the chip and the printed code carry. */
  serial: string;
  form: BandForm;
  state: BandState;
  tier?: BandTier;
  vendorCode?: string;
  locationId?: string;
  place?: string;
  activatedAt?: Date;
  lostAt?: Date;
  /** First name of the guest it is linked to at the door. */
  holder?: string;
  linkedAt?: Date;
  /** When the link ends by itself: a card at the end of the stay, an event fob after the show. */
  linkedUntil?: Date;
}

/** A key fob member's visits to this business. */
export interface MemberVisits {
  visits: number;
  lastVisitAt?: Date;
}

/** An item read at the door, and what its guest holds for now, its own rail first. */
export interface BandAtDoor {
  band: Band;
  bookings: Booking[];
  member?: MemberVisits;
}

export interface BandActivation {
  /** A band number, or the link its QR code or chip carries. */
  band: string;
  form: BandForm;
  locationId: string;
  /** Required for a band. */
  tier?: BandTier;
  vendorCode?: string;
}

export interface BandEdit {
  form?: BandForm;
  locationId?: string;
  tier?: BandTier;
  /** Null clears it. */
  vendorCode?: string | null;
}

export type TicketState = 'on_sale' | 'sold_out' | 'stopped' | 'ended';

/** A date the business sells tickets for itself, paid through Stripe. */
export interface VendorTicket {
  id: string;
  locationId: string;
  place: string;
  title: string;
  details?: string;
  startsAt: Date;
  endsAt: Date;
  timezone?: string;
  priceCents: number;
  quantity: number;
  sold: number;
  state: TicketState;
  /** Where a guest opens this date to buy it. Only an https link is kept. */
  url: string;
}

export interface TicketDraft {
  locationId: string;
  title: string;
  details?: string;
  /** YYYY-MM-DD and HH:MM on the place's own clock. */
  date: string;
  startTime: string;
  endTime: string;
  priceCents: number;
  quantity: number;
}

export interface TicketEdit {
  title?: string;
  details?: string;
  priceCents?: number;
  quantity?: number;
}

export type PartyInviteState = 'PENDING' | 'ACCEPTED';

/** A host asking this business to sell tables at their Party. */
export interface PartyInvite {
  id: string;
  state: PartyInviteState;
  note?: string;
  party: { id: string; title: string; startsAt: Date; endsAt: Date; venueName: string; hostName: string; ended: boolean };
  liveSessions: number;
  /** Completed table sales on this Party owed to this business, after fees. */
  owedCents: number;
}

export type PartyTableKind = 'table' | 'after-hours';
export type BottleTerms = 'included' | 'minimum';

/** Bottles and a stretch of time this business sells on one Party. */
export interface PartyTable {
  id: string;
  name: string;
  kind: PartyTableKind;
  startsAt: Date;
  endsAt: Date;
  venueName?: string;
  bottleCount: number;
  bottleTerms: BottleTerms;
  priceCents: number;
  quantity: number;
  committed: number;
}

export interface PartyTableDraft {
  name: string;
  kind: PartyTableKind;
  /** Local date and times; an end before the start means the next day. */
  date: string;
  startTime: string;
  endTime: string;
  bottleCount: number;
  bottleTerms: BottleTerms;
  priceCents: number;
  quantity: number;
}

/** 'pending' waits for Bytspot's approval, and 'rejected' carries the reason. */
export type ActivityState = 'pending' | 'live' | 'paused' | 'rejected' | 'ended';
export type ActivityAction = 'none' | 'rsvp' | 'tickets' | 'table';

/** What is on at one of the business's places, once or every week. */
export interface Activity {
  id: string;
  /** Missing once Bytspot has unlinked the place. */
  locationId?: string;
  place: string;
  kind: string;
  title: string;
  details?: string;
  /** Its next date and times, at the place. */
  date: string;
  startTime: string;
  endTime: string;
  startsAt: string;
  endsAt: string;
  timeZone: string;
  repeatsUntil?: string;
  action: ActivityAction;
  actionUrl?: string;
  photoUrl?: string;
  state: ActivityState;
  reviewNote?: string;
}

export interface Activities {
  activities: Activity[];
  /** The places Bytspot has linked to a listing, which are the ones that can post. */
  places: { id: string; name: string }[];
}

export interface ActivityDraft {
  locationId: string;
  kind: string;
  title: string;
  details: string;
  date: string;
  startTime: string;
  endTime: string;
  repeats: boolean;
  action: ActivityAction;
  actionUrl: string;
  /** A data URI, when a photo was picked. */
  photo?: string;
}

export interface ConsoleTransport {
  welcomePages: () => Promise<SetupResult<WelcomePages>>;
  saveWelcomePage: (draft: WelcomeDraft) => Promise<SetupResult<WelcomePage>>;
  activities: () => Promise<SetupResult<Activities>>;
  createActivity: (draft: ActivityDraft) => Promise<SetupResult<Activity>>;
  editActivity: (id: string, draft: ActivityDraft) => Promise<SetupResult<Activity>>;
  removeActivity: (id: string) => Promise<SetupResult<true>>;
  patches: (kind: PatchKind) => Promise<SetupResult<Patch[]>>;
  createPatch: (draft: PatchDraft) => Promise<SetupResult<Patch>>;
  archivePatch: (id: string, kind: PatchKind) => Promise<SetupResult<true>>;
  bands: () => Promise<SetupResult<Band[]>>;
  activateBand: (draft: BandActivation) => Promise<SetupResult<{ band: Band; alreadyActive: boolean }>>;
  editBand: (id: string, edit: BandEdit) => Promise<SetupResult<Band>>;
  markBandLost: (id: string) => Promise<SetupResult<Band>>;
  tickets: () => Promise<SetupResult<VendorTicket[]>>;
  createTicket: (draft: TicketDraft) => Promise<SetupResult<VendorTicket>>;
  editTicket: (id: string, edit: TicketEdit) => Promise<SetupResult<VendorTicket>>;
  withdrawTicket: (id: string) => Promise<SetupResult<VendorTicket>>;
  partyInvites: () => Promise<SetupResult<PartyInvite[]>>;
  answerPartyInvite: (id: string, answer: 'accept' | 'decline') => Promise<SetupResult<PartyInviteState | 'DECLINED'>>;
  partyTables: (partyId: string) => Promise<SetupResult<PartyTable[]>>;
  addPartyTable: (partyId: string, draft: PartyTableDraft) => Promise<SetupResult<PartyTable>>;
  withdrawPartyTable: (id: string) => Promise<SetupResult<true>>;
  bookings: (when: BookingsWhen) => Promise<SetupResult<Booking[]>>;
  moveBooking: (id: string, operation: BookingMoveId) => Promise<SetupResult<Booking>>;
  verifyPass: (code: string) => Promise<SetupResult<Booking>>;
  readBand: (band: string) => Promise<SetupResult<BandAtDoor>>;
  linkBand: (band: string, bookingId: string) => Promise<SetupResult<Band>>;
  logVisit: (band: string) => Promise<SetupResult<{ member: MemberVisits; alreadyLogged: boolean }>>;
  earnings: (days: number) => Promise<SetupResult<Earnings>>;
  team: () => Promise<SetupResult<Team>>;
  invite: (draft: InviteDraft) => Promise<SetupResult<Team>>;
  moveSeat: (id: string, operation: SeatMoveId) => Promise<SetupResult<Team>>;
  slots: (windowId: string) => Promise<SetupResult<WindowSlots>>;
  moveSlot: (windowId: string, startsAt: Date, operation: SlotMoveId, reason?: string) => Promise<SetupResult<WindowSlots>>;
  saveSchedule: (windowId: string, schedule: ScheduleDraft) => Promise<SetupResult<WindowSlots>>;
  analytics: (days: number) => Promise<SetupResult<Analytics>>;
  payouts: () => Promise<SetupResult<Payouts>>;
  payoutDashboard: () => Promise<SetupResult<string>>;
  signOutEverywhere: () => Promise<SetupResult<true>>;
}

type Json = Record<string, unknown>;

const num = (value: unknown): number => (Number.isFinite(Number(value)) ? Number(value) : 0);
const str = (value: unknown): string => (typeof value === 'string' ? value : '');
const strings = (value: unknown): string[] => (Array.isArray(value) ? value.filter((item): item is string => typeof item === 'string') : []);
const date = (value: unknown): Date | undefined => {
  if (typeof value !== 'string') return undefined;
  const parsed = new Date(value);
  return Number.isNaN(parsed.getTime()) ? undefined : parsed;
};

const BOOKING_STATES: BookingState[] = ['upcoming', 'checked_in', 'no_show', 'past'];
const PASS_STATES: PassState[] = ['ISSUED', 'ADMITTED', 'EXPIRED', 'REVOKED'];

/** Undefined when the booking has no readable time, rather than drawing it at the epoch. */
export function reviveBooking(json: Json): Booking | undefined {
  const startsAt = date(json.startsAt);
  if (!startsAt || !str(json.id)) return undefined;
  const state = str(json.state) as BookingState;
  const pass = str(json.pass) as PassState;
  return {
    id: str(json.id),
    kind: json.kind === 'ticket' ? 'ticket' : 'booking',
    title: str(json.title) || 'Booking',
    where: str(json.where),
    locationId: str(json.locationId),
    windowId: typeof json.windowId === 'string' ? json.windowId : undefined,
    startsAt,
    durationMins: num(json.durationMins),
    timezone: typeof json.timezone === 'string' ? json.timezone : undefined,
    partySize: num(json.partySize),
    guestName: typeof json.guestName === 'string' ? json.guestName : undefined,
    note: typeof json.note === 'string' ? json.note : undefined,
    priceCents: num(json.priceCents),
    payAt: json.payAt === 'bytspot' ? 'bytspot' : 'venue',
    paid: json.paid === 'paid' || json.paid === 'refunded' ? json.paid : 'at_venue',
    state: BOOKING_STATES.includes(state) ? state : 'past',
    pass: PASS_STATES.includes(pass) ? pass : 'REVOKED',
    checkedInAt: date(json.checkedInAt),
  };
}

export function reviveBookings(json: Json): Booking[] {
  const rows = Array.isArray(json.bookings) ? (json.bookings as Json[]) : [];
  return rows.map(reviveBooking).filter((row): row is Booking => row !== undefined);
}

export function reviveEarnings(json: Json): Earnings {
  const totals = (json.totals ?? {}) as Json;
  const daily = Array.isArray(json.daily) ? (json.daily as Json[]) : [];
  return {
    days: num(json.days),
    totals: {
      appGrossCents: num(totals.appGrossCents),
      feeCents: num(totals.feeCents),
      appNetCents: num(totals.appNetCents),
      refundedCents: num(totals.refundedCents),
      venueCents: num(totals.venueCents),
      bookings: num(totals.bookings),
    },
    daily: daily
      .filter((row) => /^\d{4}-\d{2}-\d{2}$/.test(str(row.date)))
      .map((row) => ({
        date: str(row.date),
        appNetCents: num(row.appNetCents),
        venueCents: num(row.venueCents),
        bookings: num(row.bookings),
      })),
    upcomingVenueCents: num(json.upcomingVenueCents),
  };
}

/** Undefined for a patch without a code or a link that is not https: it would be unsafe to hand out. */
export function revivePatch(json: Json): Patch | undefined {
  const url = str(json.url);
  const code = str(json.code);
  if (!str(json.id) || !/^[A-Z0-9]{8}$/.test(code)) return undefined;
  try {
    if (new URL(url).protocol !== 'https:') return undefined;
  } catch {
    return undefined;
  }
  return {
    id: str(json.id),
    kind: json.kind === 'partner' ? 'partner' : 'patch',
    code,
    url,
    label: str(json.label),
    partnerName: typeof json.partnerName === 'string' ? json.partnerName : undefined,
    locationId: str(json.locationId),
    place: str(json.place),
    windowId: typeof json.windowId === 'string' ? json.windowId : undefined,
    service: typeof json.service === 'string' ? json.service : undefined,
    scans: num(json.scans),
    lastScannedAt: date(json.lastScannedAt),
    createdAt: date(json.createdAt),
    asks: num(json.asks),
    bookings: num(json.bookings),
    bookedCents: num(json.bookedCents),
  };
}

export function revivePatches(json: Json): Patch[] {
  const rows = Array.isArray(json.patches) ? (json.patches as Json[]) : [];
  return rows.map(revivePatch).filter((row): row is Patch => row !== undefined);
}

/** The refusals the API would give, checked before the round-trip. */
export function patchDraftProblems(draft: PatchDraft): string[] {
  const problems: string[] = [];
  if (!draft.locationId) problems.push('Choose one of your places');
  if (!draft.label.trim()) problems.push(draft.kind === 'partner' ? 'Say where they will use it' : 'Say where it goes');
  else if (draft.label.trim().length > 60) problems.push('Keep the label under 60 characters');
  if (draft.kind === 'partner' && !draft.partnerName?.trim()) problems.push('Name the partner');
  return problems;
}

const BAND_SERIAL = /^(BYT\d{3})-?(\d{4})(?:-?[GPB])?$/;

/**
 * The band number from a typed value, a scanned QR code or a tapped link, the
 * same way the API reads it: `https://bytspot.app/BYT424-0301-b` is BYT424-0301.
 */
export function readBandSerial(raw: string): string | undefined {
  let value = raw.trim();
  if (!value || value.length > 300) return undefined;
  if (value.includes('/')) {
    try {
      const url = new URL(/^[a-z][a-z0-9+.-]*:\/\//i.test(value) ? value : `https://${value}`);
      value = url.searchParams.get('patchId') ?? url.searchParams.get('patch') ?? url.pathname.split('/').filter(Boolean).pop() ?? '';
    } catch {
      return undefined;
    }
  }
  const match = BAND_SERIAL.exec(value.toUpperCase());
  return match ? `${match[1]}-${match[2]}` : undefined;
}

/** Undefined for a band without an id or a readable number. */
export function reviveBand(json: Json): Band | undefined {
  const serial = str(json.serial);
  if (!str(json.id) || !/^BYT\d{3}-\d{4}$/.test(serial)) return undefined;
  const tier = BAND_TIERS.find((entry) => entry.id === json.tier)?.id;
  return {
    id: str(json.id),
    serial,
    form: BAND_FORMS.find((entry) => entry.id === json.form)?.id ?? 'band',
    state: json.state === 'active' || json.state === 'lost' ? json.state : 'assigned',
    tier,
    vendorCode: typeof json.vendorCode === 'string' ? json.vendorCode : undefined,
    locationId: typeof json.locationId === 'string' ? json.locationId : undefined,
    place: typeof json.place === 'string' ? json.place : undefined,
    activatedAt: date(json.activatedAt),
    lostAt: date(json.lostAt),
    holder: typeof json.holder === 'string' && json.holder ? json.holder : undefined,
    linkedAt: date(json.linkedAt),
    linkedUntil: date(json.linkedUntil),
  };
}

export function reviveMemberVisits(json: Json): MemberVisits | undefined {
  if (typeof json.visits !== 'number' || !Number.isFinite(json.visits)) return undefined;
  return { visits: Math.max(0, Math.floor(json.visits)), lastVisitAt: date(json.lastVisitAt) };
}

/** Undefined without a readable band. Bookings that do not read are left off. */
export function reviveBandAtDoor(json: Json): BandAtDoor | undefined {
  const band = reviveBand((json.band ?? {}) as Json);
  if (!band) return undefined;
  const bookings = (Array.isArray(json.bookings) ? (json.bookings as Json[]) : [])
    .map(reviveBooking)
    .filter((row): row is Booking => row !== undefined);
  const member = json.member ? reviveMemberVisits(json.member as Json) : undefined;
  return member ? { band, bookings, member } : { band, bookings };
}

export function reviveBands(json: Json): Band[] {
  const rows = Array.isArray(json.bands) ? (json.bands as Json[]) : [];
  return rows.map(reviveBand).filter((row): row is Band => row !== undefined);
}

/** The refusals the API would give, checked before the round-trip. */
export function bandActivationProblems(draft: BandActivation): string[] {
  const problems: string[] = [];
  if (!readBandSerial(draft.band)) problems.push('Enter a band number like BYT424-0301, or scan the band');
  if (!draft.locationId) problems.push('Choose one of your places');
  if (draft.form === 'band' && !draft.tier) problems.push('Choose a tier for the band');
  if ((draft.vendorCode?.trim().length ?? 0) > 40) problems.push('Keep your code under 40 characters');
  return problems;
}

const TICKET_STATES: TicketState[] = ['on_sale', 'sold_out', 'stopped', 'ended'];

/** Undefined for a ticket without an id, readable times or an https link. */
export function reviveTicket(json: Json): VendorTicket | undefined {
  const startsAt = date(json.startsAt);
  const endsAt = date(json.endsAt);
  const url = str(json.url);
  if (!str(json.id) || !startsAt || !endsAt) return undefined;
  try {
    if (new URL(url).protocol !== 'https:') return undefined;
  } catch {
    return undefined;
  }
  const state = str(json.state) as TicketState;
  return {
    id: str(json.id),
    locationId: str(json.locationId),
    place: str(json.place),
    title: str(json.title) || 'Ticket',
    details: typeof json.details === 'string' && json.details ? json.details : undefined,
    startsAt,
    endsAt,
    timezone: typeof json.timezone === 'string' ? json.timezone : undefined,
    priceCents: num(json.priceCents),
    quantity: num(json.quantity),
    sold: num(json.sold),
    state: TICKET_STATES.includes(state) ? state : 'ended',
    url,
  };
}

export function reviveTickets(json: Json): VendorTicket[] {
  const rows = Array.isArray(json.tickets) ? (json.tickets as Json[]) : [];
  return rows.map(reviveTicket).filter((row): row is VendorTicket => row !== undefined);
}

/** The refusals the API would give, checked before the round-trip. */
export function ticketDraftProblems(draft: TicketDraft): string[] {
  const problems: string[] = [];
  if (!draft.locationId) problems.push('Choose one of your places');
  if (!draft.title.trim()) problems.push('Name the date, like Sunday buffet');
  else if (draft.title.trim().length > 80) problems.push('Keep the name under 80 characters');
  if ((draft.details?.trim().length ?? 0) > 500) problems.push('Keep the details under 500 characters');
  if (!/^\d{4}-\d{2}-\d{2}$/.test(draft.date)) problems.push('Choose a date');
  if (!/^\d{2}:\d{2}$/.test(draft.startTime) || !/^\d{2}:\d{2}$/.test(draft.endTime)) problems.push('Choose when it starts and ends');
  if (!Number.isInteger(draft.priceCents) || draft.priceCents < 100) problems.push('Charge at least $1');
  else if (draft.priceCents > 1_000_000) problems.push('Charge at most $10,000');
  if (!Number.isInteger(draft.quantity) || draft.quantity < 1 || draft.quantity > 2000) problems.push('Sell between 1 and 2000');
  return problems;
}

const ACTIVITY_STATES: ActivityState[] = ['pending', 'live', 'paused', 'rejected', 'ended'];
const ACTIVITY_ACTIONS: ActivityAction[] = ['none', 'rsvp', 'tickets', 'table'];

/** Undefined for an activity without an id or readable times. */
export function reviveActivity(json: Json): Activity | undefined {
  const some = (value: unknown) => str(value) || undefined;
  if (!str(json.id) || !date(json.startsAt) || !date(json.endsAt)) return undefined;
  const state = str(json.state) as ActivityState;
  const action = str(json.action) as ActivityAction;
  return {
    id: str(json.id),
    locationId: some(json.locationId),
    place: str(json.place),
    kind: str(json.kind),
    title: str(json.title) || 'Activity',
    details: some(json.details),
    date: str(json.date),
    startTime: str(json.startTime),
    endTime: str(json.endTime),
    startsAt: str(json.startsAt),
    endsAt: str(json.endsAt),
    timeZone: str(json.timezone) || 'America/New_York',
    repeatsUntil: date(json.repeatsUntil) ? str(json.repeatsUntil) : undefined,
    action: ACTIVITY_ACTIONS.includes(action) ? action : 'none',
    actionUrl: some(json.actionUrl),
    photoUrl: /^https:\/\//.test(str(json.photoUrl)) ? str(json.photoUrl) : undefined,
    state: ACTIVITY_STATES.includes(state) ? state : 'pending',
    reviewNote: some(json.reviewNote),
  };
}

export function reviveActivities(json: Json): Activities {
  const rows = Array.isArray(json.activities) ? (json.activities as Json[]) : [];
  const places = Array.isArray(json.places) ? (json.places as Json[]) : [];
  return {
    activities: rows.map(reviveActivity).filter((row): row is Activity => row !== undefined),
    places: places.filter((place) => str(place.id)).map((place) => ({ id: str(place.id), name: str(place.name) })),
  };
}

/** What is missing, checked before the round-trip. The API checks the rest, and drink deals. */
export function activityDraftProblems(draft: ActivityDraft, isNew: boolean): string[] {
  const problems: string[] = [];
  const needsLink = draft.action === 'rsvp' || draft.action === 'tickets';
  if (isNew && !draft.photo) problems.push('Add a photo');
  if (!draft.locationId) problems.push('Choose one of your places');
  if (draft.title.trim().length < 3) problems.push('Name it, like DJ Kay all night');
  if (!/^\d{4}-\d{2}-\d{2}$/.test(draft.date)) problems.push('Choose a date');
  if (!/^\d{2}:\d{2}$/.test(draft.startTime) || !/^\d{2}:\d{2}$/.test(draft.endTime)) problems.push('Choose when it starts and ends');
  if (needsLink && !/^https:\/\/\S+\.\S+/.test(draft.actionUrl.trim())) problems.push('Paste the full https link the button opens');
  return problems;
}

const INVITE_STATES: PartyInviteState[] = ['PENDING', 'ACCEPTED'];

export function revivePartyInvite(json: Json): PartyInvite | undefined {
  const party = (json.party ?? {}) as Json;
  const startsAt = date(party.startsAt);
  const endsAt = date(party.endsAt);
  const state = str(json.state) as PartyInviteState;
  if (!str(json.id) || !str(party.id) || !startsAt || !endsAt || !INVITE_STATES.includes(state)) return undefined;
  return {
    id: str(json.id),
    state,
    note: typeof json.note === 'string' && json.note ? json.note : undefined,
    party: {
      id: str(party.id),
      title: str(party.title) || 'Party',
      startsAt,
      endsAt,
      venueName: str(party.venueName),
      hostName: str(party.hostName) || 'A Bytspot host',
      ended: party.ended === true,
    },
    liveSessions: num(json.liveSessions),
    owedCents: num(json.owedCents),
  };
}

export function revivePartyInvites(json: Json): PartyInvite[] {
  const rows = Array.isArray(json.invites) ? (json.invites as Json[]) : [];
  return rows.map(revivePartyInvite).filter((row): row is PartyInvite => row !== undefined);
}

export function revivePartyTable(json: Json): PartyTable | undefined {
  const startsAt = date(json.startsAt);
  const endsAt = date(json.endsAt);
  if (!str(json.id) || !startsAt || !endsAt) return undefined;
  return {
    id: str(json.id),
    name: str(json.name) || 'Table',
    kind: json.kind === 'after-hours' ? 'after-hours' : 'table',
    startsAt,
    endsAt,
    venueName: typeof json.venueName === 'string' && json.venueName ? json.venueName : undefined,
    bottleCount: num(json.bottleCount),
    bottleTerms: json.bottleTerms === 'minimum' ? 'minimum' : 'included',
    priceCents: num(json.priceCents),
    quantity: num(json.quantity),
    committed: num(json.committed),
  };
}

export function revivePartyTables(json: Json): PartyTable[] {
  const rows = Array.isArray(json.sessions) ? (json.sessions as Json[]) : [];
  return rows.map(revivePartyTable).filter((row): row is PartyTable => row !== undefined);
}

/** Local wall-clock times to instants; an end at or before the start rolls to the next day. */
export function partyTableTimes(draft: Pick<PartyTableDraft, 'date' | 'startTime' | 'endTime'>): { startsAt: Date; endsAt: Date } | undefined {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(draft.date) || !/^\d{2}:\d{2}$/.test(draft.startTime) || !/^\d{2}:\d{2}$/.test(draft.endTime)) return undefined;
  const startsAt = new Date(`${draft.date}T${draft.startTime}`);
  const endsAt = new Date(`${draft.date}T${draft.endTime}`);
  if (Number.isNaN(startsAt.getTime()) || Number.isNaN(endsAt.getTime())) return undefined;
  if (endsAt <= startsAt) endsAt.setDate(endsAt.getDate() + 1);
  return { startsAt, endsAt };
}

/** The refusals the API would give, checked before the round-trip. */
export function partyTableDraftProblems(draft: PartyTableDraft): string[] {
  const problems: string[] = [];
  if (!draft.name.trim()) problems.push('Name the table, like Front booth');
  else if (draft.name.trim().length > 80) problems.push('Keep the name under 80 characters');
  if (!partyTableTimes(draft)) problems.push('Choose a date and when it starts and ends');
  if (!Number.isInteger(draft.bottleCount) || draft.bottleCount < 0 || draft.bottleCount > 200) problems.push('Bottles must be between 0 and 200');
  else if (draft.bottleTerms === 'minimum' && draft.bottleCount === 0) problems.push('A bottle minimum needs at least one bottle');
  if (!Number.isInteger(draft.priceCents) || draft.priceCents < 1) problems.push('Charge at least $0.01');
  else if (draft.priceCents > 10_000_000) problems.push('Charge at most $100,000');
  if (!Number.isInteger(draft.quantity) || draft.quantity < 1 || draft.quantity > 500) problems.push('Sell between 1 and 500');
  return problems;
}

export function reviveTeam(json: Json): Team {
  const seats = Array.isArray(json.seats) ? (json.seats as Json[]) : [];
  return {
    seats: seats.map((seat) => ({
      id: str(seat.id),
      personId: str(seat.personId),
      email: str(seat.email),
      name: typeof seat.name === 'string' ? seat.name : undefined,
      role: str(seat.role) as BookableStaffRoleId,
      state: str(seat.state) as BookableSeatState,
      locationIds: strings(seat.locationIds),
      bookableIds: strings(seat.bookableIds),
      invitedAt: date(seat.invitedAt),
      inviteExpired: seat.inviteExpired === true,
      you: seat.you === true,
    })),
    canInvite: strings(json.canInvite) as BookableStaffRoleId[],
  };
}

function reviveWindow(json: Json): VendorWindow {
  return {
    id: str(json.id),
    skuTemplateId: str(json.skuTemplateId),
    title: str(json.title) || str(json.skuTemplateId),
    domain: str(json.domain),
    locationId: str(json.locationId),
    weekdays: Array.isArray(json.weekdays) ? json.weekdays.map(Number).filter(Number.isInteger) : [],
    openMins: num(json.openMins),
    closeMins: num(json.closeMins),
    quantity: num(json.quantity),
    priceCents: num(json.priceCents),
    maxGuests: num(json.maxGuests),
    durationMins: typeof json.durationMins === 'number' ? json.durationMins : undefined,
    intent: str(json.intent) || 'request',
    published: json.published === true,
    coverUrl: typeof json.coverUrl === 'string' ? json.coverUrl : undefined,
  };
}

export function reviveSlots(json: Json): WindowSlots {
  const slots = Array.isArray(json.slots) ? (json.slots as Json[]) : [];
  return {
    window: reviveWindow((json.window ?? {}) as Json),
    timezone: typeof json.timezone === 'string' ? json.timezone : undefined,
    slots: slots
      .map((slot) => ({
        startsAt: date(slot.startsAt),
        startMins: num(slot.startMins),
        weekday: num(slot.weekday),
        state: str(slot.state) as BookableSlotState,
        quantity: num(slot.quantity),
        committed: num(slot.committed),
        remaining: num(slot.remaining),
      }))
      .filter((slot): slot is LiveSlot => slot.startsAt !== undefined),
  };
}

export function reviveAnalytics(json: Json): Analytics {
  const top = Array.isArray(json.top) ? (json.top as Json[]) : [];
  return {
    days: num(json.days),
    requests: num(json.requests),
    offers: num(json.offers),
    declined: num(json.declined),
    booked: num(json.booked),
    winRate: json.winRate === null || json.winRate === undefined ? null : num(json.winRate),
    paidCents: num(json.paidCents),
    netCents: num(json.netCents),
    refunds: num(json.refunds),
    payAtVenueCents: num(json.payAtVenueCents),
    checkIns: num(json.checkIns),
    checkInGuests: num(json.checkInGuests),
    top: top.map((row) => ({
      windowId: str(row.windowId),
      title: str(row.title),
      booked: num(row.booked),
      valueCents: num(row.valueCents),
    })),
  };
}

function revivePayout(raw: unknown): PayoutAccount | undefined {
  if (!raw || typeof raw !== 'object') return undefined;
  const payout = raw as Json;
  if (typeof payout.reference !== 'string') return undefined;
  return {
    reference: payout.reference,
    status: payout.status === 'active' || payout.status === 'restricted' ? payout.status : 'pending',
    last4: typeof payout.last4 === 'string' ? payout.last4 : undefined,
    detail: typeof payout.detail === 'string' ? payout.detail : undefined,
  };
}

export function revivePayouts(json: Json): Payouts {
  const totals = (json.totals ?? {}) as Json;
  const lines = Array.isArray(json.lines) ? (json.lines as Json[]) : [];
  return {
    payout: revivePayout(json.payout),
    totals: {
      netCents: num(totals.netCents),
      feeCents: num(totals.feeCents),
      bookings: num(totals.bookings),
      refunds: num(totals.refunds),
    },
    lines: lines.map((line) => ({
      id: str(line.id),
      title: str(line.title),
      paidAt: date(line.paidAt) ?? new Date(0),
      status: line.status === 'refunded' ? 'refunded' : 'completed',
      amountCents: num(line.amountCents),
      feeCents: num(line.feeCents),
      netCents: num(line.netCents),
      currency: str(line.currency) || 'usd',
      refundReason: typeof line.refundReason === 'string' ? line.refundReason : undefined,
    })),
  };
}

const PASS_QR_PREFIX = 'BYTSPOT-PASS:';

/** A typed code (any case, spaces or dashes) or a scanned pass QR, as the 8-character code. */
export function readPassCode(raw: string): string | undefined {
  let value = raw.trim().toUpperCase();
  if (value.startsWith(PASS_QR_PREFIX)) value = value.slice(PASS_QR_PREFIX.length);
  value = value.replace(/[\s-]/g, '');
  return /^[A-Z0-9]{8}$/.test(value) ? value : undefined;
}

/** Whether two instants fall on the same calendar day where the place is. */
export function sameLocalDay(a: Date, b: Date, timezone?: string): boolean {
  const day = (at: Date) => {
    try {
      return at.toLocaleDateString('en-CA', { timeZone: timezone });
    } catch {
      return at.toLocaleDateString('en-CA');
    }
  };
  return day(a) === day(b);
}

/** Only an https link to the processor is opened; anything else is refused. */
export function safeDashboardUrl(raw: unknown): string | undefined {
  if (typeof raw !== 'string') return undefined;
  try {
    const url = new URL(raw);
    return url.protocol === 'https:' && /(^|\.)stripe\.com$/.test(url.hostname) ? url.toString() : undefined;
  } catch {
    return undefined;
  }
}

export function formatCents(cents: number, currency = 'usd'): string {
  return new Intl.NumberFormat('en-US', { style: 'currency', currency: currency.toUpperCase() }).format(cents / 100);
}

async function readJson(response: Response): Promise<Json> {
  try {
    return (await response.json()) as Json;
  } catch {
    return {};
  }
}

export function httpConsoleTransport(authorized: AuthorizedFetch): ConsoleTransport {
  const send = async <T,>(path: string, init: RequestInit, map: (json: Json) => T | undefined): Promise<SetupResult<T>> => {
    const response = await authorized(path, init);
    const json = await readJson(response);
    if (!response.ok) {
      const blockers = Array.isArray(json.blockers) ? strings(json.blockers) : undefined;
      return { status: response.status, blockers };
    }
    const value = map(json);
    return value === undefined ? { status: 502, blockers: ['That did not load. Try again'] } : { status: response.status, value };
  };
  const post = (body: unknown) => ({
    method: 'POST' as const,
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  });
  const get = { method: 'GET' as const };
  const windowPath = (id: string) => `/vendor/windows/${encodeURIComponent(id)}`;

  const booking = (json: Json) => reviveBooking((json.booking ?? {}) as Json);
  const ticket = (json: Json) => reviveTicket((json.ticket ?? {}) as Json);
  const activity = (json: Json) => reviveActivity((json.activity ?? {}) as Json);
  const activityBody = (draft: ActivityDraft) => post({
    locationId: draft.locationId,
    kind: draft.kind,
    title: draft.title.trim(),
    ...(draft.details.trim() ? { details: draft.details.trim() } : {}),
    date: draft.date,
    startTime: draft.startTime,
    endTime: draft.endTime,
    repeats: draft.repeats,
    action: draft.action,
    ...(draft.action === 'rsvp' || draft.action === 'tickets' ? { actionUrl: draft.actionUrl.trim() } : {}),
    ...(draft.photo ? { photo: draft.photo } : {}),
  });

  return {
    welcomePages: () => send('/vendor/welcome-pages', get, reviveWelcomePages),
    saveWelcomePage: (draft) => send('/vendor/welcome-pages', post(welcomeBody(draft)), (json) => reviveWelcomePage((json.page ?? {}) as Json)),
    activities: () => send('/vendor/activities', get, reviveActivities),
    createActivity: (draft) => send('/vendor/activities', activityBody(draft), activity),
    editActivity: (id, draft) => send(`/vendor/activities/${encodeURIComponent(id)}`, activityBody(draft), activity),
    removeActivity: (id) => send(`/vendor/activities/${encodeURIComponent(id)}/remove`, post({}), () => true as const),
    patches: (kind) => send(`/vendor/patches?kind=${encodeURIComponent(kind)}`, get, revivePatches),
    createPatch: (draft) =>
      send(
        '/vendor/patches',
        post({
          kind: draft.kind,
          locationId: draft.locationId,
          label: draft.label.trim(),
          ...(draft.windowId ? { windowId: draft.windowId } : {}),
          ...(draft.kind === 'partner' && draft.partnerName?.trim() ? { partnerName: draft.partnerName.trim() } : {}),
        }),
        (json) => revivePatch((json.patch ?? {}) as Json),
      ),
    archivePatch: (id, kind) => send(`/vendor/patches/${encodeURIComponent(id)}/archive`, post({ kind }), () => true as const),
    bands: () => send('/vendor/bands', get, reviveBands),
    activateBand: (draft) =>
      send(
        '/vendor/bands/activate',
        post({
          band: draft.band.trim(),
          form: draft.form,
          locationId: draft.locationId,
          ...(draft.tier ? { tier: draft.tier } : {}),
          ...(draft.vendorCode?.trim() ? { vendorCode: draft.vendorCode.trim() } : {}),
        }),
        (json) => {
          const band = reviveBand((json.band ?? {}) as Json);
          return band ? { band, alreadyActive: json.alreadyActive === true } : undefined;
        },
      ),
    editBand: (id, edit) =>
      send(
        `/vendor/bands/${encodeURIComponent(id)}`,
        post({
          ...(edit.form ? { form: edit.form } : {}),
          ...(edit.locationId ? { locationId: edit.locationId } : {}),
          ...(edit.tier ? { tier: edit.tier } : {}),
          ...(edit.vendorCode !== undefined ? { vendorCode: edit.vendorCode?.trim() || null } : {}),
        }),
        (json) => reviveBand((json.band ?? {}) as Json),
      ),
    markBandLost: (id) => send(`/vendor/bands/${encodeURIComponent(id)}/lost`, post({}), (json) => reviveBand((json.band ?? {}) as Json)),
    tickets: () => send('/vendor/tickets', get, reviveTickets),
    createTicket: (draft) =>
      send(
        '/vendor/tickets',
        post({
          locationId: draft.locationId,
          title: draft.title.trim(),
          ...(draft.details?.trim() ? { details: draft.details.trim() } : {}),
          date: draft.date,
          startTime: draft.startTime,
          endTime: draft.endTime,
          priceCents: draft.priceCents,
          quantity: draft.quantity,
        }),
        ticket,
      ),
    editTicket: (id, edit) =>
      send(
        `/vendor/tickets/${encodeURIComponent(id)}`,
        post({
          ...(edit.title !== undefined ? { title: edit.title.trim() } : {}),
          ...(edit.details !== undefined ? { details: edit.details.trim() } : {}),
          ...(edit.priceCents !== undefined ? { priceCents: edit.priceCents } : {}),
          ...(edit.quantity !== undefined ? { quantity: edit.quantity } : {}),
        }),
        ticket,
      ),
    withdrawTicket: (id) => send(`/vendor/tickets/${encodeURIComponent(id)}/withdraw`, post({}), ticket),
    partyInvites: () => send('/vendor/party-invites', get, revivePartyInvites),
    answerPartyInvite: (id, answer) =>
      send(`/vendor/party-invites/${encodeURIComponent(id)}/${answer}`, post({}), (json) => {
        const state = str(json.state);
        return state === 'PENDING' || state === 'ACCEPTED' || state === 'DECLINED' ? state : undefined;
      }),
    partyTables: (partyId) => send(`/vendor/parties/${encodeURIComponent(partyId)}/sessions`, get, revivePartyTables),
    addPartyTable: async (partyId, draft) => {
      const times = partyTableTimes(draft);
      if (!times) return { status: 400, blockers: ['Choose a date and when it starts and ends'] };
      const response = await authorized(
        `/vendor/parties/${encodeURIComponent(partyId)}/sessions`,
        post({
          name: draft.name.trim(),
          kind: draft.kind,
          startsAt: times.startsAt.toISOString(),
          endsAt: times.endsAt.toISOString(),
          bottleCount: draft.bottleCount,
          bottleTerms: draft.bottleTerms,
          priceCents: draft.priceCents,
          quantity: draft.quantity,
        }),
      );
      const json = await readJson(response);
      if (!response.ok) {
        // A refused draft names every field at once rather than a blocker.
        const issues = Array.isArray(json.issues) ? (json.issues as Json[]).map((issue) => str(issue.message)).filter(Boolean) : [];
        const blockers = Array.isArray(json.blockers) ? strings(json.blockers) : [];
        return { status: response.status, blockers: issues.length ? issues : blockers.length ? blockers : undefined };
      }
      const table = revivePartyTable(json);
      return table ? { status: response.status, value: table } : { status: 502, blockers: ['That did not load. Try again'] };
    },
    withdrawPartyTable: (id) => send(`/vendor/sessions/${encodeURIComponent(id)}`, { method: 'DELETE' }, () => true as const),
    bookings: (when) => send(`/vendor/bookings?when=${encodeURIComponent(when)}`, get, reviveBookings),
    moveBooking: (id, operation) => send(`/vendor/bookings/${encodeURIComponent(id)}/state`, post({ operation }), booking),
    verifyPass: (code) => send('/vendor/passes/verify', post({ code }), booking),
    readBand: (band) => send('/vendor/passes/band', post({ band: band.trim() }), reviveBandAtDoor),
    linkBand: (band, bookingId) =>
      send('/vendor/passes/band/link', post({ band: band.trim(), bookingId }), (json) => reviveBand((json.band ?? {}) as Json)),
    logVisit: (band) =>
      send('/vendor/passes/band/visit', post({ band: band.trim() }), (json) => {
        const member = reviveMemberVisits((json.member ?? {}) as Json);
        return member ? { member, alreadyLogged: json.alreadyLogged === true } : undefined;
      }),
    earnings: (days) => send(`/vendor/earnings?days=${encodeURIComponent(String(days))}`, get, reviveEarnings),
    team: () => send('/vendor/seats', get, reviveTeam),
    invite: (draft) => send('/vendor/seats', post(draft), reviveTeam),
    moveSeat: (id, operation) => send(`/vendor/seats/${encodeURIComponent(id)}/state`, post({ operation }), reviveTeam),
    slots: (windowId) => send(`${windowPath(windowId)}/slots`, get, reviveSlots),
    moveSlot: (windowId, startsAt, operation, reason) =>
      send(`${windowPath(windowId)}/slots`, post({ startsAt: startsAt.toISOString(), operation, reason }), reviveSlots),
    saveSchedule: (windowId, schedule) => send(`${windowPath(windowId)}/schedule`, post(schedule), reviveSlots),
    analytics: (days) => send(`/vendor/analytics?days=${encodeURIComponent(String(days))}`, get, reviveAnalytics),
    payouts: () => send('/vendor/payouts', get, revivePayouts),
    payoutDashboard: () => send('/vendor/payouts/dashboard', post({}), (json) => safeDashboardUrl(json.url)),
    signOutEverywhere: async () => {
      const response = await authorized('/vendor/auth/sign-out-everywhere', post({}));
      return response.ok ? { status: response.status, value: true } : { status: response.status, blockers: ['That did not go through. Try again'] };
    },
  };
}

/** In memory, for the demo build only. Holds no seeded businesses or people. */
export function demoConsoleTransport(): ConsoleTransport {
  let team: Team = { seats: [], canInvite: ['manager', 'staff', 'door', 'serviceProvider'] };
  const empty: Analytics = {
    days: 30, requests: 0, offers: 0, declined: 0, booked: 0, winRate: null,
    paidCents: 0, netCents: 0, refunds: 0, payAtVenueCents: 0, checkIns: 0, checkInGuests: 0, top: [],
  };
  return {
    activities: async () => ({ status: 200, value: { activities: [], places: [] } }),
    createActivity: async () => ({ status: 409, blockers: ['Activities are not available in the demo build'] }),
    editActivity: async () => ({ status: 404, blockers: ['That activity is not here'] }),
    removeActivity: async () => ({ status: 404, blockers: ['That activity is not here'] }),
    welcomePages: async () => ({ status: 200, value: { pages: [], approved: true } }),
    saveWelcomePage: async (draft) => ({ status: 200, value: { ...welcomeBody(draft), url: 'https://api.bytspot.app/welcome/DEMO2345', views: 0 } }),
    patches: async () => ({ status: 200, value: [] }),
    createPatch: async () => ({ status: 409, blockers: ['Patches are not available in the demo build'] }),
    archivePatch: async () => ({ status: 404, blockers: ['That patch is not here'] }),
    bands: async () => ({ status: 200, value: [] }),
    activateBand: async () => ({ status: 404, blockers: ['Bands are not available in the demo build'] }),
    editBand: async () => ({ status: 404, blockers: ['That band is not here'] }),
    markBandLost: async () => ({ status: 404, blockers: ['That band is not here'] }),
    tickets: async () => ({ status: 200, value: [] }),
    createTicket: async () => ({ status: 409, blockers: ['Tickets are not available in the demo build'] }),
    editTicket: async () => ({ status: 404, blockers: ['That ticket is not here'] }),
    withdrawTicket: async () => ({ status: 404, blockers: ['That ticket is not here'] }),
    partyInvites: async () => ({ status: 200, value: [] }),
    answerPartyInvite: async () => ({ status: 404, blockers: ['That request is not here'] }),
    partyTables: async () => ({ status: 404, blockers: ['That party is not here'] }),
    addPartyTable: async () => ({ status: 404, blockers: ['That party is not here'] }),
    withdrawPartyTable: async () => ({ status: 404, blockers: ['That table is not here'] }),
    bookings: async () => ({ status: 200, value: [] }),
    moveBooking: async () => ({ status: 404, blockers: ['That booking is not here'] }),
    verifyPass: async () => ({ status: 404, blockers: ['No booking here has that pass'] }),
    readBand: async () => ({ status: 404, blockers: ['Bands are not available in the demo build'] }),
    linkBand: async () => ({ status: 404, blockers: ['Bands are not available in the demo build'] }),
    logVisit: async () => ({ status: 404, blockers: ['Bands are not available in the demo build'] }),
    earnings: async (days) => ({
      status: 200,
      value: {
        days,
        totals: { appGrossCents: 0, feeCents: 0, appNetCents: 0, refundedCents: 0, venueCents: 0, bookings: 0 },
        daily: [],
        upcomingVenueCents: 0,
      },
    }),
    team: async () => ({ status: 200, value: team }),
    invite: async (draft) => {
      team = {
        ...team,
        seats: [
          ...team.seats,
          {
            id: `demo_seat_${team.seats.length + 1}`,
            personId: `demo_person_${team.seats.length + 1}`,
            email: draft.email,
            role: draft.role,
            state: 'INVITED',
            locationIds: draft.locationIds,
            bookableIds: draft.bookableIds,
            invitedAt: new Date(),
            inviteExpired: false,
            you: false,
          },
        ],
      };
      return { status: 201, value: team };
    },
    moveSeat: async (id, operation) => {
      const to: BookableSeatState = operation === 'SUSPEND_SEAT' ? 'SUSPENDED' : operation === 'RESTORE_SEAT' ? 'ACTIVE' : 'REVOKED';
      team = {
        ...team,
        seats: team.seats.map((seat) => (seat.id === id ? { ...seat, state: to } : seat)).filter((seat) => seat.state !== 'REVOKED'),
      };
      return { status: 200, value: team };
    },
    slots: async () => ({ status: 404, blockers: ['Publish a service to see its times'] }),
    moveSlot: async () => ({ status: 404, blockers: ['Publish a service to see its times'] }),
    saveSchedule: async () => ({ status: 404, blockers: ['Publish a service to see its times'] }),
    analytics: async (days) => ({ status: 200, value: { ...empty, days } }),
    payouts: async () => ({ status: 200, value: { totals: { netCents: 0, feeCents: 0, bookings: 0, refunds: 0 }, lines: [] } }),
    payoutDashboard: async () => ({ status: 409, blockers: ['Finish payout setup first'] }),
    signOutEverywhere: async () => ({ status: 204, value: true }),
  };
}
