import React from 'react';
import { useQuery } from '@tanstack/react-query';
import portfolioService from '../../services/portfolio';
import { usePrivacy } from '../../contexts/PrivacyContext';
import { useCurrency } from '../../contexts/CurrencyContext';
import LoadingSpinner from '../ui/LoadingSpinner';
import LookThroughFlowChart from './LookThroughFlowChart';

// Exposure tab: where the portfolio's money actually ends up, fund by fund.
const LookThroughFlowCard: React.FC<{ portfolioId: number }> = ({ portfolioId }) => {
  const { isPrivateMode } = usePrivacy();
  const { formatAmount } = useCurrency();
  const { data, isLoading, isError } = useQuery({
    queryKey: ['look-through-flow', portfolioId],
    queryFn: () => portfolioService.getLookThroughFlow(portfolioId),
    staleTime: 5 * 60 * 1000,
  });

  // A flow needs at least one fund to look through.
  if (!isLoading && (isError || !data || !data.sources.some((s) => s.kind === 'etf'))) return null;

  return (
    <div className="card card-forest mb-4">
      <div className="card-body p-3 p-md-4">
        <div className="d-flex flex-wrap justify-content-between align-items-baseline gap-2 mb-3">
          <div>
            <div className="fw-semibold" style={{ color: '#000537', fontSize: '0.95rem' }}>Where your money actually goes</div>
            <div style={{ fontSize: '0.75rem', color: '#a1a1aa', marginTop: 2 }}>
              Each position opened up to the companies inside. Point at a company to see which positions hold it.
            </div>
          </div>
        </div>
        {isLoading || !data ? (
          <div className="d-flex justify-content-center py-5"><LoadingSpinner text="Looking through your funds…" /></div>
        ) : (
          <LookThroughFlowChart
            data={data}
            formatValue={isPrivateMode ? undefined : (v) => formatAmount(v, false)}
          />
        )}
      </div>
    </div>
  );
};

export default LookThroughFlowCard;
