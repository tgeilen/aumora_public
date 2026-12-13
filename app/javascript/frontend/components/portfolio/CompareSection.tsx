import React, { useMemo, useState } from 'react';
import { CorrelationCard } from './CorrelationCard';
import { useSearchParams } from 'react-router-dom';
import { keepPreviousData, useQuery } from '@tanstack/react-query';
import portfolioService, { Portfolio, UnresolvedRef } from '../../services/portfolio';
import ComparisonChart from './ComparisonChart';
import FinancialsChart, { FinancialsData } from './FinancialsChart';
import InsightsSection from './InsightsSection';
import LoadingSpinner from '../ui/LoadingSpinner';

// Compare tab: the same comparison/financials data the chat agent uses
// (compare_instruments, get_financials), driven directly from the UI.
// State lives in the URL (?tab=compare&refs=AAPL,MSFT&period=3y) so a view can be
// bookmarked or shared.

const NAVY = '#000537';
const MUTED = '#71717a';
const MAX_REFS = 5;

const PERIODS = ['1m', '6m', 'ytd', '1y', '3y', '5y', '10y', 'max'] as const;
type Period = (typeof PERIODS)[number];

const isoDate = (d: Date) =>
  `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;

const periodStart = (p: Period): string => {
  const d = new Date();
  if (p === 'max') return '1980-01-01';
  if (p === 'ytd') return `${d.getFullYear()}-01-01`;
  const n = parseInt(p, 10);
  if (p.endsWith('m')) d.setMonth(d.getMonth() - n);
  else d.setFullYear(d.getFullYear() - n);
  return isoDate(d);
};

const pill = (active: boolean): React.CSSProperties => ({
  border: `1px solid ${active ? NAVY : '#e4e4e7'}`,
  background: active ? NAVY : '#fff',
  color: active ? '#fff' : '#3f3f46',
  borderRadius: 999,
  padding: '3px 11px',
  fontSize: '0.78rem',
  cursor: 'pointer',
  whiteSpace: 'nowrap',
});

interface Props {
  portfolioId: number;
  portfolio?: Portfolio;
}

const CompareSection: React.FC<Props> = ({ portfolioId, portfolio }) => {
  const [searchParams, setSearchParams] = useSearchParams();
  const refs = useMemo(
    () => (searchParams.get('refs') || '').split(',').map((r) => r.trim()).filter(Boolean).slice(0, MAX_REFS),
    [searchParams],
  );
  const periodParam = searchParams.get('period') as Period | null;
  const period: Period = periodParam && PERIODS.includes(periodParam) ? periodParam : '1y';
  const [draft, setDraft] = useState('');

  const update = (next: { refs?: string[]; period?: Period }) => {
    const params = new URLSearchParams(searchParams);
    const r = next.refs ?? refs;
    if (r.length) params.set('refs', r.join(','));
    else params.delete('refs');
    params.set('period', next.period ?? period);
    params.set('tab', 'compare');
    setSearchParams(params, { replace: true });
  };

  const addRef = (raw: string) => {
    const ref = raw.trim();
    if (!ref || refs.length >= MAX_REFS) return;
    if (refs.some((r) => r.toLowerCase() === ref.toLowerCase())) return;
    update({ refs: [...refs, ref] });
  };
  const removeRef = (ref: string) => update({ refs: refs.filter((r) => r !== ref) });
  const replaceRef = (from: string, to: string) =>
    update({ refs: refs.map((r) => (r === from ? to : r)).filter((r, i, a) => a.indexOf(r) === i) });

  const onKeyDown = (e: React.KeyboardEvent<HTMLInputElement>) => {
    if (e.key === 'Enter' || e.key === ',') {
      e.preventDefault();
      addRef(draft);
      setDraft('');
    } else if (e.key === 'Backspace' && !draft && refs.length) {
      removeRef(refs[refs.length - 1]);
    }
  };

  // Quick-add from the portfolio: direct stocks first, then ETFs.
  const suggestions = useMemo(() => {
    const assets = (portfolio?.asset_entries || []).map((e) => ({ ref: e.asset.identifier, name: e.asset.name }));
    const etfs = (portfolio?.entries || []).map((e) => ({ ref: e.etf.ticker, name: e.etf.name }));
    const taken = new Set(refs.map((r) => r.toLowerCase()));
    return [...assets, ...etfs].filter((s) => s.ref && !taken.has(s.ref.toLowerCase())).slice(0, 14);
  }, [portfolio, refs]);

  const from = periodStart(period);
  const comparison = useQuery({
    queryKey: ['instrument-comparison', portfolioId, refs.join(','), from],
    queryFn: () => portfolioService.getInstrumentComparison(portfolioId, refs, from),
    enabled: refs.length >= 2,
    staleTime: 10 * 60 * 1000,
    placeholderData: keepPreviousData,
    retry: false,
  });
  const data = refs.length >= 2 ? comparison.data : undefined;

  // Financials only make sense for companies, not funds.
  const stocks = (data?.instruments || []).filter((x) => x.type === 'asset');

  return (
    <div className="d-flex flex-column gap-4">
      <div className="chart-card">
        <div className="fw-semibold mb-1" style={{ fontSize: '0.95rem', color: NAVY }}>Compare stocks &amp; ETFs</div>
        <div style={{ fontSize: '0.8rem', color: MUTED, marginBottom: 12 }}>
          Add 2–{MAX_REFS} tickers or names (e.g. AAPL, Microsoft, IWDA). Press Enter to add.
        </div>

        <div
          className="d-flex flex-wrap align-items-center gap-2"
          style={{ border: '1px solid #e4e4e7', borderRadius: 12, padding: '6px 8px', minHeight: 42 }}
        >
          {refs.map((r) => (
            <span key={r} style={{ ...pill(true), display: 'inline-flex', alignItems: 'center', gap: 6, cursor: 'default' }}>
              {r}
              <button
                type="button"
                aria-label={`Remove ${r}`}
                onClick={() => removeRef(r)}
                className="border-0 bg-transparent p-0"
                style={{ color: '#fff', opacity: 0.7, lineHeight: 1, cursor: 'pointer' }}
              >
                ×
              </button>
            </span>
          ))}
          {refs.length < MAX_REFS && (
            <input
              value={draft}
              onChange={(e) => setDraft(e.target.value)}
              onKeyDown={onKeyDown}
              onBlur={() => { if (draft.trim()) { addRef(draft); setDraft(''); } }}
              placeholder={refs.length ? 'Add another…' : 'Ticker or company name'}
              className="border-0 flex-grow-1"
              style={{ outline: 'none', fontSize: '0.85rem', minWidth: 140, padding: '4px 2px' }}
            />
          )}
        </div>

        {suggestions.length > 0 && refs.length < MAX_REFS && (
          <div className="d-flex flex-wrap align-items-center gap-2 mt-2">
            <span style={{ fontSize: '0.75rem', color: MUTED }}>From your portfolio:</span>
            {suggestions.map((s) => (
              <button key={s.ref} type="button" title={s.name} onClick={() => addRef(s.ref)} style={pill(false)}>
                + {s.ref}
              </button>
            ))}
          </div>
        )}

        <div className="d-flex flex-wrap gap-2 mt-3">
          {PERIODS.map((p) => (
            <button key={p} type="button" onClick={() => update({ period: p })} style={pill(p === period)}>
              {p.toUpperCase()}
            </button>
          ))}
        </div>
      </div>

      {data?.unresolved?.length ? <UnresolvedNotice items={data.unresolved} onPick={replaceRef} onRemove={removeRef} /> : null}

      {refs.length < 2 ? (
        <div className="text-center py-4" style={{ fontSize: '0.85rem', color: '#a1a1aa' }}>
          Pick at least two instruments to compare.
        </div>
      ) : comparison.isLoading ? (
        <div className="chart-card d-flex justify-content-center py-5">
          <LoadingSpinner text="Fetching prices and fundamentals…" />
        </div>
      ) : comparison.isError ? (
        <div className="alert alert-warning mb-0">Comparison failed to load. Try again in a moment.</div>
      ) : data && data.instruments.length > 0 ? (
        <div style={{ opacity: comparison.isFetching ? 0.55 : 1, transition: 'opacity 0.15s' }}>
          <ComparisonChart data={data} />
          {data.instruments.length < 2 && (
            <div style={{ fontSize: '0.78rem', color: MUTED, marginTop: 6 }}>
              Only one instrument could be found, so there is nothing to compare it against yet.
            </div>
          )}
        </div>
      ) : null}

      {data && data.instruments.length > 0 && (
        <InsightsSection
          portfolioId={portfolioId}
          refs={data.instruments.map((x) => x.ref)}
          from={from}
          labels={Object.fromEntries(data.instruments.map((x) => [x.ref, x.ticker || x.ref]))}
        />
      )}

      {data && data.instruments.length >= 2 && (
        <CorrelationCard
          portfolioId={portfolioId}
          refs={data.instruments.map((x) => x.ref)}
          title="How they move together"
        />
      )}

      {stocks.length > 0 && <FinancialsPanel portfolioId={portfolioId} stocks={stocks.map((x) => ({ ref: x.ref, label: x.ticker || x.ref, name: x.name }))} />}
    </div>
  );
};

const UnresolvedNotice: React.FC<{
  items: UnresolvedRef[];
  onPick: (from: string, to: string) => void;
  onRemove: (ref: string) => void;
}> = ({ items, onPick, onRemove }) => (
  <div className="chart-card" style={{ borderColor: '#fde68a', background: '#fffbeb' }}>
    {items.map((u) => (
      <div key={u.ref} style={{ fontSize: '0.8rem', color: '#78350f', marginBottom: 4 }}>
        <strong>{u.ref}</strong>{' '}
        {u.candidates.length ? 'matches several instruments. Did you mean:' : 'was not found in the database.'}{' '}
        {u.candidates.slice(0, 6).map((c) => {
          const ref = (c.type === 'etf' ? c.ticker : c.identifier) || c.name;
          return (
            <button key={`${c.type}-${ref}`} type="button" onClick={() => onPick(u.ref, ref)}
                    style={{ ...pill(false), margin: '2px 4px 2px 0' }} title={c.name}>
              {ref} · {c.name.length > 28 ? `${c.name.slice(0, 28)}…` : c.name}
            </button>
          );
        })}
        <button type="button" onClick={() => onRemove(u.ref)} className="border-0 bg-transparent"
                style={{ color: '#92400e', textDecoration: 'underline', fontSize: '0.78rem' }}>
          remove
        </button>
      </div>
    ))}
  </div>
);

// --- Financials for one of the compared stocks ---------------------------------

type Num = number | null | undefined;

const scaleFor = (max: number) =>
  max >= 1e12 ? { div: 1e12, unit: 'T' } : max >= 1e9 ? { div: 1e9, unit: 'B' } : max >= 1e6 ? { div: 1e6, unit: 'M' } : { div: 1, unit: '' };

const periodLabel = (end: string, frequency?: string) => {
  const d = new Date(end);
  if (Number.isNaN(d.getTime())) return end;
  return frequency === 'quarterly'
    ? `Q${Math.floor(d.getUTCMonth() / 3) + 1} ${String(d.getUTCFullYear()).slice(2)}`
    : `FY${d.getUTCFullYear()}`;
};

type RowKind = 'amount' | 'pct' | 'eps' | 'mult';
const ROWS: { key: string; label: string; kind: RowKind; ratio?: boolean; strong?: boolean }[] = [
  { key: 'revenue', label: 'Revenue', kind: 'amount', strong: true },
  { key: 'revenue_growth', label: '  growth', kind: 'pct', ratio: true },
  { key: 'gross_margin', label: 'Gross margin', kind: 'pct', ratio: true },
  { key: 'operating_income', label: 'Operating income', kind: 'amount' },
  { key: 'operating_margin', label: '  margin', kind: 'pct', ratio: true },
  { key: 'net_income', label: 'Net income', kind: 'amount', strong: true },
  { key: 'net_margin', label: '  margin', kind: 'pct', ratio: true },
  { key: 'diluted_eps', label: 'EPS (diluted)', kind: 'eps' },
  { key: 'eps_growth', label: '  growth', kind: 'pct', ratio: true },
  { key: 'free_cash_flow', label: 'Free cash flow', kind: 'amount', strong: true },
  { key: 'fcf_margin', label: '  margin', kind: 'pct', ratio: true },
  { key: 'research_development', label: 'R&D', kind: 'amount' },
  { key: 'rd_intensity', label: '  % of revenue', kind: 'pct', ratio: true },
  { key: 'dividends_paid', label: 'Dividends paid', kind: 'amount' },
  { key: 'share_buybacks', label: 'Share buybacks', kind: 'amount' },
  { key: 'return_on_equity', label: 'Return on equity', kind: 'pct', ratio: true },
  { key: 'cash', label: 'Cash', kind: 'amount' },
  { key: 'total_debt', label: 'Total debt', kind: 'amount' },
  { key: 'debt_to_equity', label: 'Debt / equity', kind: 'mult', ratio: true },
];

const FinancialsPanel: React.FC<{ portfolioId: number; stocks: { ref: string; label: string; name: string }[] }> = ({
  portfolioId, stocks,
}) => {
  const [picked, setPicked] = useState<string | null>(null);
  const [frequency, setFrequency] = useState<'annual' | 'quarterly'>('annual');
  const active = stocks.find((s) => s.ref === picked)?.ref ?? stocks[0].ref;

  const q = useQuery({
    queryKey: ['instrument-financials', portfolioId, active, frequency],
    queryFn: () => portfolioService.getInstrumentFinancials(portfolioId, active, frequency, frequency === 'annual' ? 10 : 8),
    staleTime: 30 * 60 * 1000,
    retry: false,
  });
  const fin = q.data;

  return (
    <div className="chart-card">
      <div className="d-flex flex-wrap justify-content-between align-items-center gap-2 mb-3">
        <div className="d-flex flex-wrap align-items-center gap-2">
          <span className="fw-semibold me-1" style={{ fontSize: '0.95rem', color: NAVY }}>Financials</span>
          {stocks.map((s) => (
            <button key={s.ref} type="button" title={s.name} onClick={() => setPicked(s.ref)} style={pill(s.ref === active)}>
              {s.label}
            </button>
          ))}
        </div>
        <div className="d-flex gap-2">
          {(['annual', 'quarterly'] as const).map((f) => (
            <button key={f} type="button" onClick={() => setFrequency(f)} style={pill(f === frequency)}>
              {f === 'annual' ? 'Annual' : 'Quarterly'}
            </button>
          ))}
        </div>
      </div>

      {q.isLoading ? (
        <div className="d-flex justify-content-center py-5"><LoadingSpinner text="Loading statements…" /></div>
      ) : q.isError ? (
        <div style={{ fontSize: '0.82rem', color: MUTED }}>Financials could not be loaded right now.</div>
      ) : !fin || fin.status !== 'resolved' ? (
        <div style={{ fontSize: '0.82rem', color: MUTED }}>
          No financial statements available for this instrument
          {fin?.rate_limited ? ' (data provider is rate-limiting, try again shortly)' : ''}.
          {fin?.notes?.map((n) => <div key={n} style={{ fontSize: '0.75rem', marginTop: 4 }}>{n}</div>)}
        </div>
      ) : (
        <>
          <FinancialsChart data={fin as FinancialsData} bare />
          <FinancialsTable data={fin as FinancialsData} />
          {fin.notes && fin.notes.length > 0 && (
            <ul style={{ fontSize: '0.72rem', color: '#a1a1aa', margin: '10px 0 0', paddingLeft: 16 }}>
              {fin.notes.map((n) => <li key={n}>{n}</li>)}
            </ul>
          )}
        </>
      )}
    </div>
  );
};

const FinancialsTable: React.FC<{ data: FinancialsData }> = ({ data }) => {
  // Oldest -> newest, matching the chart above.
  const periods = [...(data.periods || [])].reverse();
  const ratios = new Map((data.ratios || []).map((r) => [r.period_end as string, r]));
  const max = Math.max(0, ...periods.map((p) => Math.abs((p.revenue as number) || 0)));
  const { div, unit } = scaleFor(max);

  const fmt = (v: Num | string, kind: RowKind) => {
    if (typeof v !== 'number') return '–';
    switch (kind) {
      case 'pct': return `${(v * 100).toFixed(1)}%`;
      case 'mult': return `${v.toFixed(2)}×`;
      case 'eps': return v.toFixed(2);
      default: return (v / div).toLocaleString('en-US', { maximumFractionDigits: div === 1 ? 0 : 1 });
    }
  };
  const valueOf = (row: (typeof ROWS)[number], p: Record<string, Num | string>) =>
    row.ratio ? ratios.get(p.period_end as string)?.[row.key] : p[row.key];
  const rows = ROWS.filter((r) => periods.some((p) => typeof valueOf(r, p) === 'number'));

  if (!periods.length) return null;
  return (
    <div style={{ overflowX: 'auto', marginTop: 14 }}>
      <table style={{ width: '100%', fontSize: '0.78rem', borderCollapse: 'collapse' }}>
        <thead>
          <tr>
            <th style={{ textAlign: 'left', color: MUTED, fontWeight: 500, padding: '4px 6px', whiteSpace: 'nowrap' }}>
              {data.currency} {unit}
            </th>
            {periods.map((p) => (
              <th key={p.period_end as string} style={{ textAlign: 'right', color: MUTED, fontWeight: 500, padding: '4px 6px', whiteSpace: 'nowrap' }}>
                {periodLabel(p.period_end as string, data.frequency)}
              </th>
            ))}
          </tr>
        </thead>
        <tbody>
          {rows.map((r) => {
            const sub = r.label.startsWith('  ');
            return (
              <tr key={r.key} style={{ borderTop: sub ? 'none' : '1px solid #f1f1f3' }}>
                <td style={{
                  color: sub ? '#a1a1aa' : '#52525b', padding: sub ? '1px 6px 4px 18px' : '4px 6px',
                  whiteSpace: 'nowrap', fontWeight: r.strong ? 600 : 400,
                }}>
                  {r.label.trim()}
                </td>
                {periods.map((p) => {
                  const v = valueOf(r, p);
                  const negative = typeof v === 'number' && v < 0;
                  return (
                    <td key={p.period_end as string} style={{
                      textAlign: 'right', padding: sub ? '1px 6px 4px' : '4px 6px', fontVariantNumeric: 'tabular-nums',
                      color: negative ? '#b91c1c' : sub ? '#71717a' : NAVY, fontWeight: r.strong ? 600 : 400,
                    }}>
                      {fmt(v, r.kind)}
                    </td>
                  );
                })}
              </tr>
            );
          })}
        </tbody>
      </table>
    </div>
  );
};

export default CompareSection;
