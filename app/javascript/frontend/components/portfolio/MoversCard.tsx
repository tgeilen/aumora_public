import React, { useState } from 'react';
import { PerformancePosition } from '../../services/portfolio';
import { usePrivacy } from '../../contexts/PrivacyContext';
import { useCurrency } from '../../contexts/CurrencyContext';
import { shortName } from './ReturnBreakdown';

type Sort = 'pct' | 'value' | 'weight';
const SORTS: { key: Sort; label: string }[] = [
  { key: 'value', label: 'Change €' },
  { key: 'pct', label: 'Change %' },
  { key: 'weight', label: 'Size' },
];

const POS = '#15803d';
const NEG = '#b91c1c';
const MUTED = '#71717a';
const FAINT = '#a1a1aa';
const COLLAPSED = 8;

const tone = (v: number | null | undefined) => (v == null ? MUTED : v >= 0 ? POS : NEG);
const pct = (v: number | null | undefined) => (v == null ? '–' : `${v >= 0 ? '+' : '−'}${Math.abs(v).toFixed(2)}%`);

// Value moved today: current value / (1 + r) is yesterday's close.
const dayValue = (p: PerformancePosition) =>
  p.day_change_pct == null ? 0 : (p.current_value * p.day_change_pct) / (100 + p.day_change_pct);

// Today's move of every holding as a diverging bar (green right, red left),
// sortable by money impact, % move or size. Values arrive in USD.
const MoversCard: React.FC<{ positions: PerformancePosition[]; total: number }> = ({ positions, total }) => {
  const { isPrivateMode } = usePrivacy();
  const { formatAmount, displayCurrency } = useCurrency();
  const [sort, setSort] = useState<Sort>('value');
  const [all, setAll] = useState(false);
  const money = (usd: number) => formatAmount(usd, isPrivateMode, { minimumFractionDigits: 0, maximumFractionDigits: 0 });
  const signed = (usd: number) => `${usd >= 0 ? '+' : '−'}${money(Math.abs(usd))}`;

  const rows = positions.map((p) => ({ p, move: dayValue(p) }));
  const priced = rows.filter((r) => r.p.day_change_pct != null);
  const dayMove = priced.reduce((s, r) => s + r.move, 0);
  const dayPct = (dayMove / (total - dayMove || 1)) * 100;
  const up = priced.filter((r) => r.p.day_change_pct! > 0).length;
  const down = priced.filter((r) => r.p.day_change_pct! < 0).length;
  const flat = priced.length - up - down;
  const best = [...priced].sort((a, b) => b.move - a.move)[0];
  const worst = [...priced].sort((a, b) => a.move - b.move)[0];

  const sorted = [...rows].sort((a, b) => {
    if (sort === 'weight') return b.p.current_value - a.p.current_value;
    if (sort === 'value') return b.move - a.move;
    return (b.p.day_change_pct ?? -Infinity) - (a.p.day_change_pct ?? -Infinity);
  });
  const metric = (r: (typeof rows)[number]) => (sort === 'pct' ? r.p.day_change_pct ?? 0 : r.move);
  const maxAbs = Math.max(...sorted.map((r) => Math.abs(metric(r))), 1e-9);
  const shown = all ? sorted : sorted.slice(0, COLLAPSED);
  const currencySymbol = displayCurrency === 'EUR' ? '€' : displayCurrency;

  return (
    <div className="card card-forest h-100">
      <div className="card-body p-3 p-md-4">
        <div className="d-flex justify-content-between align-items-baseline">
          <h5 className="card-title mb-0 fw-semibold text-forest-600">Today</h5>
          <div className="d-flex gap-2">
            {SORTS.map((s) => (
              <button key={s.key} type="button" onClick={() => setSort(s.key)} className="border-0 bg-transparent p-0"
                style={{ fontSize: '0.75rem', fontWeight: s.key === sort ? 600 : 500, color: s.key === sort ? '#000537' : FAINT }}>
                {s.key === 'value' ? `Change ${currencySymbol}` : s.label}
              </button>
            ))}
          </div>
        </div>
        <div style={{ marginTop: 6, fontVariantNumeric: 'tabular-nums' }}>
          <span style={{ fontSize: '1.35rem', fontWeight: 600, color: tone(dayMove) }}>{signed(dayMove)}</span>
          <span style={{ fontSize: '0.85rem', color: tone(dayPct), marginLeft: 8 }}>{pct(dayPct)}</span>
        </div>

        <div className="d-flex" style={{ height: 6, borderRadius: 3, overflow: 'hidden', gap: 2, marginTop: 10 }}>
          {up > 0 && <div style={{ flex: up, background: POS }} />}
          {flat > 0 && <div style={{ flex: flat, background: '#d4d4d8' }} />}
          {down > 0 && <div style={{ flex: down, background: NEG }} />}
        </div>
        <div className="d-flex gap-3" style={{ fontSize: '0.75rem', marginTop: 6 }}>
          <span style={{ color: POS }}>{up} up</span>
          {flat > 0 && <span style={{ color: MUTED }}>{flat} flat</span>}
          <span style={{ color: NEG }}>{down} down</span>
          {best && worst && best !== worst && (
            <span className="ms-auto text-truncate" style={{ color: FAINT }}>
              Biggest lift <span style={{ color: '#18181b' }}>{shortName(best.p.name)}</span> · drag{' '}
              <span style={{ color: '#18181b' }}>{shortName(worst.p.name)}</span>
            </span>
          )}
        </div>

        <div style={{ marginTop: 10 }}>
          {shown.map((r, i) => {
            const m = metric(r);
            const w = (Math.abs(m) / maxAbs) * 100;
            return (
              <div key={`${r.p.type}-${r.p.id}`} style={{ padding: '8px 0', borderTop: i ? '1px solid #f4f4f5' : 'none' }}>
                <div className="d-flex justify-content-between gap-3" style={{ fontSize: '0.84rem' }}>
                  <span className="text-truncate" style={{ color: '#18181b', fontWeight: 500 }}>{shortName(r.p.name)}</span>
                  <span style={{ color: tone(r.p.day_change_pct), fontWeight: 600, fontVariantNumeric: 'tabular-nums' }}>{pct(r.p.day_change_pct)}</span>
                </div>
                <div className="d-flex justify-content-between gap-3" style={{ fontSize: '0.74rem', color: FAINT, fontVariantNumeric: 'tabular-nums' }}>
                  <span>{money(r.p.current_value)} · {((r.p.current_value / (total || 1)) * 100).toFixed(1)}%</span>
                  <span style={{ color: tone(r.move), fontWeight: 500 }}>{r.p.day_change_pct == null ? 'no quote' : signed(r.move)}</span>
                </div>
                <div className="d-flex align-items-center" style={{ height: 5, marginTop: 4 }}>
                  <div className="d-flex justify-content-end" style={{ flex: 1 }}>
                    {m < 0 && <div style={{ width: `${w}%`, height: 5, borderRadius: 3, background: NEG }} />}
                  </div>
                  <div style={{ width: 1, height: 9, background: '#d4d4d8' }} />
                  <div className="d-flex" style={{ flex: 1 }}>
                    {m > 0 && <div style={{ width: `${w}%`, height: 5, borderRadius: 3, background: POS }} />}
                  </div>
                </div>
              </div>
            );
          })}
        </div>
        {sorted.length > COLLAPSED && (
          <button type="button" onClick={() => setAll(!all)} className="border-0 bg-transparent p-0"
            style={{ fontSize: '0.8rem', fontWeight: 600, color: '#4f46e5', marginTop: 6 }}>
            {all ? 'Show less' : `All ${sorted.length} holdings`}
          </button>
        )}
        <div style={{ fontSize: '0.7rem', color: FAINT, marginTop: 8 }}>Change since the previous close.</div>
      </div>
    </div>
  );
};

export default MoversCard;
