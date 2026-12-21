import { AnimatePresence, motion, useReducedMotion } from 'motion/react';
import { useEffect, useRef, useState } from 'react';
import { ArrowLeft, ArrowRight, Check, ChevronDown, MapPin, Plus, Sparkles } from 'lucide-react';
import { DeepSpaceSurface } from './DeepSpaceGround';
import { PLAN_IDEAS, PLAN_NEEDS, PLAN_STEPS, amountError, budgetSummary, planAmounts, planMoney, createPlanInput, emptyPlanDraft, localDateTimeInput, planArea, planDraftError, planEditDraft, planEditError, planEditInput, planErrorMessage, planErrorRetryable, planItemStatus, validPlanCoords, type CreatePlanInput, type Plan, type PlanApi, type PlanCoords, type PlanDraft, type PlanEditDraft, type PlanPlaceMatch } from '../utils/planRpc';

const spring = { type: 'spring' as const, stiffness: 320, damping: 30, mass: 0.8 };
interface PlanSectionProps {
  api: PlanApi;
  authenticated: boolean;
  viewerId?: string;
  groundDrawn?: boolean;
  onSignIn: () => void;
  onExploreNeed: (need: string) => void;
}
const dateLabel = (date: string | null) => date ? new Date(date).toLocaleString([], { dateStyle: 'medium', timeStyle: 'short' }) : 'Time to be decided';

const dateRange = (start: string | null, end: string | null) => end ? `${dateLabel(start)} – ${dateLabel(end)}` : dateLabel(start);

function PlanDetailsFields({ draft, patch, disabled, items }: {
  draft: PlanEditDraft; patch: (values: Partial<PlanEditDraft>) => void; disabled: boolean; items?: Plan['items'];
}) {
  const minStart = localDateTimeInput(new Date());
  const error = amountError(draft);
  return <>
    <label>Start date & time<input type="datetime-local" min={minStart} disabled={disabled} value={draft.startsAt}
      onChange={event => patch({ startsAt: event.target.value, ...(!event.target.value && { endsAt: '' }) })} /></label>
    <label>End date & time (optional)<input type="datetime-local" min={draft.startsAt || minStart} disabled={disabled || !draft.startsAt} value={draft.endsAt}
      onChange={event => patch({ endsAt: event.target.value })} /></label>
    <p className="plan-footnote">Times use {Intl.DateTimeFormat().resolvedOptions().timeZone}. Pick a later day for a multi-day plan.</p>
    <label>Group size<input type="number" inputMode="numeric" min={1} max={200} step={1} disabled={disabled} value={draft.partySize} onChange={event => patch({ partySize: event.target.value })} placeholder="To be decided" /></label>
    <h3>Plan Budget · USD</h3>
    <p className="plan-footnote">Visible to the group. Estimate the entire trip, excluding accepted Bytspot offers. Shared costs count once.</p>
    <label>Group budget<input inputMode="decimal" placeholder="Optional" disabled={disabled} value={draft.budget} onChange={event => patch({ budget: event.target.value })} /></label>
    <label>Shared costs (hotel, car)<input inputMode="decimal" placeholder="Optional" disabled={disabled} value={draft.sharedEstimate} onChange={event => patch({ sharedEstimate: event.target.value })} /></label>
    <label>Other costs per person (flight, meals)<input inputMode="decimal" placeholder="Optional" disabled={disabled} value={draft.eachEstimate} onChange={event => patch({ eachEstimate: event.target.value })} /></label>
    <div aria-live="polite" className="plan-footnote">{error || budgetSummary(planAmounts(draft), Number(draft.partySize), items).map(line => <p key={line}>{line}</p>)}</div>
  </>;
}

function WhereFields({ areaLabel, coords, disabled, locating, note, search, onArea, onPick, onLocate, onClear }: {
  areaLabel: string; coords: PlanCoords | null; disabled: boolean; locating: boolean; note: string;
  search: (query: string) => Promise<PlanPlaceMatch[]>;
  onArea: (value: string) => void; onPick: (match: PlanPlaceMatch) => void; onLocate: () => void; onClear: () => void;
}) {
  const [matches, setMatches] = useState<PlanPlaceMatch[]>([]);
  const [searching, setSearching] = useState(false);
  const [searchNote, setSearchNote] = useState('');
  const latest = useRef(0);
  const query = areaLabel.trim();

  async function find() {
    if (query.length < 2 || searching) return;
    const version = ++latest.current;
    setSearching(true); setSearchNote(''); setMatches([]);
    try {
      const found = await search(query);
      if (latest.current !== version) return;
      setMatches(found);
      if (!found.length) setSearchNote(`No places found for “${query}”. Try a neighborhood and city.`);
    } catch {
      if (latest.current === version) setSearchNote("Couldn't search places right now. Try again.");
    } finally {
      if (latest.current === version) setSearching(false);
    }
  }

  if (coords) {
    return <div className="plan-stack">
      <p className="plan-where-chosen"><MapPin aria-hidden="true" size={18} /><span>{planArea(areaLabel, coords)}</span>
        <button type="button" className="plan-button" disabled={disabled} onClick={() => { latest.current += 1; setMatches([]); setSearchNote(''); onClear(); }}>Change</button></p>
      {note && <p className="plan-footnote" role="status">{note}</p>}
    </div>;
  }
  return <div className="plan-stack">
    <label>Area, venue or address<input maxLength={80} value={areaLabel} disabled={disabled} placeholder="To be decided" autoComplete="off" enterKeyHint="search"
      onChange={event => { latest.current += 1; setMatches([]); setSearchNote(''); setSearching(false); onArea(event.target.value); }}
      onKeyDown={event => { if (event.key === 'Enter') { event.preventDefault(); void find(); } }} /></label>
    <button type="button" className="plan-button" disabled={disabled || searching || query.length < 2} onClick={() => void find()}>{searching ? 'Searching…' : 'Find this place'}</button>
    {matches.length > 0 && <ul className="plan-where-matches" aria-label="Matching places">
      {matches.map(match => <li key={match.id}><button type="button" className="plan-button" disabled={disabled} onClick={() => { setMatches([]); setSearchNote(''); onPick(match); }}>
        <strong>{match.name}</strong>{match.address && <span className="plan-footnote">{match.address}</span>}
      </button></li>)}
    </ul>}
    {searchNote && <p className="plan-footnote" role="status">{searchNote}</p>}
    <button type="button" className="plan-button" disabled={disabled || locating} onClick={onLocate}><MapPin aria-hidden="true" size={18} />{locating ? 'Finding your location…' : 'Use my current location'}</button>
    {note && <p className="plan-footnote" role="status">{note}</p>}
  </div>;
}

export function PlanSection({ api, authenticated, viewerId, groundDrawn = false, onSignIn, onExploreNeed }: PlanSectionProps) {
  const reducedMotion = useReducedMotion();
  const [plans, setPlans] = useState<Plan[]>([]);
  const [selected, setSelected] = useState<Plan | null>(null);
  const [creating, setCreating] = useState(false);
  const [step, setStep] = useState(0);
  const [draft, setDraft] = useState<PlanDraft>(emptyPlanDraft);
  const [showDetails, setShowDetails] = useState(false);
  const [busy, setBusy] = useState(false);
  const [loading, setLoading] = useState(authenticated);
  const [error, setError] = useState('');
  const [loadError, setLoadError] = useState('');
  const [cancelPrompt, setCancelPrompt] = useState(false);
  const [pendingInput, setPendingInput] = useState<CreatePlanInput | null>(null);
  const [createdId, setCreatedId] = useState<string | null>(null);
  const [editing, setEditing] = useState<PlanEditDraft | null>(null);
  const [locating, setLocating] = useState(false);
  const [refreshNote, setRefreshNote] = useState('');
  const [locationNote, setLocationNote] = useState('');
  const request = useRef(0);
  const busyRef = useRef(false);
  const heading = useRef<HTMLHeadingElement>(null);
  const scroll = useRef<HTMLDivElement>(null);
  const transition = reducedMotion ? { duration: 0 } : spring;

  useEffect(() => {
    let current = true;
    setSelected(null); setPlans([]); setError(''); setLoadError(''); setEditing(null);
    if (!authenticated) return;
    setLoading(true);
    api.list().then(rows => { if (current) setPlans(rows); })
      .catch(() => { if (current) setLoadError('Your plans could not be loaded. Retry when you are connected.'); })
      .finally(() => { if (current) setLoading(false); });
    return () => { current = false; request.current += 1; };
  }, [api, authenticated, viewerId]);

  useEffect(() => {
    scroll.current?.scrollTo?.({ top: 0 });
    heading.current?.focus({ preventScroll: true });
  }, [step, creating, selected?.id]);

  async function reload() {
    setLoading(true); setLoadError('');
    try { setPlans(await api.list()); }
    catch { setLoadError('Your plans could not be loaded. Retry when you are connected.'); }
    finally { setLoading(false); }
  }

  async function run(action: () => Promise<void>, failure: (problem: unknown) => string = problem => planErrorMessage(problem, 'That action could not be completed. Please retry.')) {
    if (busyRef.current) return;
    busyRef.current = true; setBusy(true); setError('');
    const version = ++request.current;
    try { await action(); }
    catch (problem) { if (request.current === version) setError(failure(problem)); }
    finally { if (request.current === version) { busyRef.current = false; setBusy(false); } }
  }

  function locate(apply: (coords: PlanCoords) => void) {
    setLocationNote('');
    if (typeof navigator === 'undefined' || !('geolocation' in navigator)) { setLocationNote('Location is not available here. Type an area instead.'); return; }
    setLocating(true);
    navigator.geolocation.getCurrentPosition(position => {
      setLocating(false);
      const coords = { latitude: position.coords.latitude, longitude: position.coords.longitude };
      if (validPlanCoords(coords)) apply(coords);
      else setLocationNote('We could not get a usable location. Type an area instead.');
    }, problem => {
      setLocating(false);
      setLocationNote(problem.code === problem.PERMISSION_DENIED ? 'Location access is off. Type an area instead.' : 'We could not get your location. Type an area instead.');
    }, { timeout: 15_000, maximumAge: 300_000 });
  }

  function start(idea?: typeof PLAN_IDEAS[number]) {
    if (!authenticated) { onSignIn(); return; }
    setDraft(idea ? { ...emptyPlanDraft(), ...idea, needs: [...idea.needs] } : emptyPlanDraft());
    setPendingInput(null); setCreatedId(null); setStep(0); setError(''); setCreating(true); setSelected(null); setShowDetails(false); setEditing(null); setLocationNote('');
  }

  function advance() {
    const problem = planDraftError(draft);
    if (problem) { setError(problem); return; }
    setError(''); setStep(value => Math.min(value + 1, 2));
  }

  async function create() {
    if (busyRef.current) return;
    if (!authenticated) { onSignIn(); return; }
    const problem = pendingInput ? null : planDraftError(draft);
    if (problem) { setError(problem); return; }
    // Once sent, retry the same payload/key. A timeout may have committed on
    // the server. Never turn a retry into a second plan or change its intent.
    const input = pendingInput ?? createPlanInput(draft, crypto.randomUUID());
    setPendingInput(input);
    let id = createdId;
    await run(async () => {
      const created = id ?? await api.create(input);
      id = created;
      setCreatedId(created);
      const plan = await api.get(created);
      setPlans(rows => [plan, ...rows.filter(row => row.id !== created)]);
      setSelected(plan); setCreating(false); setPendingInput(null); setCreatedId(null);
    }, failure => {
      if (id || planErrorRetryable(failure)) return planErrorMessage(failure, 'That action could not be completed. Your draft is unchanged. Please retry.');
      setPendingInput(null);
      return planErrorMessage(failure, 'Your plan could not be created. Check the details and try again.');
    });
  }

  async function saveEdit() {
    if (!selected || !editing) return;
    const problem = planEditError(selected, editing);
    if (problem) { setError(problem); return; }
    const input = planEditInput(selected, editing);
    if (!Object.keys(input).length) { setEditing(null); setError(''); return; }
    const id = selected.id;
    await run(async () => {
      await api.update(id, input);
      const plan = await api.get(id);
      setSelected(plan); setEditing(null); setLocationNote('');
      setPlans(rows => rows.map(row => row.id === id ? plan : row));
    }, failure => planErrorMessage(failure, 'Your changes could not be saved. Please retry.'));
  }

  async function updatePlan(action: 'confirm' | 'cancel' | 'accepted' | 'maybe' | 'declined') {
    if (!selected) return;
    const id = selected.id;
    await run(async () => {
      if (action === 'confirm' || action === 'cancel') await api[action](id);
      else await api.respond(id, action);
      const plan = await api.get(id);
      setSelected(plan); setCancelPrompt(false);
      setPlans(rows => rows.map(row => row.id === id ? plan : row));
    });
  }

  const title = creating ? PLAN_STEPS[step] : selected ? selected.title : 'Plan';
  const editable = !busy && !pendingInput;
  const activePlan = selected && !['cancelled', 'completed', 'expired'].includes(selected.state);
  const owner = Boolean(viewerId && selected?.creatorUserId === viewerId);
  const press = reducedMotion ? undefined : { scale: 0.97 };
  const patchDraft = (values: Partial<PlanDraft>) => setDraft(current => ({ ...current, ...values }));
  const patchEdit = (values: Partial<PlanEditDraft>) => setEditing(current => current && { ...current, ...values });
  const selectedId = selected?.id;
  const refreshPlan = useRef<(() => Promise<void>) | null>(null);
  useEffect(() => {
    setRefreshNote('');
    if (!selectedId || !activePlan || editing || !authenticated) return;
    let current = true;
    let pending = false;
    async function refresh() {
      if (!selectedId || pending || busyRef.current || document.hidden) return;
      pending = true;
      const version = request.current;
      try {
        const fresh = await api.get(selectedId);
        if (current && request.current === version) {
          setSelected(fresh);
          setPlans(rows => rows.map(row => row.id === selectedId ? fresh : row));
          setRefreshNote(`Plan refreshed at ${new Date().toLocaleTimeString()}.`);
        }
      } catch {
        if (current && request.current === version) setRefreshNote('Could not refresh. Showing the last saved figures.');
      } finally { pending = false; }
    }
    refreshPlan.current = refresh;
    const timer = setInterval(refresh, 60_000);
    document.addEventListener('visibilitychange', refresh);
    return () => { current = false; refreshPlan.current = null; clearInterval(timer); document.removeEventListener('visibilitychange', refresh); };
  }, [selectedId, activePlan, editing, authenticated, viewerId, api]);

  return <DeepSpaceSurface alreadyDrawn={groundDrawn}>
    <section className="plan-section" aria-label="Plan" data-testid="plan-section">
      <div className="plan-scroll" ref={scroll}>
        <header className="plan-header">
          <p className="plan-eyebrow">YOUR TIME. YOUR PEOPLE.</p>
          <h1 ref={heading} tabIndex={-1}>{title}</h1>
          {!creating && !selected && <p>One idea. A plan you can make happen.</p>}
          {creating && <ol className="plan-progress" aria-label="Plan creation steps">{PLAN_STEPS.map((label, index) => <li key={label} aria-current={index === step ? 'step' : undefined}><span />{label}</li>)}</ol>}
        </header>
        {error && <p className="plan-notice" role="alert">{error}</p>}
        <AnimatePresence mode="wait" initial={false}>
          <motion.div key={creating ? `step-${step}` : selected ? selected.id : 'overview'} initial={{ opacity: 0, y: reducedMotion ? 0 : 8 }} animate={{ opacity: 1, y: 0 }} exit={{ opacity: 0, y: reducedMotion ? 0 : -8 }} transition={transition} className="plan-stack">
            {!creating && !selected && <>
              <div className="plan-panel plan-intro">
                <Sparkles aria-hidden="true" className="plan-accent" size={32} />
                <h2>Start with the idea.</h2>
                <p>Bring the place, people, and practical details together. Creating a plan does not book anything.</p>
                <motion.button className="plan-button plan-primary" whileTap={press} transition={transition} onClick={() => start()}><Plus aria-hidden="true" size={20} />Start a Plan</motion.button>
              </div>
              <section aria-labelledby="plan-ideas-heading" className="plan-stack">
                <h2 id="plan-ideas-heading">A little inspiration</h2>
                <div className="plan-ideas">{PLAN_IDEAS.map(idea => <motion.button key={idea.title} className="plan-panel plan-idea" onClick={() => start(idea)} whileTap={press} transition={transition}><span>{idea.title}</span><ArrowRight aria-hidden="true" size={20} /></motion.button>)}</div>
                <p className="plan-footnote">Ideas only—not reserved places or confirmed availability.</p>
              </section>
              <section aria-labelledby="plan-list-heading" className="plan-stack">
                <h2 id="plan-list-heading">Your plans</h2>
                {!authenticated ? <div className="plan-panel"><p>Sign in to create a plan or see the plans you are part of.</p><button className="plan-button" onClick={onSignIn}>Sign in</button></div>
                  : loading ? <p role="status">Loading your plans…</p>
                    : loadError ? <div className="plan-panel" role="alert"><p>{loadError}</p><button className="plan-button" onClick={() => void reload()}>Retry loading plans</button></div>
                      : !plans.length ? <div className="plan-panel"><h3>Room for your next idea</h3><p>No plans yet. Start one above, then decide the details with your people.</p></div>
                        : plans.map(plan => <button key={plan.id} className="plan-panel plan-row" disabled={busy} onClick={() => void run(async () => { setSelected(await api.get(plan.id)); })}><span><strong>{plan.title}</strong><span className="plan-footnote">{dateRange(plan.startsAt, plan.endsAt)}</span><span className="plan-footnote">{plan.readiness.going} going · {plan.readiness.pending} pending</span></span><span className="plan-badge">{plan.state}</span></button>)}
              </section>
            </>}
            {creating && step === 0 && <div className="plan-panel plan-stack">
              <h2>What do you have in mind?</h2>
              <label>Plan title<input maxLength={80} value={draft.title} disabled={!editable} onChange={event => patchDraft({ title: event.target.value })} placeholder="A night with the crew" autoComplete="off" /></label>
              <label>The idea<textarea maxLength={280} value={draft.intent} disabled={!editable} onChange={event => patchDraft({ intent: event.target.value })} placeholder="What would make this time together great?" rows={3} /></label>
              <p className="plan-footnote">You can leave time and group size open until you know.</p>
            </div>}
            {creating && step === 1 && <>
              <div className="plan-panel plan-stack"><h2>What should this plan include?</h2><p>Choose what you still need. Nothing is held or booked here.</p><div className="plan-needs">{PLAN_NEEDS.map(need => <motion.button key={need} aria-pressed={draft.needs.includes(need)} className="plan-button plan-choice" whileTap={press} transition={transition} disabled={!editable} onClick={() => patchDraft({ needs: draft.needs.includes(need) ? draft.needs.filter(item => item !== need) : [...draft.needs, need] })}>{draft.needs.includes(need) && <Check aria-hidden="true" size={16} />}{need}</motion.button>)}</div></div>
              <div className="plan-panel"><button className="plan-disclosure" aria-expanded={showDetails} aria-controls="plan-timing-fields" onClick={() => setShowDetails(value => !value)}>Dates, group size & budget · optional<ChevronDown aria-hidden="true" size={20} /></button><AnimatePresence initial={false}>{showDetails && <motion.div id="plan-timing-fields" className="plan-stack plan-disclosure-content" initial={{ height: 0, opacity: 0 }} animate={{ height: 'auto', opacity: 1 }} exit={{ height: 0, opacity: 0 }} transition={transition}>
                <PlanDetailsFields draft={draft} patch={patchDraft} disabled={!editable} />
              </motion.div>}</AnimatePresence></div>
              <div className="plan-panel plan-stack"><h2>Where</h2><p>Optional. Pick a place so venues near your group can be asked.</p><WhereFields areaLabel={draft.areaLabel} coords={draft.coords} disabled={!editable} locating={locating} note={locationNote} search={api.searchPlaces} onArea={areaLabel => patchDraft({ areaLabel })} onPick={match => patchDraft({ areaLabel: match.name, coords: match.coords })} onLocate={() => locate(coords => patchDraft({ areaLabel: '', coords }))} onClear={() => patchDraft({ areaLabel: '', coords: null })} /></div>
            </>}
            {creating && step === 2 && <div className="plan-panel plan-stack"><h2>{draft.title}</h2><p>{draft.intent}</p><dl className="plan-summary"><dt>When</dt><dd>{dateRange(draft.startsAt, draft.endsAt)}</dd><dt>People</dt><dd>{draft.partySize || 'To be decided'}</dd><dt>Where</dt><dd>{planArea(draft.areaLabel, draft.coords) ?? 'To be decided'}</dd><dt>Still to arrange</dt><dd>{draft.needs.join(', ') || 'No needs selected'}</dd></dl>{(draft.budget || draft.eachEstimate || draft.sharedEstimate) && <div><h3>Plan Budget</h3>{budgetSummary(planAmounts(draft), Number(draft.partySize)).map(line => <p key={line}>{line}</p>)}</div>}<p className="plan-footnote">This creates a proposed plan. Attendance, bookings, and payments are confirmed separately.</p>{pendingInput && <p role="status">{createdId ? 'Your plan was created. Retry to load it.' : 'An attempt was sent. Retry safely with the same details.'}</p>}</div>}
            {selected && !creating && <>
              <div className="plan-panel plan-stack"><span className="plan-badge">{selected.state}</span><p>{selected.intent}</p><dl className="plan-summary"><dt>When</dt><dd>{dateRange(selected.startsAt, selected.endsAt)}</dd><dt>Group size</dt><dd>{selected.partySize ?? 'To be decided'}</dd><dt>Where</dt><dd>{selected.areaLabel ?? 'To be decided'}</dd><dt>Attendance</dt><dd>{selected.readiness.going} going · {selected.readiness.maybe} maybe · {selected.readiness.pending} pending</dd></dl>{selected.expiresAt && (selected.state === 'proposed' || selected.state === 'confirmed') && <p className="plan-footnote">{selected.state === 'proposed' ? `Confirm before ${dateLabel(selected.expiresAt)} or this plan expires.` : `Invite link and plan close ${dateLabel(selected.expiresAt)}.`}</p>}<p className="plan-footnote">Plan confirmation is the organizer's decision—not a booking or everyone's RSVP.</p>{owner && activePlan && !editing && <button className="plan-button" disabled={busy} onClick={() => { setEditing(planEditDraft(selected)); setError(''); setLocationNote(''); setCancelPrompt(false); }}>Edit details</button>}</div>
              {!editing && <div className="plan-panel plan-stack"><h2>Plan Budget</h2>
                {budgetSummary(selected, selected.partySize, selected.items).map(line => <p key={line}>{line}</p>)}
                <p className="plan-footnote">Outside prices are estimates. Check them with the provider when dates change, and remove any costs now covered by accepted offers.</p>
                {activePlan && <button className="plan-button" disabled={busy} onClick={() => void refreshPlan.current?.()}>Refresh plan</button>}
                {refreshNote && <p className="plan-footnote" role="status">{refreshNote}</p>}
              </div>}
              {owner && activePlan && editing && <div className="plan-panel plan-stack" role="group" aria-labelledby="plan-edit-heading"><h2 id="plan-edit-heading">Edit details</h2>
                <PlanDetailsFields draft={editing} patch={patchEdit} disabled={busy} items={selected.items} />
                <WhereFields areaLabel={editing.areaLabel} coords={editing.coords} disabled={busy} locating={locating} note={locationNote} search={api.searchPlaces} onArea={areaLabel => patchEdit({ areaLabel })} onPick={match => patchEdit({ areaLabel: match.name, coords: match.coords })} onLocate={() => locate(coords => patchEdit({ areaLabel: '', coords }))} onClear={() => patchEdit({ areaLabel: '', coords: null })} />
                <p className="plan-footnote">Clear a field to leave it undecided.</p>
                <button className="plan-button plan-primary" disabled={busy || locating} onClick={() => void saveEdit()}>{busy ? 'Saving…' : 'Save changes'}</button>
                <button className="plan-button" disabled={busy} onClick={() => { setEditing(null); setError(''); setLocationNote(''); }}>Cancel</button>
              </div>}
              <div className="plan-panel plan-stack"><h2>Still to arrange</h2>{selected.openNeeds.length ? selected.openNeeds.map(need => <button className="plan-button plan-choice" key={need} onClick={() => onExploreNeed(need)}>Explore {need}<ArrowRight size={16} aria-hidden="true" /></button>) : <p>No open needs. Check individual items for booking status.</p>}<p className="plan-footnote">Exploring does not attach or book an option.</p></div>
              {!!selected.items.length && <div className="plan-panel plan-stack"><h2>In this plan</h2>{selected.items.map(item => <div key={item.id}><h3>{item.title}</h3>{item.status !== 'cancelled' && item.offerPriceCents != null && <p>Offer: {planMoney(item.offerPriceCents)} per person</p>}<p>{planItemStatus(item)}{item.guestBooking?.bookedFor && item.status !== 'cancelled' && !item.booked ? ` for ${dateLabel(item.guestBooking.bookedFor)}` : ''} · {item.needKind}</p>{item.tableBooking && item.status !== 'cancelled' && <a className="plan-footnote" href={item.tableBooking.url} target="_blank" rel="noopener noreferrer">Book on {item.tableBooking.label} ↗</a>}</div>)}</div>}
              {activePlan && <div className="plan-panel plan-stack"><h2>{owner ? 'Organize your plan' : 'Your attendance'}</h2>{owner && selected.state === 'proposed' && <button className="plan-button plan-primary" disabled={busy} onClick={() => void updatePlan('confirm')}>Confirm plan</button>}{(['accepted', 'maybe', 'declined'] as const).map(response => <button key={response} className="plan-button" disabled={busy} onClick={() => void updatePlan(response)}>{response === 'accepted' ? "I'm going" : response === 'maybe' ? 'Maybe' : "Can't go"}</button>)}{owner && <button className="plan-button" disabled={busy} onClick={() => setCancelPrompt(true)}>Cancel plan…</button>}{cancelPrompt && <div role="group" aria-label="Confirm cancellation"><p>Cancel this plan? This cannot be undone and does not cancel separate bookings.</p><button className="plan-button" disabled={busy} onClick={() => void updatePlan('cancel')}>Yes, cancel plan</button><button className="plan-button" disabled={busy} onClick={() => setCancelPrompt(false)}>Keep plan</button></div>}</div>}
            </>}
          </motion.div>
        </AnimatePresence>
      </div>
      {(creating || selected) && <footer className="plan-footer">
        <motion.button className="plan-button" whileTap={press} transition={transition} disabled={busy || Boolean(pendingInput)} onClick={() => { setError(''); setCancelPrompt(false); setEditing(null); setLocationNote(''); if (creating && step > 0) setStep(value => value - 1); else { setCreating(false); setSelected(null); } }}><ArrowLeft aria-hidden="true" size={20} />{creating && step > 0 ? 'Back' : 'All plans'}</motion.button>
        {creating && <motion.button className="plan-button plan-primary" whileTap={press} transition={transition} disabled={busy} onClick={() => step === 2 ? void create() : advance()}>{busy ? 'Saving…' : step === 2 ? pendingInput ? 'Retry safely' : 'Create plan' : 'Continue'}{!busy && <ArrowRight aria-hidden="true" size={20} />}</motion.button>}
      </footer>}
      {busy && <span className="plan-sr-only" role="status">Updating plan…</span>}
    </section>
  </DeepSpaceSurface>;
}
