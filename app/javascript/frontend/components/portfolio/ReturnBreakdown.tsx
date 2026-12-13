import React, { useState } from 'react';
import { useQuery, keepPreviousData } from '@tanstack/react-query';
import portfolioService, { ContributionData, ContributionPosition } from '../../services/portfolio';
import { usePrivacy } from '../../contexts/PrivacyContext';
import { useCurrency } from '../../contexts/CurrencyContext';
import LoadingSpinner from '../ui/LoadingSpinner';

// What drove the return: per holding in money, split into price, dividends and
// currency, against the MSCI ACWI. Amounts arrive in the display currency.

const PERIODS = [
  { key: 'ytd', label: 'YTD', months: 0 },
  { key: '1y', label: '1Y', months: 12 },
  { key: '3y', label: '3Y', months: 36 },
  { key: '5y', label: '5Y', months: 60 },
] as const;
type PeriodKey = (typeof PERIODS)[number]['key'];

const POS = '#15803d';
const NEG = '#b91c1c';
const MUTED = '#71717a';
const FAINT = '#a1a1aa';

const periodStart = (months: number) => {
  const d = new Date();
  if (months === 0) return `${d.getFullYear()}-01-01`;
  d.setMonth(d.getMonth() - months);
  return d.toISOString().slice(0, 10);
};
const pct = (v: number | null | undefined) => (v == null ? '–' : `${v >= 0 ? '+' : '−'}${Math.abs(v).toFixed(1)}%`);
const tone = (v: number | null | undefined) => (v == null ? MUTED : v >= 0 ? POS : NEG);
export const shortName = (name: string) =>
  name
    .replace(/\b(iShares|Xtrackers|Core|UCITS|ETF|INC|CORP(ORATION)?|AG|SE|PLC|HOLDING|GROUP|LTD|\(DE\)|Acc|Dist|1C|N)\b\.?/gi, '')
    .replace(/\s+/g, ' ')
    .trim();

export const ReturnBreakdownView: React.FC<{ data: ContributionData; periods?: React.ReactNode }> = ({ data, periods }) => {
  const [open, setOpen] = useState<string | null>(null);
  const [all, setAll] = useState(false);
  const { isPrivateMode } = usePrivacy();
  const money = (v: number) =>
    `${v >= 0 ? '+' : '−'}${isPrivateMode ? '***' : new Intl.NumberFormat('en-US', { style: 'currency', currency: data.currency, maximumFractionDigits: 0 }).format(Math.abs(v))}`;

  const rows = [...data.positions].sort((a, b) => b.total - a.total);
  const top = rows.filter((r) => r.total > 0).slice(0, 3);
  const drag = rows.filter((r) => r.total < 0).slice(-1);
  const shown = all ? rows : [...top, ...drag];
  const maxAbs = Math.max(...rows.map((r) => Math.abs(r.total)), 1);

  return (
    <div className="card card-forest h-100">
      <div className="card-body p-3 p-md-4">
        <div className="d-flex justify-content-between align-items-baseline">
          <h5 className="card-title mb-0 fw-semibold text-forest-600">What drove your return</h5>
          {periods}
        </div>
        <div style={{ fontSize: '0.95rem', marginTop: 8, fontVariantNumeric: 'tabular-nums' }}>
          <span style={{ color: tone(data.return_pct), fontWeight: 600 }}>{pct(data.return_pct)}</span>
          <span style={{ color: tone(data.gain) }}> · {money(data.gain)}</span>
          {data.benchmark && <span style={{ color: MUTED, fontSize: '0.82rem' }}> · {data.benchmark.name} {pct(data.benchmark.return_pct)}</span>}
        </div>
        <div style={{ fontSize: '0.75rem', color: FAINT, marginTop: 4, fontVariantNumeric: 'tabular-nums' }}>
          Price {money(data.effects.price.amount)} · Dividends {money(data.effects.dividends.amount)} · Currency {money(data.effects.currency.amount)}
        </div>

        <div style={{ marginTop: 10 }}>
          {shown.map((r) => {
            const k = `${r.kind}-${r.id}`;
            return <Row key={k} r={r} maxAbs={maxAbs} money={money} open={open === k} onClick={() => setOpen(open === k ? null : k)} />;
          })}
        </div>
        {(rows.length > shown.length || all) && (
          <button type="button" onClick={() => setAll(!all)} className="border-0 bg-transparent p-0"
            style={{ fontSize: '0.8rem', fontWeight: 600, color: '#4f46e5', marginTop: 6 }}>
            {all ? 'Show less' : `All ${rows.length} holdings`}
          </button>
        )}
        {all && (
          <div style={{ fontSize: '0.7rem', color: FAINT, marginTop: 10, lineHeight: 1.45 }}>
            Since {new Date(data.from).toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric' })}, assuming
            today&apos;s share counts. Currency shows only for holdings quoted in another currency — a EUR-listed ETF carries it inside its price.
            {data.uncovered.length ? ` Not included: ${data.uncovered.map((u) => shortName(u.name)).join(', ')}.` : ''}
          </div>
        )}
      </div>
    </div>
  );
};

const Row: React.FC<{ r: ContributionPosition; maxAbs: number; money: (v: number) => string; open: boolean; onClick: () => void }> = ({
  r, maxAbs, money, open, onClick,
}) => (
  <div role="button" onClick={onClick} style={{ padding: '7px 0', cursor: 'pointer' }}>
    <div className="d-flex justify-content-between gap-3">
      <span className="text-truncate" style={{ fontSize: '0.85rem', color: '#18181b' }}>{shortName(r.name)}</span>
      <span style={{ fontSize: '0.85rem', fontWeight: 500, color: tone(r.total), fontVariantNumeric: 'tabular-nums' }}>{money(r.total)}</span>
    </div>
    <div style={{ height: 3, marginTop: 5 }}>
      <div style={{ width: `${(Math.abs(r.total) / maxAbs) * 100}%`, height: 3, borderRadius: 2, background: r.total >= 0 ? '#86c99a' : '#e8a0a0' }} />
    </div>
    {open && (
      <div style={{ fontSize: '0.75rem', color: MUTED, marginTop: 6, fontVariantNumeric: 'tabular-nums' }}>
        Own return {pct(r.return_pct)} · price {money(r.price)}
        {Math.abs(r.dividends) >= 1 ? ` · dividends ${money(r.dividends)}` : ''}
        {Math.abs(r.currency) >= 1 ? ` · currency ${money(r.currency)}` : ''}
      </div>
    )}
  </div>
);

// Performance tab: with a small period switch in the header.
export const ReturnBreakdownCard: React.FC<{ portfolioId: number }> = ({ portfolioId }) => {
  const [period, setPeriod] = useState<PeriodKey>('ytd');
  const { displayCurrency } = useCurrency();
  const from = periodStart(PERIODS.find((p) => p.key === period)!.months);
  const q = useQuery({
    queryKey: ['portfolio-contribution', portfolioId, from, displayCurrency],
    queryFn: () => portfolioService.getContribution(portfolioId, from, displayCurrency),
    staleTime: 5 * 60 * 1000,
    placeholderData: keepPreviousData,
  });
  const periods = (
    <div className="d-flex gap-2">
      {PERIODS.map((p) => (
        <button key={p.key} type="button" onClick={() => setPeriod(p.key)} className="border-0 bg-transparent p-0"
          style={{ fontSize: '0.75rem', fontWeight: p.key === period ? 600 : 500, color: p.key === period ? '#000537' : FAINT }}>
          {p.label}
        </button>
      ))}
    </div>
  );
  if (!q.data)
    return (
      <div className="card card-forest h-100">
        <div className="card-body p-3 p-md-4">
          <div className="d-flex justify-content-between align-items-baseline">
            <h5 className="card-title mb-0 fw-semibold text-forest-600">What drove your return</h5>
            {periods}
          </div>
          {q.isError
            ? <div style={{ fontSize: '0.82rem', color: MUTED, marginTop: 12 }}>Could not be computed right now.</div>
            : <LoadingSpinner size="sm" text="Breaking down your return…" />}
        </div>
      </div>
    );
  return (
    <div className="h-100" style={{ opacity: q.isFetching ? 0.6 : 1, transition: 'opacity 0.15s' }}>
      <ReturnBreakdownView data={q.data} periods={periods} />
    </div>
  );
};
