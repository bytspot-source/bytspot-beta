import { useEffect, useState } from 'react';
import { PROMO_KIND_LABELS, promoKindLabel, promoWeekly, promoWhen } from '../promo/promoText.ts';
import {
  activityDraftProblems,
  type Activities,
  type Activity,
  type ActivityAction,
  type ActivityDraft,
  type ActivityState,
  type ConsoleTransport,
} from './consoleTransport';
import { PHOTO_PICK_MIME, preparePhoto, readAsDataUri } from './photoPrep.ts';

const STATE_LABELS: Record<ActivityState, string> = {
  pending: 'Waiting for approval',
  live: 'Approved',
  paused: 'Paused by Bytspot',
  rejected: 'Not approved',
  ended: 'Ended',
};

const BUTTONS: [ActivityAction, string][] = [
  ['none', 'No button'],
  ['rsvp', 'RSVP'],
  ['tickets', 'Get tickets'],
  ['table', 'Request a table (uses your booking link on Bytspot)'],
];

const draftFor = (activity: Activity): ActivityDraft => ({
  locationId: activity.locationId ?? '',
  kind: activity.kind,
  title: activity.title,
  details: activity.details ?? '',
  date: activity.date,
  startTime: activity.startTime,
  endTime: activity.endTime,
  repeats: activity.repeatsUntil !== undefined,
  action: activity.action,
  actionUrl: activity.actionUrl ?? '',
});

function Problems({ list }: { list: string[] }) {
  return list.length ? (
    <ul className="vendor-reasons" role="alert">
      {list.map((problem) => (
        <li key={problem} className="vendor-reason-fixable">
          {problem}
        </li>
      ))}
    </ul>
  ) : null;
}

function ActivityForm({
  first,
  current,
  places,
  onSend,
  onCancel,
}: {
  first: ActivityDraft;
  /** The one being changed, or undefined for a new one. */
  current?: Activity;
  places: Activities['places'];
  /** Sends it, and answers with what stopped it. */
  onSend: (draft: ActivityDraft) => Promise<string[]>;
  onCancel: () => void;
}) {
  const [draft, setDraft] = useState(first);
  const [problems, setProblems] = useState<string[]>([]);
  const [busy, setBusy] = useState(false);
  const set = (edit: Partial<ActivityDraft>) => setDraft((now) => ({ ...now, ...edit }));
  const shown = draft.photo ?? current?.photoUrl;

  const pick = async (file: File) => {
    setBusy(true);
    try {
      const prepared = await preparePhoto(file);
      if (prepared.ok === false) {
        setProblems([prepared.reason === 'unreadable' ? 'This browser can’t open that file. Save it as a JPEG or PNG and try again.' : 'That image is too detailed to shrink. Try a different one.']);
        return;
      }
      set({ photo: await readAsDataUri(prepared.file) });
      setProblems([]);
    } catch {
      setProblems(['That photo did not open. Try a different one.']);
    } finally {
      setBusy(false);
    }
  };

  const send = async () => {
    const local = activityDraftProblems(draft, !current);
    if (local.length) {
      setProblems(local);
      return;
    }
    setBusy(true);
    const refused = await onSend(draft);
    setBusy(false);
    setProblems(refused);
  };

  return (
    <form
      onSubmit={(event) => {
        event.preventDefault();
        void send();
      }}
    >
      <h2 className="vendor-section-title">{current ? 'Change this activity' : 'New activity'}</h2>
      {shown ? <img src={shown} alt="Your photo" className="vendor-activity-photo" /> : null}
      <label className="vendor-chip vendor-activity-pick">
        {shown ? 'Change photo' : 'Add a photo'}
        <input
          type="file"
          accept={PHOTO_PICK_MIME.join(',')}
          disabled={busy}
          onChange={(event) => {
            const file = event.target.files?.[0];
            event.target.value = '';
            if (file) void pick(file);
          }}
        />
      </label>
      {places.length > 1 || !draft.locationId ? (
        <label className="vendor-field">
          <span>Place</span>
          <select value={draft.locationId} onChange={(event) => set({ locationId: event.target.value })}>
            {draft.locationId ? null : <option value="">Choose a place</option>}
            {places.map((place) => (
              <option key={place.id} value={place.id}>
                {place.name}
              </option>
            ))}
          </select>
        </label>
      ) : null}
      <label className="vendor-field">
        <span>What is it</span>
        <select value={draft.kind} onChange={(event) => set({ kind: event.target.value })}>
          {Object.entries(PROMO_KIND_LABELS).map(([id, label]) => (
            <option key={id} value={id}>
              {label}
            </option>
          ))}
        </select>
      </label>
      <label className="vendor-field">
        <span>Name guests see</span>
        <input value={draft.title} maxLength={60} placeholder="DJ Kay all night" onChange={(event) => set({ title: event.target.value })} />
      </label>
      <label className="vendor-field">
        <span>Details (optional)</span>
        <textarea value={draft.details} maxLength={240} rows={3} onChange={(event) => set({ details: event.target.value })} />
      </label>
      <p className="vendor-muted">Leave out drink prices and deals.</p>
      <label className="vendor-field">
        <span>Date</span>
        <input type="date" value={draft.date} onChange={(event) => set({ date: event.target.value })} />
      </label>
      <label className="vendor-field">
        <span>Starts</span>
        <input type="time" value={draft.startTime} onChange={(event) => set({ startTime: event.target.value })} />
      </label>
      <label className="vendor-field">
        <span>Ends</span>
        <input type="time" value={draft.endTime} onChange={(event) => set({ endTime: event.target.value })} />
      </label>
      <p className="vendor-muted">Times are in Atlanta. An end before the start means the next day.</p>
      <label className="vendor-check">
        <input type="checkbox" checked={draft.repeats} onChange={(event) => set({ repeats: event.target.checked })} />
        Repeat every week
      </label>
      {draft.repeats ? <p className="vendor-muted">It repeats for 12 weeks. Save it again to keep it going.</p> : null}
      <label className="vendor-field">
        <span>Button guests can tap</span>
        <select value={draft.action} onChange={(event) => set({ action: event.target.value as ActivityAction })}>
          {BUTTONS.map(([id, label]) => (
            <option key={id} value={id}>
              {label}
            </option>
          ))}
        </select>
      </label>
      {draft.action === 'rsvp' || draft.action === 'tickets' ? (
        <label className="vendor-field">
          <span>Link the button opens</span>
          <input type="url" value={draft.actionUrl} maxLength={500} placeholder="https://" onChange={(event) => set({ actionUrl: event.target.value })} />
        </label>
      ) : null}
      {current?.state === 'live' ? <p className="vendor-muted">Guests won’t see it again until Bytspot approves the change.</p> : null}
      <Problems list={problems} />
      <div className="vendor-demand-actions">
        <button type="submit" className="vendor-chip vendor-chip-on" disabled={busy}>
          {busy ? 'One moment…' : 'Send for approval'}
        </button>
        <button type="button" className="vendor-chip" disabled={busy} onClick={onCancel}>
          Cancel
        </button>
      </div>
    </form>
  );
}

/** What is on at this business's places, posted by the business and approved by Bytspot. */
export function ActivitiesView({ transport }: { transport: ConsoleTransport }) {
  const [loaded, setLoaded] = useState<Activities | undefined>(undefined);
  const [problems, setProblems] = useState<string[]>([]);
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  /** The id being changed, 'new' for a new one, or null. */
  const [open, setOpen] = useState<string | null>(null);

  useEffect(() => {
    let live = true;
    void transport.activities().then((result) => {
      if (!live) return;
      if (result.value) setLoaded(result.value);
      else setProblems(result.blockers ?? ['That did not load. Try again']);
    });
    return () => {
      live = false;
    };
  }, [transport]);

  const show = (id: string | null) => {
    setOpen(id);
    setNote('');
    setProblems([]);
  };

  const send = async (draft: ActivityDraft, id?: string): Promise<string[]> => {
    const result = id ? await transport.editActivity(id, draft) : await transport.createActivity(draft);
    if (!result.value) return result.blockers ?? ['That did not send. Try again'];
    const sent = result.value;
    setLoaded((now) => now && { ...now, activities: [sent, ...now.activities.filter((row) => row.id !== sent.id)] });
    show(null);
    setNote(`${sent.title} was sent to Bytspot. Guests see it once it’s approved.`);
    return [];
  };

  const remove = async (activity: Activity) => {
    if (!window.confirm(`Remove ${activity.title}?${activity.repeatsUntil ? ' Every week of it goes.' : ''}`)) return;
    setBusy(true);
    const result = await transport.removeActivity(activity.id);
    setBusy(false);
    if (!result.value) {
      setProblems(result.blockers ?? ['That did not go through. Try again']);
      return;
    }
    setLoaded((now) => now && { ...now, activities: now.activities.filter((row) => row.id !== activity.id) });
    setProblems([]);
    setNote(`${activity.title} is removed. Guests no longer see it.`);
  };

  if (!loaded) return problems.length ? <Problems list={problems} /> : <p className="vendor-muted">Loading…</p>;
  const { activities, places } = loaded;
  const blank: ActivityDraft = {
    locationId: places.length === 1 ? places[0].id : '', kind: 'dj', title: '', details: '', date: '', startTime: '', endTime: '', repeats: false, action: 'none', actionUrl: '',
  };

  return (
    <>
      <section className="vendor-card">
        {open === 'new' ? (
          <ActivityForm first={blank} places={places} onSend={(draft) => send(draft)} onCancel={() => show(null)} />
        ) : (
          <>
            <p className="vendor-muted">Post what’s on, with a photo. Bytspot checks it, then guests see it in the app, on your Bytspot TV and on Bytspot’s page for travelers.</p>
            {places.length ? (
              <button type="button" className="vendor-chip vendor-chip-on" onClick={() => show('new')}>
                Add an activity
              </button>
            ) : (
              <p className="vendor-muted">First, Bytspot has to connect your place to its listing. Email update@bytspot.app and ask us to connect it.</p>
            )}
          </>
        )}
        {note ? <p className="vendor-muted" role="status">{note}</p> : null}
        <Problems list={problems} />
      </section>

      {activities.length === 0 ? <p className="vendor-muted">Nothing posted yet.</p> : (
        <ul className="vendor-demand-list">
          {activities.map((activity) => (
            <li key={activity.id} className="vendor-card">
              {open === activity.id ? (
                <ActivityForm first={draftFor(activity)} current={activity} places={places} onSend={(draft) => send(draft, activity.id)} onCancel={() => show(null)} />
              ) : (
                <>
                  <div className="vendor-card-top">
                    <strong>{activity.title}</strong>
                    <span className="vendor-muted">{STATE_LABELS[activity.state]}</span>
                  </div>
                  {activity.photoUrl ? <img src={activity.photoUrl} alt="" loading="lazy" className="vendor-activity-photo" /> : null}
                  <p className="vendor-muted">
                    {promoKindLabel(activity.kind)} · {activity.place}
                  </p>
                  <p className="vendor-muted">{promoWhen(activity, new Date())}</p>
                  {activity.repeatsUntil ? <p className="vendor-muted">{promoWeekly(activity, activity.repeatsUntil)}</p> : null}
                  {activity.state === 'rejected' ? <p>{activity.reviewNote ? `Bytspot said: ${activity.reviewNote}` : 'Change it and send it again.'}</p> : null}
                  <div className="vendor-demand-actions">
                    <button type="button" className="vendor-chip" disabled={busy || !places.length} onClick={() => show(activity.id)}>
                      {activity.state === 'ended' ? 'Post again' : 'Change'}
                    </button>
                    <button type="button" className="vendor-chip" disabled={busy} onClick={() => void remove(activity)}>
                      Remove
                    </button>
                  </div>
                </>
              )}
            </li>
          ))}
        </ul>
      )}
    </>
  );
}
