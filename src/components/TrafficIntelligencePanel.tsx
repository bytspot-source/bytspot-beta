import { ChevronRight } from 'lucide-react';

interface TrafficIntelligencePanelProps {
  isDarkMode: boolean;
  isExpanded: boolean;
  onToggle: () => void;
}

/**
 * Mounted by MapSection, which the shipping web entry does not boot.
 * Road incidents and live speeds are not available, so this panel stays empty
 * of invented alerts, speed limits, and random speeds.
 */
export function TrafficIntelligencePanel({ isDarkMode, isExpanded, onToggle }: TrafficIntelligencePanelProps) {
  if (!isExpanded) return null;

  return (
    <div
      data-testid="traffic-intelligence-panel"
      role="dialog"
      aria-label="Traffic Intelligence"
      className={`fixed top-16 right-0 bottom-24 z-40 flex w-[340px] max-w-[90vw] flex-col border-l-2 border-slate-600 shadow-2xl ${isDarkMode ? 'bg-slate-950' : 'bg-slate-900'}`}
    >
      <div className="flex items-center justify-between border-b border-slate-700 px-4 py-4">
        <h3 className="text-[17px] text-white" style={{ fontWeight: 700 }}>
          Traffic Intel
        </h3>
        <button
          type="button"
          onClick={onToggle}
          className="flex h-8 w-8 items-center justify-center rounded-full border border-slate-500 bg-slate-900 text-white"
          aria-label="Close Traffic Intelligence"
        >
          <ChevronRight className="h-4 w-4" strokeWidth={2.5} />
        </button>
      </div>
      <p className="px-4 py-4 text-[14px] text-slate-100" style={{ fontWeight: 500 }}>
        Road incidents and live speeds aren&apos;t available. No drive time or congestion is estimated here.
      </p>
    </div>
  );
}
