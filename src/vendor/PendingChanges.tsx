import type { PendingChange } from './profile.ts';

/**
 * Changes waiting for Bytspot. Said where the vendor made them, because the
 * screen still shows the approved details and would otherwise look unsaved.
 */
export function PendingChanges({
  changes,
  busy,
  onWithdraw,
}: {
  changes: PendingChange[];
  busy: boolean;
  /** Absent for a seat that cannot edit the business. */
  onWithdraw?: (id: string) => void;
}) {
  if (changes.length === 0) return null;
  return (
    <ul className="vendor-pending" aria-label="Waiting for Bytspot">
      {changes.map((change) => (
        <li key={change.id}>
          <div>
            <strong>{change.value}</strong>
            <p className="vendor-muted">
              Waiting for Bytspot to approve. {change.kind === 'place' && !change.locationId ? 'Guests cannot see this place yet.' : 'Guests still see your current details.'}
            </p>
          </div>
          {onWithdraw ? (
            <button type="button" className="vendor-link" disabled={busy} aria-label={`Undo ${change.value}`} onClick={() => onWithdraw(change.id)}>
              Undo
            </button>
          ) : null}
        </li>
      ))}
    </ul>
  );
}
