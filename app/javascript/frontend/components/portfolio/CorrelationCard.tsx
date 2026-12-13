import React, { useState } from 'react';
import { useQuery } from '@tanstack/react-query';
import portfolioService, { CorrelationData, CorrelationPair } from '../../services/portfolio';
import LoadingSpinner from '../ui/LoadingSpinner';

const NAVY = '#000537';
const MUTED = '#71717a';
const FAINT = '#a1a1aa';
const NEG = '#b91c1c';

// White → navy as correlation rises (negative pairs read as white).
function cellColor(v: number) {
  const t = Math.max(0, Math.min(1, v));
  return {
    background: `rgb(${Math.round(255 * (1 - t))},${Math.round(255 - 250 * t)},${Math.round(255 - 200 * t)})`,
    color: t > 0.5 ? '#fff' : '#18181b',
  };
}

const VERDICT: Record<CorrelationPair['verdict'], string> = {
  near_duplicate: 'Effectively one position',
  high: 'Move closely together',
  diversifying: 'Diversify each other',
};

const sub: React.CSSProperties = { fontSize: '0.66rem', fontWeight: 600, color: FAINT, textTransform: 'uppercase', letterSpacing: '0.06em' };

const PairRow: React.FC<{ p: CorrelationPair }> = ({ p }) => (
  <div className="d-flex align-items-center gap-3">
    <div style={{ flex: 1, minWidth: 0 }}>
      <div className="text-truncate" style={{ fontSize: '0.82rem', fontWeight: 500, color: '#18181b' }}>{p.a_name} · {p.b_name}</div>
      <div style={{ fontSize: '0.74rem', color: MUTED }}>
        {VERDICT[p.verdict]}
        {p.holdings_overlap != null ? ` · ${Math.round(p.holdings_overlap * 100)}% of holdings overlap` : ''}
      </div>
    </div>
    <span style={{ fontSize: '0.92rem', fontWeight: 600, color: p.verdict === 'near_duplicate' ? NEG : NAVY, fontVariantNumeric: 'tabular-nums' }}>
      {p.correlation.toFixed(2)}
    </span>
  </div>
);

// Heatmap + near-duplicate detector for a correlation result.
export const CorrelationView: React.FC<{ data: CorrelationData; title?: string }> = ({ data, title = 'Correlation' }) => {
  const [cell, setCell] = useState<[number, number] | null>(null);
  const card = (body: React.ReactNode) => (
    <div className="card card-forest h-100">
      <div className="card-body p-3 p-md-4">
        <h5 className="card-title mb-1 fw-semibold text-forest-600">{title}</h5>
        {body}
      </div>
    </div>
  );
  if (data.status !== 'ok' || !data.labels || !data.matrix)
    return card(<div style={{ fontSize: '0.8rem', color: MUTED }}>{data.note || 'Not enough price history to compare these.'}</div>);

  const labels = data.labels;
  const matrix = data.matrix;
  const n = labels.length;
  const size = n <= 6 ? 44 : n <= 10 ? 34 : 26;
  const showValues = size >= 30;
  const selected = cell && cell[0] !== cell[1]
    ? { a: data.names?.[cell[0]] || labels[cell[0]], b: data.names?.[cell[1]] || labels[cell[1]], v: matrix[cell[0]][cell[1]] }
    : null;
  const pairs = data.pairs || [];
  const dupes = data.near_duplicates || [];
  const diversifiers = [...pairs].sort((a, b) => a.correlation - b.correlation).slice(0, 2);

  return card(
    <>
      {data.basis && <div style={{ fontSize: '0.75rem', color: MUTED }}>How closely they move together · {data.basis}</div>}
      <div style={{ overflowX: 'auto', marginTop: 12 }}>
        <table style={{ borderCollapse: 'separate', borderSpacing: 2 }}>
          <thead>
            <tr>
              <th />
              {labels.map((l) => (
                <th key={l} style={{ fontSize: '0.6rem', fontWeight: 600, color: MUTED, textAlign: 'center', width: size, maxWidth: size, overflow: 'hidden', whiteSpace: 'nowrap', textOverflow: 'ellipsis' }} title={l}>{l}</th>
              ))}
            </tr>
          </thead>
          <tbody>
            {labels.map((row, i) => (
              <tr key={row}>
                <th style={{ fontSize: '0.64rem', fontWeight: 600, color: MUTED, textAlign: 'right', paddingRight: 6, whiteSpace: 'nowrap' }}>{row}</th>
                {labels.map((col, j) => {
                  const v = matrix[i][j];
                  const diag = i === j;
                  const c = diag || v == null ? { background: '#f4f4f5', color: FAINT } : cellColor(v);
                  const active = cell && ((cell[0] === i && cell[1] === j) || (cell[0] === j && cell[1] === i));
                  return (
                    <td key={col} onClick={() => setCell([i, j])}
                      title={diag || v == null ? undefined : `${data.names?.[i] || row} ↔ ${data.names?.[j] || col}: ${v.toFixed(2)}`}
                      style={{
                        width: size, height: size, minWidth: size, borderRadius: 5, textAlign: 'center', cursor: 'pointer',
                        background: c.background, color: c.color, fontSize: '0.64rem', fontWeight: 600, fontVariantNumeric: 'tabular-nums',
                        outline: active ? '2px solid #4f46e5' : 'none', outlineOffset: -2,
                      }}>
                      {showValues ? (diag ? '—' : v == null ? '·' : v.toFixed(2).replace(/^0/, '')) : null}
                    </td>
                  );
                })}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <div style={{ fontSize: '0.7rem', color: FAINT, marginTop: 6 }}>
        {selected && selected.v != null ? `${selected.a} ↔ ${selected.b}: ${selected.v.toFixed(2)}` : 'Click a cell for the pair'}
      </div>

      {dupes.length ? (
        <div style={{ marginTop: 12, padding: 10, borderRadius: 10, background: '#fdf2f2', display: 'flex', flexDirection: 'column', gap: 8 }}>
          <div style={{ fontSize: '0.8rem', fontWeight: 600, color: NEG }}>Near-duplicates</div>
          {dupes.map((p) => <PairRow key={`${p.a}-${p.b}`} p={p} />)}
        </div>
      ) : (
        <div style={{ fontSize: '0.75rem', color: MUTED, marginTop: 10 }}>No near-duplicates (correlation ≥ 0.95).</div>
      )}
      {pairs.length > 2 && (
        <div className="d-flex flex-column" style={{ marginTop: 12, gap: 8 }}>
          <div style={sub}>Most related</div>
          {pairs.filter((p) => p.verdict !== 'near_duplicate').slice(0, 2).map((p) => <PairRow key={`h-${p.a}-${p.b}`} p={p} />)}
          <div style={sub}>Best diversifiers</div>
          {diversifiers.map((p) => <PairRow key={`d-${p.a}-${p.b}`} p={p} />)}
        </div>
      )}
    </>
  );
};

// The portfolio's own holdings (Analytics tab), or any refs (Compare).
export const CorrelationCard: React.FC<{ portfolioId: number; refs?: string[]; title?: string }> = ({ portfolioId, refs, title }) => {
  const q = useQuery({
    queryKey: ['portfolio-correlation', portfolioId, (refs || []).join(',')],
    queryFn: () => portfolioService.getCorrelation(portfolioId, refs),
    staleTime: 10 * 60 * 1000,
    retry: false,
  });
  if (q.isLoading)
    return (
      <div className="card card-forest h-100">
        <div className="card-body p-3 p-md-4">
          <h5 className="card-title mb-1 fw-semibold text-forest-600">{title || 'Correlation'}</h5>
          <LoadingSpinner size="sm" text="Comparing price histories…" />
        </div>
      </div>
    );
  if (!q.data) return null;
  return <CorrelationView data={q.data} title={title} />;
};

export default CorrelationCard;
