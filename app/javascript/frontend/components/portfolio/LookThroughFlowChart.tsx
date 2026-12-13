import React, { useLayoutEffect, useMemo, useRef, useState } from 'react';
import { LookThroughFlow } from '../../services/portfolio';
import './LookThroughFlowChart.css';

// Look-through flow: each position as the statement lists it (left) flowing
// into the companies actually inside it (right), the rest pooled as "others".
// Hover, click or tab to a company to see which positions it sits in.

interface Props {
  data: LookThroughFlow;
  // Money formatter (display currency); omit to show percentages only.
  formatValue?: (usd: number) => string;
  // Company highlighted first (defaults to the biggest).
  initialTarget?: string;
  // Ribbons draw in once on mount (respects reduced motion).
  animate?: boolean;
  height?: number;
}

// Sized to its container in real pixels, so labels never shrink with the chart.
function useWidth<T extends HTMLElement>(): [React.RefObject<T>, number] {
  const ref = useRef<T>(null);
  const [width, setWidth] = useState(0);
  useLayoutEffect(() => {
    if (!ref.current) return;
    const update = () => setWidth(ref.current?.clientWidth ?? 0);
    update();
    const ro = new ResizeObserver(update);
    ro.observe(ref.current);
    return () => ro.disconnect();
  }, []);
  return [ref, width];
}

const titleCase = (s: string | null | undefined) =>
  (s || '').toLowerCase().replace(/\b(inc|corp|plc|ag|se|nv|co|ltd|frn)\b\.?/g, '').replace(/\s+/g, ' ').trim()
    .replace(/(^|\s)\S/g, (c) => c.toUpperCase());

const LookThroughFlowChart: React.FC<Props> = ({ data, formatValue, initialTarget, animate = false, height = 420 }) => {
  const [ref, width] = useWidth<HTMLDivElement>();
  const firstTarget = initialTarget ?? data.targets[0]?.id ?? 'OTHER';
  const [active, setActive] = useState(firstTarget);
  const total = data.total_value || 1;
  const pct = (v: number) => `${((v / total) * 100).toFixed(1)}%`;

  const compact = width > 0 && width < 560;
  const leftCol = compact ? 48 : 120;
  const rightCol = compact ? 92 : 190;
  const barW = 6;
  const top = 26;
  const H = height;
  const leftBarX = leftCol;
  const rightBarX = Math.max(width - rightCol, leftBarX + 40);

  const layout = useMemo(() => {
    const gapL = data.sources.length > 10 ? 4 : 8;
    const gapR = 14;
    const usable = H - top - Math.max(gapL * (data.sources.length - 1), gapR * (data.targets.length - 1));
    const k = usable / total;

    const place = (ids: { id: string; value: number }[], gap: number) => {
      const span = ids.reduce((s, n) => s + n.value * k, 0) + gap * (ids.length - 1);
      let y = top + (H - top - span) / 2;
      const out: Record<string, { y: number; h: number; cursor: number }> = {};
      ids.forEach((n) => { const h = n.value * k; out[n.id] = { y, h, cursor: y }; y += h + gap; });
      return out;
    };
    const src = place(data.sources, gapL);
    const tgt = place(data.targets, gapR);
    const targetOrder = (id: string) => data.targets.findIndex((t) => t.id === id);
    const sourceOrder = (id: string) => data.sources.findIndex((s) => s.id === id);

    // Stack ribbons in target order inside a source, and in source order inside a target.
    const ribbons = [...data.links]
      .sort((a, b) => sourceOrder(a.source) - sourceOrder(b.source) || targetOrder(a.target) - targetOrder(b.target))
      .map((l) => {
        const h = l.value * k;
        const y0 = src[l.source].cursor; src[l.source].cursor += h;
        const y1 = tgt[l.target].cursor; tgt[l.target].cursor += h;
        return { ...l, h, y0, y1 };
      });
    // Label centres: at their bar, pushed apart so small neighbours don't collide.
    const labelY: Record<string, number> = {};
    let prev = -Infinity;
    data.targets.forEach((t) => {
      const mid = tgt[t.id].y + tgt[t.id].h / 2;
      labelY[t.id] = Math.max(mid, prev + (compact ? 28 : 32)); // both layouts draw two-line labels
      prev = labelY[t.id];
    });
    let prevSrc = -Infinity;
    const srcLabelY: Record<string, number> = {};
    data.sources.forEach((s) => {
      const mid = src[s.id].y + src[s.id].h / 2;
      srcLabelY[s.id] = Math.max(mid, prevSrc + 15);
      prevSrc = srcLabelY[s.id];
    });
    return { src, tgt, ribbons, labelY, srcLabelY };
  }, [data, H, total, compact]);

  const x0 = leftBarX + barW;
  const x1 = rightBarX;
  const xm = (x0 + x1) / 2;
  const path = (y0: number, y1: number, h: number) =>
    `M${x0},${y0} C${xm},${y0} ${xm},${y1} ${x1},${y1} L${x1},${y1 + h} C${xm},${y1 + h} ${xm},${y0 + h} ${x0},${y0 + h} Z`;

  const activeTarget = data.targets.find((t) => t.id === active);
  const targetLabel = (id: string) => (id === 'OTHER' ? `${data.other_count.toLocaleString('en')} others` : id);
  const money = (v: number) => (formatValue ? ` (${formatValue(v)})` : '');

  let caption = '';
  if (activeTarget?.id === 'OTHER') {
    caption = `The other ${data.other_count.toLocaleString('en')} companies all come from inside your funds: ${pct(activeTarget.value)} of the portfolio${money(activeTarget.value)}.`;
  } else if (activeTarget) {
    const name = titleCase(activeTarget.name) || activeTarget.label;
    const through = `it's ${pct(activeTarget.value)} of the portfolio${money(activeTarget.value)}`;
    caption = activeTarget.direct_value > 0
      ? `${name} sits in ${activeTarget.positions} of your ${data.sources.length} positions. You hold ${pct(activeTarget.direct_value)} directly; looked through, ${through}.`
      : `${name} sits in ${activeTarget.positions} of your ${data.sources.length} positions. Looked through, ${through}.`;
  }

  const ribbonClass = (t: string) =>
    ['ltf-ribbon', t === 'OTHER' ? 'is-other' : '', t === active ? 'is-active' : ''].filter(Boolean).join(' ');

  return (
    <figure className={`ltf${animate ? ' ltf-animate' : ''}${compact ? ' ltf-compact' : ''}`} ref={ref}>
      {width > 0 && (
        <svg width={width} height={H} role="img"
             aria-label={`Your ${data.sources.length} positions flowing into the companies inside them.`}>
          <defs>
            <clipPath id="ltf-reveal">
              <rect className="ltf-reveal" x="0" y="0" width={width} height={H} />
            </clipPath>
          </defs>
          <text className="ltf-head" x={0} y={12}>Your positions</text>
          <text className="ltf-head" x={rightBarX} y={12}>What's inside</text>

          <g clipPath={animate ? 'url(#ltf-reveal)' : undefined}>
            {layout.ribbons.map((r, i) => <path key={i} className={ribbonClass(r.target)} d={path(r.y0, r.y1, r.h)} />)}
          </g>

          {data.sources.map((s) => {
            const n = layout.src[s.id];
            const lit = data.links.some((l) => l.source === s.id && l.target === active);
            return (
              <g key={s.id} className={lit ? 'ltf-src is-lit' : 'ltf-src'}>
                <title>{`${s.name}: ${pct(s.value)}`}</title>
                <rect x={leftBarX} y={n.y} width={barW} height={Math.max(n.h, 2)} rx="1"
                      className={s.kind === 'etf' ? 'ltf-bar-etf' : 'ltf-bar-stock'} />
                <text x={leftBarX - 8} y={layout.srcLabelY[s.id] + 4} textAnchor="end" className="ltf-src-label">
                  {s.label}{!compact && <tspan className="ltf-pct" dx="5">{pct(s.value)}</tspan>}
                </text>
              </g>
            );
          })}

          {data.targets.map((t) => {
            const n = layout.tgt[t.id];
            const isActive = t.id === active;
            const mid = compact ? layout.labelY[t.id] + 5 : layout.labelY[t.id];
            const name = t.id === 'OTHER' ? 'via your funds' : titleCase(t.name);
            return (
              <g key={t.id} className={isActive ? 'ltf-tgt is-active' : 'ltf-tgt'} tabIndex={0} role="button"
                 aria-pressed={isActive} aria-label={`${targetLabel(t.id)}, ${pct(t.value)} of the portfolio`}
                 onMouseEnter={() => setActive(t.id)} onFocus={() => setActive(t.id)} onClick={() => setActive(t.id)}>
                <rect className="ltf-hit" x={rightBarX - 4} y={Math.min(n.y, mid - 16) - 3} width={rightCol + 4}
                      height={Math.max(n.h, 32) + 6} rx="6" />
                <rect x={rightBarX} y={n.y} width={barW} height={Math.max(n.h, 2)} rx="1"
                      className={t.id === 'OTHER' ? 'ltf-bar-other' : 'ltf-bar-company'} />
                <text x={rightBarX + barW + 9} y={mid - 2} className="ltf-tgt-label">
                  {compact && t.id === 'OTHER' ? 'Others' : targetLabel(t.id)}
                  {!compact && <tspan className="ltf-pct" dx="6">{pct(t.value)}</tspan>}
                </text>
                <text x={rightBarX + barW + 9} y={mid + 13} className={compact ? 'ltf-tgt-name ltf-pct' : 'ltf-tgt-name'}>
                  {compact ? pct(t.value) : name}
                </text>
              </g>
            );
          })}
        </svg>
      )}
      <figcaption aria-live="polite">{caption}</figcaption>
    </figure>
  );
};

export default LookThroughFlowChart;
