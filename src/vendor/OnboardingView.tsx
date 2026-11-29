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
  onGeocode: (query: string, kind: BookableLocationKindId) => Promise<GeocodeCandidate[]>;
  blockers: string[];
  busy: boolean;
  media: MediaTransport;
  authorizedFetch?: AuthorizedFetch;
}

/**
 * The gate a business passes through on the way to selling. It reads the seller
 * rather than tracking a position, so closing a location puts an item back and
 * satisfying one takes it away without anything being reset.
 */
export function OnboardingView({
  session,
  profile,
  onEdit,
  onStartPayout,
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

  return (
    <>
      <section className="vendor-card">
        <h2 className="vendor-section-title">{copy?.title ?? 'Set up'}</h2>
        <p className="vendor-muted vendor-question">{copy?.body}</p>
        {seller.state === 'SUSPENDED' && seller.pausedReason ? <p className="vendor-muted">Reason from Bytspot: {seller.pausedReason}</p> : null}
        <p className="vendor-muted">
          {progress.done} of {progress.total} done
        </p>

        {!canAdvance ? (
          <p className="vendor-muted">
            A {staffRoleLabel(session.seat.role)} seat can see what is missing but cannot supply it. The owner or a manager finishes
            this.
          </p>
        ) : null}

        {blockers.length > 0 ? (
          <ul className="vendor-reasons">
            {blockers.map((blocker) => (
              <li key={blocker} className="vendor-reason-fixable">
                {blocker}
              </li>
            ))}
          </ul>
        ) : null}
      </section>

      {canAdvance ? (
        <section className="vendor-card">
          <BusinessKindPicker
            mode={seller.businessMode}
            kind={profile.businessKind}
            busy={busy}
            onPick={(id) => onEdit({ field: 'businessKind', value: id })}
          />
        </section>
      ) : null}

      {copy?.checklist ? <WhatHappensNext /> : null}

      {copy?.checklist ? (
        <ul className="vendor-demand-list">
          {items.map((item) => (
            <ChecklistRow
              key={item.requirement.id}
              item={item}
              session={session}
              profile={profile}
              editable={canAdvance && !item.done && item.requirement.id === next?.requirement.id}
              busy={busy}
              onEdit={onEdit}
              onStartPayout={onStartPayout}
              onGeocode={onGeocode}
              media={media}
              authorizedFetch={authorizedFetch}
            />
          ))}
        </ul>
      ) : null}
    </>
  );
}


/**
 * The part a vendor cannot see happening, said once so a wait does not read
 * as a failure. Each line is something the console already enforces.
 */
export function WhatHappensNext() {
  return (
    <section className="vendor-card" aria-label="What happens next">
      <h2 className="vendor-section-title">What happens next</h2>
      <ol className="vendor-demand-list">
        <li>Finish the items below. Your offerings remain drafts until the business is approved, so you can build them now.</li>
        <li>Upload your menu under Menu on each place, then add dishes using only names printed on it. Bytspot reviews the menu before guests see it, and each dish shows whether it is pending, approved or rejected.</li>
        <li>Payout setup opens our payment provider&apos;s own form. If it does not open, your details are still saved. The wait is on our side, and we email you when it works.</li>
        <li>When everything is in, this screen changes to &quot;Waiting for Bytspot to approve&quot;. We email you the moment you are approved, and a menu review lasts 30 days.</li>
      </ol>
    </section>
  );
}

function ChecklistRow({
  item,
  session,
  profile,
  editable,
  busy,
  onEdit,
  onStartPayout,
  onGeocode,
  media,
  authorizedFetch,
}: {
  item: OnboardingItem;
  session: VendorSession;
  profile: VendorProfile;
  editable: boolean;
  busy: boolean;
  onEdit: (edit: ProfileEdit) => void;
  onStartPayout: () => void;
  onGeocode: OnboardingViewProps['onGeocode'];
  media: MediaTransport;
  authorizedFetch?: AuthorizedFetch;
}) {
  const { step } = item;

  return (
    <li className="vendor-card">
      <p className="vendor-section-title">
        {item.done ? '✓ ' : ''}
        {step.title}
      </p>
      <p className="vendor-muted">{step.question}</p>
      <p className="vendor-muted">
        {item.done ? 'Done. ' : `${item.requirement.label} — `}
        {item.done ? `Needed before ${item.blocks.toLowerCase()}.` : `blocks ${item.blocks.toLowerCase()}.`}
      </p>

      {!editable ? null : step.kind === 'location' ? (
        <LocationForm
          session={session}
          cottageKind={step.cottageKind}
          busy={busy}
          onEdit={onEdit}
          onGeocode={onGeocode}
        />
      ) : step.kind === 'payout' ? (
        <PayoutField profile={profile} busy={busy} onStartPayout={onStartPayout} />
      ) : (
        <TextField field={step.field} kind={step.kind} busy={busy} onEdit={onEdit} />
      )}

      {step.kind === 'location'
        ? profile.locations.map((location) => (
            <MediaPicker
              key={location.id}
              session={session}
              transport={media}
              parent="location"
              parentId={location.id}
              authorizedFetch={authorizedFetch}
            />
          ))
        : null}
    </li>
  );
}

function TextField({
  field,
  kind,
  busy,
  onEdit,
}: {
  field: string;
  kind: 'text' | 'email';
  busy: boolean;
  onEdit: (edit: ProfileEdit) => void;
}) {
  const [value, setValue] = useState('');
  const target = kind === 'email' ? 'contactEmail' : 'legalName';

  return (
    <>
      <label className="vendor-field">
        <span>{field}</span>
        <input
          value={value}
          onChange={(event) => setValue(event.target.value)}
          type={kind === 'email' ? 'email' : 'text'}
          inputMode={kind === 'email' ? 'email' : 'text'}
          autoComplete={kind === 'email' ? 'email' : 'organization'}
        />
      </label>
      <button
        type="button"
        className="vendor-button"
        disabled={busy || value.trim().length === 0}
        onClick={() => onEdit({ field: target, value } as ProfileEdit)}
      >
        Save
      </button>
    </>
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

  if (payout && !payoutIsUsable(payout) && !payoutNeedsOwner(payout)) {
    return (
      <p className="vendor-muted">
        Stripe is checking the details you sent. Nothing else is needed from you; this updates on its own, usually within
        minutes.
      </p>
    );
  }

  if (payout && !payoutIsUsable(payout)) {
    return (
      <>
        <p className="vendor-muted">
          {payout.status === 'restricted'
            ? 'Your payout provider is holding this account.'
            : 'Your payout provider is still checking this account.'}
          {payout.detail ? ` ${payout.detail}` : ''}
        </p>
        <button type="button" className="vendor-button" disabled={busy} onClick={onStartPayout}>
          Continue with provider
        </button>
      </>
    );
  }

  return (
    <>
      <p className="vendor-muted">
        Bank details are entered with our payment provider, not here. We are given back an account reference and
        whether it can receive money.
      </p>
      <button type="button" className="vendor-button" disabled={busy} onClick={onStartPayout}>
        Set up payouts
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
      <div className="vendor-filters" role="group" aria-label="Kind of business">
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
