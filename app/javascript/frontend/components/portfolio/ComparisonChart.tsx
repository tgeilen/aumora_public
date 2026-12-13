import React from 'react';
import {
  ResponsiveContainer, LineChart, Line, XAxis, YAxis, Tooltip, CartesianGrid, ReferenceLine, Legend,
} from 'recharts';

// Artifact emitted by the compare_instruments tool (kind: "comparison").
type Num = number | null | undefined;

export interface ComparisonInstrument {
  ref: string;
  name: string;
  ticker?: string;
  type?: string;
  return_common_window?: Num;
  performance?: { annualized_return?: Num; annualized_volatility?: Num; max_drawdown?: Num } | null;
  fundamentals?: Record<string, Num> | null;
  profile?: Record<string, unknown> | null;
}

export interface ComparisonData {
  common_start?: string;
  to?: string;
  instruments: ComparisonInstrument[];
  chart: { keys: { key: string; name: string; ticker?: string }[]; points: Record<string, string | number | null>[] };
}

const NAVY = '#000537';
const COLORS = ['#000537', '#2563eb', '#d97706', '#15803d', '#9333ea'];

const pct = (v: Num, signed = true) =>
  v == null ? '–' : `${signed && v >= 0 ? '+' : ''}${(v * 100).toFixed(1)}%`;
const mult = (v: Num) => (v == null ? '–' : `${v.toFixed(1)}×`);
const big = (v: Num) => {
  if (v == null) return '–';
  const abs = Math.abs(v);
  if (abs >= 1e12) return `${(v / 1e12).toFixed(2)}T`;
  if (abs >= 1e9) return `${(v / 1e9).toFixed(1)}B`;
  if (abs >= 1e6) return `${(v / 1e6).toFixed(0)}M`;
  return v.toFixed(0);
};
const shortDate = (d: string) => {
  const dt = new Date(d);
  return Number.isNaN(dt.getTime()) ? d : dt.toLocaleDateString('en-US', { month: 'short', year: '2-digit' });
};

// Metric rows of the side-by-side table: label + how to read it off an instrument.
const ROWS: { label: string; get: (x: ComparisonInstrument) => string }[] = [
  { label: 'Return (common window)', get: (x) => pct(x.return_common_window) },
  { label: 'Annualized return', get: (x) => pct(x.performance?.annualized_return) },
  { label: 'Volatility', get: (x) => pct(x.performance?.annualized_volatility, false) },
  { label: 'Max drawdown', get: (x) => pct(x.performance?.max_drawdown) },
  { label: 'P/E (trailing)', get: (x) => mult(x.fundamentals?.trailing_pe) },
  { label: 'P/E (forward)', get: (x) => mult(x.fundamentals?.forward_pe) },
  { label: 'EV/EBITDA', get: (x) => mult(x.fundamentals?.ev_to_ebitda) },
  { label: 'P/B', get: (x) => mult(x.fundamentals?.price_to_book) },
  { label: 'Dividend yield', get: (x) => pct(x.fundamentals?.dividend_yield, false) },
  { label: 'Net margin', get: (x) => pct(x.fundamentals?.profit_margin, false) },
  { label: 'ROE', get: (x) => pct(x.fundamentals?.return_on_equity, false) },
  { label: 'Revenue growth', get: (x) => pct(x.profile?.revenue_growth as Num) },
  { label: 'Market cap', get: (x) => big(x.fundamentals?.market_cap) },
];

const ComparisonChart: React.FC<{ data: ComparisonData }> = ({ data }) => {
  const keys = data.chart?.keys || [];
  const points = data.chart?.points || [];
  const instruments = data.instruments || [];
  // Hide metric rows that are empty for every instrument (e.g. P/E for ETFs).
  const rows = ROWS.filter((r) => instruments.some((x) => r.get(x) !== '–'));

  return (
    <div className="chart-card">
      <div className="d-flex justify-content-between align-items-baseline" style={{ marginBottom: 10 }}>
        <span className="fw-semibold" style={{ fontSize: '0.85rem', color: NAVY }}>Comparison</span>
        <span style={{ fontSize: '0.72rem', color: '#a1a1aa' }}>
          {data.common_start ? `since ${data.common_start}` : ''} · price return, local currency
        </span>
      </div>

      {points.length > 1 ? (
        <ResponsiveContainer width="100%" height={220}>
          <LineChart data={points} margin={{ top: 4, right: 8, bottom: 0, left: 0 }}>
            <CartesianGrid vertical={false} stroke="#f1f1f3" />
            <XAxis dataKey="date" tickFormatter={shortDate} tick={{ fontSize: 11, fill: '#71717a' }} minTickGap={40} />
            <YAxis tickFormatter={(v: number) => pct(v)} tick={{ fontSize: 11, fill: '#71717a' }} width={52} />
            <ReferenceLine y={0} stroke="#d4d4d8" />
            <Tooltip formatter={(v: number) => pct(v)} labelFormatter={shortDate} contentStyle={{ fontSize: 12, borderRadius: 8 }} />
            <Legend wrapperStyle={{ fontSize: 11 }} />
            {keys.map((k, i) => (
              <Line key={k.key} type="monotone" dataKey={k.key} name={k.ticker || k.name}
                    stroke={COLORS[i % COLORS.length]} strokeWidth={2} dot={false} connectNulls />
            ))}
          </LineChart>
        </ResponsiveContainer>
      ) : (
        <div style={{ fontSize: '0.8rem', color: '#a1a1aa' }}>No overlapping price history.</div>
      )}

      {rows.length > 0 && (
        <div style={{ overflowX: 'auto', marginTop: 12 }}>
          <table style={{ width: '100%', fontSize: '0.78rem', borderCollapse: 'collapse' }}>
            <thead>
              <tr>
                <th style={{ textAlign: 'left', color: '#71717a', fontWeight: 500, padding: '4px 6px' }} />
                {instruments.map((x, i) => (
                  <th key={x.ref} style={{ textAlign: 'right', padding: '4px 6px', color: COLORS[i % COLORS.length], whiteSpace: 'nowrap' }}>
                    {x.ticker || x.ref}
                  </th>
                ))}
              </tr>
            </thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.label} style={{ borderTop: '1px solid #f1f1f3' }}>
                  <td style={{ color: '#52525b', padding: '4px 6px', whiteSpace: 'nowrap' }}>{r.label}</td>
                  {instruments.map((x) => (
                    <td key={x.ref} style={{ textAlign: 'right', padding: '4px 6px', color: NAVY, fontVariantNumeric: 'tabular-nums' }}>
                      {r.get(x)}
                    </td>
                  ))}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
};

export default ComparisonChart;
