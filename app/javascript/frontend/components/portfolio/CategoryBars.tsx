import React, { useState } from 'react';
import { useQuery } from '@tanstack/react-query';
import portfolioService, { CategoryMember } from '../../services/portfolio';
import LoadingSpinner from '../ui/LoadingSpinner';

const FAINT = '#a1a1aa';
const STEP = 5;
const MAX = 25;

const Chevron: React.FC<{ open: boolean }> = ({ open }) => (
  <svg width="9" height="9" viewBox="0 0 16 16" fill="currentColor"
    style={{ color: FAINT, flexShrink: 0, transform: open ? 'rotate(90deg)' : 'none', transition: 'transform 0.15s' }}>
    <path d="M5.5 2.5 11 8l-5.5 5.5-1-1L9 8 4.5 3.5z" />
  </svg>
);

// Sector / region bars on the Holdings tab. A row expands to the biggest
// look-through holdings in that category ("Show more" adds 5, up to 25).
const CategoryBars: React.FC<{
  portfolioId: number;
  kind: 'industries' | 'countries';
  title: string;
  items: { name: string; value: number }[];
  isLoading?: boolean;
}> = ({ portfolioId, kind, title, items, isLoading }) => {
  const [open, setOpen] = useState<Record<string, number>>({});
  const anyOpen = Object.values(open).some(Boolean);
  const members = useQuery({
    queryKey: ['portfolio-category-members', portfolioId],
    queryFn: () => portfolioService.getCategoryMembers(portfolioId),
    enabled: anyOpen,
    staleTime: 10 * 60 * 1000,
  });
  const max = items[0]?.value ?? 1;
  const membersOf = (name: string): CategoryMember[] =>
    [...(members.data?.[kind]?.[name] || [])].sort((a, b) => b.weight - a.weight);

  return (
    <div className="card card-forest h-100">
      <div className="card-body p-3 p-md-4">
        <div className="d-flex justify-content-between align-items-baseline mb-4">
          <span className="fw-semibold" style={{ fontSize: '0.95rem', color: '#000537' }}>{title}</span>
          <span style={{ fontSize: '0.7rem', color: FAINT }}>Click a row for its biggest holdings</span>
        </div>
        {isLoading ? (
          <LoadingSpinner size="sm" text="Loading..." />
        ) : items.length === 0 ? (
          <div style={{ color: FAINT, fontSize: '0.875rem' }}>No data available</div>
        ) : (
          <div style={{ display: 'flex', flexDirection: 'column', gap: '10px' }}>
            {items.map((item) => {
              const expandable = !/^Others?\b/i.test(item.name);
              const shown = open[item.name] || 0;
              const list = shown ? membersOf(item.name) : [];
              return (
                <div key={item.name}>
                  <div
                    role={expandable ? 'button' : undefined}
                    onClick={expandable ? () => setOpen((o) => ({ ...o, [item.name]: o[item.name] ? 0 : STEP })) : undefined}
                    style={{ display: 'flex', alignItems: 'center', gap: '12px', cursor: expandable ? 'pointer' : 'default' }}
                  >
                    <span style={{ width: '160px', flexShrink: 0, display: 'flex', alignItems: 'center', gap: 6, fontSize: '0.82rem', color: '#52525b', whiteSpace: 'nowrap', overflow: 'hidden' }}>
                      {expandable ? <Chevron open={!!shown} /> : <span style={{ width: 9 }} />}
                      <span style={{ overflow: 'hidden', textOverflow: 'ellipsis' }}>{item.name}</span>
                    </span>
                    <div style={{ flex: 1, height: '6px', background: '#f4f4f5', borderRadius: '3px', overflow: 'hidden' }}>
                      <div style={{ width: `${max > 0 ? (item.value / max) * 100 : 0}%`, height: '100%', background: '#000537', borderRadius: '3px', transition: 'width 0.4s ease' }} />
                    </div>
                    <span style={{ width: '48px', flexShrink: 0, textAlign: 'right', fontSize: '0.82rem', color: '#52525b', fontVariantNumeric: 'tabular-nums', whiteSpace: 'nowrap' }}>{(item.value * 100).toFixed(1)}%</span>
                  </div>
                  {shown > 0 && (
                    <div style={{ margin: '8px 0 4px 15px', paddingLeft: 10, borderLeft: '2px solid #f4f4f5', display: 'flex', flexDirection: 'column', gap: 6 }}>
                      {members.isLoading ? (
                        <span style={{ fontSize: '0.75rem', color: FAINT }}>Loading holdings…</span>
                      ) : list.length === 0 ? (
                        <span style={{ fontSize: '0.75rem', color: FAINT }}>No single holdings available.</span>
                      ) : (
                        <>
                          {list.slice(0, shown).map((m) => (
                            <div key={m.identifier} className="d-flex justify-content-between gap-3" style={{ fontSize: '0.78rem' }}>
                              <span className="text-truncate" style={{ color: '#18181b' }} title={m.name}>{m.name}</span>
                              <span style={{ color: '#71717a', whiteSpace: 'nowrap', fontVariantNumeric: 'tabular-nums' }}>
                                {item.value > 0 ? `${Math.round((m.weight / item.value) * 100)}% of it · ` : ''}
                                {(m.weight * 100).toFixed(1)}%
                              </span>
                            </div>
                          ))}
                          {list.length > shown && shown < MAX && (
                            <button type="button" className="border-0 bg-transparent p-0 text-start"
                              onClick={() => setOpen((o) => ({ ...o, [item.name]: Math.min(MAX, shown + STEP) }))}
                              style={{ fontSize: '0.75rem', fontWeight: 600, color: '#4f46e5' }}>
                              Show more
                            </button>
                          )}
                        </>
                      )}
                    </div>
                  )}
                </div>
              );
            })}
          </div>
        )}
      </div>
    </div>
  );
};

export default CategoryBars;
