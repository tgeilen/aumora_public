import React from 'react';
import {
  ResponsiveContainer, ComposedChart, Bar, Line, XAxis, YAxis, Tooltip, CartesianGrid, Legend,
} from 'recharts';

// Artifact emitted by the get_financials tool (kind: "financials").
type Num = number | null | undefined;

export interface FinancialsData {
  name: string;
  reported_name?: string;
  ticker?: string;
  source?: string;
  currency?: string;
  frequency?: string;
  periods: Record<string, Num | string>[];
  ratios: Record<string, Num | string>[];
  summary?: Record<string, Num | string>;
  notes?: string[];
}

const NAVY = '#000537';

const pct = (v: Num) => (v == null ? '–' : `${(v * 100).toFixed(1)}%`);
const scaleFor = (max: number) =>
  max >= 1e12 ? { div: 1e12, unit: 'T' } : max >= 1e9 ? { div: 1e9, unit: 'B' } : max >= 1e6 ? { div: 1e6, unit: 'M' } : { div: 1, unit: '' };

const label = (end: string, frequency?: string) => {
  const d = new Date(end);
  if (Number.isNaN(d.getTime())) return end;
  return frequency === 'quarterly'
    ? `Q${Math.floor(d.getUTCMonth() / 3) + 1} ${String(d.getUTCFullYear()).slice(2)}`
    : `FY${d.getUTCFullYear()}`;
};

// bare: render without the card frame (when embedded in another card).
const FinancialsChart: React.FC<{ data: FinancialsData; bare?: boolean }> = ({ data, bare = false }) => {
  // Oldest -> newest for a left-to-right time axis.
  const periods = [...(data.periods || [])].reverse();
  const ratios = new Map((data.ratios || []).map((r) => [r.period_end as string, r]));
  const max = Math.max(0, ...periods.map((p) => Math.abs((p.revenue as number) || 0)));
  const { div, unit } = scaleFor(max);
  const scaled = (v: Num | string) => (typeof v === 'number' ? +(v / div).toFixed(2) : null);

  const rows = periods.map((p) => {
    const r = ratios.get(p.period_end as string) || {};
    return {
      period: label(p.period_end as string, data.frequency),
      revenue: scaled(p.revenue),
      net_income: scaled(p.net_income),
      free_cash_flow: scaled(p.free_cash_flow),
      net_margin: typeof r.net_margin === 'number' ? r.net_margin : null,
    };
  });
  const s = data.summary || {};
  const sourceLabel = data.source === 'sec' ? 'SEC filings' : 'Yahoo Finance';

  return (
    <div className={bare ? undefined : 'chart-card'}>
      <div className="d-flex justify-content-between align-items-baseline" style={{ marginBottom: 10 }}>
        <span className="fw-semibold" style={{ fontSize: '0.85rem', color: NAVY }}>
          {data.reported_name || data.name} <span style={{ color: '#a1a1aa', fontWeight: 400 }}>{data.ticker}</span>
        </span>
        <span style={{ fontSize: '0.72rem', color: '#a1a1aa' }}>
          {data.currency} {unit} · {sourceLabel}
        </span>
      </div>

      {rows.length > 0 ? (
        <ResponsiveContainer width="100%" height={220}>
          <ComposedChart data={rows} margin={{ top: 4, right: 8, bottom: 0, left: 0 }}>
            <CartesianGrid vertical={false} stroke="#f1f1f3" />
            <XAxis dataKey="period" tick={{ fontSize: 11, fill: '#71717a' }} />
            <YAxis yAxisId="amt" tick={{ fontSize: 11, fill: '#71717a' }} width={44} />
            <YAxis yAxisId="pct" orientation="right" tickFormatter={(v: number) => pct(v)} tick={{ fontSize: 11, fill: '#71717a' }} width={44} />
            <Tooltip
              formatter={(v: number, name: string) => (name === 'Net margin' ? pct(v) : `${v}${unit}`)}
              contentStyle={{ fontSize: 12, borderRadius: 8 }}
            />
            <Legend wrapperStyle={{ fontSize: 11 }} />
            <Bar yAxisId="amt" dataKey="revenue" name="Revenue" fill="#c7cbe8" radius={[3, 3, 0, 0]} />
            <Bar yAxisId="amt" dataKey="net_income" name="Net income" fill={NAVY} radius={[3, 3, 0, 0]} />
            <Bar yAxisId="amt" dataKey="free_cash_flow" name="Free cash flow" fill="#2563eb" radius={[3, 3, 0, 0]} />
            <Line yAxisId="pct" dataKey="net_margin" name="Net margin" stroke="#d97706" strokeWidth={2} dot={{ r: 2 }} connectNulls />
          </ComposedChart>
        </ResponsiveContainer>
      ) : (
        <div style={{ fontSize: '0.8rem', color: '#a1a1aa' }}>No financial statements available.</div>
      )}

      {(s.revenue_cagr != null || s.eps_cagr != null) && (
        <div style={{ fontSize: '0.75rem', color: '#52525b', marginTop: 8 }}>
          {s.years_covered}-year CAGR — revenue {pct(s.revenue_cagr as Num)} · EPS {pct(s.eps_cagr as Num)} · FCF {pct(s.fcf_cagr as Num)}
        </div>
      )}
    </div>
  );
};

export default FinancialsChart;
