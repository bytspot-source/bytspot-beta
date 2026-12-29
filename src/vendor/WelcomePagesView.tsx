import { useEffect, useState } from 'react';
import { createPortal } from 'react-dom';
import { QRCodeSVG } from 'qrcode.react';
import type { ConsoleTransport } from './consoleTransport';
import type { VendorLocation } from './locations';
import {
  blankWelcomeDraft,
  FAVORITE_LIMIT,
  welcomeDraftProblems,
  wifiCode,
  wifiProblems,
  type WelcomeDraft,
  type WelcomePage,
  type WelcomePages,
  type WifiDetails,
} from './welcomePages.ts';

const OFFLINE = ['That did not go through. Check your connection and try again'];

const BOXES: { field: 'welcome' | 'checkIn' | 'houseRules' | 'checkOut'; label: string; hint: string }[] = [
  { field: 'welcome', label: 'Welcome note', hint: 'We are glad you are here. Make yourself at home.' },
  { field: 'checkIn', label: 'Check-in', hint: 'Check-in is after 3 PM. Park in spot 12.' },
  { field: 'houseRules', label: 'House rules', hint: 'No smoking. Quiet after 10 PM.' },
  { field: 'checkOut', label: 'Check-out', hint: 'Check-out is by 11 AM. Leave towels in the tub.' },
];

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

function PageForm({
  first,
  onSave,
  onCancel,
}: {
  first: WelcomeDraft;
  onSave: (draft: WelcomeDraft) => Promise<string[]>;
  onCancel: () => void;
}) {
  const [draft, setDraft] = useState(first);
  const [problems, setProblems] = useState<string[]>([]);
  const [busy, setBusy] = useState(false);

  const save = async () => {
    const local = welcomeDraftProblems(draft);
    setProblems(local);
    if (local.length) return;
    setBusy(true);
    const refused = await onSave(draft);
    setBusy(false);
    setProblems(refused);
  };
  const setFavorite = (index: number, edit: Partial<{ name: string; note: string }>) =>
    setDraft({ ...draft, favorites: draft.favorites.map((item, at) => (at === index ? { ...item, ...edit } : item)) });

  return (
    <form
      onSubmit={(event) => {
        event.preventDefault();
        void save();
      }}
    >
      <p className="vendor-muted">
        Anyone with the link can read this page. Send door codes and lockbox codes to your guest privately, not here.
      </p>
      <label className="vendor-field">
        <span>Name guests see</span>
        <input value={draft.title} maxLength={80} onChange={(event) => setDraft({ ...draft, title: event.target.value })} />
      </label>
      {BOXES.map(({ field, label, hint }) => (
        <label key={field} className="vendor-field">
          <span>{label}</span>
          <textarea
            value={draft[field]}
            maxLength={2000}
            rows={3}
            placeholder={hint}
            onChange={(event) => setDraft({ ...draft, [field]: event.target.value })}
          />
        </label>
      ))}
      <label className="vendor-field">
        <span>Phone guests can call</span>
        <input
          type="tel"
          value={draft.phone}
          maxLength={40}
          onChange={(event) => setDraft({ ...draft, phone: event.target.value })}
        />
      </label>
      <fieldset className="vendor-field">
        <legend>Your favorite places nearby</legend>
        {draft.favorites.map((item, index) => (
          <div key={index} className="vendor-welcome-favorite">
            <input
              aria-label={`Favorite ${index + 1}`}
              value={item.name}
              maxLength={80}
              placeholder="Corner Café"
              onChange={(event) => setFavorite(index, { name: event.target.value })}
            />
            <input
              aria-label={`Why you like favorite ${index + 1}`}
              value={item.note}
              maxLength={160}
              placeholder="Best biscuits, opens at 7"
              onChange={(event) => setFavorite(index, { note: event.target.value })}
            />
            <button
              type="button"
              className="vendor-chip"
              aria-label={`Remove favorite ${index + 1}`}
              onClick={() => setDraft({ ...draft, favorites: draft.favorites.filter((_, at) => at !== index) })}
            >
              Remove
            </button>
          </div>
        ))}
        {draft.favorites.length < FAVORITE_LIMIT ? (
          <button
            type="button"
            className="vendor-chip"
            onClick={() => setDraft({ ...draft, favorites: [...draft.favorites, { name: '', note: '' }] })}
          >
            Add a place
          </button>
        ) : null}
      </fieldset>
      <label className="vendor-choice">
        <input
          type="checkbox"
          checked={draft.published}
          onChange={(event) => setDraft({ ...draft, published: event.target.checked })}
        />
        <span>Guests can open this page</span>
      </label>
      <Problems list={problems} />
      <div className="vendor-demand-actions">
        <button type="submit" className="vendor-chip vendor-chip-on" disabled={busy}>
          {busy ? 'Saving…' : 'Save page'}
        </button>
        <button type="button" className="vendor-chip" disabled={busy} onClick={onCancel}>
          Cancel
        </button>
      </div>
    </form>
  );
}

/**
 * The card a host prints. The Wi-Fi details live only in this component: they
 * are never sent or saved, so they are typed again for each new print.
 */
function PrintCard({ page }: { page: WelcomePage }) {
  const [wifi, setWifi] = useState<WifiDetails>({ name: '', password: '' });
  const problems = wifiProblems(wifi);
  const code = problems.length ? undefined : wifiCode(wifi);

  const codes = (
    <>
      {code ? (
        <div className="vendor-welcome-code">
          <QRCodeSVG value={code} size={180} level="M" marginSize={2} title="Wi-Fi code" />
          <strong>1. Join the Wi-Fi</strong>
          <span>{wifi.name}</span>
        </div>
      ) : null}
      <div className="vendor-welcome-code">
        <QRCodeSVG value={page.url} size={180} level="M" marginSize={2} title="Welcome page code" />
        <strong>{code ? '2. Open your guide' : 'Open your guide'}</strong>
        <span>Check-in, house rules and places nearby</span>
      </div>
    </>
  );

  return (
    <section aria-label={`Card for ${page.title}`}>
      <h3 className="vendor-section-title">Card to print</h3>
      <label className="vendor-field">
        <span>Wi-Fi name</span>
        <input
          value={wifi.name}
          maxLength={32}
          autoComplete="off"
          autoCapitalize="none"
          spellCheck={false}
          onChange={(event) => setWifi({ ...wifi, name: event.target.value })}
        />
      </label>
      <label className="vendor-field">
        <span>Wi-Fi password</span>
        <input
          value={wifi.password}
          maxLength={63}
          autoComplete="off"
          autoCapitalize="none"
          spellCheck={false}
          onChange={(event) => setWifi({ ...wifi, password: event.target.value })}
        />
      </label>
      <p className="vendor-muted">
        The password goes only into the printed code. Bytspot never receives or saves it, so type it again if you print a new
        card. Use a guest network if your router has one.
      </p>
      <Problems list={problems} />
      <div className="vendor-welcome-card">{codes}</div>
      <div className="vendor-demand-actions">
        <button type="button" className="vendor-chip vendor-chip-on" disabled={problems.length > 0} onClick={() => window.print()}>
          Print card
        </button>
      </div>
      {createPortal(
        <div className="vendor-welcome-print" aria-hidden="true">
          <h1>Welcome to {page.title}</h1>
          <p>Point your phone camera at a code.</p>
          <div className="vendor-welcome-card">{codes}</div>
          <p>Bytspot</p>
        </div>,
        document.body,
      )}
    </section>
  );
}

/** One welcome page per place, with the card that opens it. */
export function WelcomePagesView({ transport, locations }: { transport: ConsoleTransport; locations: VendorLocation[] }) {
  const places = locations.filter((location) => location.state !== 'CLOSED');
  const [loaded, setLoaded] = useState<WelcomePages | undefined>(undefined);
  const [problems, setProblems] = useState<string[]>([]);
  const [open, setOpen] = useState<{ id: string; show: 'form' | 'card' } | undefined>(undefined);
  const [note, setNote] = useState('');
  /** One save at a time, so its answer never closes a form opened after it. */
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    let live = true;
    void transport.welcomePages().then((result) => {
      if (!live) return;
      if (result.value) setLoaded(result.value);
      else setProblems(result.blockers ?? ['That did not load. Try again']);
    }).catch(() => {
      if (live) setProblems(OFFLINE);
    });
    return () => {
      live = false;
    };
  }, [transport]);

  const save = async (draft: WelcomeDraft): Promise<string[]> => {
    setSaving(true);
    const result = await transport.saveWelcomePage(draft).catch(() => ({ value: undefined, blockers: OFFLINE }));
    setSaving(false);
    const page = result.value;
    if (!page) return result.blockers ?? ['That did not save. Try again'];
    setLoaded((current) => ({
      approved: current?.approved ?? false,
      pages: [...(current?.pages ?? []).filter((item) => item.locationId !== page.locationId), page],
    }));
    setNote('Saved.');
    setOpen({ id: page.locationId, show: 'card' });
    return [];
  };

  return (
    <>
      <section className="vendor-card">
        <p className="vendor-muted">
          Make a page for guests staying with you: check-in, house rules and your favorite places. Print a card with two codes, one
          to join your Wi-Fi and one to open the page. Guests need no app or sign-in.
        </p>
        {places.length === 0 ? <p className="vendor-muted">Add a place first, under Locations.</p> : null}
        {loaded && !loaded.approved ? (
          <p className="vendor-muted">You can get everything ready now. Guests can open the page once Bytspot approves your business.</p>
        ) : null}
        <Problems list={problems} />
      </section>
      {!loaded && !problems.length ? <p className="vendor-muted">Loading…</p> : null}
      {loaded ? (
        <ul className="vendor-demand-list">
          {places.map((place) => {
            const page = loaded.pages.find((item) => item.locationId === place.id);
            const showing = open?.id === place.id ? open.show : undefined;
            const toggle = (show: 'form' | 'card') => {
              setNote('');
              setOpen(showing === show ? undefined : { id: place.id, show });
            };
            return (
              <li key={place.id} className="vendor-card">
                <div className="vendor-card-top">
                  <strong>{page?.title ?? place.label}</strong>
                  <span className="vendor-muted">{!page ? 'No page yet' : !page.published ? 'Off' : loaded.approved ? 'On' : 'Waiting for approval'}</span>
                </div>
                {page ? (
                  <p className="vendor-muted vendor-patch-url">
                    <a href={page.url} target="_blank" rel="noreferrer">
                      {page.url}
                    </a>
                    {' · '}opened {page.views} {page.views === 1 ? 'time' : 'times'}
                  </p>
                ) : null}
                {showing === 'form' ? null : (
                  <div className="vendor-demand-actions">
                    <button type="button" className={page ? 'vendor-chip' : 'vendor-chip vendor-chip-on'} disabled={saving} onClick={() => toggle('form')}>
                      {page ? 'Edit page' : 'Make a page'}
                    </button>
                    {page ? (
                      <button type="button" className="vendor-chip" disabled={saving} aria-expanded={showing === 'card'} onClick={() => toggle('card')}>
                        {showing === 'card' ? 'Hide card' : 'Wi-Fi and page codes'}
                      </button>
                    ) : null}
                  </div>
                )}
                {note && showing === 'card' ? <p className="vendor-upload-ok" role="status">{note}</p> : null}
                {showing === 'form' ? (
                  <PageForm first={page ?? blankWelcomeDraft(place)} onSave={save} onCancel={() => setOpen(undefined)} />
                ) : null}
                {showing === 'card' && page ? <PrintCard page={page} /> : null}
              </li>
            );
          })}
        </ul>
      ) : null}
    </>
  );
}
