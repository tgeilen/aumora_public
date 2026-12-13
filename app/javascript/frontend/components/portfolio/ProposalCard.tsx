import React from 'react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import portfolioService, { ChangeProposal, ProposalOperation } from '../../services/portfolio';
import { usePrivacy } from '../../contexts/PrivacyContext';
import { useCurrency } from '../../contexts/CurrencyContext';

const NAVY = '#000537';
const MUTED = '#71717a';
const POS = '#15803d';
const NEG = '#b91c1c';

const OP_LABEL: Record<ProposalOperation['op'], string> = { create: 'New', update: 'Change', delete: 'Remove' };
const OP_COLOR: Record<ProposalOperation['op'], string> = { create: POS, update: '#4f46e5', delete: NEG };
const STATUS: Record<ChangeProposal['status'], { label: string; color: string }> = {
  pending: { label: 'Waiting for you', color: MUTED },
  applied: { label: 'Applied', color: POS },
  rejected: { label: 'Declined', color: MUTED },
  stale: { label: 'Out of date', color: NEG },
};

const day = (d: string | null) =>
  d ? new Date(d).toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric' }) : '–';
const shares = (n: number) => n.toLocaleString('en-US', { maximumFractionDigits: 4 });

const errorMessage = (e: unknown) => {
  const r = (e as { response?: { data?: { error?: string; errors?: string[] } } }).response?.data;
  return r?.error || r?.errors?.join(', ') || 'Could not apply the changes.';
};

// Edits the chat agent proposed. Nothing is saved until the owner accepts; the
// status is read from the server, so a reopened conversation shows the outcome.
const ProposalCard: React.FC<{ data: ChangeProposal & { portfolio_id: number } }> = ({ data }) => {
  const pid = data.portfolio_id;
  const qc = useQueryClient();
  const { isPrivateMode } = usePrivacy();
  const { formatAmount } = useCurrency();
  const money = (usd: number, digits = 0) =>
    formatAmount(usd, isPrivateMode, { minimumFractionDigits: digits, maximumFractionDigits: digits });
  const key = ['proposal', pid, data.id];

  const q = useQuery({
    queryKey: key,
    queryFn: () => portfolioService.getProposal(pid, data.id),
    initialData: data,
    initialDataUpdatedAt: 0, // confirm the live status once
  });
  const proposal = q.data;

  const act = useMutation({
    mutationFn: (accept: boolean) =>
      accept ? portfolioService.applyProposal(pid, data.id) : portfolioService.rejectProposal(pid, data.id),
    onSuccess: (res, accept) => {
      qc.setQueryData(key, res);
      // Positions changed: every portfolio view is out of date.
      if (accept) qc.invalidateQueries({ predicate: (query) => query.queryKey[0] !== 'proposal' });
    },
    onError: (e) => {
      const body = (e as { response?: { data?: ChangeProposal } }).response?.data;
      if (body?.status) qc.setQueryData(key, body);
    },
  });

  const delta = proposal.operations.reduce((s, op) => s + op.value_after - op.value_before, 0);
  const status = STATUS[proposal.status];

  return (
    <div className="card card-forest" style={{ border: '1px solid #dfe3f3', maxWidth: 560 }}>
      <div className="card-body p-3 p-md-4">
        <div className="d-flex justify-content-between align-items-baseline mb-2">
          <span className="fw-semibold" style={{ color: NAVY, fontSize: '0.95rem' }}>Portfolio changes</span>
          <span style={{ fontSize: '0.78rem', fontWeight: 500, color: status.color }}>{status.label}</span>
        </div>

        {proposal.operations.map((op) => {
          const costChanged = op.op !== 'delete' && op.purchase_price_after != null && op.purchase_price_after !== op.purchase_price_before;
          const dateChanged = op.op !== 'delete' && op.purchase_date_after && op.purchase_date_after !== op.purchase_date_before;
          return (
            <div key={`${op.kind}-${op.instrument_id}`} style={{ borderTop: '1px solid #f4f4f5', padding: '8px 0' }}>
              <div className="d-flex align-items-center gap-2">
                <span style={{
                  fontSize: '0.68rem', fontWeight: 600, color: OP_COLOR[op.op], border: `1px solid ${OP_COLOR[op.op]}`,
                  borderRadius: 5, padding: '0 5px', lineHeight: '16px',
                }}>{OP_LABEL[op.op]}</span>
                <span className="text-truncate" style={{ fontWeight: 600, fontSize: '0.88rem', color: '#18181b' }}>{op.name}</span>
              </div>
              <div style={{ fontSize: '0.84rem', color: '#18181b', marginTop: 3, fontVariantNumeric: 'tabular-nums' }}>
                {op.op === 'create'
                  ? `${shares(op.shares_after)} shares · ${money(op.value_after)}`
                  : op.op === 'delete'
                    ? `${shares(op.shares_before)} shares · ${money(op.value_before)} removed`
                    : op.shares_after !== op.shares_before
                      ? `${shares(op.shares_before)} → ${shares(op.shares_after)} shares · ${money(op.value_after)}`
                      : `${shares(op.shares_after)} shares`}
              </div>
              {costChanged && (
                <div style={{ fontSize: '0.78rem', color: MUTED, fontVariantNumeric: 'tabular-nums' }}>
                  Cost per share {op.purchase_price_before != null ? `${money(op.purchase_price_before, 2)} → ` : ''}
                  {money(op.purchase_price_after!, 2)}
                </div>
              )}
              {dateChanged && (
                <div style={{ fontSize: '0.78rem', color: MUTED }}>
                  Bought {op.purchase_date_before ? `${day(op.purchase_date_before)} → ` : ''}{day(op.purchase_date_after)}
                </div>
              )}
            </div>
          );
        })}

        <div className="d-flex justify-content-between" style={{ borderTop: '1px solid #f4f4f5', paddingTop: 8 }}>
          <span style={{ fontSize: '0.78rem', color: MUTED }}>Portfolio value</span>
          <span style={{ fontSize: '0.84rem', fontWeight: 600, color: delta >= 0 ? POS : NEG, fontVariantNumeric: 'tabular-nums' }}>
            {delta >= 0 ? '+' : '−'}{money(Math.abs(delta))}
          </span>
        </div>

        {act.isError && <div style={{ fontSize: '0.8rem', color: NEG, marginTop: 8 }}>{errorMessage(act.error)}</div>}

        {proposal.status === 'pending' ? (
          <div className="d-flex gap-2 mt-3">
            <button type="button" className="btn flex-fill" disabled={act.isPending} onClick={() => act.mutate(false)}
              style={{ background: '#eef0f8', color: NAVY, fontSize: '0.85rem', fontWeight: 600 }}>
              Decline
            </button>
            <button type="button" className="btn flex-fill" disabled={act.isPending} onClick={() => act.mutate(true)}
              style={{ background: NAVY, color: '#fff', fontSize: '0.85rem', fontWeight: 600 }}>
              {act.isPending ? 'Applying…' : 'Accept'}
            </button>
          </div>
        ) : proposal.status === 'stale' ? (
          <div style={{ fontSize: '0.78rem', color: MUTED, marginTop: 8 }}>
            The portfolio changed since this was proposed. Ask again for an updated proposal.
          </div>
        ) : null}
      </div>
    </div>
  );
};

export default ProposalCard;
