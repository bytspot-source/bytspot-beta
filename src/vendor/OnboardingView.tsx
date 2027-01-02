import { useMemo, useState } from 'react';
import type { BookableLocationKindId } from '../utils/bookableTemplates.ts';
import {
  canAdvanceOnboarding,
  nextOnboardingItem,
  onboardingHeadline,
  onboardingItems,
  onboardingProgress,
  type OnboardingItem,
} from './onboarding.ts';
import type { GeocodeCandidate } from './geocoding.ts';
import { LocationForm } from './LocationForm.tsx';
import { MediaPicker } from './MediaPicker.tsx';
import type { MediaTransport } from './mediaTransport.ts';
import { PendingChanges } from './PendingChanges.tsx';
import { payoutIsUsable, payoutNeedsOwner, type ProfileEdit, type VendorProfile } from './profile.ts';
import type { VendorSession } from './seller.ts';
import type { AuthorizedFetch } from './setupTransport.ts';
import { getBusinessKind, getVendorBookableType, listBusinessKinds, staffRoleLabel, type VendorBusinessMode } from './vendorConsole.ts';

export interface OnboardingViewProps {
  session: VendorSession;
  profile: VendorProfile;
  /** Rejected edits come back as blockers rather than being applied. */
  onEdit: (edit: ProfileEdit) => void;
  onStartPayout: () => void;
  onWithdraw: (changeId: string) => void;
  onGeocode: (query: string, kind: BookableLocationKindId) => Promise<GeocodeCandidate[]>;
  blockers: string[];
  busy: boolean;
  media: MediaTransport;
  authorizedFetch?: AuthorizedFetch;
}

/**
 * The gate a business passes through on the way to going live: one card, one
 * open question at a time. It reads the seller rather than tracking a position,
 * so closing a location puts an item back and satisfying one takes it away
 * without anything being reset.
 */
export function OnboardingView({
  session,
  profile,
  onEdit,
  onStartPayout,
  onWithdraw,
  onGeocode,
  blockers,
  busy,
  media,
  authorizedFetch,
}: OnboardingViewProps) {
  const { seller } = session;
  const items = useMemo(() => onboardingItems(seller), [seller]);
  const progress = onboardingProgress(seller);
  const copy = onboardingHeadline(seller);
  const next = nextOnboardingItem(seller);
  const canAdvance = canAdvanceOnboarding(session);
  const settingUp = seller.state === 'DRAFT' || seller.state === 'PENDING';

  return (
    <>
      <section className="vendor-card vendor-setup">
        <h2 className="vendor-setup-title">{copy?.title ?? 'Set up'}</h2>
        <p className="vendor-muted">{copy?.body}</p>
        {seller.state === 'SUSPENDED' && seller.pausedReason ? <p className="vendor-muted">Reason from Bytspot: {seller.pausedReason}</p> : null}

        {copy?.checklist ? (
          <div className="vendor-progress">
            <progress value={progress.done} max={progress.total} aria-label="Setup progress" />
            <span className="vendor-muted">
              {progress.done} of {progress.total}
            </span>
          </div>
        ) : null}

        {!canAdvance ? (
          <p className="vendor-muted">
            A {staffRoleLabel(session.seat.role)} seat can see this but cannot change it. The owner or a manager finishes it.
          </p>
        ) : null}

        {blockers.length > 0 ? (
          <ul className="vendor-reasons" role="alert">
            {blockers.map((blocker) => (
              <li key={blocker} className="vendor-reason-fixable">
                {blocker}
              </li>
            ))}
          </ul>
        ) : null}

        <PendingChanges changes={profile.pendingChanges ?? []} busy={busy} onWithdraw={canAdvance ? onWithdraw : undefined} />

        {copy?.checklist ? (
          <ol className="vendor-setup-list">
            {items.map((item, index) => (
              <SetupRow
                key={item.requirement.id}
                number={index + 1}
                item={item}
                session={session}
                profile={profile}
                open={canAdvance && !item.done && item.requirement.id === next?.requirement.id}
                canEdit={canAdvance}
                busy={busy}
                onEdit={onEdit}
                onGeocode={onGeocode}
              />
            ))}
          </ol>
        ) : null}
      </section>

      {settingUp && canAdvance && !next ? (
        <section className="vendor-card">
          <BusinessKindPicker
            mode={seller.businessMode}
            kind={profile.businessKind}
            busy={busy}
            onPick={(id) => onEdit({ field: 'businessKind', value: id })}
          />
        </section>
      ) : null}

      {settingUp && canAdvance && profile.locations.length > 0 ? (
        <details className="vendor-card vendor-optional">
          <summary>
            <span>Add photos and a menu</span>
            <span className="vendor-optional-tag">Optional</span>
          </summary>
          {profile.locations.map((location) => (
            <MediaPicker
              key={location.id}
              session={session}
              transport={media}
              parent="location"
              parentId={location.id}
              authorizedFetch={authorizedFetch}
            />
          ))}
        </details>
      ) : null}

      {settingUp && canAdvance && !next ? (
        <details className="vendor-card vendor-optional">
          <summary>
            <span>Get paid through Bytspot</span>
            <span className="vendor-optional-tag">{payoutIsUsable(profile.payout) ? 'Connected' : 'Optional'}</span>
          </summary>
          <PayoutField profile={profile} busy={busy} onStartPayout={onStartPayout} />
        </details>
      ) : null}
    </>
  );
}

/** What was saved for a finished row, so the vendor can check it at a glance. */
function savedValue(item: OnboardingItem, profile: VendorProfile): string | undefined {
  if (item.step.kind === 'email') return profile.contactEmail;
  if (item.step.kind === 'text') return profile.legalName;
  const place = profile.locations.find((location) => location.state === 'ACTIVE');
  return place?.address || place?.label;
}

function SetupRow({
  number,
  item,
  session,
  profile,
  open,
  canEdit,
  busy,
  onEdit,
  onGeocode,
}: {
  number: number;
  item: OnboardingItem;
  session: VendorSession;
  profile: VendorProfile;
  open: boolean;
  canEdit: boolean;
  busy: boolean;
  onEdit: (edit: ProfileEdit) => void;
  onGeocode: OnboardingViewProps['onGeocode'];
}) {
  const { step } = item;
  const [changing, setChanging] = useState(false);
  const saved = item.done ? savedValue(item, profile) : undefined;
  const textual = step.kind !== 'location';
  const editing = open || (changing && canEdit && textual);

  return (
    <li className={`vendor-setup-row${item.done ? ' vendor-setup-done' : ''}${editing ? ' vendor-setup-open' : ''}`}>
      <span className="vendor-setup-mark" aria-hidden="true">
        {item.done ? '✓' : number}
      </span>
      <div className="vendor-setup-body">
        <p className="vendor-setup-name">
          {step.title}
          {item.done ? <span className="vendor-sr-only"> (done)</span> : null}
        </p>
        {editing ? <p className="vendor-muted">{step.question}</p> : saved ? <p className="vendor-muted">{saved}</p> : null}
        {!editing ? null : step.kind === 'location' ? (
          <LocationForm session={session} cottageKind={step.cottageKind} busy={busy} onEdit={onEdit} onGeocode={onGeocode} simple />
        ) : (
          <TextField
            label={step.title}
            kind={step.kind}
            initial={saved ?? ''}
            busy={busy}
            onEdit={(edit) => {
              setChanging(false);
              onEdit(edit);
            }}
          />
        )}
      </div>
      {item.done && canEdit && textual ? (
        <button type="button" className="vendor-link" disabled={busy} aria-label={`${changing ? 'Cancel editing' : 'Edit'} ${step.title}`} onClick={() => setChanging((value) => !value)}>
          {changing ? 'Cancel' : 'Edit'}
        </button>
      ) : null}
    </li>
  );
}

function TextField({
  label,
  kind,
  initial,
  busy,
  onEdit,
}: {
  label: string;
  kind: 'text' | 'email';
  initial: string;
  busy: boolean;
  onEdit: (edit: ProfileEdit) => void;
}) {
  const [value, setValue] = useState(initial);
  const target = kind === 'email' ? 'contactEmail' : 'legalName';

  return (
    <form
      onSubmit={(event) => {
        event.preventDefault();
        onEdit({ field: target, value } as ProfileEdit);
      }}
    >
      <label className="vendor-field">
        <span className="vendor-sr-only">{label}</span>
        <input
          value={value}
          onChange={(event) => setValue(event.target.value)}
          type={kind === 'email' ? 'email' : 'text'}
          inputMode={kind === 'email' ? 'email' : 'text'}
          autoComplete={kind === 'email' ? 'email' : 'organization'}
        />
      </label>
      <button type="submit" className="vendor-button" disabled={busy || value.trim().length === 0 || value.trim() === initial}>
        Save
      </button>
    </form>
  );
}

/**
 * A handoff, not a form. Bank details entered here would live in the DOM, in a
 * devtools snapshot and in any error report that serialises component state, so
 * the processor collects them and we are handed back a reference and a status.
 */
function PayoutField({
  profile,
  busy,
  onStartPayout,
}: {
  profile: VendorProfile;
  busy: boolean;
  onStartPayout: () => void;
}) {
  const payout = profile.payout;

  if (payoutIsUsable(payout)) {
    return <p className="vendor-muted">Stripe is connected. Your share of paid tickets goes to your own account.</p>;
  }

  if (payout && !payoutNeedsOwner(payout)) {
    return (
      <p className="vendor-muted">
        Stripe is checking the details you sent. Nothing else is needed from you; this updates on its own.
      </p>
    );
  }

  return (
    <>
      <p className="vendor-muted">
        You do not need this to go live. Guests pay you directly, as they do today. Connect Stripe only if you want to sell
        paid tickets on Bytspot. You enter your bank details with Stripe, never with us.
      </p>
      {payout?.detail ? <p className="vendor-muted">{payout.detail}</p> : null}
      <button type="button" className="vendor-chip" disabled={busy} onClick={onStartPayout}>
        {payout ? 'Continue with Stripe' : 'Connect Stripe'}
      </button>
    </>
  );
}

/**
 * The one question that narrows Bookables. Unanswered it is the whole card;
 * answered it collapses to the choice and a way to change it.
 */
export function BusinessKindPicker({
  mode,
  kind,
  busy,
  onPick,
}: {
  mode: VendorBusinessMode;
  kind?: string;
  busy: boolean;
  onPick: (id: string) => void;
}) {
  const chosen = getBusinessKind(kind);
  const [changing, setChanging] = useState(false);
  const typeLabels = (ids: string[]) => ids.map((id) => getVendorBookableType(id)?.label ?? id).join(', ');

  if (chosen && !changing) {
    return (
      <>
        <p className="vendor-section-title">✓ {chosen.label}</p>
        <p className="vendor-muted">You will set up {typeLabels(chosen.bookableTypes)}. You can add another category in Bookables.</p>
        <button type="button" className="vendor-chip" disabled={busy} onClick={() => setChanging(true)}>
          Change
        </button>
      </>
    );
  }

  return (
    <>
      <p className="vendor-section-title">What kind of business are you?</p>
      <p className="vendor-muted">We only show you what fits. You can add another category later.</p>
      <div className="vendor-filters vendor-kinds" role="group" aria-label="Kind of business">
        {listBusinessKinds(mode).map((item) => (
          <button
            key={item.id}
            type="button"
            className={item.id === kind ? 'vendor-chip vendor-chip-on' : 'vendor-chip'}
            disabled={busy}
            title={typeLabels(item.bookableTypes)}
            onClick={() => {
              setChanging(false);
              onPick(item.id);
            }}
          >
            {item.label}
          </button>
        ))}
      </div>
      {changing ? (
        <button type="button" className="vendor-chip" onClick={() => setChanging(false)}>
          Keep {chosen?.label}
        </button>
      ) : null}
    </>
  );
}
