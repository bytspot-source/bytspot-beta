import { useCallback, useEffect, useId, useRef, useState } from 'react';
import { directionsUrl } from '../promo/promoText.ts';
import { API_BASE_URL, trpc } from '../utils/trpc';
import {
  activitiesFor, activityLabel, daypart, placeLabel, placeLists, PLACES_SHOWN, STAY_FILTERS, stayHeading, stayWhen, swipeable, travelText,
  type Stay, type StayActivity, type StayFilter, type StayPlace,
} from './stayText.ts';
import './stay.css';

const APP_STORE_URL = 'https://apps.apple.com/app/id6761876421';
/** A page left open this long is read again when the guest comes back to it. */
const STALE_MS = 5 * 60_000;

/** Counts without holding up the tap. keepalive lets it finish after the page is left. */
function count(path: 'plates.note' | 'promos.note', input: object): void {
  fetch(`${API_BASE_URL}/trpc/${path}`, {
    method: 'POST', keepalive: true, headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(input),
  }).catch(() => undefined);
}

/** True once for each visit, so a reload isn't another scan. */
function isNewVisit(code: string): boolean {
  const key = `bytspot_stay_${code}`;
  try {
    if (sessionStorage.getItem(key)) return false;
    sessionStorage.setItem(key, '1');
  } catch { /* Storage is off: count the load. */ }
  return true;
}

/** What is on near a guest's stay, for the code on a traveler plate. No app, sign-in or location needed. */
export function StayPage({ code }: { code: string | null }) {
  const [stay, setStay] = useState<Stay | null>(null);
  const [problem, setProblem] = useState<'missing' | 'failed' | null>(code ? null : 'missing');
  const [filter, setFilter] = useState<StayFilter>('all');
  const [now, setNow] = useState(() => new Date());
  const loadedAt = useRef(0);

  const load = useCallback(async () => {
    if (!code) return;
    try {
      const found: Stay = await trpc.plates.open.query({ code });
      loadedAt.current = Date.now();
      setNow(new Date());
      setStay(found);
      setProblem(null);
      if (isNewVisit(code)) count('plates.note', { code, event: 'scan' });
    } catch (err) {
      setProblem((err as { data?: { code?: string } })?.data?.code === 'NOT_FOUND' ? 'missing' : 'failed');
    }
  }, [code]);

  useEffect(() => {
    void load();
    const clock = setInterval(() => setNow(new Date()), 60_000);
    const back = () => {
      if (document.visibilityState !== 'visible') return;
      setNow(new Date());
      if (loadedAt.current && Date.now() - loadedAt.current > STALE_MS) void load();
    };
    document.addEventListener('visibilitychange', back);
    return () => { clearInterval(clock); document.removeEventListener('visibilitychange', back); };
  }, [load]);

  const part = stay && daypart(now, stay.timeZone);
  const heading = stay && part && stayHeading(stay.area, part, filter);
  useEffect(() => { if (heading) document.title = `${heading} · Bytspot`; }, [heading]);

  // A failed refresh keeps what is already on the page.
  if (!stay || !part) {
    return (
      <main className="stay">
        <Brand />
        {!problem ? <p className="stay-muted" role="status">Loading…</p> : (
          <>
            <h1>{problem === 'missing' ? "This code isn't in use" : "This page didn't load"}</h1>
            <p className="stay-muted">{problem === 'missing' ? 'Ask your host for the current one.' : 'Check your connection and try again.'}</p>
            {problem === 'failed' && <button type="button" className="stay-button primary" onClick={() => { setProblem(null); void load(); }}>Try again</button>}
          </>
        )}
      </main>
    );
  }

  const activities = activitiesFor(stay.activities, filter, now);
  const lists = placeLists(stay.places, filter, part).filter(({ places }) => places.length > 0);
  const tapped = (promoId?: string) => {
    count('plates.note', { code, event: 'tap' });
    if (promoId) count('promos.note', { events: [{ promoId, event: 'action', surface: 'link' }] });
  };
  return (
    <main className="stay">
      <header>
        <Brand />
        <h1>{heading}</h1>
        <p className="stay-muted">What's near your stay</p>
      </header>
      <div className="stay-filters" role="group" aria-label="Show">
        {STAY_FILTERS.map(([id, label]) => (
          <button key={id} type="button" className="stay-chip" aria-pressed={filter === id} onClick={() => setFilter(id)}>{label}</button>
        ))}
      </div>
      {/* A new key puts each filter back at its first photo, with the short lists. */}
      <Activities key={`on-${filter}`} activities={activities} now={now} onTap={tapped} />
      {lists.map(({ title, places }, i) => <Places key={`${title}-${filter}`} title={title} note={i === 0} places={places} onTap={tapped} />)}
      {!activities.length && !lists.length && <p className="stay-muted">Nothing here right now. Try another filter.</p>}
      {!/Android/i.test(navigator.userAgent) && (
        <footer className="stay-app">
          <span>Save spots and plan your trip</span>
          <a href={APP_STORE_URL} rel="noopener noreferrer">Get Bytspot App</a>
        </footer>
      )}
    </main>
  );
}

function Brand() {
  return <p className="stay-brand"><img src="/icon-192.png" alt="" width="28" height="28" />Bytspot</p>;
}

function Activities({ activities, now, onTap }: { activities: StayActivity[]; now: Date; onTap: (promoId?: string) => void }) {
  const [all, setAll] = useState(false);
  const few = swipeable(activities);
  if (!activities.length) return null;
  return (
    <section aria-labelledby="stay-on">
      <div className="stay-row">
        <h2 id="stay-on">What's on this week</h2>
        {activities.length > few.length && (
          <button type="button" className="stay-link" aria-expanded={all} onClick={() => setAll(!all)}>{all ? 'Show less' : `See all ${activities.length}`}</button>
        )}
      </div>
      <ul className={all ? 'stay-list' : 'stay-swipe'} tabIndex={all ? undefined : 0} aria-label="What's on this week, soonest first">
        {(all ? activities : few).map((activity) => (
          <li key={activity.id} className="stay-card">
            <Photo url={activity.photoUrl} tag={stayWhen(activity, now)} />
            <div className="stay-words">
              <p className="stay-kind">{activityLabel(activity)}</p>
              <h3>{activity.title}</h3>
              <p>{activity.venueName}</p>
              <p className="stay-muted">{travelText(activity)}</p>
              {(activity.price || activity.moreDates > 0) && (
                <p className="stay-muted">{[activity.price, activity.moreDates > 0 && `${activity.moreDates} more ${activity.moreDates === 1 ? 'date' : 'dates'} this week`].filter(Boolean).join(' · ')}</p>
              )}
              {activity.details && <p className="stay-muted">{activity.details}</p>}
              <Buttons item={activity} name={activity.venueName} onTap={onTap} promoId={activity.source === 'promo' ? activity.id : undefined} />
            </div>
          </li>
        ))}
      </ul>
    </section>
  );
}

function Places({ title, note, places, onTap }: { title: string; note: boolean; places: StayPlace[]; onTap: () => void }) {
  const [all, setAll] = useState(false);
  const id = useId();
  return (
    <section aria-labelledby={id}>
      <h2 id={id}>{title}</h2>
      {note && <p className="stay-muted">Travel times are estimates. Check hours before you go.</p>}
      <ul className="stay-list">
        {(all ? places : places.slice(0, PLACES_SHOWN)).map((place) => (
          <li key={place.id} className="stay-card">
            {place.photoUrl && <Photo url={place.photoUrl} />}
            <div className="stay-words">
              <h3>{place.name}</h3>
              <p className="stay-muted">{placeLabel(place.category)} · {travelText(place)}</p>
              <Buttons item={place} name={place.name} onTap={onTap} />
            </div>
          </li>
        ))}
      </ul>
      {!all && places.length > PLACES_SHOWN && (
        <button type="button" className="stay-button" onClick={() => setAll(true)}>See all {places.length} places</button>
      )}
    </section>
  );
}

function Photo({ url, tag }: { url: string | null; tag?: string }) {
  const [failed, setFailed] = useState(false);
  return (
    <div className="stay-photo">
      {url && !failed && <img src={url} alt="" loading="lazy" decoding="async" onError={() => setFailed(true)} />}
      {tag && <span>{tag}</span>}
    </div>
  );
}

function Buttons({ item, name, onTap, promoId }: { item: StayActivity | StayPlace; name: string; onTap: (promoId?: string) => void; promoId?: string }) {
  const isApple = /iPhone|iPad|iPod/.test(navigator.userAgent);
  return (
    <div className="stay-buttons">
      {item.action && <a className="stay-button primary" href={item.action.url} rel="noopener noreferrer" onClick={() => onTap(promoId)}>{item.action.label}</a>}
      <a className="stay-button" href={directionsUrl({ ...item, name }, isApple)} rel="noopener noreferrer" aria-label={`Directions to ${name}`} onClick={() => onTap()}>Directions</a>
    </div>
  );
}
