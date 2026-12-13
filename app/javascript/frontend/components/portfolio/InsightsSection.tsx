import React, { useState } from 'react';
import { useQuery } from '@tanstack/react-query';
import ReactMarkdown from 'react-markdown';
import remarkGfm from 'remark-gfm';
import {
  ResponsiveContainer, LineChart, Line, XAxis, YAxis, Tooltip, CartesianGrid, ReferenceArea, ReferenceLine,
} from 'recharts';
import portfolioService, {
  InstrumentInsight, InsightSignal, PeerMetric, ValuationStat,
} from '../../services/portfolio';
import LoadingSpinner from '../ui/LoadingSpinner';

// Insights under the Compare tab: AI read, developments, valuation against the
// stock's own history, and percentile ranks within its sector. All numbers are
// computed by the analytical service; the AI card only narrates them.

const NAVY = '#000537';
const MUTED = '#71717a';
const FAINT = '#a1a1aa';
const COLORS = ['#000537', '#2563eb', '#d97706', '#15803d', '#9333ea'];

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

const ordinal = (p: number) => {
  const n = Math.round(p * 100);
  const s = n % 100 >= 11 && n % 100 <= 13 ? 'th' : ({ 1: 'st', 2: 'nd', 3: 'rd' } as Record<number, string>)[n % 10] || 'th';
  return `${n}${s}`;
};
const mult = (v: number | null | undefined) => (v == null ? '–' : `${v.toFixed(1)}×`);
const pct = (v: number | null | undefined, signed = false) =>
  v == null ? '–' : `${signed && v >= 0 ? '+' : ''}${(v * 100).toFixed(1)}%`;

const Card: React.FC<{ title: string; subtitle?: React.ReactNode; right?: React.ReactNode; children: React.ReactNode }> = ({
  title, subtitle, right, children,
}) => (
  <div className="chart-card">
    <div className="d-flex flex-wrap justify-content-between align-items-baseline gap-2" style={{ marginBottom: 12 }}>
      <div>
        <div className="fw-semibold" style={{ fontSize: '0.95rem', color: NAVY }}>{title}</div>
        {subtitle && <div style={{ fontSize: '0.75rem', color: FAINT, marginTop: 2 }}>{subtitle}</div>}
      </div>
      {right}
    </div>
    {children}
  </div>
);

interface Props {
  portfolioId: number;
  refs: string[];
  from: string;
  labels: Record<string, string>; // ref -> ticker shown in the comparison
}

const InsightsSection: React.FC<Props> = ({ portfolioId, refs, from, labels }) => {
  const insights = useQuery({
    queryKey: ['instrument-insights', portfolioId, refs.join(',')],
    queryFn: () => portfolioService.getInstrumentInsights(portfolioId, refs),
    enabled: refs.length > 0,
    staleTime: 30 * 60 * 1000,
    retry: false,
  });

  const all = insights.data?.instruments || [];
  const stocks = all.filter((x) => x.status === 'ok');
  const label = (x: InstrumentInsight) => labels[x.ref] || x.ticker || x.ref;
  const color = (x: InstrumentInsight) => COLORS[Math.max(0, refs.indexOf(x.ref)) % COLORS.length];

  return (
    <>
      <AiAnalysisCard portfolioId={portfolioId} refs={refs} from={from} />

      {insights.isLoading ? (
        <div className="chart-card d-flex justify-content-center py-5">
          <LoadingSpinner text="Building valuation history and peer ranks…" />
        </div>
      ) : insights.isError ? (
        <div className="alert alert-warning mb-0">Insights could not be loaded right now.</div>
      ) : stocks.length === 0 ? (
        all.length > 0 && (
          <div style={{ fontSize: '0.8rem', color: MUTED }}>
            Insights cover individual companies; none of the selected instruments is a stock with data.
          </div>
        )
      ) : (
        <>
          <DevelopmentsCard stocks={stocks} label={label} color={color} />
          <ValuationHistoryCard stocks={stocks} label={label} color={color} />
          <PeersCard stocks={stocks} label={label} color={color} />
          {all.some((x) => x.status !== 'ok') && (
            <div style={{ fontSize: '0.75rem', color: FAINT }}>
              Not covered: {all.filter((x) => x.status !== 'ok').map((x) => `${label(x)} (${x.status === 'not_applicable' ? 'fund' : 'no data'})`).join(', ')}.
            </div>
          )}
        </>
      )}
    </>
  );
};

// --- AI analysis ------------------------------------------------------------------

const AiAnalysisCard: React.FC<{ portfolioId: number; refs: string[]; from: string }> = ({ portfolioId, refs, from }) => {
  const key = `${refs.join(',')}|${from}`;
  const [requested, setRequested] = useState<string | null>(null);
  const q = useQuery({
    queryKey: ['instrument-analysis', portfolioId, key],
    queryFn: () => portfolioService.getInstrumentAnalysis(portfolioId, refs, from),
    enabled: requested === key,
    staleTime: 12 * 60 * 60 * 1000,
    retry: false,
  });
  const show = requested === key;

  return (
    <Card
      title="AI analysis"
      subtitle="Written from the numbers on this page: valuation, developments and sector ranks. Not investment advice."
      right={!show && (
        <button type="button" onClick={() => setRequested(key)} style={pill(true)}>
          Analyze {refs.length > 1 ? 'these stocks' : 'this stock'}
        </button>
      )}
    >
      {!show ? null : q.isLoading ? (
        <div className="d-flex justify-content-center py-4"><LoadingSpinner text="Writing analysis… (~20 s)" /></div>
      ) : q.data?.status === 'demo' ? (
        <div style={{ fontSize: '0.82rem', color: MUTED }}>
          The AI analysis isn't part of the demo — create a free account to have any stock comparison written up.
        </div>
      ) : q.isError || q.data?.status !== 'ok' ? (
        <div style={{ fontSize: '0.82rem', color: MUTED }}>
          The analysis could not be generated right now.{' '}
          <button type="button" className="border-0 bg-transparent p-0" style={{ color: NAVY, textDecoration: 'underline' }}
                  onClick={() => q.refetch()}>Try again</button>
        </div>
      ) : (
        <>
          <div className="chat-md" style={{ fontSize: '0.86rem', color: '#27272a', lineHeight: 1.55 }}>
            <ReactMarkdown remarkPlugins={[remarkGfm]}>{q.data.text || ''}</ReactMarkdown>
          </div>
          <div style={{ fontSize: '0.7rem', color: FAINT, marginTop: 8 }}>
            {q.data.model} · {q.data.generated_at ? new Date(q.data.generated_at).toLocaleString() : ''}
          </div>
        </>
      )}
    </Card>
  );
};

// --- Developments -----------------------------------------------------------------

const TONE: Record<InsightSignal['tone'], { mark: string; color: string; bg: string }> = {
  positive: { mark: '▲', color: '#15803d', bg: '#f0fdf4' },
  warning: { mark: '!', color: '#b45309', bg: '#fffbeb' },
  neutral: { mark: '•', color: '#52525b', bg: '#f4f4f5' },
};

type CardProps = {
  stocks: InstrumentInsight[];
  label: (x: InstrumentInsight) => string;
  color: (x: InstrumentInsight) => string;
};

const DevelopmentsCard: React.FC<CardProps> = ({ stocks, label, color }) => (
  <Card title="Developments & warning signs" subtitle="Rule-based checks on the last 3–4 fiscal years and recent earnings.">
    <div className="row g-3">
      {stocks.map((x) => (
        <div key={x.ref} className={stocks.length > 1 ? 'col-12 col-md-6 col-xl-4' : 'col-12'}>
          <div className="fw-semibold mb-2" style={{ fontSize: '0.82rem', color: color(x) }}>{label(x)}</div>
          {(x.developments || []).length === 0 ? (
            <div style={{ fontSize: '0.78rem', color: FAINT }}>Nothing stands out.</div>
          ) : (
            <div className="d-flex flex-column gap-2">
              {(x.developments || []).map((d) => {
                const t = TONE[d.tone];
                return (
                  <div key={d.id} style={{ background: t.bg, borderRadius: 10, padding: '7px 10px' }}>
                    <div style={{ fontSize: '0.8rem', fontWeight: 600, color: t.color }}>
                      <span style={{ display: 'inline-block', width: 14 }}>{t.mark}</span>{d.title}
                    </div>
                    <div style={{ fontSize: '0.75rem', color: '#52525b', marginLeft: 14 }}>{d.detail}</div>
                  </div>
                );
              })}
            </div>
          )}
        </div>
      ))}
    </div>
  </Card>
);

// --- Valuation vs own history ------------------------------------------------------

const VAL_METRICS: { key: 'pe' | 'ps' | 'pfcf'; label: string }[] = [
  { key: 'pe', label: 'P/E' },
  { key: 'ps', label: 'P/S' },
  { key: 'pfcf', label: 'P/FCF' },
];

// min..max track, shaded p25-p75 band, median tick, current dot.
const RangeBar: React.FC<{ s: ValuationStat; color: string }> = ({ s, color }) => {
  const span = s.max - s.min || 1;
  const at = (v: number) => `${Math.min(100, Math.max(0, ((v - s.min) / span) * 100))}%`;
  return (
    <div style={{ position: 'relative', height: 14, minWidth: 120 }}
         title={`range ${mult(s.min)}–${mult(s.max)}, middle half ${mult(s.p25)}–${mult(s.p75)}, median ${mult(s.median)}`}>
      <div style={{ position: 'absolute', top: 6, left: 0, right: 0, height: 2, background: '#e4e4e7', borderRadius: 2 }} />
      <div style={{ position: 'absolute', top: 3, height: 8, left: at(s.p25), width: `calc(${at(s.p75)} - ${at(s.p25)})`, background: '#e0e3f4', borderRadius: 3 }} />
      <div style={{ position: 'absolute', top: 1, height: 12, width: 2, left: at(s.median), background: '#9ca3af' }} />
      <div style={{ position: 'absolute', top: 2, width: 10, height: 10, marginLeft: -5, left: at(s.current), background: color, borderRadius: '50%', border: '2px solid #fff', boxShadow: '0 0 0 1px ' + color }} />
    </div>
  );
};

const ValuationHistoryCard: React.FC<CardProps> = ({ stocks, label, color }) => {
  const withHistory = stocks.filter((x) => x.valuation && Object.keys(x.valuation.stats || {}).length > 0);
  const [picked, setPicked] = useState<string | null>(null);
  const [metric, setMetric] = useState<'pe' | 'ps' | 'pfcf'>('pe');
  if (withHistory.length === 0) {
    return (
      <Card title="Valuation vs. own history">
        <div style={{ fontSize: '0.8rem', color: MUTED }}>
          Not enough history to build a valuation band (needs at least two years of reported figures).
          {stocks.flatMap((x) => x.notes || []).slice(0, 2).map((n) => <div key={n} style={{ fontSize: '0.74rem', color: FAINT }}>{n}</div>)}
        </div>
      </Card>
    );
  }
  const active = withHistory.find((x) => x.ref === picked) || withHistory[0];
  const stat = active.valuation!.stats[metric];
  const series = active.valuation!.series.map((p) => ({ date: p.date, value: p[metric] }));
  const firstYear = active.valuation!.series[0]?.date.slice(0, 4);

  return (
    <Card
      title="Valuation vs. own history"
      subtitle={`Monthly multiples on the last reported fiscal year · dot = today, shaded = middle half of the stock's own history, tick = median`}
    >
      <div style={{ overflowX: 'auto' }}>
        <table style={{ width: '100%', fontSize: '0.78rem', borderCollapse: 'collapse' }}>
          <thead>
            <tr style={{ color: MUTED }}>
              <th style={{ textAlign: 'left', fontWeight: 500, padding: '4px 6px' }} />
              {VAL_METRICS.map((m) => <th key={m.key} style={{ textAlign: 'left', fontWeight: 500, padding: '4px 6px' }}>{m.label}</th>)}
            </tr>
          </thead>
          <tbody>
            {withHistory.map((x) => (
              <tr key={x.ref} style={{ borderTop: '1px solid #f1f1f3' }}>
                <td style={{ padding: '8px 6px', fontWeight: 600, color: color(x), whiteSpace: 'nowrap' }}>{label(x)}</td>
                {VAL_METRICS.map((m) => {
                  const s = x.valuation!.stats[m.key];
                  return (
                    <td key={m.key} style={{ padding: '8px 6px', verticalAlign: 'top', minWidth: 160 }}>
                      {s ? (
                        <>
                          <div style={{ color: NAVY, fontVariantNumeric: 'tabular-nums' }}>
                            <strong>{mult(s.current)}</strong>{' '}
                            <span style={{ color: MUTED }}>vs. median {mult(s.median)} ({pct(s.vs_median, true)})</span>
                          </div>
                          <RangeBar s={s} color={color(x)} />
                          <div style={{ fontSize: '0.7rem', color: FAINT }}>
                            pricier than {ordinal(s.percentile)} pct of {Math.round(s.months / 12)}y history
                          </div>
                        </>
                      ) : <span style={{ color: FAINT }}>–</span>}
                    </td>
                  );
                })}
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      <div className="d-flex flex-wrap gap-2 align-items-center mt-3 mb-2">
        {withHistory.length > 1 && withHistory.map((x) => (
          <button key={x.ref} type="button" onClick={() => setPicked(x.ref)} style={pill(x.ref === active.ref)}>{label(x)}</button>
        ))}
        <span style={{ width: 8 }} />
        {VAL_METRICS.map((m) => (
          <button key={m.key} type="button" onClick={() => setMetric(m.key)} style={pill(m.key === metric)}>{m.label}</button>
        ))}
      </div>
      {stat ? (
        <ResponsiveContainer width="100%" height={200}>
          <LineChart data={series} margin={{ top: 6, right: 8, bottom: 0, left: 0 }}>
            <CartesianGrid vertical={false} stroke="#f1f1f3" />
            <XAxis dataKey="date" tickFormatter={(d: string) => d.slice(0, 4)} tick={{ fontSize: 11, fill: MUTED }} minTickGap={40} />
            <YAxis tickFormatter={(v: number) => `${v}×`} tick={{ fontSize: 11, fill: MUTED }} width={44} domain={['auto', 'auto']} />
            <ReferenceArea y1={stat.p25} y2={stat.p75} fill="#e0e3f4" fillOpacity={0.6} />
            <ReferenceLine y={stat.median} stroke="#9ca3af" strokeDasharray="4 3" />
            <Tooltip formatter={(v: number) => mult(v)} labelFormatter={(d: string) => d} contentStyle={{ fontSize: 12, borderRadius: 8 }} />
            <Line type="monotone" dataKey="value" name={VAL_METRICS.find((m) => m.key === metric)!.label}
                  stroke={color(active)} strokeWidth={2} dot={false} connectNulls={false} />
          </LineChart>
        </ResponsiveContainer>
      ) : (
        <div style={{ fontSize: '0.78rem', color: FAINT }}>No {metric.toUpperCase()} history (e.g. losses or negative cash flow).</div>
      )}
      <div style={{ fontSize: '0.7rem', color: FAINT, marginTop: 4 }}>
        Since {firstYear} · {active.financials_source === 'sec' ? 'SEC filings' : 'Yahoo Finance'} figures, {active.valuation!.quote_currency} prices.
        {active.financials_source !== 'sec' && ' Yahoo covers ~4 fiscal years; SEC filers get up to 10.'}
      </div>
    </Card>
  );
};

// --- Sector percentiles ------------------------------------------------------------

const PEER_ROWS: { key: string; label: string; fmt: (v: number | null | undefined) => string }[] = [
  { key: 'trailing_pe', label: 'P/E (trailing)', fmt: mult },
  { key: 'forward_pe', label: 'P/E (forward)', fmt: mult },
  { key: 'ev_to_ebitda', label: 'EV/EBITDA', fmt: mult },
  { key: 'price_to_book', label: 'P/B', fmt: mult },
  { key: 'revenue_growth', label: 'Revenue growth', fmt: (v) => pct(v, true) },
  { key: 'operating_margin', label: 'Operating margin', fmt: (v) => pct(v) },
  { key: 'profit_margin', label: 'Net margin', fmt: (v) => pct(v) },
  { key: 'return_on_equity', label: 'ROE', fmt: (v) => pct(v) },
  { key: 'debt_to_equity', label: 'Debt/equity', fmt: (v) => (v == null ? '–' : v.toFixed(2)) },
  { key: 'dividend_yield', label: 'Dividend yield', fmt: (v) => pct(v) },
];

const PercentileBar: React.FC<{ m: PeerMetric; color: string }> = ({ m, color }) => (
  <div style={{ position: 'relative', height: 6, background: '#f1f1f3', borderRadius: 3, marginTop: 3 }}>
    <div style={{ position: 'absolute', left: '50%', top: -2, width: 1, height: 10, background: '#d4d4d8' }} />
    {m.percentile != null && (
      <div style={{ position: 'absolute', top: -2, width: 10, height: 10, marginLeft: -5, borderRadius: '50%',
                    left: `${m.percentile * 100}%`, background: color, border: '2px solid #fff', boxShadow: `0 0 0 1px ${color}` }} />
    )}
  </div>
);

const PeersCard: React.FC<CardProps> = ({ stocks, label, color }) => {
  const ranked = stocks.filter((x) => x.peers && Object.keys(x.peers.metrics || {}).length > 0);
  const rows = PEER_ROWS.filter((r) => ranked.some((x) => x.peers!.metrics[r.key]?.percentile != null));
  const groups = ranked.map((x) => `${label(x)}: ${x.peers!.group_size} ${x.peers!.group === 'industry' ? x.peers!.industry : x.peers!.sector} peers`);

  return (
    <Card
      title="Vs. sector peers"
      subtitle={ranked.length
        ? <>Percentile within the stock's industry (or sector when the industry is small) among stocks Aumora tracks · bar centre = peer median · {groups.join(' · ')}</>
        : undefined}
    >
      {rows.length === 0 ? (
        <div style={{ fontSize: '0.8rem', color: MUTED }}>
          Not enough peers with data yet: ranks need at least 12 companies from the same sector. The peer universe grows as fundamentals are refreshed.
        </div>
      ) : (
        <div style={{ overflowX: 'auto' }}>
          <table style={{ width: '100%', fontSize: '0.78rem', borderCollapse: 'collapse' }}>
            <thead>
              <tr>
                <th style={{ textAlign: 'left', color: MUTED, fontWeight: 500, padding: '4px 6px' }} />
                {ranked.map((x) => (
                  <th key={x.ref} style={{ textAlign: 'left', padding: '4px 6px', color: color(x), minWidth: 130 }}>{label(x)}</th>
                ))}
              </tr>
            </thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.key} style={{ borderTop: '1px solid #f1f1f3' }}>
                  <td style={{ color: '#52525b', padding: '6px', whiteSpace: 'nowrap' }}>{r.label}</td>
                  {ranked.map((x) => {
                    const m = x.peers!.metrics[r.key];
                    return (
                      <td key={x.ref} style={{ padding: '6px', fontVariantNumeric: 'tabular-nums' }}
                          title={m ? `peer median ${r.fmt(m.median)} · ${m.n} peers` : undefined}>
                        {m && m.percentile != null ? (
                          <>
                            <span style={{ color: NAVY }}>{r.fmt(m.value)}</span>{' '}
                            <span style={{ color: FAINT, fontSize: '0.7rem' }}>{ordinal(m.percentile)} pct · med. {r.fmt(m.median)}</span>
                            <PercentileBar m={m} color={color(x)} />
                          </>
                        ) : <span style={{ color: FAINT }}>–</span>}
                      </td>
                    );
                  })}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </Card>
  );
};

export default InsightsSection;
